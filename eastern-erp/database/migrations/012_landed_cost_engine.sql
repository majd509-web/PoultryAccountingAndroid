-- Eastern Trading ERP migration 012
-- Install landed-cost allocation engine and shipment profitability views.
BEGIN;
-- Eastern Trading ERP: landed-cost allocation and shipment profitability.
-- PostgreSQL 14+. Depends on database/schema.sql and migrations/002_operational_documents_and_posting.sql.
-- USD is the functional currency. This script uses the exact columns in the current base schema.

CREATE TABLE IF NOT EXISTS shipment_item_valuation (
  shipment_item_id uuid PRIMARY KEY REFERENCES shipment_items(id) ON DELETE RESTRICT,
  purchase_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(purchase_cost_usd >= 0),
  capitalized_landed_cost_usd numeric(20,2) NOT NULL DEFAULT 0 CHECK(capitalized_landed_cost_usd >= 0),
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

-- Allocate one capitalizable shipment cost to all items using value or quantity.
-- Rounding remainder is assigned to the final item so allocated totals equal the source cost.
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
  IF NOT v_cost.is_capitalizable THEN
    RAISE EXCEPTION 'This cost is not marked as capitalizable';
  END IF;
  IF p_basis NOT IN ('VALUE','QUANTITY') THEN
    RAISE EXCEPTION 'Supported allocation bases are VALUE and QUANTITY';
  END IF;
  IF EXISTS (SELECT 1 FROM shipment_cost_allocations WHERE shipment_cost_id=p_cost_id) THEN
    RAISE EXCEPTION 'Cost already allocated; reverse it through an approved workflow first';
  END IF;

  SELECT sum(CASE p_basis
    WHEN 'VALUE' THEN line_value_usd
    WHEN 'QUANTITY' THEN quantity
  END)
  INTO v_total_basis
  FROM shipment_items WHERE shipment_id=v_cost.shipment_id;

  IF COALESCE(v_total_basis,0) <= 0 THEN
    RAISE EXCEPTION 'Shipment allocation basis total must be positive';
  END IF;

  INSERT INTO shipment_cost_allocations(
    shipment_cost_id,shipment_item_id,allocation_basis,allocated_amount_usd
  )
  SELECT p_cost_id,si.id,p_basis,
    round(v_cost.amount_usd *
      (CASE p_basis WHEN 'VALUE' THEN si.line_value_usd WHEN 'QUANTITY' THEN si.quantity END)
      / v_total_basis,2)
  FROM shipment_items si
  WHERE si.shipment_id=v_cost.shipment_id;

  GET DIAGNOSTICS v_rows=ROW_COUNT;
  IF v_rows=0 THEN RAISE EXCEPTION 'Shipment has no items'; END IF;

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

-- Aggregations are isolated in subqueries to avoid multiplying shipment costs by sales-line joins.
CREATE OR REPLACE VIEW eastern_shipment_profit_summary AS
WITH item_totals AS (
  SELECT shipment_id, sum(line_value_usd) purchase_cost_usd
  FROM shipment_items GROUP BY shipment_id
),
cost_totals AS (
  SELECT shipment_id,
    sum(amount_usd) FILTER (WHERE is_capitalizable) capitalizable_costs_usd,
    sum(amount_usd) FILTER (WHERE NOT is_capitalizable) period_expenses_usd
  FROM shipment_costs GROUP BY shipment_id
),
sales_totals AS (
  SELECT sd.shipment_id,
    sum(sl.line_total_usd) total_sales_usd,
    sum(sl.cost_of_goods_usd) total_cogs_usd,
    sum(sl.line_total_usd) FILTER (WHERE sd.sale_channel='VESSEL') vessel_sales_usd,
    sum(sl.cost_of_goods_usd) FILTER (WHERE sd.sale_channel='VESSEL') vessel_cogs_usd,
    sum(sl.line_total_usd) FILTER (WHERE sd.sale_channel='WAREHOUSE') warehouse_sales_usd,
    sum(sl.cost_of_goods_usd) FILTER (WHERE sd.sale_channel='WAREHOUSE') warehouse_cogs_usd
  FROM sales_documents sd
  JOIN sales_lines sl ON sl.document_id=sd.id
  WHERE sd.status='POSTED'
  GROUP BY sd.shipment_id
)
SELECT s.id shipment_id,s.shipment_no,
  COALESCE(i.purchase_cost_usd,0) purchase_cost_usd,
  COALESCE(c.capitalizable_costs_usd,0) capitalizable_costs_usd,
  COALESCE(c.period_expenses_usd,0) period_expenses_usd,
  COALESCE(x.vessel_sales_usd,0) vessel_sales_usd,
  COALESCE(x.vessel_cogs_usd,0) vessel_cogs_usd,
  COALESCE(x.warehouse_sales_usd,0) warehouse_sales_usd,
  COALESCE(x.warehouse_cogs_usd,0) warehouse_cogs_usd,
  COALESCE(x.total_sales_usd,0) total_sales_usd,
  COALESCE(x.total_sales_usd,0)-COALESCE(x.total_cogs_usd,0)-COALESCE(c.period_expenses_usd,0) contribution_after_direct_period_expenses_usd
FROM shipments s
LEFT JOIN item_totals i ON i.shipment_id=s.id
LEFT JOIN cost_totals c ON c.shipment_id=s.id
LEFT JOIN sales_totals x ON x.shipment_id=s.id;

-- Important accounting rules:
-- 1) A cost paid by a third party on the company's behalf is a company cost only if the company is liable for it.
-- 2) A customer-paid inland delivery charge is excluded from the seller's landed cost.
-- 3) Advances remain receivables until matched with approved supporting costs and settlement postings.
-- 4) The profitability view is a management summary; statutory gross profit must be derived from posted journal lines.
-- 5) Inventory receipts, vessel sales, warehouse issues and journal posting must run atomically in the server API.

COMMIT;
