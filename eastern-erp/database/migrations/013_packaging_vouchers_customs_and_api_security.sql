-- Migration 013: inventory presentations, packaging conversions, cash vouchers,
-- customs declaration search, and strict API-only access.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pg_trgm;

ALTER TABLE public.shipments
  ADD COLUMN IF NOT EXISTS customs_declaration_no varchar(100),
  ADD COLUMN IF NOT EXISTS declared_quantity_tonnes numeric(20,4);
ALTER TABLE public.shipments
  ADD CONSTRAINT shipments_declared_quantity_positive
  CHECK (declared_quantity_tonnes IS NULL OR declared_quantity_tonnes > 0);
CREATE INDEX IF NOT EXISTS shipments_customs_declaration_idx ON public.shipments(customs_declaration_no);
CREATE INDEX IF NOT EXISTS shipments_display_name_trgm_idx ON public.shipments USING gin(display_name gin_trgm_ops);
CREATE INDEX IF NOT EXISTS shipments_customs_declaration_trgm_idx ON public.shipments USING gin(customs_declaration_no gin_trgm_ops);

CREATE TABLE IF NOT EXISTS public.item_stock_variants(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 item_id uuid NOT NULL REFERENCES public.items(id) ON DELETE RESTRICT,
 variant_code varchar(40) NOT NULL,
 variant_name_ar varchar(160) NOT NULL,
 presentation_type text NOT NULL CHECK(presentation_type IN ('BULK','PACKAGED')),
 package_weight_kg numeric(20,6),
 is_default boolean NOT NULL DEFAULT false,
 is_active boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT now(),
 UNIQUE(item_id,variant_code),
 CHECK((presentation_type='BULK' AND package_weight_kg IS NULL) OR
       (presentation_type='PACKAGED' AND package_weight_kg IS NOT NULL AND package_weight_kg>0))
);
CREATE UNIQUE INDEX IF NOT EXISTS item_stock_variants_one_default_idx
 ON public.item_stock_variants(item_id) WHERE is_default=true;

INSERT INTO public.item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,is_default)
SELECT i.id,'BULK','دوكما','BULK',true FROM public.items i
ON CONFLICT(item_id,variant_code) DO NOTHING;

ALTER TABLE public.inventory_movements
 ADD COLUMN IF NOT EXISTS stock_variant_id uuid REFERENCES public.item_stock_variants(id);
UPDATE public.inventory_movements im
SET stock_variant_id=v.id
FROM public.item_stock_variants v
WHERE im.stock_variant_id IS NULL AND v.item_id=im.item_id AND v.is_default=true;
CREATE INDEX IF NOT EXISTS inventory_movements_variant_warehouse_idx
 ON public.inventory_movements(item_id,stock_variant_id,warehouse_id,movement_date,id);

CREATE TABLE IF NOT EXISTS public.packaging_operations(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 operation_no varchar(60) NOT NULL UNIQUE,
 operation_date date NOT NULL,
 item_id uuid NOT NULL REFERENCES public.items(id),
 source_variant_id uuid NOT NULL REFERENCES public.item_stock_variants(id),
 target_variant_id uuid NOT NULL REFERENCES public.item_stock_variants(id),
 source_warehouse_id uuid NOT NULL REFERENCES public.warehouses(id),
 destination_warehouse_id uuid NOT NULL REFERENCES public.warehouses(id),
 quantity_base numeric(20,4) NOT NULL CHECK(quantity_base>0),
 source_cost_usd numeric(20,2) NOT NULL DEFAULT 0,
 additional_cost_usd numeric(20,2) NOT NULL DEFAULT 0,
 total_cost_usd numeric(20,2) NOT NULL DEFAULT 0,
 journal_entry_id uuid REFERENCES public.journal_entries(id),
 status text NOT NULL DEFAULT 'POSTED' CHECK(status IN ('POSTED','REVERSED')),
 notes text,
 created_by uuid REFERENCES public.users(id),
 created_at timestamptz NOT NULL DEFAULT now(),
 CHECK(source_variant_id<>target_variant_id)
);
CREATE TABLE IF NOT EXISTS public.packaging_cost_lines(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 operation_id uuid NOT NULL REFERENCES public.packaging_operations(id) ON DELETE RESTRICT,
 line_no integer NOT NULL,
 description text NOT NULL,
 cost_type text NOT NULL DEFAULT 'OTHER',
 currency_code text NOT NULL REFERENCES public.currencies(code),
 exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate>0),
 amount_currency numeric(20,2) NOT NULL CHECK(amount_currency>=0),
 amount_usd numeric(20,2) NOT NULL CHECK(amount_usd>=0),
 offset_account_id uuid NOT NULL REFERENCES public.accounts(id),
 party_id uuid REFERENCES public.counterparties(id),
 UNIQUE(operation_id,line_no)
);
CREATE INDEX IF NOT EXISTS packaging_operations_item_date_idx
 ON public.packaging_operations(item_id,operation_date);
