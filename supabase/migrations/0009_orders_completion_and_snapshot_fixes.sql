-- Orders completion fixes and forward additions. 0008 is already applied and immutable.
alter table public.order_items add column if not exists image_object_key_snapshot text;

create or replace function public.create_vendor_order(
  p_vendor_id uuid,p_channel text,p_customer jsonb,p_delivery jsonb,p_payment_method_id uuid,p_lines jsonb,p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid:=auth.uid(); v_method public.vendor_payment_methods%rowtype; v_product public.products%rowtype; v_variant public.product_variants%rowtype;
  v_inv public.inventory_items%rowtype; v_line jsonb; v_order_id uuid:=gen_random_uuid(); v_customer_id uuid; v_order_no text;
  v_invoice_no text; v_item_id uuid; v_token text; v_invoice_token text; v_subtotal bigint:=0; v_ship bigint:=0; v_total bigint;
  v_free bigint; v_expiry integer:=60; v_quantity integer; v_unit bigint; v_counter public.order_number_counters%rowtype;
  v_name text; v_phone text; v_email text; v_delivery text; v_options jsonb; v_image text; v_state text;
begin
  if p_channel not in ('storefront','manual','whatsapp') then raise exception 'Invalid sales channel' using errcode='22023'; end if;
  if v_actor is null then
    if p_channel<>'storefront' or not exists(select 1 from public.storefronts s join public.vendors v on v.id=s.vendor_id where s.vendor_id=p_vendor_id and s.status='published' and v.status='active') then raise exception 'Published storefront unavailable' using errcode='42501'; end if;
  elsif not app_private.has_vendor_permission(p_vendor_id,'orders:manage') then raise exception 'Order permission required' using errcode='42501'; end if;
  if jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines) not between 1 and 50 then raise exception 'Invalid order items' using errcode='22023'; end if;
  if p_idempotency_key is not null then
    if char_length(p_idempotency_key) not between 16 and 128 then raise exception 'Invalid idempotency key' using errcode='22023'; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_vendor_id::text||':'||p_idempotency_key,0));
    if exists(select 1 from public.orders where vendor_id=p_vendor_id and idempotency_key=p_idempotency_key) then
      return (select jsonb_build_object('order_id',id,'order_number',order_number,'total_kobo',total_kobo,'already_created',true) from public.orders where vendor_id=p_vendor_id and idempotency_key=p_idempotency_key);
    end if;
  end if;
  v_name:=nullif(btrim(p_customer->>'name'),''); v_phone:=nullif(btrim(p_customer->>'phone'),''); v_email:=nullif(lower(btrim(p_customer->>'email')),'');
  if v_name is null or (v_phone is null and v_email is null) then raise exception 'Customer name and phone or email are required' using errcode='22023'; end if;
  select * into v_method from public.vendor_payment_methods where id=p_payment_method_id and vendor_id=p_vendor_id and is_active for share;
  if not found then raise exception 'Payment method unavailable' using errcode='P0002'; end if;
  v_delivery:=coalesce(p_delivery->>'method','pickup');
  if v_delivery not in ('delivery','pickup','digital') then raise exception 'Invalid delivery method' using errcode='22023'; end if;
  if v_delivery='delivery' and (nullif(btrim(p_delivery->>'address_line1'),'') is null or nullif(btrim(p_delivery->>'city'),'') is null or nullif(btrim(p_delivery->>'state'),'') is null) then raise exception 'Delivery address is incomplete' using errcode='22023'; end if;
  select flat_delivery_fee_kobo,free_delivery_threshold_kobo,reservation_expiry_minutes into v_ship,v_free,v_expiry from public.vendor_settings where vendor_id=p_vendor_id;
  if v_delivery='delivery' then
    if not coalesce((select delivery_enabled from public.vendor_settings where vendor_id=p_vendor_id),false) then raise exception 'Delivery is disabled' using errcode='22023'; end if;
  else v_ship:=0; end if;
  if v_delivery='pickup' and not coalesce((select pickup_enabled from public.vendor_settings where vendor_id=p_vendor_id),false) then raise exception 'Pickup is disabled' using errcode='22023'; end if;
  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_quantity:=(v_line->>'quantity')::integer;
    if v_quantity not between 1 and 1000 then raise exception 'Invalid item quantity' using errcode='22023'; end if;
    select * into v_product from public.products where id=(v_line->>'product_id')::uuid and vendor_id=p_vendor_id and status='published' for share;
    if not found then raise exception 'Product unavailable' using errcode='P0002'; end if;
    select * into v_variant from public.product_variants where id=(v_line->>'variant_id')::uuid and vendor_id=p_vendor_id and product_id=v_product.id and is_active and deleted_at is null for share;
    if not found or (v_product.product_type='variable' and v_variant.is_default) or (v_product.product_type<>'variable' and not v_variant.is_default) or v_variant.sku is null then raise exception 'Variation unavailable' using errcode='P0002'; end if;
    v_subtotal:=v_subtotal+coalesce(v_variant.sale_price_kobo,v_variant.price_kobo)::bigint*v_quantity::bigint;
    if v_subtotal>9000000000000000 then raise exception 'Order total is too large' using errcode='22003'; end if;
  end loop;
  if v_free is not null and v_delivery='delivery' and v_subtotal>=v_free then v_ship:=0; end if;
  v_total:=v_subtotal+v_ship;
  if v_phone is not null then
    insert into public.customers(vendor_id,full_name,phone,phone_normalized,email) values(p_vendor_id,v_name,v_phone,nullif(regexp_replace(v_phone,'[^0-9+]','','g'),''),v_email)
    on conflict(vendor_id,phone_normalized) where phone_normalized is not null and deleted_at is null do update set full_name=excluded.full_name,phone=excluded.phone,email=coalesce(excluded.email,public.customers.email) returning id into v_customer_id;
  else
    insert into public.customers(vendor_id,full_name,email) values(p_vendor_id,v_name,v_email) returning id into v_customer_id;
  end if;
  insert into public.order_number_counters(vendor_id) values(p_vendor_id) on conflict do nothing;
  update public.order_number_counters set next_order_number=next_order_number+1 where vendor_id=p_vendor_id returning * into v_counter;
  select coalesce(order_number_prefix,'ZN') into v_order_no from public.vendor_settings where vendor_id=p_vendor_id;
  v_order_no:=coalesce(v_order_no,'ZN')||'-'||lpad((v_counter.next_order_number-1)::text,6,'0');
  v_token:=encode(extensions.gen_random_bytes(32),'hex'); v_invoice_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.orders(id,vendor_id,customer_id,order_number,channel,subtotal_kobo,shipping_fee_kobo,total_kobo,customer_name_snapshot,customer_phone_snapshot,customer_email_snapshot,
    delivery_method,recipient_name,recipient_phone,delivery_address_line1,delivery_address_line2,delivery_city,delivery_state,delivery_landmark,delivery_notes,customer_note,
    selected_payment_method_id,payment_method_type_snapshot,payment_method_label_snapshot,payment_instructions_snapshot,allow_unpaid_fulfillment,reservation_expires_at,created_by_user_id,idempotency_key,order_access_token_hash,order_access_token_expires_at)
  values(v_order_id,p_vendor_id,v_customer_id,v_order_no,p_channel,v_subtotal,v_ship,v_total,v_name,v_phone,v_email,v_delivery,coalesce(p_delivery->>'recipient_name',v_name),coalesce(p_delivery->>'recipient_phone',v_phone),
    p_delivery->>'address_line1',p_delivery->>'address_line2',p_delivery->>'city',p_delivery->>'state',p_delivery->>'landmark',p_delivery->>'notes',p_customer->>'note',v_method.id,v_method.method_type,v_method.label,v_method.instructions,
    v_method.allow_unpaid_fulfillment,now()+make_interval(mins=>greatest(coalesce(v_expiry,60),1)),v_actor,p_idempotency_key,encode(extensions.digest(v_token,'sha256'),'hex'),now()+interval '7 days');
  insert into public.order_payments(vendor_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo) values(p_vendor_id,v_order_id,v_method.method_type,v_method.label,v_method.instructions,v_total);
  insert into public.order_status_history(vendor_id,order_id,status_kind,new_status,actor_type,actor_user_id) values
    (p_vendor_id,v_order_id,'fulfillment','pending',case when v_actor is null then 'customer' else 'vendor' end,v_actor),(p_vendor_id,v_order_id,'payment','unpaid',case when v_actor is null then 'customer' else 'vendor' end,v_actor);
  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_product from public.products where id=(v_line->>'product_id')::uuid and vendor_id=p_vendor_id;
    select * into v_variant from public.product_variants where id=(v_line->>'variant_id')::uuid and vendor_id=p_vendor_id;
    v_quantity:=(v_line->>'quantity')::integer; v_unit:=coalesce(v_variant.sale_price_kobo,v_variant.price_kobo);
    select coalesce(jsonb_agg(jsonb_build_object('option',pa.name,'value',pav.value,'color_hex',pav.color_hex) order by po.position,pov.position),'[]'::jsonb) into v_options
      from public.product_variant_option_values pvov join public.product_options po on po.id=pvov.product_option_id join public.product_attributes pa on pa.id=po.attribute_id
      join public.product_attribute_values pav on pav.id=pvov.attribute_value_id join public.product_option_values pov on pov.product_option_id=po.id and pov.attribute_value_id=pav.id where pvov.variant_id=v_variant.id;
    select coalesce((select r2_key from public.product_images where vendor_id=p_vendor_id and product_id=v_product.id and variant_id=v_variant.id and deleted_at is null order by is_primary desc,position limit 1),
      (select r2_key from public.product_images where vendor_id=p_vendor_id and product_id=v_product.id and variant_id is null and deleted_at is null order by is_primary desc,position limit 1)) into v_image;
    select * into v_inv from public.inventory_items where vendor_id=p_vendor_id and variant_id=v_variant.id for update;
    v_state:='none';
    if found and v_inv.track_inventory then
      if v_inv.quantity_on_hand-v_inv.quantity_reserved<v_quantity then raise exception 'Insufficient stock for %',v_product.name using errcode='23514'; end if;
      update public.inventory_items set quantity_reserved=quantity_reserved+v_quantity where id=v_inv.id returning * into v_inv; v_state:='reserved';
    end if;
    v_item_id:=gen_random_uuid();
    insert into public.order_items(id,vendor_id,order_id,product_id,variant_id,product_type_snapshot,product_name_snapshot,product_slug_snapshot,variant_name_snapshot,sku_snapshot,option_values_snapshot,image_object_key_snapshot,
      regular_price_kobo,sale_price_kobo,unit_price_kobo,quantity,weight_grams_snapshot,length_cm_snapshot,width_cm_snapshot,height_cm_snapshot,track_inventory_snapshot,inventory_state)
    values(v_item_id,p_vendor_id,v_order_id,v_product.id,v_variant.id,v_product.product_type,v_product.name,v_product.slug,v_variant.name,v_variant.sku,v_options,v_image,v_variant.price_kobo,v_variant.sale_price_kobo,v_unit,v_quantity,
      v_variant.weight_grams,v_variant.length_cm,v_variant.width_cm,v_variant.height_cm,coalesce(v_inv.track_inventory,false),v_state);
    if v_state='reserved' then insert into public.inventory_movements(vendor_id,variant_id,order_id,order_item_id,movement_type,reserved_delta,on_hand_after,reserved_after,idempotency_key,actor_type,actor_user_id)
      values(p_vendor_id,v_variant.id,v_order_id,v_item_id,'reservation',v_quantity,v_inv.quantity_on_hand,v_inv.quantity_reserved,'reserve:'||v_item_id,case when v_actor is null then 'system' else 'vendor' end,v_actor); end if;
  end loop;
  update public.order_number_counters set next_invoice_number=next_invoice_number+1 where vendor_id=p_vendor_id returning * into v_counter;
  select coalesce(invoice_number_prefix,'INV') into v_invoice_no from public.vendor_settings where vendor_id=p_vendor_id;
  v_invoice_no:=coalesce(v_invoice_no,'INV')||'-'||lpad((v_counter.next_invoice_number-1)::text,6,'0');
  insert into public.invoices(vendor_id,order_id,invoice_number,access_token_hash) values(p_vendor_id,v_order_id,v_invoice_no,encode(extensions.digest(v_invoice_token,'sha256'),'hex'));
  return jsonb_build_object('order_id',v_order_id,'order_number',v_order_no,'total_kobo',v_total,'order_access_token',v_token,'invoice_access_token',v_invoice_token);
