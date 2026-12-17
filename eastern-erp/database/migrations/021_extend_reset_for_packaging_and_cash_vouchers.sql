-- Eastern Trading ERP migration 009
-- Controlled reset of operational transactions. Master data, users, permissions,
-- backup history, migration history and audit history are intentionally retained.
-- Requires migrations 002-008 and a verified encrypted backup run immediately
-- before reset. This function is not a substitute for API authorization.

BEGIN;

INSERT INTO permissions(permission_code,description_ar)
VALUES('RESET_OPERATIONAL_DATA','تصفير الحركات التشغيلية بعد نسخة احتياطية مؤكدة')
ON CONFLICT(permission_code) DO NOTHING;

CREATE OR REPLACE FUNCTION eastern_reset_operational_data(
  p_actor_user_id uuid,
  p_backup_run_id uuid,
  p_confirmation text,
  p_reason text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
AS $$
DECLARE
  v_counts jsonb;
  v_backup backup_runs%ROWTYPE;
BEGIN
  IF p_confirmation IS DISTINCT FROM 'تصفير جميع الحركات' THEN
    RAISE EXCEPTION 'Reset confirmation text does not match';
  END IF;
  IF p_reason IS NULL OR length(trim(p_reason))<8 THEN
    RAISE EXCEPTION 'A reset reason of at least 8 characters is required';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM users u
    JOIN user_roles ur ON ur.user_id=u.id
    JOIN role_permissions rp ON rp.role_id=ur.role_id
    JOIN permissions p ON p.id=rp.permission_id
    WHERE u.id=p_actor_user_id
      AND u.is_active=true
      AND p.permission_code='RESET_OPERATIONAL_DATA'
  ) THEN
    RAISE EXCEPTION 'User is not authorized to reset operational data';
  END IF;

  SELECT * INTO v_backup
  FROM backup_runs
  WHERE id=p_backup_run_id
    AND status IN ('SUCCESS','RESTORE_TESTED')
    AND encrypted=true
    AND completed_at IS NOT NULL
    AND object_reference IS NOT NULL
    AND checksum_sha256 ~ '^[0-9a-fA-F]{64}$'
  FOR SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'A completed encrypted backup with a valid SHA-256 checksum is required before reset';
  END IF;

  -- Snapshot counts for the audit record. This is intentionally metadata only.
  SELECT jsonb_build_object(
    'shipments',(SELECT count(*) FROM shipments),
    'shipment_items',(SELECT count(*) FROM shipment_items),
    'shipment_costs',(SELECT count(*) FROM shipment_costs),
    'shipment_cost_allocations',(SELECT count(*) FROM shipment_cost_allocations),
    'packaging_operations',(SELECT count(*) FROM packaging_operations),
    'packaging_cost_lines',(SELECT count(*) FROM packaging_cost_lines),
    'cash_vouchers',(SELECT count(*) FROM cash_vouchers),
    'cash_voucher_lines',(SELECT count(*) FROM cash_voucher_lines),
    'advances',(SELECT count(*) FROM advances),
    'purchase_documents',(SELECT count(*) FROM purchase_documents),
    'purchase_lines',(SELECT count(*) FROM purchase_lines),
    'sales_documents',(SELECT count(*) FROM sales_documents),
    'sales_lines',(SELECT count(*) FROM sales_lines),
    'sales_margin_alerts',(SELECT count(*) FROM sales_margin_alerts),
    'inventory_movements',(SELECT count(*) FROM inventory_movements),
    'vessel_inventory_movements',(SELECT count(*) FROM vessel_inventory_movements),
    'inventory_transfers',(SELECT count(*) FROM inventory_transfers),
    'transport_trips',(SELECT count(*) FROM transport_trips),
    'advance_settlements',(SELECT count(*) FROM advance_settlements),
    'cash_transfers',(SELECT count(*) FROM cash_transfers),
    'expense_documents',(SELECT count(*) FROM expense_documents),
    'journal_entries',(SELECT count(*) FROM journal_entries),
    'journal_lines',(SELECT count(*) FROM journal_lines),
    'stock_alert_events',(SELECT count(*) FROM stock_alert_events)
  ) INTO v_counts;

  -- TRUNCATE is atomic in PostgreSQL and bypasses row-level immutability triggers
  -- only for this explicitly authorized reset operation. No CASCADE is used:
  -- if an unlisted dependency exists, PostgreSQL aborts and rolls back everything.
  TRUNCATE TABLE
    sales_margin_alerts,
    cash_voucher_lines,
    cash_vouchers,
    packaging_cost_lines,
    packaging_operations,
    stock_alert_events,
    inventory_movements,
    vessel_inventory_movements,
    journal_lines,
    sales_lines,
    purchase_lines,
    advance_settlements,
    cash_transfers,
    expense_documents,
    inventory_transfers,
    sales_documents,
    purchase_documents,
    shipment_cost_allocations,
    shipment_costs,
    shipment_items,
    shipments,
    advances,
    transport_trips,
    journal_entries
  RESTART IDENTITY;

  INSERT INTO audit_log(user_id,action,entity_type,after_data)
  VALUES(
    p_actor_user_id,
    'RESET_OPERATIONAL_DATA',
    'COMPANY_DATASET',
    jsonb_build_object(
      'backup_run_id',p_backup_run_id,
      'reason',trim(p_reason),
      'deleted_row_counts',v_counts,
      'master_data_preserved',true,
      'backup_history_preserved',true,
      'audit_history_preserved',true,
      'reset_at',now()
    )
  );

  RETURN jsonb_build_object(
    'status','SUCCESS',
    'backup_run_id',p_backup_run_id,
    'deleted_row_counts',v_counts,
    'master_data_preserved',true,
    'audit_history_preserved',true
  );
END $$;

REVOKE ALL ON FUNCTION eastern_reset_operational_data(uuid,uuid,text,text) FROM PUBLIC;

COMMENT ON FUNCTION eastern_reset_operational_data(uuid,uuid,text,text) IS
'Admin-only transactional reset of operational records. Requires RESET_OPERATIONAL_DATA permission, exact typed confirmation, reason and a completed encrypted backup with SHA-256 checksum. Preserves master data, users, backup history and audit history, including bulk/packaged presentation definitions.';

COMMIT;