CREATE INDEX IF NOT EXISTS packaging_cost_lines_party_idx ON public.packaging_cost_lines(party_id);

CREATE TABLE IF NOT EXISTS public.cash_vouchers(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 voucher_no varchar(60) NOT NULL UNIQUE,
 voucher_type text NOT NULL CHECK(voucher_type IN ('RECEIPT','PAYMENT')),
 voucher_date date NOT NULL,
 cash_account_id uuid NOT NULL REFERENCES public.cash_accounts(id),
 currency_code text NOT NULL REFERENCES public.currencies(code),
 exchange_rate numeric(20,8) NOT NULL CHECK(exchange_rate>0),
 total_amount_currency numeric(20,2) NOT NULL CHECK(total_amount_currency>0),
 total_amount_usd numeric(20,2) NOT NULL CHECK(total_amount_usd>0),
 party_id uuid REFERENCES public.counterparties(id),
 journal_entry_id uuid REFERENCES public.journal_entries(id),
 description text NOT NULL,
 status text NOT NULL DEFAULT 'POSTED' CHECK(status IN ('POSTED','REVERSED')),
 created_by uuid REFERENCES public.users(id),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS public.cash_voucher_lines(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 voucher_id uuid NOT NULL REFERENCES public.cash_vouchers(id) ON DELETE RESTRICT,
 line_no integer NOT NULL,
 account_id uuid NOT NULL REFERENCES public.accounts(id),
 party_id uuid REFERENCES public.counterparties(id),
 description text,
 amount_currency numeric(20,2) NOT NULL CHECK(amount_currency>0),
 amount_usd numeric(20,2) NOT NULL CHECK(amount_usd>0),
 UNIQUE(voucher_id,line_no)
);
CREATE INDEX IF NOT EXISTS cash_vouchers_date_idx ON public.cash_vouchers(voucher_date,voucher_no);
CREATE INDEX IF NOT EXISTS cash_vouchers_party_idx ON public.cash_vouchers(party_id);

-- Keep a bulk variant as the default for all newly created items.
CREATE OR REPLACE FUNCTION public.eastern_seed_bulk_stock_variant()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 INSERT INTO public.item_stock_variants(item_id,variant_code,variant_name_ar,presentation_type,is_default)
 VALUES(NEW.id,'BULK','دوكما','BULK',true)
 ON CONFLICT(item_id,variant_code) DO NOTHING;
 RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS eastern_seed_bulk_stock_variant_after_item ON public.items;
CREATE TRIGGER eastern_seed_bulk_stock_variant_after_item
AFTER INSERT ON public.items FOR EACH ROW EXECUTE FUNCTION public.eastern_seed_bulk_stock_variant();

-- Each presentation has its own moving weighted average, warehouse balance and cost.
CREATE OR REPLACE FUNCTION public.eastern_guard_inventory_movement()
RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 v_on_hand numeric(24,4);
 v_stock_value numeric(24,2);
 v_avg_cost numeric(24,8);
 v_qty numeric(24,4);
 v_unit_family text;
 v_base_unit text;
 v_lock_key bigint;
 v_variant_item uuid;
BEGIN
 IF TG_OP<>'INSERT' THEN
   RAISE EXCEPTION 'Inventory movements are immutable; post a reversal movement instead';
 END IF;
 SELECT unit_family,base_unit_code INTO v_unit_family,v_base_unit
 FROM public.items WHERE id=NEW.item_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inventory item not found'; END IF;
 IF NEW.stock_variant_id IS NULL THEN
   SELECT id INTO NEW.stock_variant_id FROM public.item_stock_variants
   WHERE item_id=NEW.item_id AND is_default=true AND is_active=true;
 END IF;
 SELECT item_id INTO v_variant_item FROM public.item_stock_variants
 WHERE id=NEW.stock_variant_id AND is_active=true;
 IF v_variant_item IS DISTINCT FROM NEW.item_id THEN
   RAISE EXCEPTION 'Stock presentation does not belong to this item or is inactive';
 END IF;
 IF NEW.entered_quantity IS NOT NULL THEN
   IF NEW.entered_unit_code IS NULL THEN RAISE EXCEPTION 'Entered unit is required'; END IF;
   v_qty:=round(public.eastern_convert_item_quantity(NEW.item_id,NEW.entered_quantity,NEW.entered_unit_code),4);
   NEW.entered_quantity:=round(NEW.entered_quantity,8);
   IF NEW.quantity_in>0 THEN NEW.quantity_in:=v_qty; END IF;
   IF NEW.quantity_out>0 THEN NEW.quantity_out:=v_qty; END IF;
 END IF;
 IF (NEW.quantity_in>0 AND NEW.quantity_out>0) OR (NEW.quantity_in=0 AND NEW.quantity_out=0) THEN
   RAISE EXCEPTION 'A stock movement must contain exactly one positive direction';
 END IF;
 IF NEW.movement_type IN ('RECEIPT','TRANSFER_IN') AND NOT(NEW.quantity_in>0 AND NEW.quantity_out=0) THEN
   RAISE EXCEPTION 'Movement type % must increase stock',NEW.movement_type;
 END IF;
 IF NEW.movement_type IN ('ISSUE','TRANSFER_OUT','SALE') AND NOT(NEW.quantity_out>0 AND NEW.quantity_in=0) THEN
   RAISE EXCEPTION 'Movement type % must decrease stock',NEW.movement_type;
 END IF;
 v_lock_key:=hashtextextended(NEW.item_id::text||':'||NEW.stock_variant_id::text||':'||NEW.warehouse_id::text,0);
 PERFORM pg_advisory_xact_lock(v_lock_key);
 SELECT COALESCE(sum(quantity_in-quantity_out),0),
        COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_in>0),0)-
        COALESCE(sum(total_cost_usd) FILTER(WHERE quantity_out>0),0)
 INTO v_on_hand,v_stock_value
 FROM public.inventory_movements
 WHERE item_id=NEW.item_id AND stock_variant_id=NEW.stock_variant_id AND warehouse_id=NEW.warehouse_id;
 IF NEW.quantity_out>0 THEN
   IF NEW.quantity_out>v_on_hand THEN
     RAISE EXCEPTION 'Insufficient stock in selected presentation. Available %, requested % %',v_on_hand,NEW.quantity_out,v_base_unit;
   END IF;
   IF v_on_hand<=0 OR v_stock_value<0 THEN RAISE EXCEPTION 'Invalid stock valuation'; END IF;
   v_avg_cost:=v_stock_value/v_on_hand;
   NEW.total_cost_usd:=CASE WHEN NEW.quantity_out=v_on_hand THEN v_stock_value ELSE round(NEW.quantity_out*v_avg_cost,2) END;
   NEW.unit_cost_usd:=round(NEW.total_cost_usd/NEW.quantity_out,6);
 ELSE
   IF NEW.unit_cost_usd IS NULL OR NEW.unit_cost_usd<0 THEN RAISE EXCEPTION 'Receipt requires non-negative unit cost'; END IF;
   IF NEW.movement_type='TRANSFER_IN' AND NEW.source_type='INVENTORY_TRANSFER' THEN
     SELECT total_cost_usd,unit_cost_usd INTO NEW.total_cost_usd,NEW.unit_cost_usd
     FROM public.inventory_transfers
     WHERE id=NEW.source_id AND item_id=NEW.item_id AND to_warehouse_id=NEW.warehouse_id AND quantity=NEW.quantity_in;
     IF NOT FOUND THEN RAISE EXCEPTION 'Transfer valuation source not found'; END IF;
   ELSE
     NEW.total_cost_usd:=round(NEW.quantity_in*NEW.unit_cost_usd,2);
   END IF;
 END IF;
 NEW.posted_at:=COALESCE(NEW.posted_at,now());
 RETURN NEW;