end $$;

create or replace function app_private.apply_order_item_stock(p_order_id uuid,p_action text,p_actor_id uuid,p_reason text,p_only_item uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_line public.order_items%rowtype; v_inv public.inventory_items%rowtype; v_move text; v_on integer; v_reserved integer;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  for v_line in select * from public.order_items where order_id=p_order_id and track_inventory_snapshot and (p_only_item is null or id=p_only_item) order by variant_id for update loop
    select * into v_inv from public.inventory_items where vendor_id=v_order.vendor_id and variant_id=v_line.variant_id for update;
    v_move:=null; v_on:=0; v_reserved:=0;
    if p_action='return_restore' and v_line.inventory_state='deducted' then v_move:='return_restore'; v_on:=v_line.quantity;
      update public.inventory_items set quantity_on_hand=quantity_on_hand+v_line.quantity where id=v_inv.id returning * into v_inv; update public.order_items set inventory_state='restored' where id=v_line.id;
    elsif p_action='cancel_restore' and v_line.inventory_state='deducted' then v_move:='cancellation_restore'; v_on:=v_line.quantity;
      update public.inventory_items set quantity_on_hand=quantity_on_hand+v_line.quantity where id=v_inv.id returning * into v_inv; update public.order_items set inventory_state='restored' where id=v_line.id;
    elsif p_action='release' and v_line.inventory_state='reserved' then v_move:='reservation_release'; v_reserved:=-v_line.quantity;
      update public.inventory_items set quantity_reserved=quantity_reserved-v_line.quantity where id=v_inv.id returning * into v_inv; update public.order_items set inventory_state='released' where id=v_line.id;
    elsif p_action='deduct' and v_line.inventory_state='reserved' then v_move:='sale_deduction'; v_on:=-v_line.quantity; v_reserved:=-v_line.quantity;
      update public.inventory_items set quantity_on_hand=quantity_on_hand-v_line.quantity,quantity_reserved=quantity_reserved-v_line.quantity where id=v_inv.id returning * into v_inv; update public.order_items set inventory_state='deducted' where id=v_line.id;
    end if;
    if v_move is not null then insert into public.inventory_movements(vendor_id,variant_id,order_id,order_item_id,movement_type,on_hand_delta,reserved_delta,on_hand_after,reserved_after,idempotency_key,reason,actor_type,actor_user_id)
      values(v_order.vendor_id,v_line.variant_id,p_order_id,v_line.id,v_move,v_on,v_reserved,v_inv.quantity_on_hand,v_inv.quantity_reserved,p_action||':'||v_line.id,p_reason,case when p_actor_id is null then 'system' else 'vendor' end,p_actor_id)
      on conflict (idempotency_key) where idempotency_key is not null do nothing; end if;
  end loop;
end $$;

create or replace function public.restore_returned_order_stock(p_order_id uuid,p_order_item_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_item public.order_items%rowtype; v_actor uuid:=auth.uid();
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status not in ('delivered','completed') or v_order.payment_status<>'paid' then raise exception 'Only paid, delivered orders can have returned stock restored' using errcode='55000'; end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason)>500 then raise exception 'Return confirmation reason required' using errcode='22023'; end if;
  select * into v_item from public.order_items where id=p_order_item_id and vendor_id=v_order.vendor_id and order_id=p_order_id for update;
  if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
  if v_item.inventory_state='restored' then return jsonb_build_object('restored',true,'idempotent',true); end if;
  if v_item.inventory_state<>'deducted' then raise exception 'No deducted stock to restore' using errcode='55000'; end if;
  perform app_private.apply_order_item_stock(p_order_id,'return_restore',v_actor,btrim(p_reason),v_item.id);
  return jsonb_build_object('restored',true,'idempotent',false);
end $$;

create or replace function public.save_vendor_payment_method(p_vendor_id uuid,p_method_id uuid,p_method_type text,p_label text,p_instructions text,p_public_config jsonb,p_is_active boolean,p_allow_unpaid boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid:=auth.uid(); v_row public.vendor_payment_methods%rowtype;
begin
  if v_actor is null or not app_private.has_vendor_permission(p_vendor_id,'payment_methods:manage') then raise exception 'Payment method permission denied' using errcode='42501'; end if;
  if p_method_type not in ('bank_transfer','cash_on_delivery','custom_instructions') or char_length(btrim(coalesce(p_label,''))) not between 1 and 80 or char_length(coalesce(p_instructions,''))>2000 or jsonb_typeof(coalesce(p_public_config,'{}'::jsonb))<>'object' or (p_allow_unpaid and p_method_type<>'cash_on_delivery') then raise exception 'Invalid payment method' using errcode='22023'; end if;
  if p_method_id is null then insert into public.vendor_payment_methods(vendor_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment) values(p_vendor_id,p_method_type,btrim(p_label),nullif(btrim(p_instructions),''),coalesce(p_public_config,'{}'::jsonb),p_is_active,p_allow_unpaid) returning * into v_row;
  else update public.vendor_payment_methods set method_type=p_method_type,label=btrim(p_label),instructions=nullif(btrim(p_instructions),''),public_config=coalesce(p_public_config,'{}'::jsonb),is_active=p_is_active,allow_unpaid_fulfillment=p_allow_unpaid,updated_at=now() where id=p_method_id and vendor_id=p_vendor_id returning * into v_row; end if;
  if v_row.id is null then raise exception 'Payment method not found' using errcode='P0002'; end if;
  return jsonb_build_object('id',v_row.id,'vendor_id',v_row.vendor_id,'method_type',v_row.method_type,'label',v_row.label,'instructions',v_row.instructions,'public_config',v_row.public_config,'is_active',v_row.is_active,'allow_unpaid_fulfillment',v_row.allow_unpaid_fulfillment);
end $$;

create or replace view public.storefront_payment_methods_public as
select pm.id,pm.vendor_id,pm.method_type,pm.label,pm.instructions,pm.public_config from public.vendor_payment_methods pm
join public.storefronts s on s.vendor_id=pm.vendor_id and s.status='published' join public.vendors v on v.id=pm.vendor_id and v.status='active' where pm.is_active;
grant select on public.storefront_payment_methods_public to anon,authenticated;

create or replace function public.create_manual_order_with_payment(p_vendor_id uuid,p_customer jsonb,p_delivery jsonb,p_payment_method_id uuid,p_lines jsonb,p_reference text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_result jsonb; v_payment jsonb;
begin
  if not app_private.has_vendor_permission(p_vendor_id,'payments:confirm') then raise exception 'Payment permission required' using errcode='42501'; end if;
  v_result:=public.create_vendor_order(p_vendor_id,'manual',p_customer,p_delivery,p_payment_method_id,p_lines,p_idempotency_key);
  v_payment:=public.confirm_order_payment((v_result->>'order_id')::uuid,p_reference,'Immediate vendor-recorded payment');
  return v_result||v_payment;
end $$;

create or replace function public.replace_order_payment_attempt(p_order_id uuid,p_payment_method_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_old public.order_payments%rowtype; v_method public.vendor_payment_methods%rowtype; v_actor uuid:=auth.uid(); v_new uuid;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status<>'pending' or v_order.payment_status not in ('unpaid','pending_confirmation') then raise exception 'Payment method is frozen' using errcode='55000'; end if;
  select * into v_old from public.order_payments where order_id=p_order_id and is_current for update;
  if not found or v_old.status='confirmed' then raise exception 'Current payment attempt cannot be replaced' using errcode='55000'; end if;
  select * into v_method from public.vendor_payment_methods where id=p_payment_method_id and vendor_id=v_order.vendor_id and is_active for share;
  if not found then raise exception 'Payment method unavailable' using errcode='P0002'; end if;
  update public.order_payments set is_current=false,status='cancelled' where id=v_old.id;
  insert into public.order_payments(vendor_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo) values(v_order.vendor_id,v_order.id,v_method.method_type,v_method.label,v_method.instructions,v_order.total_kobo) returning id into v_new;
  update public.orders set selected_payment_method_id=v_method.id,payment_method_type_snapshot=v_method.method_type,payment_method_label_snapshot=v_method.label,payment_instructions_snapshot=v_method.instructions,allow_unpaid_fulfillment=v_method.allow_unpaid_fulfillment,payment_status='unpaid' where id=v_order.id;
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id) values(v_order.vendor_id,v_order.id,v_old.id,v_old.status,'cancelled','vendor',v_actor),(v_order.vendor_id,v_order.id,v_new,null,'pending','vendor',v_actor);
  if v_order.payment_status='pending_confirmation' then insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason) values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid','vendor',v_actor,'Payment method replaced'); end if;
  return jsonb_build_object('order_id',v_order.id,'payment_status','unpaid','order_payment_id',v_new);
end $$;

create or replace function public.expire_vendor_order_reservations(p_vendor_id uuid,p_limit integer default 100)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid(); v_count integer:=0;
begin
  if v_actor is not null and not app_private.has_vendor_permission(p_vendor_id,'orders:manage') then raise exception 'Order permission denied' using errcode='42501'; end if;
  if p_limit not between 1 and 500 then raise exception 'Invalid batch size' using errcode='22023'; end if;
  for v_order in select * from public.orders where vendor_id=p_vendor_id and fulfillment_status='pending' and payment_status<>'paid' and reservation_expires_at<=now() order by reservation_expires_at for update skip locked limit p_limit loop
    perform app_private.apply_order_stock(v_order.id,'release',v_actor,'Reservation expired',null);
    update public.order_payments set status='cancelled',is_current=false where order_id=v_order.id and is_current and status in ('pending','awaiting_confirmation');
    update public.orders set fulfillment_status='cancelled',payment_status='unpaid',cancelled_at=now(),cancelled_reason='reservation_expired',reservation_expires_at=null where id=v_order.id;
    insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason) values(v_order.vendor_id,v_order.id,'fulfillment','pending','cancelled',case when v_actor is null then 'system' else 'vendor' end,v_actor,'reservation_expired');
    if v_order.payment_status='pending_confirmation' then insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason) values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid',case when v_actor is null then 'system' else 'vendor' end,v_actor,'reservation_expired'); end if;
    v_count:=v_count+1;
  end loop;
  return v_count;
