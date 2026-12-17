-- Eastern Trading ERP: landed-cost allocation and shipment gross-margin engine.
-- PostgreSQL 14+. This is a reviewed design draft; execute only after schema integration tests.
-- All source documents retain original currency/rate; allocation and stock valuation are in USD base currency.

CREATE TABLE IF NOT EXISTS shipment_cost_allocation_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_cost_id uuid NOT NULL REFERENCES shipment_costs(id) ON DELETE RESTRICT,
  basis text NOT NULL CHECK (basis IN ('VALUE','WEIGHT','QUANTITY','VOLUME','MANUAL')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS shipment_cost_allocations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_cost_id uuid NOT NULL REFERENCES shipment_costs(id) ON DELETE RESTRICT,
  shipment_item_id uuid NOT NULL REFERENCES shipment_items(id) ON DELETE RESTRICT,
  basis text NOT NULL CHECK (basis IN ('VALUE','WEIGHT','QUANTITY','VOLUME','MANUAL')),
  basis_amount numeric(20,6) NOT NULL CHECK (basis_amount >= 0),
  basis_total numeric(20,6) NOT NULL CHECK (basis_total > 0),
  allocated_amount_usd numeric(20,2) NOT NULL CHECK (allocated_amount_usd >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(shipment_cost_id, shipment_item_id)
);

CREATE TABLE IF NOT EXISTS shipment_item_valuation (
  shipment_item_id uuid PRIMARY KEY REFERENCES shipment_items(id) ON DELETE RESTRICT,
  purchase_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(purchase_cost_usd >= 0),
  landed_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(landed_cost_usd >= 0),
  quantity_received numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_received >= 0),
  quantity_sold_vessel numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_sold_vessel >= 0),
  quantity_in_warehouses numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_in_warehouses >= 0),
  quantity_sold_warehouse numeric(20,4) NOT NULL DEFAULT 0 CHECK(quantity_sold_warehouse >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK(quantity_sold_vessel + quantity_in_warehouses + quantity_sold_warehouse <= quantity_received)
);

CREATE TABLE IF NOT EXISTS shipment_cost_payer_settlements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  shipment_cost_id uuid NOT NULL REFERENCES shipment_costs(id) ON DELETE RESTRICT,
  payer_counterparty_id uuid NOT NULL REFERENCES counterparties(id),
  paid_from_cash_account_id uuid REFERENCES cash_accounts(id),
  paid_by_company boolean NOT NULL DEFAULT true,
  amount_currency numeric(20,2) NOT NULL CHECK(amount_currency > 0),
  currency_code text NOT NULL REFERENCES currencies(code),
  exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate > 0),
  amount_usd numeric(20,2) NOT NULL CHECK(amount_usd > 0),
  payment_date date NOT NULL,
  journal_entry_id uuid UNIQUE REFERENCES journal_entries(id),
  notes text
);

CREATE OR REPLACE FUNCTION eastern_allocate_shipment_cost(
  p_cost_id uuid,
  p_basis text
) RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
  v_cost shipment_costs%ROWTYPE;
  v_total_basis numeric(20,6);
  v_rows integer;
