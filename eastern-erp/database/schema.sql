-- Eastern Trading ERP - PostgreSQL starter schema
-- USD is the functional/base currency. All posted journal lines carry immutable USD base values.
-- Apply through a controlled migration process; do not run against production without review.

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE currencies (
  code text PRIMARY KEY CHECK (code IN ('USD','SYP')),
  name_ar text NOT NULL,
  is_base boolean NOT NULL DEFAULT false
);
INSERT INTO currencies(code,name_ar,is_base) VALUES
 ('USD','دولار أمريكي',true),('SYP','ليرة سورية',false)
ON CONFLICT (code) DO NOTHING;

CREATE TABLE exchange_rates (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rate_date date NOT NULL,
  from_currency text NOT NULL REFERENCES currencies(code),
  to_currency text NOT NULL REFERENCES currencies(code),
  rate numeric(20,8) NOT NULL CHECK (rate > 0),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(rate_date,from_currency,to_currency),
  CHECK (from_currency <> to_currency)
);

CREATE TABLE accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code varchar(40) NOT NULL UNIQUE,
  name_ar varchar(200) NOT NULL,
  parent_id uuid REFERENCES accounts(id),
  level_no integer NOT NULL CHECK(level_no >= 1),
  account_class text NOT NULL CHECK(account_class IN ('ASSET','LIABILITY','EQUITY','REVENUE','EXPENSE','COGS')),
  normal_side char(1) NOT NULL CHECK(normal_side IN ('D','C')),
  statement_group text NOT NULL CHECK(statement_group IN ('BALANCE','TRADING','PROFIT_LOSS')),
  is_postable boolean NOT NULL DEFAULT true,
  is_active boolean NOT NULL DEFAULT true,
  is_control boolean NOT NULL DEFAULT false,
  currency_code text REFERENCES currencies(code),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (parent_id IS NULL OR parent_id <> id)
);
CREATE INDEX accounts_parent_idx ON accounts(parent_id);
CREATE INDEX accounts_name_idx ON accounts(name_ar);

CREATE TABLE counterparties (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  party_code varchar(40) UNIQUE,
  name_ar varchar(200) NOT NULL,
  party_type text NOT NULL CHECK(party_type IN ('SUPPLIER','CUSTOMER','CLEARING_AGENT','CARRIER','DRIVER','OTHER')),
  phone varchar(40),
  address text,
  control_account_id uuid REFERENCES accounts(id),
  is_active boolean NOT NULL DEFAULT true,
  notes text
);

CREATE TABLE warehouses (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code varchar(40) NOT NULL UNIQUE,
  name_ar varchar(200) NOT NULL,
  location text,
  manager_name varchar(200),
  is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sku varchar(60) UNIQUE,
  name_ar varchar(200) NOT NULL,
  unit_name_ar varchar(40) NOT NULL DEFAULT 'طن',
  inventory_account_id uuid REFERENCES accounts(id),
  cogs_account_id uuid REFERENCES accounts(id),
  revenue_account_id uuid REFERENCES accounts(id),
  is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE shipments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_no varchar(60) NOT NULL UNIQUE,
  direction text NOT NULL CHECK(direction IN ('IMPORT','EXPORT')),
  vessel_name varchar(200),
  port_name varchar(200),
  supplier_id uuid REFERENCES counterparties(id),
  customer_id uuid REFERENCES counterparties(id),
  shipment_date date NOT NULL,
  arrival_date date,
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  status text NOT NULL DEFAULT 'DRAFT' CHECK(status IN ('DRAFT','IN_PROGRESS','PART_RECEIVED','RECEIVED','CLOSED','CANCELLED')),
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE shipment_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES shipments(id),
  item_id uuid NOT NULL REFERENCES items(id),
  quantity numeric(20,4) NOT NULL CHECK(quantity > 0),
  unit_price numeric(20,6) NOT NULL CHECK(unit_price >= 0),
  line_value_currency numeric(20,2) NOT NULL CHECK(line_value_currency >= 0),
  line_value_usd numeric(20,2) NOT NULL CHECK(line_value_usd >= 0),
  UNIQUE(shipment_id,item_id,id)
);

CREATE TABLE shipment_costs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_id uuid NOT NULL REFERENCES shipments(id),
  cost_date date NOT NULL,
  cost_type text NOT NULL CHECK(cost_type IN ('SEA_FREIGHT','CUSTOMS','CLEARANCE','TAX','PORT','INLAND_TRANSPORT','INSURANCE','HANDLING','OTHER')),
  description text NOT NULL,
  payer_id uuid REFERENCES counterparties(id),
  paid_from_account_id uuid REFERENCES accounts(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  amount_currency numeric(20,2) NOT NULL CHECK(amount_currency >= 0),
  amount_usd numeric(20,2) NOT NULL CHECK(amount_usd >= 0),
  is_capitalizable boolean NOT NULL DEFAULT true,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX shipment_costs_shipment_idx ON shipment_costs(shipment_id);

CREATE TABLE shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_cost_id uuid NOT NULL REFERENCES shipment_costs(id),
  shipment_item_id uuid NOT NULL REFERENCES shipment_items(id),
  allocation_basis text NOT NULL CHECK(allocation_basis IN ('VALUE','QUANTITY','WEIGHT','MANUAL')),
  allocated_amount_usd numeric(20,2) NOT NULL CHECK(allocated_amount_usd >= 0),
  UNIQUE(shipment_cost_id,shipment_item_id)
);

