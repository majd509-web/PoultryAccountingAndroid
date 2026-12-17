-- Eastern Trading ERP migration 007
-- Named shipments, central item catalogue, warehouse-specific reorder alerts,
-- and auditable below-cost sales warnings.
-- Requires schema.sql and migrations 002-006.

BEGIN;

-- A business-friendly shipment name is separate from the unique shipment number.
ALTER TABLE shipments ADD COLUMN IF NOT EXISTS display_name varchar(180);
UPDATE shipments SET display_name='شحنة '||shipment_no WHERE display_name IS NULL;
ALTER TABLE shipments ALTER COLUMN display_name SET NOT NULL;
CREATE INDEX IF NOT EXISTS shipments_display_name_idx ON shipments(display_name);

-- Extend the item master. Items remain the single catalogue used by purchasing,
-- sales, shipment lines, stock counts and inter-warehouse transfers.
CREATE TABLE IF NOT EXISTS item_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category_code varchar(40) NOT NULL UNIQUE,
  name_ar varchar(160) NOT NULL,
  parent_id uuid REFERENCES item_categories(id),
  is_active boolean NOT NULL DEFAULT true,
  CHECK(parent_id IS NULL OR parent_id<>id)
);

ALTER TABLE items
  ADD COLUMN IF NOT EXISTS category_id uuid REFERENCES item_categories(id),
  ADD COLUMN IF NOT EXISTS barcode varchar(100),
  ADD COLUMN IF NOT EXISTS description text,
  ADD COLUMN IF NOT EXISTS manufacturer varchar(160),
  ADD COLUMN IF NOT EXISTS default_purchase_unit_code varchar(20) REFERENCES measurement_units(code),
  ADD COLUMN IF NOT EXISTS default_sales_unit_code varchar(20) REFERENCES measurement_units(code),
  ADD COLUMN IF NOT EXISTS allow_fractional_quantity boolean NOT NULL DEFAULT true;

CREATE UNIQUE INDEX IF NOT EXISTS items_barcode_unique_idx
  ON items(barcode) WHERE barcode IS NOT NULL AND btrim(barcode)<>'';
CREATE INDEX IF NOT EXISTS items_category_active_idx ON items(category_id,is_active);
CREATE INDEX IF NOT EXISTS items_name_active_idx ON items(name_ar,is_active);

-- One rule can apply to one item globally (warehouse_id NULL), or to a
-- particular item/warehouse pair. Specific warehouse rules override global rules.
CREATE TABLE IF NOT EXISTS stock_alert_rules (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  warehouse_id uuid REFERENCES warehouses(id) ON DELETE CASCADE,
  minimum_quantity_base numeric(24,4) NOT NULL CHECK(minimum_quantity_base>=0),
  is_enabled boolean NOT NULL DEFAULT true,
  notify_below_minimum boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS stock_alert_rule_global_unique_idx
  ON stock_alert_rules(item_id) WHERE warehouse_id IS NULL;
CREATE UNIQUE INDEX IF NOT EXISTS stock_alert_rule_warehouse_unique_idx
  ON stock_alert_rules(item_id,warehouse_id) WHERE warehouse_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS stock_alert_rules_enabled_idx
  ON stock_alert_rules(item_id,warehouse_id) WHERE is_enabled=true;

CREATE TABLE IF NOT EXISTS stock_alert_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rule_id uuid NOT NULL REFERENCES stock_alert_rules(id),
  item_id uuid NOT NULL REFERENCES items(id),
  warehouse_id uuid NOT NULL REFERENCES warehouses(id),
  movement_id uuid NOT NULL REFERENCES inventory_movements(id),
  quantity_after_base numeric(24,4) NOT NULL,
  minimum_quantity_base numeric(24,4) NOT NULL,
  event_type text NOT NULL DEFAULT 'BELOW_MINIMUM' CHECK(event_type='BELOW_MINIMUM'),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(rule_id,movement_id)
);

CREATE OR REPLACE FUNCTION eastern_check_stock_alert_after_movement()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_current numeric(24,4);
  v_previous numeric(24,4);
  v_rule record;
