-- Eastern Trading ERP migration 005
-- Atomic warehouse-sale posting: stock issue, weighted-average COGS and balanced GL entry.
-- Requires migrations 002, 003 and 004. Apply in a PostgreSQL staging database first.

BEGIN;

CREATE UNIQUE INDEX IF NOT EXISTS inventory_sale_line_once_idx
  ON inventory_movements(source_id)
  WHERE source_type='SALE_LINE';

CREATE OR REPLACE FUNCTION eastern_guard_sales_document()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_status text;
  v_document_id uuid;
BEGIN
  IF TG_TABLE_NAME='sales_documents' THEN
    IF TG_OP='DELETE' THEN
      IF OLD.status='POSTED' THEN RAISE EXCEPTION 'Posted sales documents are immutable'; END IF;
      RETURN OLD;
    END IF;
    IF TG_OP='UPDATE' AND OLD.status='POSTED' THEN
      RAISE EXCEPTION 'Posted sales documents are immutable; reverse the posting instead';
    END IF;
    RETURN NEW;
  END IF;

  v_document_id := CASE WHEN TG_OP='DELETE' THEN OLD.document_id ELSE NEW.document_id END;
  SELECT status INTO v_status FROM sales_documents WHERE id=v_document_id;
  IF v_status='POSTED' THEN
    RAISE EXCEPTION 'Lines of a posted sales document are immutable';
  END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_sales_document_guard ON sales_documents;
CREATE TRIGGER eastern_sales_document_guard
BEFORE UPDATE OR DELETE ON sales_documents
FOR EACH ROW EXECUTE FUNCTION eastern_guard_sales_document();

DROP TRIGGER IF EXISTS eastern_sales_lines_guard ON sales_lines;
CREATE TRIGGER eastern_sales_lines_guard
BEFORE INSERT OR UPDATE OR DELETE ON sales_lines
FOR EACH ROW EXECUTE FUNCTION eastern_guard_sales_document();

