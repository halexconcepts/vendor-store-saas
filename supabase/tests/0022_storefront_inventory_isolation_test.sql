\set ON_ERROR_STOP on
begin;

create schema zuta_0022_test;
create table zuta_0022_test.ids(k text primary key, v uuid not null);
create function zuta_0022_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0022_test.ids where k = p_key
$$;
create function zuta_0022_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0022_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL: % (expected error)', p_label using errcode = 'P0001';
exception when raise_exception then
  if sqlerrm like 'FAIL: %' then
    raise;
  end if;
  raise notice 'PASS: %', p_label;
when others then
  raise notice 'PASS: %', p_label;
end;
$$;
create function zuta_0022_test.storefront_access(p_vendor uuid, p_storefront uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select app_private.has_storefront_access(p_vendor, p_storefront)
$$;
grant usage on schema zuta_0022_test to authenticated, anon;
grant select on zuta_0022_test.ids to authenticated, anon;
grant execute on function zuta_0022_test.id(text), zuta_0022_test.assert(boolean, text),
  zuta_0022_test.expect_error(text, text), zuta_0022_test.storefront_access(uuid, uuid) to authenticated, anon;

select zuta_0022_test.assert((
  select count(*) = 2
  from pg_attribute
  where attrelid in ('public.inventory_items'::regclass, 'public.inventory_movements'::regclass)
    and attname = 'storefront_id'
    and attnotnull
    and not attisdropped
), 'inventory items and movements require Storefront ownership');
select zuta_0022_test.assert(exists(
  select 1 from pg_indexes
  where schemaname = 'public'
    and tablename = 'inventory_movements'
    and indexname = 'inventory_movements_storefront_created_idx'
), 'Storefront movement history index exists');
select zuta_0022_test.assert(
  exists(select 1 from pg_trigger where tgrelid = 'public.inventory_items'::regclass
    and tgname = 'inventory_items_prevent_identity_change' and not tgisinternal and tgenabled <> 'D'),
  'inventory ownership identity guard trigger is enabled');
select zuta_0022_test.assert(
  to_regprocedure('public.adjust_inventory(uuid,integer,text,text,text)') is null
  and to_regprocedure('public.update_inventory_settings(uuid,boolean,integer)') is null
  and to_regprocedure('public.bulk_adjust_inventory(jsonb)') is null,
  'legacy Vendor-only inventory RPC overloads are removed');
select zuta_0022_test.assert(
  has_function_privilege('authenticated', 'public.adjust_inventory(uuid,uuid,integer,text,text,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.update_inventory_settings(uuid,uuid,boolean,integer)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.bulk_adjust_inventory(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.adjust_inventory(uuid,uuid,integer,text,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.update_inventory_settings(uuid,uuid,boolean,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.bulk_adjust_inventory(uuid,jsonb)', 'EXECUTE'),
  'explicit Storefront inventory RPCs are authenticated-only');
select zuta_0022_test.assert(
  not has_table_privilege('authenticated', 'public.inventory_items', 'INSERT')
  and not has_table_privilege('authenticated', 'public.inventory_items', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.inventory_items', 'DELETE')
  and not has_table_privilege('authenticated', 'public.inventory_movements', 'INSERT')
  and not has_table_privilege('authenticated', 'public.inventory_movements', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.inventory_movements', 'DELETE'),
  'direct inventory table writes remain closed to authenticated users');

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_manager uuid := gen_random_uuid();
  v_staff uuid := gen_random_uuid();
  v_outsider uuid := gen_random_uuid();
  v_vendor uuid := gen_random_uuid();
  v_sf_active uuid := gen_random_uuid();
  v_sf_old uuid := gen_random_uuid();
  v_product_active uuid := gen_random_uuid();
  v_product_old uuid := gen_random_uuid();
  v_variant_active uuid := gen_random_uuid();
  v_variant_old uuid := gen_random_uuid();
  v_method_active uuid := gen_random_uuid();
  v_method_old uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_owner, 'authenticated', 'authenticated', 'm22-owner-' || v_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_manager, 'authenticated', 'authenticated', 'm22-manager-' || v_manager || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_staff, 'authenticated', 'authenticated', 'm22-staff-' || v_staff || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_outsider, 'authenticated', 'authenticated', 'm22-outsider-' || v_outsider || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status)
  values(v_vendor, v_owner, '0022 Inventory Vendor ' || v_suffix, 'active');
  insert into public.vendor_members(vendor_id, user_id, role, status, permissions)
  values
    (v_vendor, v_manager, 'manager', 'active', '{"inventory:manage":true,"orders:manage":true,"payments:confirm":true,"catalog:manage":true}'),
    (v_vendor, v_staff, 'staff', 'active', '{}');
  insert into public.storefronts(id, vendor_id, slug, display_name, status, deleted_at)
  values
    (v_sf_active, v_vendor, 'm22-active-' || v_suffix, 'Active Storefront', 'published', null),
    (v_sf_old, v_vendor, 'm22-old-' || v_suffix, 'Archived Storefront', 'disabled', now());
  insert into public.storefront_members(vendor_id, storefront_id, user_id, status)
  values
    (v_vendor, v_sf_active, v_manager, 'active'),
    (v_vendor, v_sf_active, v_staff, 'active');
  insert into public.storefront_settings(vendor_id, storefront_id)
  values(v_vendor, v_sf_active), (v_vendor, v_sf_old);
  insert into public.vendor_settings(vendor_id, pickup_enabled, delivery_enabled, default_low_stock_threshold)
  values(v_vendor, true, false, 5);
  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility, currency)
  values
    (v_product_active, v_vendor, v_sf_active, '0022 Active Product', 'm22-active-product-' || v_suffix, 'simple', 'published', 'public', 'NGN'),
    (v_product_old, v_vendor, v_sf_old, '0022 Archived Product', 'm22-old-product-' || v_suffix, 'simple', 'published', 'public', 'NGN');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku, price_kobo, is_default, variant_key, is_active)
  values
    (v_variant_active, v_vendor, v_sf_active, v_product_active, 'Default', 'M22-ACTIVE-' || v_suffix, 2500, true, '__default__', true),
    (v_variant_old, v_vendor, v_sf_old, v_product_old, 'Default', 'M22-OLD-' || v_suffix, 3500, true, '__default__', true);
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions, is_active)
  values
    (v_method_active, v_vendor, v_sf_active, 'bank_transfer', 'Active transfer', 'Use the active account', true),
    (v_method_old, v_vendor, v_sf_old, 'bank_transfer', 'Archived transfer', 'Use the archived account', true);
  insert into zuta_0022_test.ids values
    ('owner', v_owner), ('manager', v_manager), ('staff', v_staff), ('outsider', v_outsider),
    ('vendor', v_vendor), ('sf_active', v_sf_active), ('sf_old', v_sf_old),
    ('product_active', v_product_active), ('product_old', v_product_old),
    ('variant_active', v_variant_active), ('variant_old', v_variant_old),
    ('method_active', v_method_active), ('method_old', v_method_old);