BEGIN
  SELECT COALESCE(sum(quantity_in-quantity_out),0)
    INTO v_current
  FROM inventory_movements
  WHERE item_id=NEW.item_id AND warehouse_id=NEW.warehouse_id;

  v_previous:=v_current-NEW.quantity_in+NEW.quantity_out;

  -- A warehouse-specific rule takes precedence over the global item rule.
  SELECT * INTO v_rule
  FROM stock_alert_rules
  WHERE item_id=NEW.item_id
    AND (warehouse_id=NEW.warehouse_id OR warehouse_id IS NULL)
  ORDER BY (warehouse_id IS NOT NULL) DESC
  LIMIT 1;

  IF FOUND AND v_rule.is_enabled AND v_rule.notify_below_minimum
     AND v_previous>=v_rule.minimum_quantity_base
     AND v_current<v_rule.minimum_quantity_base THEN
    INSERT INTO stock_alert_events(
      rule_id,item_id,warehouse_id,movement_id,quantity_after_base,minimum_quantity_base
    ) VALUES(
      v_rule.id,NEW.item_id,NEW.warehouse_id,NEW.id,v_current,v_rule.minimum_quantity_base
    ) ON CONFLICT(rule_id,movement_id) DO NOTHING;
  END IF;

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_stock_alert_after_movement ON inventory_movements;
CREATE TRIGGER eastern_stock_alert_after_movement
AFTER INSERT ON inventory_movements
FOR EACH ROW EXECUTE FUNCTION eastern_check_stock_alert_after_movement();

-- The user can disable and re-enable a rule without losing its threshold.
CREATE OR REPLACE FUNCTION eastern_set_stock_alert_rule(
  p_item_id uuid,
  p_warehouse_id uuid,
  p_minimum_quantity_base numeric,
  p_is_enabled boolean,
  p_notify_below_minimum boolean DEFAULT true
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_rule_id uuid;
BEGIN
  IF p_minimum_quantity_base IS NULL OR p_minimum_quantity_base<0 THEN
    RAISE EXCEPTION 'Minimum quantity must be zero or greater';
  END IF;

  IF p_warehouse_id IS NULL THEN
    INSERT INTO stock_alert_rules(item_id,warehouse_id,minimum_quantity_base,is_enabled,notify_below_minimum,updated_at)
    VALUES(p_item_id,NULL,p_minimum_quantity_base,p_is_enabled,p_notify_below_minimum,now())
    ON CONFLICT(item_id) WHERE warehouse_id IS NULL
    DO UPDATE SET minimum_quantity_base=EXCLUDED.minimum_quantity_base,
      is_enabled=EXCLUDED.is_enabled,notify_below_minimum=EXCLUDED.notify_below_minimum,updated_at=now()
    RETURNING id INTO v_rule_id;
  ELSE
    INSERT INTO stock_alert_rules(item_id,warehouse_id,minimum_quantity_base,is_enabled,notify_below_minimum,updated_at)
    VALUES(p_item_id,p_warehouse_id,p_minimum_quantity_base,p_is_enabled,p_notify_below_minimum,now())
    ON CONFLICT(item_id,warehouse_id) WHERE warehouse_id IS NOT NULL
    DO UPDATE SET minimum_quantity_base=EXCLUDED.minimum_quantity_base,
      is_enabled=EXCLUDED.is_enabled,notify_below_minimum=EXCLUDED.notify_below_minimum,updated_at=now()
    RETURNING id INTO v_rule_id;
  END IF;

  RETURN v_rule_id;
END $$;

-- Sale price control: warning is enabled by default; blocking is optional.
CREATE TABLE IF NOT EXISTS sales_pricing_settings (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton=true),
  warn_below_cost boolean NOT NULL DEFAULT true,
  block_below_cost boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO sales_pricing_settings(singleton,warn_below_cost,block_below_cost)
VALUES(true,true,false)
ON CONFLICT(singleton) DO NOTHING;

CREATE TABLE IF NOT EXISTS sales_margin_alerts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  sales_document_id uuid NOT NULL REFERENCES sales_documents(id),
  sales_line_id uuid NOT NULL REFERENCES sales_lines(id),
  item_id uuid NOT NULL REFERENCES items(id),
  sale_value_usd numeric(20,2) NOT NULL,
  actual_cost_usd numeric(20,2) NOT NULL,
  loss_amount_usd numeric(20,2) NOT NULL,
  warning_type text NOT NULL DEFAULT 'BELOW_COST' CHECK(warning_type='BELOW_COST'),
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(sales_line_id)
);

