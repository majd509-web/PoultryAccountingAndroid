BEGIN;
CREATE OR REPLACE FUNCTION public.eastern_post_stock_movement_variant(
 p_variant_id uuid,p_movement_no varchar,p_movement_date date,p_item_id uuid,p_warehouse_id uuid,
 p_movement_type text,p_quantity numeric,p_unit_code varchar,p_unit_cost_usd numeric,p_source_type text,p_source_id uuid,p_notes text
) RETURNS uuid LANGUAGE plpgsql
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE v_id uuid; v_in numeric(20,4):=0; v_out numeric(20,4):=0;
BEGIN
 IF p_movement_type IN ('RECEIPT','TRANSFER_IN') THEN v_in:=p_quantity;
 ELSIF p_movement_type IN ('ISSUE','TRANSFER_OUT','SALE') THEN v_out:=p_quantity;
 ELSE RAISE EXCEPTION 'Unsupported stock movement type'; END IF;
 INSERT INTO public.inventory_movements(
  movement_no,movement_date,item_id,stock_variant_id,warehouse_id,movement_type,
  quantity_in,quantity_out,unit_cost_usd,total_cost_usd,entered_quantity,entered_unit_code,source_type,source_id
 ) VALUES(
  p_movement_no,p_movement_date,p_item_id,p_variant_id,p_warehouse_id,p_movement_type,
  v_in,v_out,COALESCE(p_unit_cost_usd,0),0,p_quantity,p_unit_code,p_source_type,p_source_id
 ) RETURNING id INTO v_id;
 RETURN v_id;
END $$;
REVOKE EXECUTE ON FUNCTION public.eastern_post_stock_movement_variant(uuid,character varying,date,uuid,uuid,text,numeric,character varying,numeric,text,uuid,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.eastern_post_stock_movement_variant(uuid,character varying,date,uuid,uuid,text,numeric,character varying,numeric,text,uuid,text) TO service_role;
COMMIT;