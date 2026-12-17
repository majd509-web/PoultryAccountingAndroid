-- Eastern Trading ERP migration 003
-- Item-specific stock units with one canonical quantity unit per item.
-- Quantities in inventory_movements.quantity_in/out are stored in the item's base unit.
-- Existing quantities are interpreted in the unit already declared by items.unit_name_ar.
-- Review legacy data before applying where unit_name_ar was not maintained accurately.

BEGIN;

CREATE TABLE IF NOT EXISTS measurement_units (
  code varchar(20) PRIMARY KEY,
  name_ar varchar(40) NOT NULL,
  unit_family text NOT NULL CHECK (unit_family IN ('MASS','COUNT','VOLUME','LENGTH','OTHER'))
);

INSERT INTO measurement_units(code,name_ar,unit_family) VALUES
 ('KG','كيلوغرام','MASS'),
 ('TONNE','طن متري','MASS'),
 ('UNIT','قطعة','COUNT')
ON CONFLICT (code) DO UPDATE SET name_ar=EXCLUDED.name_ar, unit_family=EXCLUDED.unit_family;

ALTER TABLE items
  ADD COLUMN IF NOT EXISTS base_unit_code varchar(20),
  ADD COLUMN IF NOT EXISTS unit_family text;

-- Preserve the unit already recorded on each item as its canonical stock unit.
UPDATE items
SET base_unit_code = CASE
  WHEN lower(trim(unit_name_ar)) IN ('طن','طن متري','ton','tonne','tons') THEN 'TONNE'
  WHEN lower(trim(unit_name_ar)) IN ('كغ','كيلو','كيلوغرام','kg','kgs') THEN 'KG'
  ELSE 'UNIT'
END
WHERE base_unit_code IS NULL;

UPDATE items
SET unit_family = CASE WHEN base_unit_code IN ('KG','TONNE') THEN 'MASS' ELSE 'COUNT' END
WHERE unit_family IS NULL;

ALTER TABLE items
  ALTER COLUMN base_unit_code SET NOT NULL,
  ALTER COLUMN base_unit_code SET DEFAULT 'TONNE',
  ALTER COLUMN unit_family SET NOT NULL,
  ALTER COLUMN unit_family SET DEFAULT 'MASS';

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='items_base_unit_fk') THEN
    ALTER TABLE items ADD CONSTRAINT items_base_unit_fk
      FOREIGN KEY (base_unit_code) REFERENCES measurement_units(code);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='items_unit_family_matches_base') THEN
    ALTER TABLE items ADD CONSTRAINT items_unit_family_matches_base CHECK (
      (unit_family='MASS' AND base_unit_code IN ('KG','TONNE')) OR
      (unit_family='COUNT' AND base_unit_code='UNIT')
    );
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS item_unit_conversions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id uuid NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  unit_code varchar(20) NOT NULL REFERENCES measurement_units(code),
  factor_to_base numeric(24,12) NOT NULL CHECK (factor_to_base > 0),
  is_default_entry_unit boolean NOT NULL DEFAULT false,
  UNIQUE(item_id,unit_code)
);

-- Every item can be entered in its base unit. Mass items also support both KG and TONNE.
INSERT INTO item_unit_conversions(item_id,unit_code,factor_to_base,is_default_entry_unit)
SELECT i.id, i.base_unit_code, 1, true FROM items i
ON CONFLICT(item_id,unit_code) DO NOTHING;

INSERT INTO item_unit_conversions(item_id,unit_code,factor_to_base,is_default_entry_unit)
SELECT i.id,
       CASE WHEN i.base_unit_code='KG' THEN 'TONNE' ELSE 'KG' END,
       CASE WHEN i.base_unit_code='KG' THEN 1000 ELSE 0.001 END,
       false
FROM items i
WHERE i.unit_family='MASS'
ON CONFLICT(item_id,unit_code) DO NOTHING;

CREATE OR REPLACE FUNCTION eastern_convert_item_quantity(
  p_item_id uuid,
  p_quantity numeric,
  p_unit_code varchar
) RETURNS numeric
LANGUAGE plpgsql STABLE AS $$
DECLARE
  v_factor numeric(24,12);
