-- Eastern Trading ERP migration 011
-- Keep on-vessel goods in their dedicated inventory control account.
BEGIN;
ALTER TABLE items
  ADD COLUMN IF NOT EXISTS vessel_inventory_account_id uuid REFERENCES accounts(id);
UPDATE items
SET vessel_inventory_account_id=(SELECT id FROM accounts WHERE code='11302')
WHERE vessel_inventory_account_id IS NULL
  AND EXISTS(SELECT 1 FROM accounts WHERE code='11302');

CREATE OR REPLACE FUNCTION eastern_set_item_vessel_inventory_account()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.vessel_inventory_account_id IS NULL THEN
    SELECT id INTO NEW.vessel_inventory_account_id FROM accounts WHERE code='11302' AND is_active=true;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS eastern_item_vessel_account_default ON items;
CREATE TRIGGER eastern_item_vessel_account_default
BEFORE INSERT OR UPDATE OF vessel_inventory_account_id ON items
FOR EACH ROW EXECUTE FUNCTION eastern_set_item_vessel_inventory_account();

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
    IF COALESCE(v_item.vessel_inventory_account_id,v_item.inventory_account_id) IS NULL OR v_item.cogs_account_id IS NULL OR v_item.revenue_account_id IS NULL THEN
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
      (v_entry_id,v_no+1,COALESCE(v_item.vessel_inventory_account_id,v_item.inventory_account_id),v_doc.shipment_id,'USD',1,0,0,0,v_cost,'تخفيض بضاعة على ظهر السفينة '||v_item.name_ar);
    v_no:=v_no+2;
  END LOOP;

  UPDATE journal_entries SET status='POSTED',posted_at=now(),posted_by=p_posted_by WHERE id=v_entry_id;
  UPDATE sales_documents SET status='POSTED',journal_entry_id=v_entry_id WHERE id=v_doc.id;
  INSERT INTO audit_log(user_id,action,entity_type,entity_id,after_data)
  VALUES(p_posted_by,'POST','SALES_DOCUMENT',v_doc.id,
    jsonb_build_object('channel','VESSEL','journal_entry_id',v_entry_id,'total_cogs_usd',v_total_cost));
  RETURN v_entry_id;
END $$;

COMMENT ON COLUMN items.vessel_inventory_account_id IS
'Dedicated GL control account for goods physically on the vessel; defaults to chart account 11302.';
COMMIT;