CREATE TABLE cash_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code varchar(40) NOT NULL UNIQUE,
  name_ar varchar(160) NOT NULL,
  account_id uuid NOT NULL REFERENCES accounts(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  channel text NOT NULL CHECK(channel IN ('CASH','BANK','E_WALLET','GOLD')),
  is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE advances (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  advance_no varchar(60) NOT NULL UNIQUE,
  party_id uuid NOT NULL REFERENCES counterparties(id),
  shipment_id uuid REFERENCES shipments(id),
  cash_account_id uuid NOT NULL REFERENCES cash_accounts(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  amount_currency numeric(20,2) NOT NULL CHECK(amount_currency > 0),
  amount_usd numeric(20,2) NOT NULL CHECK(amount_usd > 0),
  advance_date date NOT NULL,
  status text NOT NULL DEFAULT 'OPEN' CHECK(status IN ('OPEN','PARTIALLY_SETTLED','SETTLED','CANCELLED')),
  notes text
);

CREATE TABLE journal_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  entry_no varchar(60) NOT NULL UNIQUE,
  entry_date date NOT NULL,
  source_type text NOT NULL,
  source_id uuid,
  description text NOT NULL,
  status text NOT NULL DEFAULT 'DRAFT' CHECK(status IN ('DRAFT','POSTED','REVERSED')),
  posted_at timestamptz,
  posted_by uuid,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE journal_lines (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  journal_entry_id uuid NOT NULL REFERENCES journal_entries(id) ON DELETE RESTRICT,
  line_no integer NOT NULL,
  account_id uuid NOT NULL REFERENCES accounts(id),
  party_id uuid REFERENCES counterparties(id),
  shipment_id uuid REFERENCES shipments(id),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  debit_currency numeric(20,2) NOT NULL DEFAULT 0 CHECK(debit_currency >= 0),
  credit_currency numeric(20,2) NOT NULL DEFAULT 0 CHECK(credit_currency >= 0),
  debit_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(debit_usd >= 0),
  credit_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(credit_usd >= 0),
  line_description text,
  UNIQUE(journal_entry_id,line_no),
  CHECK ((debit_currency = 0 OR credit_currency = 0) AND (debit_usd = 0 OR credit_usd = 0))
);
CREATE INDEX journal_lines_account_idx ON journal_lines(account_id);
CREATE INDEX journal_lines_party_idx ON journal_lines(party_id);
CREATE INDEX journal_lines_shipment_idx ON journal_lines(shipment_id);

CREATE TABLE inventory_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  movement_no varchar(60) NOT NULL UNIQUE,
  movement_date date NOT NULL,
  item_id uuid NOT NULL REFERENCES items(id),
  warehouse_id uuid NOT NULL REFERENCES warehouses(id),
  shipment_item_id uuid REFERENCES shipment_items(id),
  movement_type text NOT NULL CHECK(movement_type IN ('RECEIPT','ISSUE','TRANSFER_IN','TRANSFER_OUT','SALE','ADJUSTMENT')),
  quantity_in numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_in >= 0),
  quantity_out numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_out >= 0),
  unit_cost_usd numeric(20,6) NOT NULL DEFAULT 0 CHECK(unit_cost_usd >= 0),
  total_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(total_cost_usd >= 0),
  source_type text,
  source_id uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((quantity_in = 0) OR (quantity_out = 0))
);

CREATE TABLE transport_trips (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  trip_no varchar(60) NOT NULL UNIQUE,
  shipment_id uuid REFERENCES shipments(id),
  carrier_id uuid REFERENCES counterparties(id),
  driver_id uuid REFERENCES counterparties(id),
  driver_name varchar(200),
  driver_phone varchar(40),
  vehicle_no varchar(60),
  destination_warehouse_id uuid REFERENCES warehouses(id),
  receiving_storekeeper varchar(200),
  trip_date date NOT NULL,
  freight_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(freight_cost_usd >= 0),
  payer_party_id uuid REFERENCES counterparties(id),
  notes text
);
CREATE INDEX transport_driver_phone_idx ON transport_trips(driver_phone);
CREATE INDEX transport_vehicle_idx ON transport_trips(vehicle_no);
CREATE INDEX transport_carrier_idx ON transport_trips(carrier_id);

CREATE TABLE users (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  username varchar(80) NOT NULL UNIQUE,
  display_name_ar varchar(160) NOT NULL,
  password_hash text NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE roles (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  role_name varchar(80) NOT NULL UNIQUE
);
CREATE TABLE permissions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  permission_code varchar(100) NOT NULL UNIQUE,
  description_ar varchar(200) NOT NULL
);
CREATE TABLE user_roles (
  user_id uuid REFERENCES users(id) ON DELETE CASCADE,
  role_id uuid REFERENCES roles(id) ON DELETE CASCADE,
  PRIMARY KEY(user_id,role_id)
);
CREATE TABLE role_permissions (
  role_id uuid REFERENCES roles(id) ON DELETE CASCADE,
  permission_id uuid REFERENCES permissions(id) ON DELETE CASCADE,
  PRIMARY KEY(role_id,permission_id)
);

CREATE TABLE audit_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES users(id),
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  before_data jsonb,
  after_data jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Critical posting invariant: a journal entry must balance in USD before status can become POSTED.
-- Enforce this in a database transaction/trigger or posting service, never only in the Android UI.
-- Likewise, posted entries are immutable; corrections must use a reversing entry.