END $$;

-- Rebuild stock views with presentation as a first-class inventory dimension.
DROP VIEW IF EXISTS public.eastern_stock_reorder_status;
DROP VIEW IF EXISTS public.eastern_stock_by_warehouse;
DROP VIEW IF EXISTS public.eastern_inventory_valuation;
CREATE VIEW public.eastern_inventory_valuation
WITH(security_invoker=true) AS
SELECT im.item_id,i.sku,i.name_ar AS item_name_ar,im.stock_variant_id,v.variant_code,v.variant_name_ar,
 im.warehouse_id,w.code AS warehouse_code,w.name_ar AS warehouse_name,i.base_unit_code,i.unit_family,
 sum(im.quantity_in-im.quantity_out) AS quantity_on_hand_base,
 CASE WHEN i.unit_family='MASS' AND i.base_unit_code='KG' THEN sum(im.quantity_in-im.quantity_out)
      WHEN i.unit_family='MASS' AND i.base_unit_code='TONNE' THEN sum(im.quantity_in-im.quantity_out)*1000 END AS quantity_on_hand_kg,
 CASE WHEN i.unit_family='MASS' AND i.base_unit_code='TONNE' THEN sum(im.quantity_in-im.quantity_out)
      WHEN i.unit_family='MASS' AND i.base_unit_code='KG' THEN sum(im.quantity_in-im.quantity_out)/1000 END AS quantity_on_hand_tonne,
 COALESCE(sum(im.total_cost_usd) FILTER(WHERE im.quantity_in>0),0)-
 COALESCE(sum(im.total_cost_usd) FILTER(WHERE im.quantity_out>0),0) AS inventory_value_usd,
 CASE WHEN sum(im.quantity_in-im.quantity_out)<>0 THEN
 (COALESCE(sum(im.total_cost_usd) FILTER(WHERE im.quantity_in>0),0)-
  COALESCE(sum(im.total_cost_usd) FILTER(WHERE im.quantity_out>0),0))/sum(im.quantity_in-im.quantity_out) ELSE 0 END AS average_cost_usd_per_base_unit