end;
$$;

select zuta_0022_test.assert((
  select count(*) = 2
  from public.inventory_items
  where vendor_id = zuta_0022_test.id('vendor')
    and storefront_id in (zuta_0022_test.id('sf_active'), zuta_0022_test.id('sf_old'))
), 'variant inserts create inventories with explicit Storefront ownership');
update public.inventory_items
set quantity_on_hand = case when storefront_id = zuta_0022_test.id('sf_active') then 7 else 99 end,
    low_stock_threshold = case when storefront_id = zuta_0022_test.id('sf_active') then 2 else null end
where vendor_id = zuta_0022_test.id('vendor');

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0022_test.id('manager'), 'role', 'authenticated')::text, true);

do $$
declare
  v_result jsonb;
  v_order_id uuid;
  v_qty integer;
  v_before integer;
  v_active_variant text := zuta_0022_test.id('variant_active')::text;
begin
  perform zuta_0022_test.assert((select count(*) = 1 from public.inventory_items), 'assigned manager reads only active Storefront inventory');
  perform zuta_0022_test.assert((select count(*) = 1 from public.storefront_settings), 'Storefront settings SELECT RLS remains assignment-scoped');
  perform zuta_0022_test.assert(not zuta_0022_test.storefront_access(zuta_0022_test.id('vendor'), null), 'null Storefront access is denied');

  v_result := public.adjust_inventory(zuta_0022_test.id('sf_active'), zuta_0022_test.id('variant_active'), 3, 'restock', 'supplier_restock', 'M0022 manager adjustment');
  perform zuta_0022_test.assert(v_result ->> 'storefront_id' = zuta_0022_test.id('sf_active')::text
    and (v_result ->> 'quantity_on_hand')::integer = 10, 'authorized manager adjusts active Storefront stock');
  perform zuta_0022_test.assert((select storefront_id = zuta_0022_test.id('sf_active')
    from public.inventory_movements where id = (v_result ->> 'movement_id')::uuid), 'adjustment ledger row carries the active Storefront');

  perform zuta_0022_test.expect_error('manager cannot adjust archived Storefront stock',
    format('select public.adjust_inventory(%L,%L,1,''restock'',''test'',null)', zuta_0022_test.id('sf_old'), zuta_0022_test.id('variant_old')));
  perform zuta_0022_test.expect_error('active Storefront RPC cannot reach another Storefront variation',
    format('select public.adjust_inventory(%L,%L,1,''restock'',''test'',null)', zuta_0022_test.id('sf_active'), zuta_0022_test.id('variant_old')));

  v_result := public.update_inventory_settings(zuta_0022_test.id('sf_active'), zuta_0022_test.id('variant_active'), true, 4);
  perform zuta_0022_test.assert(v_result ->> 'storefront_id' = zuta_0022_test.id('sf_active')::text
    and (v_result ->> 'low_stock_threshold')::integer = 4, 'settings RPC is scoped to the explicit active Storefront');

  select quantity_on_hand into v_before from public.inventory_items where variant_id = zuta_0022_test.id('variant_active');
  perform zuta_0022_test.expect_error('bulk adjustment rejects a variation from another Storefront',
    format('select public.bulk_adjust_inventory(%L, %L::jsonb)', zuta_0022_test.id('sf_active'),
      jsonb_build_array(
        jsonb_build_object('variant_id', zuta_0022_test.id('variant_active'), 'on_hand_delta', 1, 'movement_type', 'restock'),
        jsonb_build_object('variant_id', zuta_0022_test.id('variant_old'), 'on_hand_delta', 1, 'movement_type', 'restock')
      )::text));
  perform zuta_0022_test.assert((select quantity_on_hand = v_before from public.inventory_items where variant_id = zuta_0022_test.id('variant_active')),
    'failed bulk adjustment leaves active stock unchanged');

  v_result := public.bulk_adjust_inventory(zuta_0022_test.id('sf_active'), jsonb_build_array(
    jsonb_build_object('variant_id', zuta_0022_test.id('variant_active'), 'on_hand_delta', 2, 'movement_type', 'restock', 'reason', 'supplier_restock')
  ));
  perform zuta_0022_test.assert((v_result ->> 'count')::integer = 1
    and v_result #>> '{items,0,storefront_id}' = zuta_0022_test.id('sf_active')::text,
    'bulk adjustment returns active Storefront scope');

  perform zuta_0022_test.expect_error('order creation rejects a payment method from another Storefront', format(
    'select public.create_vendor_order(%L,''manual'',%L::jsonb,%L::jsonb,%L,%L::jsonb,null,%L)',
    zuta_0022_test.id('sf_active'), '{"name":"Storefront Scope","phone":"08030002222"}', '{"method":"pickup"}',
    zuta_0022_test.id('method_old'),
    jsonb_build_array(jsonb_build_object('product_id', zuta_0022_test.id('product_active'), 'variant_id', zuta_0022_test.id('variant_active'), 'quantity', 1))::text,
    zuta_0022_test.id('vendor')));

  v_result := public.create_vendor_order(zuta_0022_test.id('sf_active'), 'manual',
    '{"name":"Storefront Scope","phone":"08030002222"}'::jsonb, '{"method":"pickup"}'::jsonb,
    zuta_0022_test.id('method_active'),
    jsonb_build_array(jsonb_build_object('product_id', zuta_0022_test.id('product_active'), 'variant_id', zuta_0022_test.id('variant_active'), 'quantity', 2)), null, zuta_0022_test.id('vendor'));
  v_order_id := (v_result ->> 'order_id')::uuid;
  v_result := public.confirm_order_payment(zuta_0022_test.id('sf_active'), v_order_id, 'M22-TRANSFER', 'M0022 order stock test');
  select quantity_on_hand into v_qty from public.inventory_items where variant_id = zuta_0022_test.id('variant_active');
  perform zuta_0022_test.assert(v_qty = 10, 'paid Order deducts only the matching active Storefront stock');
  perform zuta_0022_test.assert((select count(*) = 2 from public.inventory_movements
    where order_id = v_order_id and storefront_id = zuta_0022_test.id('sf_active')
      and movement_type in ('reservation', 'sale_deduction')),
    'order reservation and sale ledger rows keep the active Storefront');
  perform zuta_0022_test.assert(not exists(select 1 from public.inventory_movements
    where order_id = v_order_id and storefront_id is distinct from zuta_0022_test.id('sf_active')),
    'order stock movements never cross Storefront ownership');