-- Pre-posting estimate for the Android/Windows confirmation screen.
-- Actual cost is still determined by the posting transaction, never by the client.
CREATE OR REPLACE FUNCTION eastern_preview_sales_margin(p_sales_document_id uuid)
RETURNS TABLE(
  sales_line_id uuid,
  item_id uuid,
  item_name_ar varchar,
  quantity numeric,
  estimated_available_quantity numeric,
  sale_value_usd numeric,
  estimated_unit_cost_usd numeric,
  estimated_total_cost_usd numeric,
  below_cost boolean,
  estimated_loss_usd numeric,
  insufficient_stock boolean
) LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_doc sales_documents%ROWTYPE;
  v_line sales_lines%ROWTYPE;
  v_available numeric(24,4);
  v_reserved numeric(24,4);
  v_stock_value numeric(24,2);
  v_avg numeric(24,8);
  v_cost numeric(20,2);
BEGIN
  SELECT * INTO v_doc FROM sales_documents WHERE id=p_sales_document_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sales document not found'; END IF;

  FOR v_line IN SELECT * FROM sales_lines WHERE document_id=v_doc.id ORDER BY id LOOP
    IF v_doc.sale_channel='WAREHOUSE' THEN
      SELECT COALESCE(sum(quantity_in-quantity_out),0),
        COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_in>0),0)
        -COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_out>0),0)
      INTO v_available,v_stock_value
      FROM inventory_movements
      WHERE item_id=v_line.item_id AND warehouse_id=v_doc.warehouse_id;
    ELSE
      SELECT COALESCE(sum(quantity_in-quantity_out),0),
        COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_in>0),0)
        -COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_out>0),0)
      INTO v_available,v_stock_value
      FROM vessel_inventory_movements
      WHERE item_id=v_line.item_id AND shipment_item_id=v_line.shipment_item_id;
    END IF;

    v_avg:=CASE WHEN v_available>0 THEN v_stock_value/v_available ELSE 0 END;

    -- Earlier lines in the same draft reserve quantity in the same stock pool.
    IF v_doc.sale_channel='WAREHOUSE' THEN
      SELECT COALESCE(sum(prev.quantity),0) INTO v_reserved
      FROM sales_lines prev
      WHERE prev.document_id=v_doc.id AND prev.item_id=v_line.item_id AND prev.id<v_line.id;
    ELSE
      SELECT COALESCE(sum(prev.quantity),0) INTO v_reserved
      FROM sales_lines prev
      WHERE prev.document_id=v_doc.id AND prev.item_id=v_line.item_id
        AND prev.shipment_item_id=v_line.shipment_item_id AND prev.id<v_line.id;
    END IF;
    v_available:=greatest(v_available-v_reserved,0);
    v_cost:=round(v_line.quantity*v_avg,2);

    RETURN QUERY
    SELECT v_line.id,v_line.item_id,i.name_ar,v_line.quantity,v_available,
      v_line.line_total_usd,v_avg,v_cost,
      (v_line.line_total_usd<v_cost),
      greatest(v_cost-v_line.line_total_usd,0),
      (v_line.quantity>v_available)
    FROM items i WHERE i.id=v_line.item_id;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION eastern_guard_below_cost_sales()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_setting sales_pricing_settings%ROWTYPE;
  v_line record;
BEGIN
  IF NEW.status='POSTED' AND OLD.status IS DISTINCT FROM 'POSTED' THEN
    SELECT * INTO v_setting FROM sales_pricing_settings WHERE singleton=true;
    IF NOT FOUND THEN
      v_setting.warn_below_cost:=true;
      v_setting.block_below_cost:=false;
    END IF;

    FOR v_line IN
      SELECT sl.id AS line_id,sl.item_id,sl.line_total_usd,sl.cost_of_goods_usd
      FROM sales_lines sl WHERE sl.document_id=NEW.id
    LOOP
      IF v_line.line_total_usd<v_line.cost_of_goods_usd THEN
        IF v_setting.block_below_cost THEN
          RAISE EXCEPTION 'Sale below cost is blocked by company policy for sales line %',v_line.line_id;
        END IF;
        IF v_setting.warn_below_cost THEN
          INSERT INTO sales_margin_alerts(
            sales_document_id,sales_line_id,item_id,sale_value_usd,actual_cost_usd,loss_amount_usd
          ) VALUES(
            NEW.id,v_line.line_id,v_line.item_id,v_line.line_total_usd,
            v_line.cost_of_goods_usd,v_line.cost_of_goods_usd-v_line.line_total_usd
          ) ON CONFLICT(sales_line_id) DO NOTHING;
        END IF;
      END IF;
    END LOOP;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_below_cost_sales_guard ON sales_documents;
