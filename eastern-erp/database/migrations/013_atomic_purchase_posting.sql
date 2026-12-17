-- Eastern Trading ERP migration 013
-- Atomic direct-to-warehouse purchase posting.
BEGIN;

CREATE UNIQUE INDEX IF NOT EXISTS eastern_purchase_line_receipt_source_uq
ON inventory_movements(source_type,source_id)
WHERE source_type='PURCHASE_LINE';

CREATE OR REPLACE FUNCTION eastern_validate_purchase_posting_transition()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_journal_status text;
  v_lines integer;
  v_missing integer;
BEGIN
  IF TG_OP='INSERT' AND NEW.status='POSTED' THEN
    RAISE EXCEPTION 'Purchase documents must be posted through eastern_post_purchase_document';
  END IF;
  IF TG_OP='UPDATE' AND OLD.status='POSTED' AND NEW IS DISTINCT FROM OLD THEN
    RAISE EXCEPTION 'Posted purchase documents are immutable; use a reversal workflow';
  END IF;
  IF NEW.status='POSTED' THEN
    IF NEW.journal_entry_id IS NULL THEN RAISE EXCEPTION 'Posted purchase requires a journal entry'; END IF;
    SELECT status INTO v_journal_status FROM journal_entries WHERE id=NEW.journal_entry_id;
    IF v_journal_status IS DISTINCT FROM 'POSTED' THEN RAISE EXCEPTION 'Purchase journal must be posted first'; END IF;
    SELECT count(*) INTO v_lines FROM purchase_lines WHERE document_id=NEW.id;
    IF v_lines=0 THEN RAISE EXCEPTION 'Purchase document has no lines'; END IF;
    SELECT count(*) INTO v_missing
    FROM purchase_lines pl
    WHERE pl.document_id=NEW.id
      AND NOT EXISTS (
        SELECT 1 FROM inventory_movements im
        WHERE im.source_type='PURCHASE_LINE' AND im.source_id=pl.id
          AND im.movement_type='RECEIPT'
          AND im.warehouse_id=NEW.warehouse_id
          AND im.quantity_in=pl.quantity
      );
    IF v_missing>0 THEN RAISE EXCEPTION 'Purchase receipt movements do not match all purchase lines'; END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_purchase_posting_guard ON purchase_documents;
CREATE TRIGGER eastern_purchase_posting_guard
BEFORE INSERT OR UPDATE ON purchase_documents
FOR EACH ROW EXECUTE FUNCTION eastern_validate_purchase_posting_transition();

CREATE OR REPLACE FUNCTION eastern_guard_purchase_line_mutation()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_status text; v_document_id uuid;
BEGIN
  v_document_id:=CASE WHEN TG_OP='DELETE' THEN OLD.document_id ELSE NEW.document_id END;
  SELECT status INTO v_status FROM purchase_documents WHERE id=v_document_id;
  IF v_status='POSTED' THEN RAISE EXCEPTION 'Lines of a posted purchase are immutable'; END IF;
  IF TG_OP='DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
END $$;

DROP TRIGGER IF EXISTS eastern_purchase_line_immutable ON purchase_lines;
CREATE TRIGGER eastern_purchase_line_immutable
BEFORE INSERT OR UPDATE OR DELETE ON purchase_lines
FOR EACH ROW EXECUTE FUNCTION eastern_guard_purchase_line_mutation();