FROM public.inventory_movements im
JOIN public.items i ON i.id=im.item_id
JOIN public.item_stock_variants v ON v.id=im.stock_variant_id
JOIN public.warehouses w ON w.id=im.warehouse_id
GROUP BY im.item_id,i.sku,i.name_ar,im.stock_variant_id,v.variant_code,v.variant_name_ar,
 im.warehouse_id,w.code,w.name_ar,i.base_unit_code,i.unit_family;

CREATE VIEW public.eastern_stock_by_warehouse
WITH(security_invoker=true) AS
SELECT i.id AS item_id,i.sku,i.name_ar AS item_name_ar,i.category_id,i.base_unit_code,
 v.id AS stock_variant_id,v.variant_code,v.variant_name_ar,v.presentation_type,v.package_weight_kg,
 w.id AS warehouse_id,w.code AS warehouse_code,w.name_ar AS warehouse_name,
 COALESCE(b.quantity_on_hand_base,0) AS quantity_on_hand_base,
 COALESCE(b.inventory_value_usd,0) AS inventory_value_usd,
 COALESCE(b.average_cost_usd_per_base_unit,0) AS average_cost_usd_per_base_unit
FROM public.items i
JOIN public.item_stock_variants v ON v.item_id=i.id AND v.is_active=true
CROSS JOIN public.warehouses w
LEFT JOIN public.eastern_inventory_valuation b ON b.item_id=i.id AND b.stock_variant_id=v.id AND b.warehouse_id=w.id
WHERE i.is_active=true AND w.is_active=true;

CREATE VIEW public.eastern_stock_reorder_status
WITH(security_invoker=true) AS
SELECT s.item_id,s.sku,s.item_name_ar,s.stock_variant_id,s.variant_code,s.variant_name_ar,
 s.warehouse_id,s.warehouse_code,s.warehouse_name,s.quantity_on_hand_base,
 r.minimum_quantity_base,COALESCE(r.is_enabled,false) AS alert_enabled,
 COALESCE(r.notify_below_minimum,false) AS notify_below_minimum,
 CASE WHEN r.id IS NULL THEN false ELSE r.is_enabled AND r.notify_below_minimum AND s.quantity_on_hand_base<r.minimum_quantity_base END AS is_below_minimum,
 CASE WHEN r.id IS NULL THEN 0 ELSE GREATEST(r.minimum_quantity_base-s.quantity_on_hand_base,0) END AS replenishment_quantity_base
