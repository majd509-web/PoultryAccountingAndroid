-- Eastern Trading ERP migration 004
-- Controlled stock posting with moving weighted-average cost and negative-stock prevention.
-- Requires schema.sql, migration 002, and migration 003.
-- All quantities are stored in items.base_unit_code; outbound cost is calculated server-side.

BEGIN;

ALTER TABLE inventory_movements
  ADD COLUMN IF NOT EXISTS posted_at timestamptz,
  ADD COLUMN IF NOT EXISTS posted_by uuid REFERENCES users(id);

CREATE INDEX IF NOT EXISTS inventory_movements_item_warehouse_date_idx
  ON inventory_movements(item_id,warehouse_id,movement_date,created_at);

-- Existing rows remain as legacy history. New postings must be created through the function below.
CREATE OR REPLACE FUNCTION eastern_guard_inventory_movement()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_on_hand numeric(24,4);
  v_stock_value numeric(24,2);
  v_avg_cost numeric(24,8);
  v_qty numeric(24,4);
  v_unit_family text;
  v_base_unit text;
  v_lock_key bigint;
BEGIN
  IF TG_OP <> 'INSERT' THEN
    RAISE EXCEPTION 'Inventory movements are immutable; post a reversal movement instead';
  END IF;

  SELECT unit_family,base_unit_code INTO v_unit_family,v_base_unit
  FROM items WHERE id=NEW.item_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found'; END IF;

  IF NEW.entered_quantity IS NOT NULL THEN
    IF NEW.entered_unit_code IS NULL THEN
      RAISE EXCEPTION 'Entered unit is required when entered quantity is supplied';
    END IF;
    v_qty := round(eastern_convert_item_quantity(NEW.item_id,NEW.entered_quantity,NEW.entered_unit_code),4);
    NEW.entered_quantity := round(NEW.entered_quantity,8);
    IF NEW.quantity_in > 0 THEN NEW.quantity_in := v_qty; END IF;
    IF NEW.quantity_out > 0 THEN NEW.quantity_out := v_qty; END IF;
  END IF;

  IF (NEW.quantity_in > 0 AND NEW.quantity_out > 0)
     OR (NEW.quantity_in = 0 AND NEW.quantity_out = 0) THEN
    RAISE EXCEPTION 'A stock movement must contain exactly one positive direction';
  END IF;

  IF NEW.movement_type IN ('RECEIPT','TRANSFER_IN')
     AND NOT (NEW.quantity_in > 0 AND NEW.quantity_out = 0) THEN
    RAISE EXCEPTION 'Movement type % must increase stock',NEW.movement_type;
  END IF;
  IF NEW.movement_type IN ('ISSUE','TRANSFER_OUT','SALE')
     AND NOT (NEW.quantity_out > 0 AND NEW.quantity_in = 0) THEN
    RAISE EXCEPTION 'Movement type % must decrease stock',NEW.movement_type;
  END IF;

  v_lock_key := hashtextextended(NEW.item_id::text || ':' || NEW.warehouse_id::text,0);
  PERFORM pg_advisory_xact_lock(v_lock_key);

  SELECT COALESCE(sum(quantity_in-quantity_out),0),
         COALESCE(sum(total_cost_usd) FILTER (WHERE quantity_in>0),0)
           - COALESCE(sum(total_cost_usd) FILTER (WHERE quantity_out>0),0)
    INTO v_on_hand,v_stock_value
  FROM inventory_movements
  WHERE item_id=NEW.item_id AND warehouse_id=NEW.warehouse_id;

  IF NEW.quantity_out > 0 THEN
    IF NEW.quantity_out > v_on_hand THEN
      RAISE EXCEPTION 'Insufficient stock. Available %, requested % %',
        v_on_hand,NEW.quantity_out,v_base_unit;
    END IF;
    IF v_on_hand <= 0 OR v_stock_value < 0 THEN
      RAISE EXCEPTION 'Cannot calculate issue cost from an invalid stock valuation';
    END IF;
    v_avg_cost := v_stock_value / v_on_hand;
    NEW.total_cost_usd := CASE
      WHEN NEW.quantity_out = v_on_hand THEN v_stock_value
      ELSE round(NEW.quantity_out * v_avg_cost,2)
    END;
    NEW.unit_cost_usd := round(NEW.total_cost_usd / NEW.quantity_out,6);
  ELSE
    IF NEW.unit_cost_usd IS NULL OR NEW.unit_cost_usd < 0 THEN
      RAISE EXCEPTION 'A receipt requires a non-negative unit cost';
    END IF;
    NEW.total_cost_usd := round(NEW.quantity_in * NEW.unit_cost_usd,2);
  END IF;

  NEW.posted_at := COALESCE(NEW.posted_at,now());
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_inventory_movement_guard ON inventory_movements;
CREATE TRIGGER eastern_inventory_movement_guard
BEFORE INSERT OR UPDATE OR DELETE ON inventory_movements
FOR EACH ROW EXECUTE FUNCTION eastern_guard_inventory_movement();

-- The only supported application entry point for posting an ordinary receipt or issue.
CREATE OR REPLACE FUNCTION eastern_post_stock_movement(
  p_movement_no varchar,
  p_movement_date date,
  p_item_id uuid,
  p_warehouse_id uuid,
  p_movement_type text,
  p_quantity numeric,
  p_unit_code varchar,
  p_unit_cost_usd numeric DEFAULT NULL,
  p_source_type text DEFAULT NULL,
  p_source_id uuid DEFAULT NULL,
  p_notes text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE
  v_id uuid;
  v_qty numeric(24,4);
  v_in numeric(20,4) := 0;
  v_out numeric(20,4) := 0;
  v_cost numeric(20,6) := 0;
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;
  v_qty := round(eastern_convert_item_quantity(p_item_id,p_quantity,p_unit_code),4);

  IF p_movement_type IN ('RECEIPT','TRANSFER_IN') THEN
    v_in := v_qty;
    IF p_unit_cost_usd IS NULL OR p_unit_cost_usd < 0 THEN
      RAISE EXCEPTION 'Receipt unit cost is required';
    END IF;
    v_cost := p_unit_cost_usd;
  ELSIF p_movement_type IN ('ISSUE','TRANSFER_OUT','SALE','ADJUSTMENT') THEN
    v_out := v_qty;
  ELSE
    RAISE EXCEPTION 'Unsupported movement type %',p_movement_type;
  END IF;

  INSERT INTO inventory_movements(
    movement_no,movement_date,item_id,warehouse_id,movement_type,
    quantity_in,quantity_out,unit_cost_usd,total_cost_usd,
    entered_quantity,entered_unit_code,source_type,source_id
  ) VALUES (
    p_movement_no,p_movement_date,p_item_id,p_warehouse_id,p_movement_type,
    v_in,v_out,v_cost,0,p_quantity,p_unit_code,p_source_type,p_source_id
  ) RETURNING id INTO v_id;

  RETURN v_id;
END $$;

COMMENT ON FUNCTION eastern_post_stock_movement IS
'Post one immutable stock movement. Incoming cost is supplied from approved valuation; outgoing cost is assigned using moving weighted average under an item/warehouse transaction lock.';

COMMIT;