CREATE OR REPLACE FUNCTION eastern_post_purchase_document(
  p_document_id uuid,
  p_posted_by uuid
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_doc purchase_documents%ROWTYPE;
  v_supplier_account uuid;
  v_journal_id uuid;
  v_line purchase_lines%ROWTYPE;
  v_item items%ROWTYPE;
  v_line_count integer:=0;
  v_total_currency numeric(20,2):=0;
  v_total_usd numeric(20,2):=0;
  v_no integer:=1;
BEGIN
  SELECT * INTO v_doc FROM purchase_documents WHERE id=p_document_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase document not found'; END IF;
  IF v_doc.status='POSTED' THEN RETURN v_doc.journal_entry_id; END IF;
  IF v_doc.status<>'DRAFT' THEN RAISE EXCEPTION 'Only draft purchases can be posted'; END IF;
  IF v_doc.shipment_id IS NOT NULL THEN
    RAISE EXCEPTION 'Shipment-linked imports must use shipment receipt and landed-cost workflow, not direct purchase receipt';
  END IF;
  IF v_doc.warehouse_id IS NULL THEN RAISE EXCEPTION 'A destination warehouse is required'; END IF;

  SELECT control_account_id INTO v_supplier_account
  FROM counterparties WHERE id=v_doc.supplier_id AND is_active=true;
  IF v_supplier_account IS NULL THEN RAISE EXCEPTION 'Supplier control account is missing'; END IF;

  FOR v_line IN SELECT * FROM purchase_lines WHERE document_id=v_doc.id ORDER BY id LOOP
    SELECT * INTO v_item FROM items WHERE id=v_line.item_id AND is_active=true;
    IF NOT FOUND OR v_item.inventory_account_id IS NULL OR v_item.base_unit_code IS NULL THEN
      RAISE EXCEPTION 'Purchase item is inactive or its inventory account is missing';
    END IF;
    IF v_line.quantity<=0 OR v_line.line_total_usd<0 THEN RAISE EXCEPTION 'Invalid purchase line quantity or value'; END IF;
    PERFORM eastern_post_stock_movement(
      'PUR-'||replace(v_line.id::text,'-',''),
      v_doc.document_date,
      v_line.item_id,
      v_doc.warehouse_id,
      'RECEIPT',
      v_line.quantity,
      v_item.base_unit_code,
      CASE WHEN v_line.quantity=0 THEN 0 ELSE round(v_line.line_total_usd/v_line.quantity,6) END,
      'PURCHASE_LINE',
      v_line.id,
      'استلام مشتريات: '||v_doc.document_no
    );
    v_total_currency:=v_total_currency+v_line.line_total_currency;
    v_total_usd:=v_total_usd+v_line.line_total_usd;
    v_line_count:=v_line_count+1;
  END LOOP;
  IF v_line_count=0 THEN RAISE EXCEPTION 'Purchase document has no lines'; END IF;
  IF round(v_total_currency,2)<>round(v_doc.subtotal_currency,2)
     OR round(v_total_usd,2)<>round(v_doc.subtotal_usd,2) THEN
    RAISE EXCEPTION 'Purchase header totals do not match its lines';
  END IF;

  INSERT INTO journal_entries(entry_no,entry_date,source_type,source_id,description,status,created_by)
  VALUES('PUR-'||replace(v_doc.id::text,'-',''),v_doc.document_date,'PURCHASE',v_doc.id,
    'ترحيل فاتورة شراء '||v_doc.document_no,'DRAFT',p_posted_by)
  RETURNING id INTO v_journal_id;

  FOR v_line IN SELECT * FROM purchase_lines WHERE document_id=v_doc.id ORDER BY id LOOP
    SELECT * INTO v_item FROM items WHERE id=v_line.item_id;
    INSERT INTO journal_lines(
      journal_entry_id,line_no,account_id,currency_code,exchange_rate,
      debit_currency,credit_currency,debit_usd,credit_usd,line_description
    ) VALUES(
      v_journal_id,v_no,v_item.inventory_account_id,v_doc.currency_code,v_doc.exchange_rate,
      v_line.line_total_currency,0,v_line.line_total_usd,0,'مخزون - '||v_item.name_ar
    );
    v_no:=v_no+1;
  END LOOP;
  INSERT INTO journal_lines(
    journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,
    debit_currency,credit_currency,debit_usd,credit_usd,line_description
  ) VALUES(
    v_journal_id,v_no,v_supplier_account,v_doc.supplier_id,v_doc.currency_code,v_doc.exchange_rate,
    0,v_doc.subtotal_currency,0,v_doc.subtotal_usd,'ذمم المورد - '||v_doc.document_no
  );

  UPDATE journal_entries SET status='POSTED',posted_at=now(),posted_by=p_posted_by WHERE id=v_journal_id;
  UPDATE purchase_documents SET journal_entry_id=v_journal_id,status='POSTED' WHERE id=v_doc.id;
  RETURN v_journal_id;
END $$;

COMMENT ON FUNCTION eastern_post_purchase_document(uuid,uuid) IS
'Atomically posts a direct warehouse purchase: receipt movements, inventory debit, supplier payable credit and immutable posted document. Shipment-linked import purchases are handled by the landed-cost shipment workflow.';
COMMIT;
