-- Migration 014: packaged/bulk presentation selection on warehouse sales.
BEGIN;
ALTER TABLE public.sales_lines
 ADD COLUMN IF NOT EXISTS stock_variant_id uuid REFERENCES public.item_stock_variants(id);

CREATE OR REPLACE FUNCTION public.eastern_default_sales_line_variant()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_item uuid;
BEGIN
 IF NEW.stock_variant_id IS NULL THEN
  SELECT id INTO NEW.stock_variant_id FROM public.item_stock_variants
  WHERE item_id=NEW.item_id AND is_default=true AND is_active=true;
 END IF;
 SELECT item_id INTO v_item FROM public.item_stock_variants WHERE id=NEW.stock_variant_id AND is_active=true;
 IF v_item IS DISTINCT FROM NEW.item_id THEN
  RAISE EXCEPTION 'Selected stock presentation does not belong to this sales item';
 END IF;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS eastern_00_sales_line_variant_default ON public.sales_lines;
CREATE TRIGGER eastern_00_sales_line_variant_default
BEFORE INSERT OR UPDATE OF item_id,stock_variant_id ON public.sales_lines
FOR EACH ROW EXECUTE FUNCTION public.eastern_default_sales_line_variant();

CREATE OR REPLACE FUNCTION public.eastern_post_stock_movement_variant(
 p_variant_id uuid,p_movement_no varchar,p_movement_date date,p_item_id uuid,p_warehouse_id uuid,
 p_movement_type text,p_quantity numeric,p_unit_code varchar,p_unit_cost_usd numeric,p_source_type text,p_source_id uuid,p_notes text
) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_id uuid; v_in numeric(20,4):=0; v_out numeric(20,4):=0;
BEGIN
 IF p_movement_type IN ('RECEIPT','TRANSFER_IN') THEN v_in:=p_quantity;
 ELSIF p_movement_type IN ('ISSUE','TRANSFER_OUT','SALE') THEN v_out:=p_quantity;
 ELSE RAISE EXCEPTION 'Unsupported stock movement type'; END IF;
 INSERT INTO public.inventory_movements(
  movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,
  quantity_in,quantity_out,unit_cost_usd,total_cost_usd,entered_quantity,entered_unit_code,source_type,source_id
 ) VALUES(
  p_movement_no,p_movement_date,p_item_id,p_variant_id,p_warehouse_id,p_movement_type,
  v_in,v_out,COALESCE(p_unit_cost_usd,0),0,p_quantity,p_unit_code,p_source_type,p_source_id
 ) RETURNING id INTO v_id;
 RETURN v_id;
END $$;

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

    v_movement_id := eastern_post_stock_movement_variant(
      v_line.stock_variant_id,'SALE-' || replace(v_line.id::text,'-',''),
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
REVOKE EXECUTE ON FUNCTION public.eastern_post_stock_movement_variant(uuid,character varying,date,uuid,uuid,text,numeric,character varying,numeric,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.eastern_post_stock_movement_variant(uuid,character varying,date,uuid,uuid,text,numeric,character varying,numeric,text,uuid,text) TO service_role;
COMMIT;