FROM public.eastern_stock_by_warehouse s
LEFT JOIN LATERAL (
 SELECT rule.id,rule.minimum_quantity_base,rule.is_enabled,rule.notify_below_minimum
 FROM public.stock_alert_rules rule WHERE rule.item_id=s.item_id
 AND (rule.warehouse_id=s.warehouse_id OR rule.warehouse_id IS NULL)
 ORDER BY (rule.warehouse_id IS NOT NULL) DESC LIMIT 1
) r ON true;

CREATE OR REPLACE FUNCTION public.eastern_post_packaging_operation(
 p_operation_no varchar,p_operation_date date,p_item_id uuid,p_source_variant_id uuid,p_target_variant_id uuid,
 p_source_warehouse_id uuid,p_destination_warehouse_id uuid,p_quantity numeric,p_unit_code varchar,
 p_costs jsonb,p_created_by uuid,p_notes text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 v_op uuid; v_out uuid; v_in uuid; v_source_cost numeric(20,2); v_extra numeric(20,2):=0;
 v_total numeric(20,2); v_line jsonb; v_n integer:=0; v_cash_or_payable uuid;
 v_entry uuid; v_inventory_account uuid; v_credit_total numeric(20,2);
 v_qty numeric(20,4); v_currency text; v_rate numeric(20,8); v_amount numeric(20,2); v_usd numeric(20,2);
BEGIN
 IF p_source_variant_id=p_target_variant_id THEN RAISE EXCEPTION 'Source and target presentations must differ'; END IF;
 IF p_source_warehouse_id IS NULL OR p_destination_warehouse_id IS NULL THEN RAISE EXCEPTION 'Source and destination warehouses are required'; END IF;
 IF p_costs IS NULL OR jsonb_typeof(p_costs)<>'array' THEN RAISE EXCEPTION 'Costs must be a JSON array'; END IF;
 v_qty:=round(public.eastern_convert_item_quantity(p_item_id,p_quantity,p_unit_code),4);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_item_id::text||':'||p_source_variant_id::text||':'||p_source_warehouse_id::text,0));
 IF NOT EXISTS(SELECT 1 FROM public.item_stock_variants WHERE id=p_source_variant_id AND item_id=p_item_id AND presentation_type='BULK' AND is_active)
 THEN RAISE EXCEPTION 'Source must be an active bulk presentation of the selected item'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.item_stock_variants WHERE id=p_target_variant_id AND item_id=p_item_id AND presentation_type='PACKAGED' AND is_active)
 THEN RAISE EXCEPTION 'Target must be an active packaged presentation of the selected item'; END IF;
 INSERT INTO public.packaging_operations(operation_no,operation_date,item_id,source_variant_id,target_variant_id,source_warehouse_id,destination_warehouse_id,quantity_base,created_by,notes)
 VALUES(p_operation_no,p_operation_date,p_item_id,p_source_variant_id,p_target_variant_id,p_source_warehouse_id,p_destination_warehouse_id,v_qty,p_created_by,p_notes)
 RETURNING id INTO v_op;
 INSERT INTO public.inventory_movements(movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,quantity_out,unit_cost_usd,total_cost_usd,source_type,source_id,posted_by)
 VALUES(p_operation_no||'-OUT',p_operation_date,p_item_id,p_source_variant_id,p_source_warehouse_id,'ISSUE',v_qty,0,0,'PACKAGING',v_op,p_created_by)
 RETURNING id,total_cost_usd INTO v_out,v_source_cost;
 FOR v_line IN SELECT value FROM jsonb_array_elements(p_costs)
 LOOP
   v_n:=v_n+1;
   v_currency:=COALESCE(v_line->>'currency_code','USD');
   v_rate:=COALESCE((v_line->>'exchange_rate')::numeric,1);
   v_amount:=COALESCE((v_line->>'amount_currency')::numeric,0);
   v_usd:=COALESCE((v_line->>'amount_usd')::numeric,round(v_amount/CASE WHEN v_currency='SYP' THEN v_rate ELSE 1 END,2));
   v_cash_or_payable:=(v_line->>'offset_account_id')::uuid;
   IF v_amount<0 OR v_usd<0 OR v_rate<=0 OR v_currency NOT IN ('USD','SYP') OR v_cash_or_payable IS NULL
   THEN RAISE EXCEPTION 'Invalid packaging cost line'; END IF;
   v_extra:=v_extra+v_usd;
   INSERT INTO public.packaging_cost_lines(operation_id,line_no,description,cost_type,currency_code,exchange_rate,amount_currency,amount_usd,offset_account_id,party_id)
   VALUES(v_op,v_n,COALESCE(v_line->>'description','تكلفة تغليف إضافية'),COALESCE(v_line->>'cost_type','OTHER'),v_currency,v_rate,v_amount,v_usd,v_cash_or_payable,NULLIF(v_line->>'party_id','')::uuid);
 END LOOP;
 v_total:=v_source_cost+v_extra;
 INSERT INTO public.inventory_movements(movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,quantity_in,unit_cost_usd,total_cost_usd,source_type,source_id,posted_by)
 VALUES(p_operation_no||'-IN',p_operation_date,p_item_id,p_target_variant_id,p_destination_warehouse_id,'RECEIPT',v_qty,round(v_total/v_qty,6),0,'PACKAGING',v_op,p_created_by)
 RETURNING id INTO v_in;
 UPDATE public.packaging_operations SET source_cost_usd=v_source_cost,additional_cost_usd=v_extra,total_cost_usd=v_total WHERE id=v_op;
 IF v_extra>0 THEN
   SELECT inventory_account_id INTO v_inventory_account FROM public.items WHERE id=p_item_id;
   IF v_inventory_account IS NULL THEN RAISE EXCEPTION 'Item inventory control account is required'; END IF;
   INSERT INTO public.journal_entries(entry_no,entry_date,source_type,source_id,description,status,posted_at,posted_by,created_by)
   VALUES('PKG-'||p_operation_no,p_operation_date,'PACKAGING',v_op,'رسملة تكاليف تغليف وتحويل عرض المادة','DRAFT',now(),p_created_by,p_created_by)
   RETURNING id INTO v_entry;
   INSERT INTO public.journal_lines(journal_entry_id,line_no,account_id,currency_code,exchange_rate,debit_currency,credit_currency,debit_usd,credit_usd,line_description)
   VALUES(v_entry,1,v_inventory_account,'USD',1,v_extra,0,v_extra,0,'تكاليف إضافية محملة على المخزون المكيس');
   FOR v_line IN SELECT value FROM jsonb_array_elements(p_costs)
   LOOP
     v_n:=v_n+1;
     v_cash_or_payable:=(v_line->>'offset_account_id')::uuid;
     v_usd:=COALESCE((v_line->>'amount_usd')::numeric,round((v_line->>'amount_currency')::numeric/CASE WHEN v_line->>'currency_code'='SYP' THEN (v_line->>'exchange_rate')::numeric ELSE 1 END,2));
     IF v_usd>0 THEN
       INSERT INTO public.journal_lines(journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,debit_currency,credit_currency,debit_usd,credit_usd,line_description)
       VALUES(v_entry,v_n,v_cash_or_payable,NULLIF(v_line->>'party_id','')::uuid,COALESCE(v_line->>'currency_code','USD'),COALESCE((v_line->>'exchange_rate')::numeric,1),0,COALESCE((v_line->>'amount_currency')::numeric,v_usd),0,v_usd,COALESCE(v_line->>'description','تكلفة تغليف'));
     END IF;
   END LOOP;
   UPDATE public.journal_entries SET status='POSTED',posted_at=now(),posted_by=p_created_by WHERE id=v_entry;
   UPDATE public.packaging_operations SET journal_entry_id=v_entry WHERE id=v_op;
 END IF;
 RETURN v_op;
