-- Eastern Trading ERP migration 002
-- Operational documents, advances settlement, cash transfers and enforceable posting rules.
-- PostgreSQL 14+. Review and test on a staging database before production.

CREATE TABLE IF NOT EXISTS purchase_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_no varchar(60) NOT NULL UNIQUE,
  document_date date NOT NULL,
  supplier_id uuid NOT NULL REFERENCES counterparties(id),
  shipment_id uuid REFERENCES shipments(id),
  warehouse_id uuid REFERENCES warehouses(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  status text NOT NULL DEFAULT 'DRAFT' CHECK(status IN ('DRAFT','POSTED','CANCELLED')),
  subtotal_currency numeric(20,2) NOT NULL DEFAULT 0 CHECK(subtotal_currency >= 0),
  subtotal_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(subtotal_usd >= 0),
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS purchase_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id uuid NOT NULL REFERENCES purchase_documents(id) ON DELETE RESTRICT,
  item_id uuid NOT NULL REFERENCES items(id),
  quantity numeric(20,4) NOT NULL CHECK(quantity > 0),
  unit_price_currency numeric(20,6) NOT NULL CHECK(unit_price_currency >= 0),
  line_total_currency numeric(20,2) NOT NULL CHECK(line_total_currency >= 0),
  line_total_usd numeric(20,2) NOT NULL CHECK(line_total_usd >= 0)
);

CREATE TABLE IF NOT EXISTS sales_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_no varchar(60) NOT NULL UNIQUE,
  document_date date NOT NULL,
  customer_id uuid NOT NULL REFERENCES counterparties(id),
  shipment_id uuid REFERENCES shipments(id),
  sale_channel text NOT NULL CHECK(sale_channel IN ('VESSEL','WAREHOUSE')),
  warehouse_id uuid REFERENCES warehouses(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  status text NOT NULL DEFAULT 'DRAFT' CHECK(status IN ('DRAFT','POSTED','CANCELLED')),
  subtotal_currency numeric(20,2) NOT NULL DEFAULT 0 CHECK(subtotal_currency >= 0),
  subtotal_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(subtotal_usd >= 0),
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((sale_channel = 'VESSEL' AND warehouse_id IS NULL) OR
         (sale_channel = 'WAREHOUSE' AND warehouse_id IS NOT NULL))
);

CREATE TABLE IF NOT EXISTS sales_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  document_id uuid NOT NULL REFERENCES sales_documents(id) ON DELETE RESTRICT,
  item_id uuid NOT NULL REFERENCES items(id),
  shipment_item_id uuid REFERENCES shipment_items(id),
  quantity numeric(20,4) NOT NULL CHECK(quantity > 0),
  unit_price_currency numeric(20,6) NOT NULL CHECK(unit_price_currency >= 0),
  line_total_currency numeric(20,2) NOT NULL CHECK(line_total_currency >= 0),
  line_total_usd numeric(20,2) NOT NULL CHECK(line_total_usd >= 0),
  cost_of_goods_usd numeric(20,2) NOT NULL CHECK(cost_of_goods_usd >= 0)
);

CREATE TABLE IF NOT EXISTS advance_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  settlement_no varchar(60) NOT NULL UNIQUE,
  advance_id uuid NOT NULL REFERENCES advances(id),
  shipment_cost_id uuid REFERENCES shipment_costs(id),
  settlement_date date NOT NULL,
  amount_currency numeric(20,2) NOT NULL CHECK(amount_currency > 0),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  amount_usd numeric(20,2) NOT NULL CHECK(amount_usd > 0),
  description text NOT NULL,
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS cash_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_no varchar(60) NOT NULL UNIQUE,
  transfer_date date NOT NULL,
  from_cash_account_id uuid NOT NULL REFERENCES cash_accounts(id),
  to_cash_account_id uuid NOT NULL REFERENCES cash_accounts(id),
  from_currency text NOT NULL REFERENCES currencies(code),
  to_currency text NOT NULL REFERENCES currencies(code),
  from_amount numeric(20,2) NOT NULL CHECK(from_amount > 0),
  to_amount numeric(20,2) NOT NULL CHECK(to_amount > 0),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK(from_cash_account_id <> to_cash_account_id)
);