CREATE TRIGGER eastern_below_cost_sales_guard
BEFORE UPDATE OF status ON sales_documents
FOR EACH ROW EXECUTE FUNCTION eastern_guard_below_cost_sales();

-- Stock list includes zero-quantity catalogue items as well as positive balances.
CREATE OR REPLACE VIEW eastern_stock_by_warehouse AS
SELECT
  i.id AS item_id,
  i.sku,
  i.name_ar AS item_name_ar,
  i.category_id,
  i.base_unit_code,
  w.id AS warehouse_id,
  w.code AS warehouse_code,
  w.name_ar AS warehouse_name,
  COALESCE(b.quantity_on_hand_base,0) AS quantity_on_hand_base,
  COALESCE(b.inventory_value_usd,0) AS inventory_value_usd,
  COALESCE(b.average_cost_usd_per_base_unit,0) AS average_cost_usd_per_base_unit
FROM items i
CROSS JOIN warehouses w
LEFT JOIN eastern_inventory_valuation b
  ON b.item_id=i.id AND b.warehouse_id=w.id
WHERE i.is_active=true AND w.is_active=true;

COMMENT ON VIEW eastern_stock_by_warehouse IS
'Complete active item-by-warehouse grid, including zero balances, with quantity, moving average cost and carrying value.';


-- Stock-source suggestions for sales and replenishment. The client can sort by
-- can_fulfill first, then available quantity, without guessing stock balances.
CREATE OR REPLACE FUNCTION eastern_stock_source_options(
  p_item_id uuid,
  p_requested_quantity numeric,
  p_unit_code varchar
) RETURNS TABLE(
  warehouse_id uuid,
  warehouse_code varchar,
  warehouse_name_ar varchar,
  available_quantity_base numeric,
  average_cost_usd_per_base_unit numeric,
  inventory_value_usd numeric,
  requested_quantity_base numeric,
  can_fulfill boolean,
  shortfall_quantity_base numeric
) LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_requested numeric(24,4);
BEGIN
  IF p_requested_quantity IS NULL OR p_requested_quantity<=0 THEN
    RAISE EXCEPTION 'Requested quantity must be greater than zero';
  END IF;
  v_requested:=round(eastern_convert_item_quantity(p_item_id,p_requested_quantity,p_unit_code),4);

  RETURN QUERY
  SELECT s.warehouse_id,s.warehouse_code,s.warehouse_name,
    s.quantity_on_hand_base,s.average_cost_usd_per_base_unit,s.inventory_value_usd,
    v_requested,(s.quantity_on_hand_base>=v_requested),
    greatest(v_requested-s.quantity_on_hand_base,0)
  FROM eastern_stock_by_warehouse s
  WHERE s.item_id=p_item_id
  ORDER BY (s.quantity_on_hand_base>=v_requested) DESC,
    s.quantity_on_hand_base DESC,s.warehouse_name;
END $$;

-- Effective threshold by item and warehouse. A warehouse-specific rule wins;
-- otherwise the global item rule is inherited.
CREATE OR REPLACE VIEW eastern_stock_reorder_status AS
SELECT
  s.item_id,s.sku,s.item_name_ar,s.warehouse_id,s.warehouse_code,s.warehouse_name,
  s.quantity_on_hand_base,
  r.minimum_quantity_base,
  COALESCE(r.is_enabled,false) AS alert_enabled,
  COALESCE(r.notify_below_minimum,false) AS notify_below_minimum,
  CASE WHEN r.id IS NULL THEN false
       ELSE r.is_enabled AND r.notify_below_minimum
         AND s.quantity_on_hand_base<r.minimum_quantity_base
  END AS is_below_minimum,
  CASE WHEN r.id IS NULL THEN 0
       ELSE greatest(r.minimum_quantity_base-s.quantity_on_hand_base,0)
  END AS replenishment_quantity_base
FROM eastern_stock_by_warehouse s
LEFT JOIN LATERAL (
  SELECT rule.*
  FROM stock_alert_rules rule
  WHERE rule.item_id=s.item_id
    AND (rule.warehouse_id=s.warehouse_id OR rule.warehouse_id IS NULL)
  ORDER BY (rule.warehouse_id IS NOT NULL) DESC
  LIMIT 1
) r ON true;


-- A document cannot be marked POSTED by a direct table update. The posting
-- functions must first create the posted journal and one exact stock movement
-- for every sales line. This closes a critical bypass around the posting API.
CREATE OR REPLACE FUNCTION eastern_validate_sales_posting_transition()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_journal_status text;
  v_journal_source text;
  v_journal_source_id uuid;
  v_line_count integer;
  v_movement_count integer;
  v_cost_sum numeric(20,2);