BEGIN
  IF p_quantity IS NULL OR p_quantity <= 0 THEN
    RAISE EXCEPTION 'Quantity must be greater than zero';
  END IF;

  SELECT factor_to_base INTO v_factor
  FROM item_unit_conversions
  WHERE item_id=p_item_id AND unit_code=p_unit_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unit % is not enabled for item %', p_unit_code, p_item_id;
  END IF;

  RETURN p_quantity * v_factor;
END $$;

ALTER TABLE inventory_movements
  ADD COLUMN IF NOT EXISTS entered_quantity numeric(24,8),
  ADD COLUMN IF NOT EXISTS entered_unit_code varchar(20) REFERENCES measurement_units(code);

COMMENT ON COLUMN inventory_movements.quantity_in IS
'Canonical quantity received, expressed in items.base_unit_code. Convert user entry using eastern_convert_item_quantity.';
COMMENT ON COLUMN inventory_movements.quantity_out IS
'Canonical quantity issued, expressed in items.base_unit_code. Convert user entry using eastern_convert_item_quantity.';
COMMENT ON COLUMN inventory_movements.entered_quantity IS
'Original quantity typed by the operator, retained for audit/display.';
COMMENT ON COLUMN inventory_movements.entered_unit_code IS
'Original entry unit; canonical stock quantities remain in the item base unit.';

CREATE INDEX IF NOT EXISTS item_unit_conversions_item_idx ON item_unit_conversions(item_id);

-- One row per item/warehouse. Stock value is the signed movement cost in USD.
-- The result intentionally excludes items without movements and never fabricates balances.
CREATE OR REPLACE VIEW eastern_inventory_valuation AS
SELECT
  im.item_id,
  i.sku,
  i.name_ar AS item_name_ar,
  im.warehouse_id,
  w.code AS warehouse_code,
  w.name_ar AS warehouse_name,
  i.base_unit_code,
  i.unit_family,
  SUM(im.quantity_in-im.quantity_out) AS quantity_on_hand_base,
  CASE WHEN i.unit_family='MASS' AND i.base_unit_code='KG'
       THEN SUM(im.quantity_in-im.quantity_out)
       WHEN i.unit_family='MASS' AND i.base_unit_code='TONNE'
       THEN SUM(im.quantity_in-im.quantity_out)*1000
       ELSE NULL END AS quantity_on_hand_kg,
  CASE WHEN i.unit_family='MASS' AND i.base_unit_code='TONNE'
       THEN SUM(im.quantity_in-im.quantity_out)
       WHEN i.unit_family='MASS' AND i.base_unit_code='KG'
       THEN SUM(im.quantity_in-im.quantity_out)/1000
       ELSE NULL END AS quantity_on_hand_tonne,
  COALESCE(SUM(im.total_cost_usd) FILTER (WHERE im.quantity_in > 0),0)
    - COALESCE(SUM(im.total_cost_usd) FILTER (WHERE im.quantity_out > 0),0) AS inventory_value_usd,
  CASE WHEN SUM(im.quantity_in-im.quantity_out) <> 0 THEN
    (COALESCE(SUM(im.total_cost_usd) FILTER (WHERE im.quantity_in > 0),0)
     - COALESCE(SUM(im.total_cost_usd) FILTER (WHERE im.quantity_out > 0),0))
    / SUM(im.quantity_in-im.quantity_out)
  ELSE 0 END AS average_cost_usd_per_base_unit
FROM inventory_movements im
JOIN items i ON i.id=im.item_id
JOIN warehouses w ON w.id=im.warehouse_id
GROUP BY im.item_id,i.sku,i.name_ar,im.warehouse_id,w.code,w.name_ar,i.base_unit_code,i.unit_family;

COMMENT ON VIEW eastern_inventory_valuation IS
'Operational valuation by item and warehouse. Assumes movement total_cost_usd is positive on both receipts and issues; issue cost is subtracted in this view.';

COMMIT;