end;
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0022_test.id('staff'), 'role', 'authenticated')::text, true);
do $$
begin
  perform zuta_0022_test.assert((select count(*) = 1 from public.inventory_items), 'assigned staff can read active Storefront inventory');
  perform zuta_0022_test.expect_error('staff without inventory:manage cannot adjust stock',
    format('select public.adjust_inventory(%L,%L,1,''restock'',''test'',null)', zuta_0022_test.id('sf_active'), zuta_0022_test.id('variant_active')));
  perform zuta_0022_test.expect_error('staff without inventory:manage cannot update stock settings',
    format('select public.update_inventory_settings(%L,%L,true,3)', zuta_0022_test.id('sf_active'), zuta_0022_test.id('variant_active')));
  perform zuta_0022_test.expect_error('staff without inventory:manage cannot bulk adjust stock', format(
    'select public.bulk_adjust_inventory(%L,%L::jsonb)', zuta_0022_test.id('sf_active'),
    jsonb_build_array(jsonb_build_object('variant_id', zuta_0022_test.id('variant_active'), 'on_hand_delta', 1, 'movement_type', 'restock'))::text));
end;
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0022_test.id('outsider'), 'role', 'authenticated')::text, true);
select zuta_0022_test.assert((select count(*) = 0 from public.inventory_items)
  and (select count(*) = 0 from public.inventory_movements)
  and (select count(*) = 0 from public.storefront_settings),
  'other Vendor cannot read inventory, ledger, or Storefront settings');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0022_test.id('owner'), 'role', 'authenticated')::text, true);