END $$;

-- Package variants can be transferred between warehouses without merging their cost with bulk.
CREATE OR REPLACE FUNCTION public.eastern_transfer_stock_variant(
 p_transfer_no varchar,p_transfer_date date,p_item_id uuid,p_variant_id uuid,p_from_warehouse_id uuid,
 p_to_warehouse_id uuid,p_quantity numeric,p_unit_code varchar,p_notes text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_id uuid; v_out uuid; v_in uuid; v_qty numeric(20,4); v_unit numeric(20,6); v_total numeric(20,2); v_lock bigint;
BEGIN
 IF p_from_warehouse_id=p_to_warehouse_id THEN RAISE EXCEPTION 'Source and destination must differ'; END IF;
 v_qty:=round(public.eastern_convert_item_quantity(p_item_id,p_quantity,p_unit_code),4);
 FOR v_lock IN SELECT hashtextextended(p_item_id::text||':'||p_variant_id::text||':'||u.warehouse_id::text,0)
 FROM unnest(ARRAY[p_from_warehouse_id,p_to_warehouse_id]) AS u(warehouse_id) ORDER BY 1
 LOOP PERFORM pg_advisory_xact_lock(v_lock); END LOOP;
 INSERT INTO public.inventory_transfers(transfer_no,transfer_date,item_id,from_warehouse_id,to_warehouse_id,quantity,unit_cost_usd,total_cost_usd,notes)
 VALUES(p_transfer_no,p_transfer_date,p_item_id,p_from_warehouse_id,p_to_warehouse_id,v_qty,0,0,p_notes) RETURNING id INTO v_id;
 INSERT INTO public.inventory_movements(movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,quantity_out,unit_cost_usd,total_cost_usd,source_type,source_id)
 VALUES(p_transfer_no||'-OUT',p_transfer_date,p_item_id,p_variant_id,p_from_warehouse_id,'TRANSFER_OUT',v_qty,0,0,'INVENTORY_TRANSFER',v_id)
 RETURNING id,total_cost_usd,unit_cost_usd INTO v_out,v_total,v_unit;
 UPDATE public.inventory_transfers SET total_cost_usd=v_total,unit_cost_usd=v_unit WHERE id=v_id;
 INSERT INTO public.inventory_movements(movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,quantity_in,unit_cost_usd,total_cost_usd,source_type,source_id)
 VALUES(p_transfer_no||'-IN',p_transfer_date,p_item_id,p_variant_id,p_to_warehouse_id,'TRANSFER_IN',v_qty,v_unit,v_total,'INVENTORY_TRANSFER',v_id);
 RETURN v_id;
END $$;

-- Atomic cash receipt/payment voucher with one or more offset accounts.
CREATE OR REPLACE FUNCTION public.eastern_post_cash_voucher(
 p_voucher_no varchar,p_type text,p_date date,p_cash_account_id uuid,p_currency text,p_rate numeric,
 p_lines jsonb,p_party_id uuid,p_description text,p_actor uuid
) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_id uuid; v_entry uuid; v_cash_gl uuid; v_sum numeric(20,2):=0; v_usd numeric(20,2):=0;
 v_line jsonb; v_n integer:=0; v_amount numeric(20,2); v_line_usd numeric(20,2); v_total_currency numeric(20,2);
BEGIN
 IF p_type NOT IN ('RECEIPT','PAYMENT') OR p_currency NOT IN ('USD','SYP') OR p_rate<=0 OR jsonb_typeof(p_lines)<>'array' OR jsonb_array_length(p_lines)=0
 THEN RAISE EXCEPTION 'Invalid voucher header or lines'; END IF;
 SELECT account_id INTO v_cash_gl FROM public.cash_accounts WHERE id=p_cash_account_id AND is_active=true AND currency_code=p_currency;
 IF v_cash_gl IS NULL THEN RAISE EXCEPTION 'Selected cash account is inactive or currency does not match'; END IF;
 FOR v_line IN SELECT value FROM jsonb_array_elements(p_lines)
 LOOP
   v_amount:=(v_line->>'amount_currency')::numeric;
   v_line_usd:=COALESCE((v_line->>'amount_usd')::numeric,round(v_amount/CASE WHEN p_currency='SYP' THEN p_rate ELSE 1 END,2));
   IF v_amount<=0 OR v_line_usd<=0 OR (v_line->>'account_id') IS NULL THEN RAISE EXCEPTION 'Voucher line requires positive amount and offset account'; END IF;
   v_sum:=v_sum+v_amount; v_usd:=v_usd+v_line_usd;
 END LOOP;
 INSERT INTO public.cash_vouchers(voucher_no,voucher_type,voucher_date,cash_account_id,currency_code,exchange_rate,total_amount_currency,total_amount_usd,party_id,description,created_by)
 VALUES(p_voucher_no,p_type,p_date,p_cash_account_id,p_currency,p_rate,v_sum,v_usd,p_party_id,p_description,p_actor) RETURNING id INTO v_id;
 INSERT INTO public.journal_entries(entry_no,entry_date,source_type,source_id,description,status,created_by)
 VALUES('CV-'||p_voucher_no,p_date,'CASH_VOUCHER',v_id,p_description,'DRAFT',p_actor) RETURNING id INTO v_entry;
 INSERT INTO public.journal_lines(journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,debit_currency,credit_currency,debit_usd,credit_usd,line_description)
 VALUES(v_entry,1,v_cash_gl,p_party_id,p_currency,p_rate,
 CASE WHEN p_type='RECEIPT' THEN v_sum ELSE 0 END,
 CASE WHEN p_type='PAYMENT' THEN v_sum ELSE 0 END,
 CASE WHEN p_type='RECEIPT' THEN v_usd ELSE 0 END,
 CASE WHEN p_type='PAYMENT' THEN v_usd ELSE 0 END,p_description);
 FOR v_line IN SELECT value FROM jsonb_array_elements(p_lines)
 LOOP
   v_n:=v_n+1; v_amount:=(v_line->>'amount_currency')::numeric;
   v_line_usd:=COALESCE((v_line->>'amount_usd')::numeric,round(v_amount/CASE WHEN p_currency='SYP' THEN p_rate ELSE 1 END,2));
   INSERT INTO public.cash_voucher_lines(voucher_id,line_no,account_id,party_id,description,amount_currency,amount_usd)
   VALUES(v_id,v_n,(v_line->>'account_id')::uuid,NULLIF(v_line->>'party_id','')::uuid,v_line->>'description',v_amount,v_line_usd);
   INSERT INTO public.journal_lines(journal_entry_id,line_no,account_id,party_id,currency_code,exchange_rate,debit_currency,credit_currency,debit_usd,credit_usd,line_description)
   VALUES(v_entry,v_n+1,(v_line->>'account_id')::uuid,NULLIF(v_line->>'party_id','')::uuid,p_currency,p_rate,
    CASE WHEN p_type='PAYMENT' THEN v_amount ELSE 0 END,
    CASE WHEN p_type='RECEIPT' THEN v_amount ELSE 0 END,
    CASE WHEN p_type='PAYMENT' THEN v_line_usd ELSE 0 END,
    CASE WHEN p_type='RECEIPT' THEN v_line_usd ELSE 0 END,v_line->>'description');
 END LOOP;
 UPDATE public.journal_entries SET status='POSTED',posted_at=now(),posted_by=p_actor WHERE id=v_entry;
 UPDATE public.cash_vouchers SET journal_entry_id=v_entry WHERE id=v_id;
 RETURN v_id;
END $$;

INSERT INTO public.permissions(permission_code,description_ar) VALUES
 ('PACKAGING_CREATE','إنشاء وترحيل سند تغليف المواد'),
 ('CASH_RECEIPT_CREATE','إنشاء سند قبض'),
 ('CASH_PAYMENT_CREATE','إنشاء سند دفع'),
 ('CASH_VOUCHER_VIEW','عرض سندات القبض والدفع')
ON CONFLICT(permission_code) DO NOTHING;

-- All data access is routed through the authenticated application API.
DO $$
DECLARE t record;
BEGIN
 FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='public'
 LOOP
   EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t.tablename);
   EXECUTE format('REVOKE ALL ON TABLE public.%I FROM PUBLIC, anon, authenticated',t.tablename);
 END LOOP;
 FOR t IN SELECT sequence_name FROM information_schema.sequences WHERE sequence_schema='public'
 LOOP
   EXECUTE format('REVOKE ALL ON SEQUENCE public.%I FROM PUBLIC, anon, authenticated',t.sequence_name);
 END LOOP;
END $$;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC,anon,authenticated;
GRANT USAGE ON SCHEMA public TO service_role;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO service_role;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO service_role;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO service_role;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON TABLES FROM anon,authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE ALL ON SEQUENCES FROM anon,authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC,anon,authenticated;
COMMIT;