end $$;

create or replace function public.manage_order_access_token(p_order_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_token text;
begin
  if p_action not in ('rotate','revoke') then raise exception 'Invalid token action' using errcode='22023'; end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'documents:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if p_action='rotate' then v_token:=encode(extensions.gen_random_bytes(32),'hex'); end if;
  update public.orders set order_access_token_hash=case when p_action='rotate' then encode(extensions.digest(v_token,'sha256'),'hex') else order_access_token_hash end,
    order_access_token_expires_at=case when p_action='rotate' then now()+interval '7 days' else order_access_token_expires_at end,
    order_access_token_revoked_at=case when p_action='revoke' then now() else null end,order_access_token_rotated_at=case when p_action='rotate' then now() else order_access_token_rotated_at end where id=p_order_id;
  return jsonb_build_object('action',p_action,'access_token',v_token);
end $$;

create or replace function public.get_public_order(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
select jsonb_build_object('order_number',o.order_number,'fulfillment_status',o.fulfillment_status,'payment_status',o.payment_status,'currency',o.currency,'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'total_kobo',o.total_kobo,
  'customer_name',o.customer_name_snapshot,'delivery_method',o.delivery_method,'delivery_address_line1',o.delivery_address_line1,'delivery_city',o.delivery_city,'delivery_state',o.delivery_state,'payment_method_label',o.payment_method_label_snapshot,'payment_instructions',o.payment_instructions_snapshot,'placed_at',o.placed_at,
  'items',coalesce((select jsonb_agg(jsonb_build_object('name',i.product_name_snapshot,'variant',i.variant_name_snapshot,'sku',i.sku_snapshot,'options',i.option_values_snapshot,'quantity',i.quantity,'unit_price_kobo',i.unit_price_kobo,'line_total_kobo',i.line_total_kobo) order by i.id) from public.order_items i where i.order_id=o.id),'[]'::jsonb))
from public.orders o where o.order_access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') and o.order_access_token_revoked_at is null and o.order_access_token_expires_at>now()
$$;

do $$ begin
  if to_regprocedure('public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean)') is not null then
    execute 'revoke all on function public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean) from public,authenticated';
  end if;
end $$;

revoke all on function public.create_manual_order_with_payment(uuid,jsonb,jsonb,uuid,jsonb,text,text),public.replace_order_payment_attempt(uuid,uuid),public.manage_order_access_token(uuid,text) from public,anon;
revoke all on function public.expire_vendor_order_reservations(uuid,integer) from public,anon;
revoke all on function public.get_public_order(text) from public;
grant execute on function public.create_manual_order_with_payment(uuid,jsonb,jsonb,uuid,jsonb,text,text),public.replace_order_payment_attempt(uuid,uuid),public.manage_order_access_token(uuid,text) to authenticated;
grant execute on function public.expire_vendor_order_reservations(uuid,integer) to authenticated,service_role;
grant execute on function public.get_public_order(text) to anon,authenticated;
grant execute on function public.save_vendor_payment_method(uuid,uuid,text,text,text,jsonb,boolean,boolean) to authenticated;

revoke all on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text) from public,anon;
grant execute on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text) to anon,authenticated;
revoke all on function public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean) from public,authenticated;
grant execute on function public.save_vendor_payment_method(uuid,uuid,text,text,text,jsonb,boolean,boolean) to authenticated;
revoke all on function app_private.apply_order_item_stock(uuid,text,uuid,text,uuid) from public,anon,authenticated;
grant execute on function app_private.apply_order_item_stock(uuid,text,uuid,text,uuid) to service_role;
