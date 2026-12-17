-- Eastern Trading ERP migration 008
-- Preserve entered purchase/sales quantities and units while storing stock
-- quantities in the item's canonical base unit.
-- Requires migrations 003 and 007.

BEGIN;

ALTER TABLE purchase_lines
  ADD COLUMN IF NOT EXISTS entered_quantity numeric(24,8),
  ADD COLUMN IF NOT EXISTS entered_unit_code varchar(20) REFERENCES measurement_units(code);

ALTER TABLE sales_lines
  ADD COLUMN IF NOT EXISTS entered_quantity numeric(24,8),
  ADD COLUMN IF NOT EXISTS entered_unit_code varchar(20) REFERENCES measurement_units(code);

-- Backfill existing rows as having been entered in the item's canonical unit.
UPDATE purchase_lines pl
SET entered_quantity=pl.quantity,entered_unit_code=i.base_unit_code
FROM items i
WHERE i.id=pl.item_id AND (pl.entered_quantity IS NULL OR pl.entered_unit_code IS NULL);

UPDATE sales_lines sl
SET entered_quantity=sl.quantity,entered_unit_code=i.base_unit_code
FROM items i
WHERE i.id=sl.item_id AND (sl.entered_quantity IS NULL OR sl.entered_unit_code IS NULL);

ALTER TABLE purchase_lines
  ALTER COLUMN entered_quantity SET NOT NULL,
  ALTER COLUMN entered_unit_code SET NOT NULL;
ALTER TABLE sales_lines
  ALTER COLUMN entered_quantity SET NOT NULL,
  ALTER COLUMN entered_unit_code SET NOT NULL;

COMMENT ON COLUMN purchase_lines.quantity IS
'Canonical purchase quantity expressed in items.base_unit_code. Use entered_quantity and entered_unit_code for the operator-entered amount and unit.';
COMMENT ON COLUMN purchase_lines.entered_quantity IS
'Original purchase quantity entered by the operator; price per entered unit is retained in unit_price_currency.';
COMMENT ON COLUMN purchase_lines.entered_unit_code IS
'Purchase line entry unit; conversion to canonical quantity is server-side.';
COMMENT ON COLUMN sales_lines.quantity IS
'Canonical sales quantity expressed in items.base_unit_code. Use entered_quantity and entered_unit_code for the operator-entered amount and unit.';
COMMENT ON COLUMN sales_lines.entered_quantity IS
'Original sales quantity entered by the operator; price per entered unit is retained in unit_price_currency.';
COMMENT ON COLUMN sales_lines.entered_unit_code IS
'Sales line entry unit; conversion to canonical quantity is server-side.';

CREATE OR REPLACE FUNCTION eastern_normalize_document_line_quantity()
RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  v_base_unit varchar(20);
  v_entered_quantity numeric(24,8);
  v_entered_unit varchar(20);
BEGIN
  SELECT base_unit_code INTO v_base_unit FROM items WHERE id=NEW.item_id AND is_active=true;
  IF NOT FOUND THEN RAISE EXCEPTION 'Item is missing or inactive'; END IF;

  IF TG_OP='INSERT' THEN
    IF NEW.entered_quantity IS NULL THEN
      -- Backward-compatible API input: quantity is interpreted in the base unit.
      NEW.entered_quantity:=NEW.quantity;
      NEW.entered_unit_code:=v_base_unit;
    END IF;
  ELSE
    IF NEW.entered_quantity IS DISTINCT FROM OLD.entered_quantity
       OR NEW.entered_unit_code IS DISTINCT FROM OLD.entered_unit_code THEN
      -- The operator edited the displayed quantity or its unit.
      NULL;
    ELSIF NEW.quantity IS DISTINCT FROM OLD.quantity THEN
      -- A direct quantity edit is interpreted in the canonical base unit.
      NEW.entered_quantity:=NEW.quantity;
      NEW.entered_unit_code:=v_base_unit;
    END IF;
  END IF;

  IF NEW.entered_quantity IS NULL OR NEW.entered_quantity<=0 OR NEW.entered_unit_code IS NULL THEN
    RAISE EXCEPTION 'Entered quantity and unit are required';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM item_unit_conversions
    WHERE item_id=NEW.item_id AND unit_code=NEW.entered_unit_code
  ) THEN
    RAISE EXCEPTION 'Unit % is not enabled for item %',NEW.entered_unit_code,NEW.item_id;
  END IF;

  NEW.quantity:=round(eastern_convert_item_quantity(
    NEW.item_id,NEW.entered_quantity,NEW.entered_unit_code
  ),4);

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_purchase_line_quantity_normalize ON purchase_lines;
CREATE TRIGGER eastern_purchase_line_quantity_normalize
BEFORE INSERT OR UPDATE OF item_id,quantity,entered_quantity,entered_unit_code
ON purchase_lines
FOR EACH ROW EXECUTE FUNCTION eastern_normalize_document_line_quantity();