BEGIN
  IF TG_OP='INSERT' THEN
    IF NEW.status='POSTED' THEN
      RAISE EXCEPTION 'Sales documents must be created as DRAFT and posted through the controlled posting function';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.status='POSTED' AND OLD.status IS DISTINCT FROM 'POSTED' THEN
    IF NEW.journal_entry_id IS NULL THEN
      RAISE EXCEPTION 'A sales document cannot be posted without its journal entry';
    END IF;

    SELECT status,source_type,source_id
      INTO v_journal_status,v_journal_source,v_journal_source_id
    FROM journal_entries WHERE id=NEW.journal_entry_id;

    IF v_journal_status IS DISTINCT FROM 'POSTED'
       OR v_journal_source IS DISTINCT FROM 'SALES_DOCUMENT'
       OR v_journal_source_id IS DISTINCT FROM NEW.id THEN
      RAISE EXCEPTION 'Sales document journal entry is missing, unposted or linked to another source';
    END IF;

    SELECT count(*),COALESCE(sum(cost_of_goods_usd),0)
      INTO v_line_count,v_cost_sum
    FROM sales_lines WHERE document_id=NEW.id;
    IF v_line_count=0 THEN RAISE EXCEPTION 'Cannot post a sales document without lines'; END IF;

    IF NEW.sale_channel='WAREHOUSE' THEN
      SELECT count(*) INTO v_movement_count
      FROM inventory_movements im
      JOIN sales_lines sl ON im.source_id=sl.id
      WHERE sl.document_id=NEW.id AND im.source_type='SALE_LINE'
        AND im.movement_type='SALE';
      IF v_movement_count<>v_line_count OR EXISTS(
        SELECT 1
        FROM sales_lines sl
        LEFT JOIN inventory_movements im
          ON im.source_type='SALE_LINE' AND im.source_id=sl.id AND im.movement_type='SALE'
        WHERE sl.document_id=NEW.id
          AND (im.id IS NULL OR im.item_id<>sl.item_id OR im.warehouse_id<>NEW.warehouse_id
            OR abs(im.quantity_out-sl.quantity)>0.0001
            OR abs(im.total_cost_usd-sl.cost_of_goods_usd)>0.01)
      ) THEN
        RAISE EXCEPTION 'Warehouse sale lines do not reconcile to their stock issue movements';
      END IF;
    ELSE
      SELECT count(*) INTO v_movement_count
      FROM vessel_inventory_movements vm
      JOIN sales_lines sl ON vm.source_id=sl.id
      WHERE sl.document_id=NEW.id AND vm.source_type='VESSEL_SALE_LINE'
        AND vm.movement_type='SALE';
      IF v_movement_count<>v_line_count OR EXISTS(
        SELECT 1
        FROM sales_lines sl
        LEFT JOIN vessel_inventory_movements vm
          ON vm.source_type='VESSEL_SALE_LINE' AND vm.source_id=sl.id AND vm.movement_type='SALE'
        WHERE sl.document_id=NEW.id
          AND (vm.id IS NULL OR vm.item_id<>sl.item_id OR vm.shipment_item_id<>sl.shipment_item_id
            OR abs(vm.quantity_out-sl.quantity)>0.0001
            OR abs(vm.total_cost_usd-sl.cost_of_goods_usd)>0.01)
      ) THEN
        RAISE EXCEPTION 'Vessel sale lines do not reconcile to their vessel inventory issue movements';
      END IF;
    END IF;

    IF round(v_cost_sum,2)<>round((
      SELECT COALESCE(sum(debit_usd),0) FROM journal_lines
      WHERE journal_entry_id=NEW.journal_entry_id
        AND account_id IN (
          SELECT cogs_account_id FROM items
          WHERE id IN (SELECT item_id FROM sales_lines WHERE document_id=NEW.id)
        )
    ),2) THEN
      RAISE EXCEPTION 'Sales-line COGS does not reconcile to the posted journal COGS';
    END IF;
  END IF;

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_sales_posting_integrity_guard ON sales_documents;
CREATE TRIGGER eastern_sales_posting_integrity_guard
BEFORE INSERT OR UPDATE OF status ON sales_documents
FOR EACH ROW EXECUTE FUNCTION eastern_validate_sales_posting_transition();

COMMIT;
