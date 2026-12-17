-- Eastern Trading ERP migration 006
-- On-vessel inventory ledger and atomic vessel-sale posting.
-- Supports partial vessel receipts and sales linked to the exact shipment item.

BEGIN;

CREATE TABLE IF NOT EXISTS vessel_inventory_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  movement_no varchar(80) NOT NULL UNIQUE,
  movement_date date NOT NULL,
  shipment_item_id uuid NOT NULL REFERENCES shipment_items(id),
  item_id uuid NOT NULL REFERENCES items(id),
  movement_type text NOT NULL CHECK(movement_type IN ('RECEIPT','SALE','REVERSAL')),
  quantity_in numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_in>=0),
  quantity_out numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_out>=0),
  unit_cost_usd numeric(20,6) NOT NULL CHECK(unit_cost_usd>=0),
  total_cost_usd numeric(20,2) NOT NULL CHECK(total_cost_usd>=0),
  source_type text,
  source_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((quantity_in=0) <> (quantity_out=0))
);

CREATE INDEX IF NOT EXISTS vessel_inventory_item_balance_idx
  ON vessel_inventory_movements(shipment_item_id,movement_date,created_at);

CREATE UNIQUE INDEX IF NOT EXISTS vessel_sale_line_once_idx
  ON vessel_inventory_movements(source_id)
  WHERE source_type='VESSEL_SALE_LINE';

CREATE OR REPLACE VIEW eastern_vessel_inventory_balance AS
SELECT
  vim.shipment_item_id,
  si.shipment_id,
  vim.item_id,
  i.sku,
  i.name_ar AS item_name_ar,
  i.base_unit_code,
  SUM(vim.quantity_in-vim.quantity_out) AS quantity_on_vessel,
  SUM(vim.total_cost_usd) FILTER (WHERE vim.quantity_in>0)
    - SUM(vim.total_cost_usd) FILTER (WHERE vim.quantity_out>0) AS value_on_vessel_usd,
  CASE WHEN SUM(vim.quantity_in-vim.quantity_out)>0 THEN
    (SUM(vim.total_cost_usd) FILTER (WHERE vim.quantity_in>0)
     - SUM(vim.total_cost_usd) FILTER (WHERE vim.quantity_out>0))
     / SUM(vim.quantity_in-vim.quantity_out)
  ELSE 0 END AS average_cost_usd_per_base_unit
FROM vessel_inventory_movements vim
JOIN shipment_items si ON si.id=vim.shipment_item_id
JOIN items i ON i.id=vim.item_id
GROUP BY vim.shipment_item_id,si.shipment_id,vim.item_id,i.sku,i.name_ar,i.base_unit_code;

CREATE OR REPLACE FUNCTION eastern_guard_vessel_movement()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_on_hand numeric(20,4);
  v_value numeric(20,2);
  v_expected_item uuid;
  v_lock bigint;
BEGIN
  IF TG_OP<>'INSERT' THEN
    RAISE EXCEPTION 'Vessel inventory movements are immutable; use a documented reversal';
  END IF;

  SELECT item_id INTO v_expected_item FROM shipment_items WHERE id=NEW.shipment_item_id;
  IF NOT FOUND OR v_expected_item<>NEW.item_id THEN
    RAISE EXCEPTION 'Vessel movement item does not match shipment item';
  END IF;

  v_lock:=hashtextextended(NEW.shipment_item_id::text,0);
  PERFORM pg_advisory_xact_lock(v_lock);

  SELECT COALESCE(sum(quantity_in-quantity_out),0),
         COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_in>0),0)
          -COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_out>0),0)
    INTO v_on_hand,v_value
  FROM vessel_inventory_movements WHERE shipment_item_id=NEW.shipment_item_id;

  IF NEW.quantity_out>0 THEN
    IF NEW.quantity_out>v_on_hand THEN
      RAISE EXCEPTION 'Insufficient on-vessel quantity. Available %, requested %',v_on_hand,NEW.quantity_out;
    END IF;
    IF v_on_hand<=0 OR v_value<0 THEN RAISE EXCEPTION 'Invalid on-vessel valuation'; END IF;
    NEW.total_cost_usd:=CASE WHEN NEW.quantity_out=v_on_hand THEN v_value
      ELSE round(NEW.quantity_out*(v_value/v_on_hand),2) END;
    NEW.unit_cost_usd:=round(NEW.total_cost_usd/NEW.quantity_out,6);
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_vessel_movement_guard ON vessel_inventory_movements;
CREATE TRIGGER eastern_vessel_movement_guard
BEFORE INSERT OR UPDATE OR DELETE ON vessel_inventory_movements
FOR EACH ROW EXECUTE FUNCTION eastern_guard_vessel_movement();