DROP TRIGGER IF EXISTS eastern_sales_line_quantity_normalize ON sales_lines;
CREATE TRIGGER eastern_sales_line_quantity_normalize
BEFORE INSERT OR UPDATE OF item_id,quantity,entered_quantity,entered_unit_code
ON sales_lines
FOR EACH ROW EXECUTE FUNCTION eastern_normalize_document_line_quantity();

-- Default entry units must be enabled conversion units for the item.
CREATE OR REPLACE FUNCTION eastern_validate_item_default_units()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.default_purchase_unit_code IS NULL THEN
    NEW.default_purchase_unit_code:=NEW.base_unit_code;
  END IF;
  IF NEW.default_sales_unit_code IS NULL THEN
    NEW.default_sales_unit_code:=NEW.base_unit_code;
  END IF;

  IF TG_OP='INSERT' THEN
    -- Mass conversions are seeded by the AFTER INSERT trigger below.
    IF NEW.unit_family='MASS'
       AND (NEW.default_purchase_unit_code NOT IN ('KG','TONNE')
         OR NEW.default_sales_unit_code NOT IN ('KG','TONNE')) THEN
      RAISE EXCEPTION 'Mass item defaults must use KG or TONNE';
    END IF;
    IF NEW.unit_family='COUNT'
       AND (NEW.default_purchase_unit_code<>NEW.base_unit_code
         OR NEW.default_sales_unit_code<>NEW.base_unit_code) THEN
      RAISE EXCEPTION 'Count items initially use their canonical unit';
    END IF;
  ELSE
    IF NEW.default_purchase_unit_code<>NEW.base_unit_code
       AND NOT EXISTS(SELECT 1 FROM item_unit_conversions
         WHERE item_id=NEW.id AND unit_code=NEW.default_purchase_unit_code) THEN
      RAISE EXCEPTION 'Default purchase unit is not enabled for item %',NEW.id;
    END IF;
    IF NEW.default_sales_unit_code<>NEW.base_unit_code
       AND NOT EXISTS(SELECT 1 FROM item_unit_conversions
         WHERE item_id=NEW.id AND unit_code=NEW.default_sales_unit_code) THEN
      RAISE EXCEPTION 'Default sales unit is not enabled for item %',NEW.id;
    END IF;
  END IF;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION eastern_seed_item_unit_conversions()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO item_unit_conversions(item_id,unit_code,factor_to_base,is_default_entry_unit)
  VALUES(NEW.id,NEW.base_unit_code,1,true)
  ON CONFLICT(item_id,unit_code) DO NOTHING;

  IF NEW.unit_family='MASS' THEN
    INSERT INTO item_unit_conversions(item_id,unit_code,factor_to_base,is_default_entry_unit)
    VALUES(
      NEW.id,
      CASE WHEN NEW.base_unit_code='KG' THEN 'TONNE' ELSE 'KG' END,
      CASE WHEN NEW.base_unit_code='KG' THEN 1000 ELSE 0.001 END,
      false
    )
    ON CONFLICT(item_id,unit_code) DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS eastern_seed_item_units_after_insert ON items;
CREATE TRIGGER eastern_seed_item_units_after_insert
AFTER INSERT ON items
FOR EACH ROW EXECUTE FUNCTION eastern_seed_item_unit_conversions();

UPDATE items
SET default_purchase_unit_code=COALESCE(default_purchase_unit_code,base_unit_code),
    default_sales_unit_code=COALESCE(default_sales_unit_code,base_unit_code);

DROP TRIGGER IF EXISTS eastern_item_default_units_guard ON items;
CREATE TRIGGER eastern_item_default_units_guard
BEFORE INSERT OR UPDATE OF base_unit_code,default_purchase_unit_code,default_sales_unit_code
ON items
FOR EACH ROW EXECUTE FUNCTION eastern_validate_item_default_units();

COMMIT;