CREATE TABLE IF NOT EXISTS expense_documents (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  expense_no varchar(60) NOT NULL UNIQUE,
  expense_date date NOT NULL,
  expense_account_id uuid NOT NULL REFERENCES accounts(id),
  paid_from_cash_account_id uuid NOT NULL REFERENCES cash_accounts(id),
  party_id uuid REFERENCES counterparties(id),
  shipment_id uuid REFERENCES shipments(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  amount_currency numeric(20,2) NOT NULL CHECK(amount_currency > 0),
  amount_usd numeric(20,2) NOT NULL CHECK(amount_usd > 0),
  description text NOT NULL,
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS inventory_transfers (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transfer_no varchar(60) NOT NULL UNIQUE,
  transfer_date date NOT NULL,
  item_id uuid NOT NULL REFERENCES items(id),
  from_warehouse_id uuid NOT NULL REFERENCES warehouses(id),
  to_warehouse_id uuid NOT NULL REFERENCES warehouses(id),
  quantity numeric(20,4) NOT NULL CHECK(quantity > 0),
  unit_cost_usd numeric(20,6) NOT NULL CHECK(unit_cost_usd >= 0),
  total_cost_usd numeric(20,2) NOT NULL CHECK(total_cost_usd >= 0),
  transport_trip_id uuid REFERENCES transport_trips(id),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK(from_warehouse_id <> to_warehouse_id)
);

CREATE TABLE IF NOT EXISTS backup_runs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  started_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  destination text NOT NULL CHECK(destination IN ('LOCAL','GOOGLE_DRIVE','SERVER')),
  object_reference text,
  checksum_sha256 varchar(64),
  encrypted boolean NOT NULL DEFAULT true,
  status text NOT NULL CHECK(status IN ('RUNNING','SUCCESS','FAILED','RESTORE_TESTED')),
  created_by uuid,
  error_message text
);

-- A posted journal entry must balance in base currency and contain at least two lines.
CREATE OR REPLACE FUNCTION eastern_assert_journal_balanced(p_entry_id uuid)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
  v_status text;
  v_count integer;
  v_debit numeric(20,2);
  v_credit numeric(20,2);
BEGIN
  SELECT status INTO v_status FROM journal_entries WHERE id = p_entry_id;
  IF NOT FOUND OR v_status <> 'POSTED' THEN RETURN; END IF;
  SELECT count(*), COALESCE(sum(debit_usd),0), COALESCE(sum(credit_usd),0)
    INTO v_count, v_debit, v_credit
    FROM journal_lines WHERE journal_entry_id = p_entry_id;
  IF v_count < 2 OR round(v_debit,2) <> round(v_credit,2) THEN
    RAISE EXCEPTION 'Journal entry % is not balanced: lines %, debit %, credit %',
      p_entry_id, v_count, v_debit, v_credit;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION eastern_check_journal_balance_trigger()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_TABLE_NAME = 'journal_entries' THEN
    PERFORM eastern_assert_journal_balanced(NEW.id);
  ELSE
    PERFORM eastern_assert_journal_balanced(COALESCE(NEW.journal_entry_id, OLD.journal_entry_id));
  END IF;
  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS eastern_journal_entry_balance ON journal_entries;
CREATE CONSTRAINT TRIGGER eastern_journal_entry_balance
AFTER INSERT OR UPDATE ON journal_entries
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION eastern_check_journal_balance_trigger();

DROP TRIGGER IF EXISTS eastern_journal_line_balance ON journal_lines;
CREATE CONSTRAINT TRIGGER eastern_journal_line_balance
AFTER INSERT OR UPDATE OR DELETE ON journal_lines
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION eastern_check_journal_balance_trigger();

-- Posted journal headers and lines cannot be edited or deleted. Reverse instead.
CREATE OR REPLACE FUNCTION eastern_protect_posted_journal()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_entry_id uuid;
  v_status text;
BEGIN
  IF TG_TABLE_NAME = 'journal_entries' THEN
    v_entry_id := COALESCE(OLD.id, NEW.id);
  ELSE
    v_entry_id := COALESCE(OLD.journal_entry_id, NEW.journal_entry_id);
  END IF;
  SELECT status INTO v_status FROM journal_entries WHERE id = v_entry_id;
  IF v_status = 'POSTED' THEN
    RAISE EXCEPTION 'Posted journal entries are immutable; create a reversing entry';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_protect_journal_header ON journal_entries;
CREATE TRIGGER eastern_protect_journal_header
BEFORE UPDATE OR DELETE ON journal_entries
FOR EACH ROW EXECUTE FUNCTION eastern_protect_posted_journal();

DROP TRIGGER IF EXISTS eastern_protect_journal_lines ON journal_lines;
CREATE TRIGGER eastern_protect_journal_lines
BEFORE INSERT OR UPDATE OR DELETE ON journal_lines
FOR EACH ROW EXECUTE FUNCTION eastern_protect_posted_journal();

-- Account hierarchy: parent must not be a posting account; prevent hierarchy cycles.
CREATE OR REPLACE FUNCTION eastern_validate_account_parent()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_parent_postable boolean;
  v_cycle boolean;
BEGIN
  IF NEW.parent_id IS NULL THEN RETURN NEW; END IF;
  SELECT is_postable INTO v_parent_postable FROM accounts WHERE id = NEW.parent_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Parent account does not exist'; END IF;
  IF v_parent_postable THEN RAISE EXCEPTION 'Parent account must be non-postable'; END IF;
  WITH RECURSIVE ancestors(id,parent_id) AS (
    SELECT id,parent_id FROM accounts WHERE id = NEW.parent_id
    UNION ALL
    SELECT a.id,a.parent_id FROM accounts a JOIN ancestors x ON a.id=x.parent_id
  )
  SELECT EXISTS(SELECT 1 FROM ancestors WHERE id=NEW.id) INTO v_cycle;
  IF v_cycle THEN RAISE EXCEPTION 'Account hierarchy cycle is not allowed'; END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_account_parent_guard ON accounts;
CREATE TRIGGER eastern_account_parent_guard
BEFORE INSERT OR UPDATE OF parent_id,is_postable ON accounts
FOR EACH ROW EXECUTE FUNCTION eastern_validate_account_parent();

CREATE INDEX IF NOT EXISTS purchase_documents_supplier_idx ON purchase_documents(supplier_id,document_date);
CREATE INDEX IF NOT EXISTS sales_documents_customer_idx ON sales_documents(customer_id,document_date);
CREATE INDEX IF NOT EXISTS advance_settlements_advance_idx ON advance_settlements(advance_id,settlement_date);
CREATE INDEX IF NOT EXISTS inventory_transfers_item_idx ON inventory_transfers(item_id,transfer_date);