CREATE OR REPLACE FUNCTION eastern_receive_to_vessel(
  p_movement_no varchar,
  p_shipment_item_id uuid,
  p_quantity numeric,
  p_movement_date date
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_line shipment_items%ROWTYPE;
  v_item items%ROWTYPE;
  v_allocated_cost numeric(20,2);
  v_expected_cost numeric(20,2);
  v_allocated_shipment_cost numeric(20,2);
  v_total_qty numeric(20,4);
  v_already_received numeric(20,4);
  v_unit_cost numeric(20,6);
  v_id uuid;
BEGIN
  IF p_quantity IS NULL OR p_quantity<=0 THEN RAISE EXCEPTION 'Receipt quantity must be positive'; END IF;
  SELECT * INTO v_line FROM shipment_items WHERE id=p_shipment_item_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipment item not found'; END IF;
  SELECT * INTO v_item FROM items WHERE id=v_line.item_id;

  SELECT COALESCE(sum(allocated_amount_usd),0)
    INTO v_allocated_cost
  FROM shipment_cost_allocations sca
  JOIN shipment_costs sc ON sc.id=sca.shipment_cost_id
  WHERE sca.shipment_item_id=v_line.id AND sc.is_capitalizable=true;

  SELECT COALESCE(sum(amount_usd),0)
    INTO v_expected_cost
  FROM shipment_costs
  WHERE shipment_id=v_line.shipment_id AND is_capitalizable=true;

  SELECT COALESCE(sum(sca.allocated_amount_usd),0)
    INTO v_allocated_shipment_cost
  FROM shipment_cost_allocations sca
  JOIN shipment_costs sc ON sc.id=sca.shipment_cost_id
  WHERE sc.shipment_id=v_line.shipment_id AND sc.is_capitalizable=true;

  IF round(v_expected_cost,2)<>round(v_allocated_shipment_cost,2) THEN
    RAISE EXCEPTION 'Cannot receive shipment item before all capitalizable shipment costs are fully allocated';
  END IF;

  v_total_qty:=round(v_line.quantity,4);
  SELECT COALESCE(sum(quantity_in),0)-COALESCE(sum(quantity_out),0)
    INTO v_already_received
  FROM vessel_inventory_movements WHERE shipment_item_id=v_line.id;

  IF v_already_received+p_quantity>v_total_qty THEN
    RAISE EXCEPTION 'Receipt exceeds ordered shipment quantity. Remaining %',v_total_qty-v_already_received;
  END IF;
  IF v_total_qty<=0 THEN RAISE EXCEPTION 'Invalid shipment item quantity'; END IF;

  v_unit_cost:=round((v_line.line_value_usd+v_allocated_cost)/v_total_qty,6);

  INSERT INTO vessel_inventory_movements(
    movement_no,movement_date,shipment_item_id,item_id,movement_type,
    quantity_in,quantity_out,unit_cost_usd,total_cost_usd,source_type,source_id
  ) VALUES (
    p_movement_no,p_movement_date,v_line.id,v_line.item_id,'RECEIPT',
    p_quantity,0,v_unit_cost,round(p_quantity*v_unit_cost,2),'SHIPMENT_ITEM',v_line.id
  ) RETURNING id INTO v_id;

  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION eastern_post_vessel_sale(
  p_sales_document_id uuid,
  p_posted_by uuid
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_doc sales_documents%ROWTYPE;
  v_line sales_lines%ROWTYPE;
  v_item items%ROWTYPE;
  v_customer_account uuid;
  v_entry_id uuid;
  v_move_id uuid;
  v_cost numeric(20,2);
  v_count integer;
  v_sum_currency numeric(20,2);
  v_sum_usd numeric(20,2);
  v_no integer:=1;
  v_total_cost numeric(20,2):=0;
BEGIN
  SELECT * INTO v_doc FROM sales_documents WHERE id=p_sales_document_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sales document not found'; END IF;
  IF v_doc.status<>'DRAFT' THEN RAISE EXCEPTION 'Only draft sales documents can be posted'; END IF;
  IF v_doc.sale_channel<>'VESSEL' OR v_doc.warehouse_id IS NOT NULL THEN
    RAISE EXCEPTION 'This function is only for vessel sales';
  END IF;

  SELECT control_account_id INTO v_customer_account
  FROM counterparties WHERE id=v_doc.customer_id AND is_active=true;
  IF v_customer_account IS NULL THEN RAISE EXCEPTION 'Customer has no active control account'; END IF;

  SELECT count(*),COALESCE(sum(line_total_currency),0),COALESCE(sum(line_total_usd),0)
  INTO v_count,v_sum_currency,v_sum_usd FROM sales_lines WHERE document_id=v_doc.id;
  IF v_count=0 OR round(v_sum_currency,2)<>round(v_doc.subtotal_currency,2)
     OR round(v_sum_usd,2)<>round(v_doc.subtotal_usd,2) THEN
    RAISE EXCEPTION 'Sales lines do not reconcile to document totals';
  END IF;
  IF EXISTS(SELECT 1 FROM sales_lines WHERE document_id=v_doc.id AND shipment_item_id IS NULL) THEN
    RAISE EXCEPTION 'Every vessel-sale line must identify its shipment item';
  END IF;

  INSERT INTO journal_entries(entry_no,entry_date,source_type,source_id,description,status,created_by)
  VALUES(v_doc.document_no||'-GL',v_doc.document_date,'SALES_DOCUMENT',v_doc.id,
    'ترحيل بيع من ظهر السفينة '||v_doc.document_no,'DRAFT',p_posted_by)
  RETURNING id INTO v_entry_id;

  INSERT INTO journal_lines(
    journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,
    debit_currency,credit_currency,debit_usd,credit_usd,line_description
  ) VALUES(v_entry_id,v_no,v_customer_account,v_doc.customer_id,v_doc.currency_code,v_doc.exchange_rate,
    v_doc.subtotal_currency,0,v_doc.subtotal_usd,0,'ذمم العميل');
  v_no:=v_no+1;

  FOR v_line IN SELECT * FROM sales_lines WHERE document_id=v_doc.id ORDER BY id LOOP
    SELECT * INTO v_item FROM items WHERE id=v_line.item_id;
    IF v_line.shipment_item_id NOT IN (
      SELECT id FROM shipment_items WHERE id=v_line.shipment_item_id AND item_id=v_line.item_id
    ) THEN RAISE EXCEPTION 'Shipment item does not match sale item'; END IF;
    IF v_item.inventory_account_id IS NULL OR v_item.cogs_account_id IS NULL OR v_item.revenue_account_id IS NULL THEN
      RAISE EXCEPTION 'Item accounting accounts are incomplete';
    END IF;

    INSERT INTO vessel_inventory_movements(
      movement_no,movement_date,shipment_item_id,item_id,movement_type,
      quantity_in,quantity_out,unit_cost_usd,total_cost_usd,source_type,source_id
    ) VALUES('VESSEL-SALE-'||replace(v_line.id::text,'-',''),
      v_doc.document_date,v_line.shipment_item_id,v_line.item_id,'SALE',
      0,v_line.quantity,0,0,'VESSEL_SALE_LINE',v_line.id)
    RETURNING id INTO v_move_id;

    SELECT total_cost_usd INTO v_cost FROM vessel_inventory_movements WHERE id=v_move_id;
    UPDATE sales_lines SET cost_of_goods_usd=v_cost WHERE id=v_line.id;
    v_total_cost:=v_total_cost+v_cost;

    INSERT INTO journal_lines(
      journal_entry_id,line_no,account_id,party_id,shipment_id,currency_code,exchange_rate,
      debit_currency,credit_currency,debit_usd,credit_usd,line_description
    ) VALUES(v_entry_id,v_no,v_item.revenue_account_id,v_doc.customer_id,v_doc.shipment_id,
      v_doc.currency_code,v_doc.exchange_rate,0,v_line.line_total_currency,0,v_line.line_total_usd,
      'إيراد بيع من السفينة '||v_item.name_ar);
    v_no:=v_no+1;

    INSERT INTO journal_lines(
      journal_entry_id,line_no,account_id,shipment_id,currency_code,exchange_rate,
      debit_currency,credit_currency,debit_usd,credit_usd,line_description
    ) VALUES
      (v_entry_id,v_no,v_item.cogs_account_id,v_doc.shipment_id,'USD',1,0,0,v_cost,0,'تكلفة بضاعة مباعة '||v_item.name_ar),
      (v_entry_id,v_no+1,v_item.inventory_account_id,v_doc.shipment_id,'USD',1,0,0,0,v_cost,'تخفيض بضاعة على ظهر السفينة '||v_item.name_ar);
    v_no:=v_no+2;
  END LOOP;

  UPDATE journal_entries SET status='POSTED',posted_at=now(),posted_by=p_posted_by WHERE id=v_entry_id;
  UPDATE sales_documents SET status='POSTED',journal_entry_id=v_entry_id WHERE id=v_doc.id;
  INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data)
  VALUES(p_posted_by,'POST','SALES_DOCUMENT',v_doc.id,
    jsonb_build_object('channel','VESSEL','journal_entry_id',v_entry_id,'total_cogs_usd',v_total_cost));
  RETURN v_entry_id;
END $$;

COMMENT ON FUNCTION eastern_receive_to_vessel IS
'Receives all or part of a shipment item into on-vessel inventory at supplier cost plus capitalizable costs allocated to that shipment item.';
COMMENT ON FUNCTION eastern_post_vessel_sale IS
'Posts a vessel sale atomically against on-vessel inventory, customer receivable, revenue, COGS, inventory and audit log.';

COMMIT;