CREATE OR REPLACE FUNCTION eastern_post_warehouse_sale(
  p_sales_document_id uuid,
  p_posted_by uuid
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_doc sales_documents%ROWTYPE;
  v_line sales_lines%ROWTYPE;
  v_item items%ROWTYPE;
  v_customer_account uuid;
  v_entry_id uuid;
  v_movement_id uuid;
  v_cost numeric(20,2);
  v_line_count integer;
  v_lines_currency numeric(20,2);
  v_lines_usd numeric(20,2);
  v_total_cost numeric(20,2) := 0;
  v_line_no integer := 1;
BEGIN
  SELECT * INTO v_doc
  FROM sales_documents
  WHERE id=p_sales_document_id
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Sales document not found'; END IF;
  IF v_doc.status<>'DRAFT' THEN RAISE EXCEPTION 'Only draft sales documents can be posted'; END IF;
  IF v_doc.sale_channel<>'WAREHOUSE' OR v_doc.warehouse_id IS NULL THEN
    RAISE EXCEPTION 'This posting function is for warehouse sales only; vessel-sale stock accounting requires the vessel inventory ledger';
  END IF;

  SELECT control_account_id INTO v_customer_account
  FROM counterparties WHERE id=v_doc.customer_id AND is_active=true;
  IF v_customer_account IS NULL THEN RAISE EXCEPTION 'Customer has no active control account'; END IF;

  SELECT count(*),COALESCE(sum(line_total_currency),0),COALESCE(sum(line_total_usd),0)
    INTO v_line_count,v_lines_currency,v_lines_usd
  FROM sales_lines WHERE document_id=v_doc.id;
  IF v_line_count=0 THEN RAISE EXCEPTION 'Sales document has no lines'; END IF;
  IF round(v_lines_currency,2)<>round(v_doc.subtotal_currency,2)
     OR round(v_lines_usd,2)<>round(v_doc.subtotal_usd,2) THEN
    RAISE EXCEPTION 'Sales document totals do not match its detail lines';
  END IF;

  IF EXISTS (
    SELECT 1 FROM sales_lines sl JOIN items i ON i.id=sl.item_id
    WHERE sl.document_id=v_doc.id
      AND (i.inventory_account_id IS NULL OR i.cogs_account_id IS NULL OR i.revenue_account_id IS NULL)
  ) THEN
    RAISE EXCEPTION 'Every sold item must have inventory, COGS and revenue accounts configured';
  END IF;

  INSERT INTO journal_entries(entry_no,entry_date,source_type,source_id,description,status,created_by)
  VALUES (v_doc.document_no || '-GL',v_doc.document_date,'SALES_DOCUMENT',v_doc.id,
          'ترحيل فاتورة مبيعات ' || v_doc.document_no,'DRAFT',p_posted_by)
  RETURNING id INTO v_entry_id;

  -- Debit customer receivable for the complete invoice value.
  INSERT INTO journal_lines(
    journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,
    debit_currency,credit_currency,debit_usd,credit_usd,line_description
  ) VALUES (
    v_entry_id,v_line_no,v_customer_account,v_doc.customer_id,v_doc.currency_code,v_doc.exchange_rate,
    v_doc.subtotal_currency,0,v_doc.subtotal_usd,0,'ذمم العميل'
  );
  v_line_no := v_line_no+1;

  FOR v_line IN
    SELECT * FROM sales_lines WHERE document_id=v_doc.id ORDER BY id
  LOOP
    SELECT * INTO v_item FROM items WHERE id=v_line.item_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Item % not found',v_line.item_id; END IF;

    v_movement_id := eastern_post_stock_movement(
      v_doc.document_no || '-' || left(replace(v_line.id::text,'-',''),20),
      v_doc.document_date,v_line.item_id,v_doc.warehouse_id,'SALE',
      v_line.quantity,v_item.base_unit_code,NULL,'SALE_LINE',v_line.id,
      'صرف بضاعة بموجب فاتورة ' || v_doc.document_no
    );

    SELECT total_cost_usd INTO v_cost
    FROM inventory_movements WHERE id=v_movement_id;

    UPDATE sales_lines SET cost_of_goods_usd=v_cost WHERE id=v_line.id;
    v_total_cost := v_total_cost+v_cost;

    -- Credit revenue in invoice currency and USD base currency.
    INSERT INTO journal_lines(
      journal_entry_id,line_no,account_id,party_id,shipment_id,currency_code,exchange_rate,
      debit_currency,credit_currency,debit_usd,credit_usd,line_description
    ) VALUES (
      v_entry_id,v_line_no,v_item.revenue_account_id,v_doc.customer_id,v_doc.shipment_id,
      v_doc.currency_code,v_doc.exchange_rate,0,v_line.line_total_currency,0,v_line.line_total_usd,
      'إيراد مبيعات ' || v_item.name_ar
    );
    v_line_no := v_line_no+1;

    -- Debit cost of goods sold and credit inventory at the exact cost assigned to the stock issue.
    INSERT INTO journal_lines(
      journal_entry_id,line_no,account_id,shipment_id,currency_code,exchange_rate,
      debit_currency,credit_currency,debit_usd,credit_usd,line_description
    ) VALUES
      (v_entry_id,v_line_no,v_item.cogs_account_id,v_doc.shipment_id,'USD',1,0,0,v_cost,0,
       'تكلفة بضاعة مباعة ' || v_item.name_ar),
      (v_entry_id,v_line_no+1,v_item.inventory_account_id,v_doc.shipment_id,'USD',1,0,0,0,v_cost,
       'تخفيض المخزون ' || v_item.name_ar);
    v_line_no := v_line_no+2;
  END LOOP;

  UPDATE journal_entries
  SET status='POSTED',posted_at=now(),posted_by=p_posted_by
  WHERE id=v_entry_id;

  UPDATE sales_documents
  SET status='POSTED',journal_entry_id=v_entry_id
  WHERE id=v_doc.id;

  INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data)
  VALUES (p_posted_by,'POST','SALES_DOCUMENT',v_doc.id,
          jsonb_build_object('journal_entry_id',v_entry_id,'total_cogs_usd',v_total_cost));

  RETURN v_entry_id;
END $$;

COMMENT ON FUNCTION eastern_post_warehouse_sale IS
'Atomically posts a warehouse sale: weighted-average stock issue, sales-line COGS, customer/revenue/COGS/inventory journal lines, immutable posted document, and audit record. Any failure rolls back the complete transaction.';

COMMIT;