do $$
begin
  perform zuta_0022_test.assert((select count(*) = 2 from public.inventory_items), 'Vendor owner retains read access to active and archived Storefront inventory');
  perform zuta_0022_test.assert((select quantity_on_hand = 99 from public.inventory_items where variant_id = zuta_0022_test.id('variant_old')),
    'archived Storefront stock balance is preserved');
  perform zuta_0022_test.assert((select count(*) = 2 from public.storefront_settings), 'owner Storefront settings reads remain Storefront-scoped');
  perform zuta_0022_test.expect_error('archived Storefront rejects owner stock adjustment', format(
    'select public.adjust_inventory(%L,%L,1,''restock'',''test'',null)', zuta_0022_test.id('sf_old'), zuta_0022_test.id('variant_old')));
  perform zuta_0022_test.expect_error('archived Storefront rejects owner settings update', format(
    'select public.update_inventory_settings(%L,%L,true,3)', zuta_0022_test.id('sf_old'), zuta_0022_test.id('variant_old')));
end;
$$;

reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select set_config('request.jwt.claim.sub', '', true);
set role anon;
select zuta_0022_test.assert((select in_stock and purchasable from public.get_storefront_variant_availability(zuta_0022_test.id('variant_active'))),
  'public availability reads the active Storefront inventory row');
select zuta_0022_test.assert(not exists(select 1 from public.get_storefront_variant_availability(zuta_0022_test.id('variant_old'))),
  'public availability does not expose archived Storefront inventory');
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select set_config('request.jwt.claim.sub', '', true);

do $$
declare v_message text;
begin
  begin
    insert into public.inventory_items(vendor_id, storefront_id, variant_id, track_inventory, quantity_on_hand, quantity_reserved)
    values(zuta_0022_test.id('vendor'), null, zuta_0022_test.id('variant_active'), true, 0, 0);
    raise exception 'FAIL: null Storefront inventory insert unexpectedly succeeded' using errcode = 'P0001';
  exception when raise_exception then
    raise;
  when others then
    v_message := sqlerrm;
  end;
  perform zuta_0022_test.assert(v_message like '%Storefront is required for this record%',
    'inventory trigger rejects a null Storefront before any write');

  v_message := null;
  begin
    update public.inventory_items
    set storefront_id = zuta_0022_test.id('sf_old')
    where vendor_id = zuta_0022_test.id('vendor') and variant_id = zuta_0022_test.id('variant_active');
    raise exception 'FAIL: inventory Storefront reassignment unexpectedly succeeded' using errcode = 'P0001';
  exception when raise_exception then
    raise;
  when others then
    v_message := sqlerrm;
  end;
  perform zuta_0022_test.assert(v_message like '%cannot be reassigned%' or v_message like '%cannot be changed%',
    'inventory storefront_id is immutable after creation');
end;
$$;

select zuta_0022_test.assert((select count(*) = 1 from public.inventory_items where variant_id = zuta_0022_test.id('variant_old')),
  'fixture inventory remains intact after guard checks');

reset role;
rollback;
\echo 'RESULT: Migration 0022 Storefront inventory isolation, RPC authorization, ledger scoping, order stock, availability, and guard regression tests passed; transaction rolled back.'