BEGIN
  SELECT * INTO v_cost FROM shipment_costs WHERE id=p_cost_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Shipment cost not found'; END IF;
  IF p_basis NOT IN ('VALUE','WEIGHT','QUANTITY','VOLUME','MANUAL') THEN
    RAISE EXCEPTION 'Unsupported allocation basis';
  END IF;

  IF EXISTS (
    SELECT 1 FROM shipment_cost_allocations
    WHERE shipment_cost_id=p_cost_id
  ) THEN
    RAISE EXCEPTION 'Cost already allocated; reverse allocation before recalculation';
  END IF;

  SELECT sum(
    CASE p_basis
      WHEN 'VALUE' THEN si.purchase_total_usd
      WHEN 'WEIGHT' THEN si.gross_weight
      WHEN 'QUANTITY' THEN si.quantity
      WHEN 'VOLUME' THEN si.volume_m3
      ELSE NULL
    END
  ) INTO v_total_basis
  FROM shipment_items si
  WHERE si.shipment_id=v_cost.shipment_id;

  IF p_basis='MANUAL' THEN
    RAISE EXCEPTION 'Manual allocation requires explicit reviewed allocation rows';
  END IF;
  IF COALESCE(v_total_basis,0) <= 0 THEN
    RAISE EXCEPTION 'Allocation basis total must be positive';
  END IF;

  INSERT INTO shipment_cost_allocations(
    shipment_cost_id,shipment_item_id,basis,basis_amount,basis_total,allocated_amount_usd
  )
  SELECT p_cost_id,si.id,p_basis,
    CASE p_basis
      WHEN 'VALUE' THEN si.purchase_total_usd
      WHEN 'WEIGHT' THEN si.gross_weight
      WHEN 'QUANTITY' THEN si.quantity
      WHEN 'VOLUME' THEN si.volume_m3
    END,
    v_total_basis,
    round(v_cost.amount_usd *
      (CASE p_basis
        WHEN 'VALUE' THEN si.purchase_total_usd
        WHEN 'WEIGHT' THEN si.gross_weight
        WHEN 'QUANTITY' THEN si.quantity
        WHEN 'VOLUME' THEN si.volume_m3
      END) / v_total_basis,2)
  FROM shipment_items si
  WHERE si.shipment_id=v_cost.shipment_id;

  GET DIAGNOSTICS v_rows=ROW_COUNT;
  IF v_rows=0 THEN RAISE EXCEPTION 'Shipment has no items'; END IF;

  -- Assign rounding remainder to the last row deterministically so allocations equal the exact cost.
  WITH ordered AS (
    SELECT id,row_number() OVER(ORDER BY shipment_item_id DESC) rn,
      sum(allocated_amount_usd) OVER() allocated_sum
    FROM shipment_cost_allocations WHERE shipment_cost_id=p_cost_id
  ), target AS (
    SELECT id,allocated_sum FROM ordered WHERE rn=1
  )
  UPDATE shipment_cost_allocations a
  SET allocated_amount_usd=a.allocated_amount_usd+(v_cost.amount_usd-target.allocated_sum)
  FROM target WHERE a.id=target.id;

  RETURN v_rows;
END $$;

CREATE OR REPLACE VIEW eastern_shipment_profit_summary AS
SELECT
  s.id shipment_id,
  s.shipment_no,
  COALESCE(sum(si.purchase_total_usd),0) purchase_cost_usd,
  COALESCE(sum(sc.amount_usd) FILTER (WHERE sc.paid_by_company),0) company_landed_cost_usd,
  COALESCE(sum(sl.line_total_usd) FILTER (WHERE sd.sale_channel='VESSEL'),0) vessel_sales_usd,
  COALESCE(sum(sl.cost_of_goods_usd) FILTER (WHERE sd.sale_channel='VESSEL'),0) vessel_cogs_usd,
  COALESCE(sum(sl.line_total_usd) FILTER (WHERE sd.sale_channel='WAREHOUSE'),0) warehouse_sales_usd,
  COALESCE(sum(sl.cost_of_goods_usd) FILTER (WHERE sd.sale_channel='WAREHOUSE'),0) warehouse_cogs_usd,
  COALESCE(sum(sl.line_total_usd),0) total_sales_usd,
  COALESCE(sum(sl.line_total_usd)-sum(sl.cost_of_goods_usd),0) gross_profit_usd
FROM shipments s
LEFT JOIN shipment_items si ON si.shipment_id=s.id
LEFT JOIN shipment_costs sc ON sc.shipment_id=s.id
LEFT JOIN sales_documents sd ON sd.shipment_id=s.id AND sd.status='POSTED'
LEFT JOIN sales_lines sl ON sl.document_id=sd.id
GROUP BY s.id,s.shipment_no;

-- Important: the summary view is a reporting starting point. Before production,
-- aggregate costs and sales in separate subqueries to prevent join multiplication.
-- The posting service must create journal entries and inventory movements atomically.
-- Do not infer the payer's payment from the cost record alone: use payer settlements.
