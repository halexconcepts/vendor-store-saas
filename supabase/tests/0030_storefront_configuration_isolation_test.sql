\set ON_ERROR_STOP on
begin;

create schema zuta_0030_test;
create table zuta_0030_test.ids(k text primary key, v uuid not null);
create table zuta_0030_test.slugs(k text primary key, v text not null);
create function zuta_0030_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0030_test.ids where k = p_key
$$;
create function zuta_0030_test.slug(p_key text) returns text language sql stable as $$
  select v from zuta_0030_test.slugs where k = p_key
$$;
create function zuta_0030_test.remember(p_key text, p_value uuid) returns void
language sql security definer set search_path = '' as $$
  insert into zuta_0030_test.ids(k, v) values(p_key, p_value)
  on conflict(k) do update set v = excluded.v
$$;
create function zuta_0030_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_0030_test.expect_error(p_label text, p_sql text) returns void language plpgsql as $$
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
grant usage on schema zuta_0030_test to anon, authenticated, service_role;
grant select on zuta_0030_test.ids, zuta_0030_test.slugs to anon, authenticated, service_role;
grant execute on function zuta_0030_test.id(text), zuta_0030_test.slug(text),
  zuta_0030_test.remember(text, uuid),
  zuta_0030_test.assert(boolean, text), zuta_0030_test.expect_error(text, text)
  to anon, authenticated, service_role;

select zuta_0030_test.assert(
  exists(select 1 from pg_indexes where schemaname = 'public'
    and indexname = 'storefronts_vendor_id_key'),
  'production one-non-deleted-Storefront-per-Vendor index remains installed'
);
drop index public.storefronts_vendor_id_key;

select zuta_0030_test.assert(
  exists(
    select 1 from pg_proc p
    where p.oid = 'public.update_storefront_settings(uuid,uuid,jsonb)'::regprocedure
      and p.prosecdef
      and p.proconfig @> array['search_path=""']::text[]
  )
  and has_function_privilege('authenticated', 'public.update_storefront_settings(uuid,uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.update_storefront_settings(uuid,uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.update_storefront_settings(uuid,uuid,jsonb)', 'EXECUTE'),
  'Storefront settings mutation is an authenticated-only fixed-search-path security definer RPC'
);
select zuta_0030_test.assert(
  (select relrowsecurity from pg_class where oid = 'public.storefront_settings'::regclass)
  and (select count(*) = 1 from pg_policies
    where schemaname = 'public' and tablename = 'storefront_settings'
      and policyname = 'storefront_settings_select_accessible' and cmd = 'SELECT'
      and roles = array['authenticated']::name[])
  and not has_table_privilege('anon', 'public.storefront_settings', 'SELECT')
  and not has_table_privilege('authenticated', 'public.storefront_settings', 'INSERT')
  and not has_table_privilege('authenticated', 'public.storefront_settings', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.storefront_settings', 'DELETE'),
  'Storefront settings remain read-only through authenticated RLS and are writable only through the RPC'
);
select zuta_0030_test.assert(
  not has_table_privilege('anon', 'public.storefronts', 'SELECT')
  and not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'storefronts'
      and policyname = 'storefronts_select_public'
  )
  and has_function_privilege('anon', 'public.get_public_storefront(text)', 'EXECUTE')
  and has_function_privilege('anon', 'public.get_public_storefront_settings(text)', 'EXECUTE')
  and has_function_privilege('anon', 'public.get_public_storefront_catalog(text)', 'EXECUTE'),
  'Anonymous Storefront reads use curated RPCs only and cannot select raw Storefront rows'
);
select zuta_0030_test.assert(
  not has_table_privilege('anon', 'public.vendor_payment_methods', 'SELECT')
  and has_table_privilege('authenticated', 'public.vendor_payment_methods', 'SELECT')
  and not has_table_privilege('authenticated', 'public.vendor_payment_methods', 'INSERT')
  and not has_table_privilege('authenticated', 'public.vendor_payment_methods', 'UPDATE')
  and has_table_privilege('anon', 'public.storefront_payment_methods_public', 'SELECT')
  and has_function_privilege('authenticated', 'public.save_vendor_payment_method(uuid,uuid,uuid,text,text,text,jsonb,boolean,boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.save_vendor_payment_method(uuid,uuid,uuid,text,text,text,jsonb,boolean,boolean)', 'EXECUTE'),
  'Payment methods remain RPC-mutated, authenticated-readable, and publicly projected without private writes'
);

do $$
declare
  v_owner_a uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_manager_a uuid := gen_random_uuid();
  v_limited_a uuid := gen_random_uuid();
  v_vendor_a uuid := gen_random_uuid();
  v_vendor_b uuid := gen_random_uuid();
  v_sf_a uuid := gen_random_uuid();
  v_sf_a2 uuid := gen_random_uuid();
  v_sf_archived uuid := gen_random_uuid();
  v_sf_b uuid := gen_random_uuid();
  v_product_a2 uuid := gen_random_uuid();
  v_variant_a2 uuid := gen_random_uuid();
  v_m_a uuid := gen_random_uuid();
  v_m_a2 uuid := gen_random_uuid();
  v_m_archived uuid := gen_random_uuid();
  v_m_b uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
  v_slug_a text := 'm30-a-' || v_suffix;
  v_slug_a2 text := 'm30-a2-' || v_suffix;
  v_slug_archived text := 'm30-arch-' || v_suffix;
  v_slug_b text := 'm30-b-' || v_suffix;
begin
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_owner_a, 'authenticated', 'authenticated', 'm30-ownera-' || v_owner_a || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_owner_b, 'authenticated', 'authenticated', 'm30-ownerb-' || v_owner_b || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_manager_a, 'authenticated', 'authenticated', 'm30-managera-' || v_manager_a || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_limited_a, 'authenticated', 'authenticated', 'm30-limiteda-' || v_limited_a || '@example.test', '', now(), '{}', '{}', now(), now());

  insert into public.vendors(id, owner_user_id, business_name, status) values
    (v_vendor_a, v_owner_a, '0030 Vendor A', 'active'),
    (v_vendor_b, v_owner_b, '0030 Vendor B', 'active');
  insert into public.vendor_members(vendor_id, user_id, role, status, permissions) values
    (v_vendor_a, v_manager_a, 'manager', 'active', '{"storefront:manage":true,"payment_methods:manage":true}'),
    (v_vendor_a, v_limited_a, 'staff', 'active', '{"orders:manage":true}');

  insert into public.storefronts(id, vendor_id, slug, display_name, tagline, status, deleted_at) values
    (v_sf_a, v_vendor_a, v_slug_a, '0030 Main Storefront', 'Main tagline', 'published', null),
    (v_sf_a2, v_vendor_a, v_slug_a2, '0030 Second Storefront', 'Second tagline', 'published', null),
    (v_sf_archived, v_vendor_a, v_slug_archived, '0030 Archived Storefront', 'Archived tagline', 'disabled', now()),
    (v_sf_b, v_vendor_b, v_slug_b, '0030 Other Storefront', 'Other tagline', 'published', null);
  insert into public.storefront_members(vendor_id, storefront_id, user_id, status) values
    (v_vendor_a, v_sf_a, v_manager_a, 'active'),
    (v_vendor_a, v_sf_a, v_limited_a, 'active');

  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes) values
    (v_vendor_a, v_sf_a, false, true, 0, null, 60),
    (v_vendor_a, v_sf_a2, true, true, 4200, 120000, 25),
    (v_vendor_a, v_sf_archived, true, false, 9999, 50000, 45),
    (v_vendor_b, v_sf_b, false, true, 100, null, 60);
  insert into public.vendor_settings(vendor_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes) values
    (v_vendor_a, true, true, 1500, null, 60),
    (v_vendor_b, true, true, 700, null, 60);

  insert into public.products(id, vendor_id, storefront_id, name, slug, product_type, status, visibility)
  values(v_product_a2, v_vendor_a, v_sf_a2, 'Second Storefront Analytics Product',
    'm30-a2-product-' || v_suffix, 'simple', 'published', 'public');
  insert into public.product_variants(id, vendor_id, storefront_id, product_id, name, sku,
    price_kobo, is_default, variant_key, is_active)
  values(v_variant_a2, v_vendor_a, v_sf_a2, v_product_a2, 'Default', 'M30-A2-' || v_suffix,
    4200, true, '__default__', true);
  update public.inventory_items
  set quantity_on_hand = 4, quantity_reserved = 0
  where vendor_id = v_vendor_a and storefront_id = v_sf_a2 and variant_id = v_variant_a2;

  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment) values
    (v_m_a, v_vendor_a, v_sf_a, 'cash_on_delivery', 'Main Cash', 'Pay on delivery', '{}'::jsonb, true, true),
    (v_m_archived, v_vendor_a, v_sf_archived, 'bank_transfer', 'Archived Bank', 'Archived instructions',
      '{"bank_name":"Archive Bank","account_name":"Archived Account","account_number":"0987654321"}'::jsonb, true, false),
    (v_m_b, v_vendor_b, v_sf_b, 'bank_transfer', 'Other Bank', 'Other instructions',
      '{"bank_name":"Other Bank","account_name":"Other Account","account_number":"1112223334"}'::jsonb, true, false);
  insert into public.vendor_payment_methods(id, vendor_id, storefront_id, method_type, label, instructions,
    public_config, is_active, allow_unpaid_fulfillment)
  values(v_m_a2, v_vendor_a, v_sf_a2, 'bank_transfer', 'Second Bank', 'Second Storefront instructions',
    '{"bank_name":"Second Bank","account_name":"Second Account","account_number":"2223334445"}'::jsonb, true, false);

  insert into zuta_0030_test.ids(k, v) values
    ('owner_a', v_owner_a), ('owner_b', v_owner_b), ('manager_a', v_manager_a), ('limited_a', v_limited_a),
    ('vendor_a', v_vendor_a), ('vendor_b', v_vendor_b),
    ('sf_a', v_sf_a), ('sf_a2', v_sf_a2), ('sf_archived', v_sf_archived), ('sf_b', v_sf_b),
    ('product_a2', v_product_a2), ('variant_a2', v_variant_a2),
    ('m_a', v_m_a), ('m_a2', v_m_a2), ('m_archived', v_m_archived), ('m_b', v_m_b);
  insert into zuta_0030_test.slugs(k, v) values
    ('sf_a', v_slug_a), ('sf_a2', v_slug_a2), ('sf_archived', v_slug_archived), ('sf_b', v_slug_b);
  perform zuta_0030_test.assert(
    (select count(*) = 2 from public.storefronts
      where vendor_id = v_vendor_a and status = 'published' and deleted_at is null),
    'rollback fixture models two published Storefronts for one Vendor'
  );
end
$$;

set role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
do $$
declare
  v_sf uuid := zuta_0030_test.id('sf_a2');
  v_result jsonb;
begin
  v_result := public.create_public_storefront_order(
    v_sf,
    '{"name":"Second Storefront Analytics Buyer","phone":"08030003088"}'::jsonb,
    '{"method":"pickup"}'::jsonb,
    zuta_0030_test.id('m_a2'),
    jsonb_build_array(jsonb_build_object(
      'product_id', zuta_0030_test.id('product_a2'),
      'variant_id', zuta_0030_test.id('variant_a2'),
      'quantity', 1
    )),
    'm30-same-vendor-' || gen_random_uuid()::text
  );
  perform zuta_0030_test.remember('order_a2', (v_result ->> 'order_id')::uuid);
  perform zuta_0030_test.assert(
    exists(select 1 from public.orders where id = (v_result ->> 'order_id')::uuid
      and vendor_id = zuta_0030_test.id('vendor_a') and storefront_id = v_sf),
    'second same-Vendor Storefront has an Order row for analytics isolation checks'
  );
end
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0030_test.id('owner_a'), 'role', 'authenticated')::text, true);

do $$
declare
  v_vendor_a uuid := zuta_0030_test.id('vendor_a');
  v_vendor_b uuid := zuta_0030_test.id('vendor_b');
  v_sf_a uuid := zuta_0030_test.id('sf_a');
  v_sf_a2 uuid := zuta_0030_test.id('sf_a2');
  v_order_a2 uuid := zuta_0030_test.id('order_a2');
  v_sf_archived uuid := zuta_0030_test.id('sf_archived');
  v_sf_b uuid := zuta_0030_test.id('sf_b');
  v_m_archived uuid := zuta_0030_test.id('m_archived');
  v_m_b uuid := zuta_0030_test.id('m_b');
  v_result jsonb;
  v_saved_method jsonb;
begin
  perform zuta_0030_test.assert(
    exists(select 1 from public.storefront_settings
      where vendor_id = v_vendor_a and storefront_id = v_sf_a2)
    and exists(select 1 from public.orders where id = v_order_a2 and storefront_id = v_sf_a2),
    'Vendor owner retains access to both active Storefront settings and analytics source data'
  );
  v_result := public.update_storefront_settings(v_vendor_a, v_sf_a,
    '{"delivery_enabled":true,"pickup_enabled":true,"flat_delivery_fee_kobo":2500,"free_delivery_threshold_kobo":100000}'::jsonb);
  perform zuta_0030_test.assert(
    v_result ->> 'storefront_id' = v_sf_a::text
    and v_result ->> 'delivery_enabled' = 'true'
    and v_result ->> 'pickup_enabled' = 'true'
    and v_result ->> 'flat_delivery_fee_kobo' = '2500'
    and v_result ->> 'free_delivery_threshold_kobo' = '100000'
    and (select delivery_enabled and pickup_enabled and flat_delivery_fee_kobo = 2500
      and free_delivery_threshold_kobo = 100000 from public.storefront_settings
      where vendor_id = v_vendor_a and storefront_id = v_sf_a),
    'owner updates delivery, pickup, flat fee, and free-delivery threshold for the exact Storefront'
  );
  v_result := public.update_storefront_settings(v_vendor_a, v_sf_a,
    '{"free_delivery_threshold_kobo":null,"pickup_enabled":false}'::jsonb);
  perform zuta_0030_test.assert(
    v_result->'free_delivery_threshold_kobo' = 'null'::jsonb
    and v_result->'pickup_enabled' = 'false'::jsonb
    and (select free_delivery_threshold_kobo is null and not pickup_enabled from public.storefront_settings
      where vendor_id = v_vendor_a and storefront_id = v_sf_a),
    'settings patch clears nullable threshold and disables pickup without changing unrelated fields'
  );
  perform zuta_0030_test.assert(
    (select delivery_enabled and not pickup_enabled and flat_delivery_fee_kobo = 9999
      and free_delivery_threshold_kobo = 50000 from public.storefront_settings
      where vendor_id = v_vendor_a and storefront_id = v_sf_archived),
    'updating one Storefront leaves the archived Storefront of the same Vendor unchanged'
  );

  v_result := public.update_storefront_details(v_vendor_a, v_sf_a,
    '{"contact_phone":"+2348000000300","brand_primary_color":"#112233","brand_accent_color":"#AABBCC","theme_key":"minimal","seo_title":"Main Storefront SEO","seo_description":"Main Storefront description","social_links":{"instagram":"https://instagram.com/main-store","website":"https://main.example.test"}}'::jsonb);
  perform zuta_0030_test.assert(
    v_result ->> 'updated' = 'true'
    and (select contact_phone = '+2348000000300' and brand_primary_color = '#112233'
      and brand_accent_color = '#AABBCC' and theme_key = 'minimal'
      and seo_title = 'Main Storefront SEO' and seo_description = 'Main Storefront description'
      and social_links ->> 'instagram' = 'https://instagram.com/main-store'
      from public.storefronts where vendor_id = v_vendor_a and id = v_sf_a),
    'owner persists branding, social links, contact phone, theme, and SEO fields on the exact Storefront'
  );
  perform zuta_0030_test.assert(
    not exists(
      select 1 from public.storefronts
      where vendor_id = v_vendor_a and id = v_sf_archived
    ),
    'archived Storefront rows stay hidden from authenticated Storefront-readable queries'
  );

  perform zuta_0030_test.expect_error('empty Storefront settings patch is rejected', format(
    'select public.update_storefront_settings(%L,%L,''{}''::jsonb)', v_vendor_a, v_sf_a));
  perform zuta_0030_test.expect_error('unsupported Storefront settings field is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"reservation_expiry_minutes":15}'));
  perform zuta_0030_test.expect_error('non-boolean delivery flag is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"delivery_enabled":"true"}'));
  perform zuta_0030_test.expect_error('negative delivery fee is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"flat_delivery_fee_kobo":-1}'));
  perform zuta_0030_test.expect_error('fractional kobo delivery fee is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"flat_delivery_fee_kobo":1500.5}'));
  perform zuta_0030_test.expect_error('string free-delivery threshold is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"free_delivery_threshold_kobo":"1000"}'));
  perform zuta_0030_test.expect_error('deleted Storefront settings cannot be changed', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_archived, '{"pickup_enabled":true}'));
  perform zuta_0030_test.expect_error('Storefront settings cannot be changed through another Vendor scope', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_b, v_sf_b, '{"delivery_enabled":true}'));
  perform zuta_0030_test.expect_error('Storefront settings cannot target another Vendor Storefront', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_b, '{"delivery_enabled":true}'));
  perform zuta_0030_test.expect_error('invalid brand colour is rejected by Storefront constraints', format(
    'select public.update_storefront_details(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"brand_primary_color":"orange"}'));

  v_saved_method := public.save_vendor_payment_method(v_vendor_a, v_sf_a, null, 'bank_transfer', 'Main Bank', 'Main instructions',
    '{"bank_name":"Main Bank","account_name":"Main Account","account_number":"0123456789"}'::jsonb, true, false);
  perform zuta_0030_test.assert(
    v_saved_method ->> 'storefront_id' = v_sf_a::text
    and v_saved_method ->> 'vendor_id' = v_vendor_a::text
    and v_saved_method ->> 'label' = 'Main Bank',
    'owner saves a payment method scoped to the active Storefront'
  );
  perform zuta_0030_test.expect_error('payment method cannot be saved on an archived Storefront', format(
    'select public.save_vendor_payment_method(%L,%L,null,''custom_instructions'',''Archived New'',null,''{}''::jsonb,true,false)',
    v_vendor_a, v_sf_archived));
  perform zuta_0030_test.expect_error('payment method cannot be updated through another Storefront scope', format(
    'select public.save_vendor_payment_method(%L,%L,%L,''custom_instructions'',''Wrong Scope'',null,''{}''::jsonb,true,false)',
    v_vendor_a, v_sf_a, v_m_archived));
  perform zuta_0030_test.expect_error('payment method cannot be updated through another Vendor scope', format(
    'select public.save_vendor_payment_method(%L,%L,%L,''custom_instructions'',''Wrong Vendor'',null,''{}''::jsonb,true,false)',
    v_vendor_a, v_sf_a, v_m_b));
  perform zuta_0030_test.assert(
    (select count(*) = 0 from public.vendor_payment_methods where id = v_m_b),
    'RLS hides another Vendor payment method from this Vendor context'
  );
  perform zuta_0030_test.assert(
    (select count(*) = 2 from public.storefront_payment_methods_public where storefront_id = v_sf_a)
    and (select count(*) = 0 from public.storefront_payment_methods_public where storefront_id = v_sf_archived),
    'public payment-method projection exposes active scoped methods and hides archived Storefront methods'
  );
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0030_test.id('manager_a'), 'role', 'authenticated')::text, true);
do $$
declare
  v_vendor uuid := zuta_0030_test.id('vendor_a');
  v_sf uuid := zuta_0030_test.id('sf_a');
  v_sf_other uuid := zuta_0030_test.id('sf_a2');
  v_result jsonb;
begin
  v_result := public.update_storefront_settings(v_vendor, v_sf, '{"flat_delivery_fee_kobo":3000}'::jsonb);
  perform zuta_0030_test.assert(
    v_result ->> 'flat_delivery_fee_kobo' = '3000'
    and (select flat_delivery_fee_kobo = 3000 from public.storefront_settings
      where vendor_id = v_vendor and storefront_id = v_sf),
    'assigned manager with storefront management permission updates Storefront settings'
  );
  v_result := public.save_vendor_payment_method(v_vendor, v_sf, null, 'custom_instructions', 'Pay at pickup', 'Pay at pickup counter', '{}'::jsonb, true, false);
  perform zuta_0030_test.assert(
    v_result ->> 'storefront_id' = v_sf::text and v_result ->> 'label' = 'Pay at pickup',
    'assigned manager with payment-method permission configures a Storefront payment method'
  );
  perform zuta_0030_test.assert(
    exists(select 1 from public.storefront_settings
      where vendor_id = v_vendor and storefront_id = v_sf)
    and not exists(select 1 from public.storefront_settings
      where vendor_id = v_vendor and storefront_id = v_sf_other)
    and not exists(select 1 from public.storefronts where id = v_sf_other),
    'assigned manager reads only the assigned Storefront private settings and identity'
  );
  perform zuta_0030_test.expect_error('assigned manager cannot update another Storefront settings', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)',
    v_vendor, v_sf_other, '{"flat_delivery_fee_kobo":1}'));
  perform zuta_0030_test.expect_error('assigned manager cannot update another Storefront branding or contact settings', format(
    'select public.update_storefront_details(%L,%L,%L::jsonb)',
    v_vendor, v_sf_other, '{"contact_phone":"+2348000000000"}'));
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0030_test.id('limited_a'), 'role', 'authenticated')::text, true);
do $$
declare
  v_vendor uuid := zuta_0030_test.id('vendor_a');
  v_sf uuid := zuta_0030_test.id('sf_a');
  v_sf_other uuid := zuta_0030_test.id('sf_a2');
  v_order_other uuid := zuta_0030_test.id('order_a2');
begin
  perform zuta_0030_test.assert(
    exists(select 1 from public.storefront_settings
      where vendor_id = v_vendor and storefront_id = v_sf)
    and not exists(select 1 from public.storefront_settings
      where vendor_id = v_vendor and storefront_id = v_sf_other),
    'Storefront settings RLS hides the other active same-Vendor Storefront from staff'
  );
  perform zuta_0030_test.assert(
    not exists(select 1 from public.storefront_members
      where vendor_id = v_vendor and storefront_id = v_sf_other)
    and not exists(select 1 from public.orders where id = v_order_other and storefront_id = v_sf_other)
    and not exists(select 1 from public.products
      where id = zuta_0030_test.id('product_a2') and storefront_id = v_sf_other),
    'staff cannot read another active Storefront assignment, products, or analytics source Orders'
  );
  perform zuta_0030_test.assert(
    exists(select 1 from public.vendor_settings where vendor_id = v_vendor)
    and exists(select 1 from public.customers
      where vendor_id = v_vendor and phone = '08030003088'),
    'Vendor-wide settings and customer data remain visible to authorized Vendor staff'
  );
  perform zuta_0030_test.expect_error('member without storefront permission cannot update Storefront settings', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor, v_sf, '{"delivery_enabled":false}'));
  perform zuta_0030_test.expect_error('member without payment-method permission cannot add a payment method', format(
    'select public.save_vendor_payment_method(%L,%L,null,''custom_instructions'',''Denied'',null,''{}''::jsonb,true,false)',
    v_vendor, v_sf));
end
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0030_test.id('owner_b'), 'role', 'authenticated')::text, true);
do $$
declare
  v_vendor_a uuid := zuta_0030_test.id('vendor_a');
  v_sf_a uuid := zuta_0030_test.id('sf_a');
  v_vendor_b uuid := zuta_0030_test.id('vendor_b');
  v_sf_b uuid := zuta_0030_test.id('sf_b');
  v_result jsonb;
begin
  perform zuta_0030_test.expect_error('another Vendor owner cannot update Storefront settings', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_a, v_sf_a, '{"delivery_enabled":false}'));
  perform zuta_0030_test.expect_error('cross-Vendor Storefront scope mismatch is rejected', format(
    'select public.update_storefront_settings(%L,%L,%L::jsonb)', v_vendor_b, v_sf_a, '{"delivery_enabled":false}'));
  v_result := public.update_storefront_settings(v_vendor_b, v_sf_b, '{"delivery_enabled":true,"flat_delivery_fee_kobo":700}'::jsonb);
  perform zuta_0030_test.assert(
    v_result ->> 'delivery_enabled' = 'true'
    and (select delivery_enabled and flat_delivery_fee_kobo = 700 from public.storefront_settings
      where vendor_id = v_vendor_b and storefront_id = v_sf_b),
    'other Vendor owner can update only its own Storefront settings'
  );
  perform zuta_0030_test.assert(
    (select count(*) = 1 from public.storefront_settings where vendor_id = v_vendor_b)
    and (select count(*) = 0 from public.storefront_settings where vendor_id = v_vendor_a),
    'RLS keeps other-Vendor Storefront settings invisible to the Vendor owner'
  );
end
$$;

reset role;
set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select zuta_0030_test.expect_error('anonymous role cannot select raw Storefront rows', 'select count(*) from public.storefronts');
select zuta_0030_test.expect_error('anonymous role cannot execute Storefront settings mutation', format(
  'select public.update_storefront_settings(%L,%L,%L::jsonb)',
  zuta_0030_test.id('vendor_a'), zuta_0030_test.id('sf_a'), '{"delivery_enabled":false}'));
select zuta_0030_test.assert(
  (public.get_public_storefront(zuta_0030_test.slug('sf_a')) ->> 'id') = zuta_0030_test.id('sf_a')::text,
  'anonymous visitor still reads the Storefront identity through the curated projection'
);
select zuta_0030_test.assert(
  (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'brand_primary_color') = '#112233'
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'theme_key') = 'minimal'
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'seo_title') = 'Main Storefront SEO'
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'delivery_enabled') = 'true'
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'pickup_enabled') = 'false'
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'flat_delivery_fee_kobo') = '3000'
  and public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) -> 'free_delivery_threshold_kobo' = 'null'::jsonb
  and (public.get_public_storefront_settings(zuta_0030_test.slug('sf_a')) ->> 'contact_phone') = '+2348000000300',
  'public Storefront settings projection returns persisted branding and current fulfillment configuration'
);
select zuta_0030_test.assert(
  (public.get_public_storefront_settings(zuta_0030_test.slug('sf_archived'))) is null,
  'archived Storefront is absent from the public settings projection'
);

reset role;
select zuta_0030_test.assert(
  (select brand_primary_color is null and seo_title is null
    from public.storefronts where id = zuta_0030_test.id('sf_archived')),
  'branding and SEO changes do not leak to the archived Storefront of the same Vendor'
);
select zuta_0030_test.assert(
  (select label = 'Archived Bank' and is_active from public.vendor_payment_methods
    where id = zuta_0030_test.id('m_archived'))
  and (select label = 'Other Bank' and is_active from public.vendor_payment_methods
    where id = zuta_0030_test.id('m_b')),
  'rejected cross-scope payment method mutations preserve archived and other-Vendor rows'
);
select zuta_0030_test.assert(
  (select delivery_enabled and not pickup_enabled and flat_delivery_fee_kobo = 3000
    and free_delivery_threshold_kobo is null from public.storefront_settings
    where vendor_id = zuta_0030_test.id('vendor_a') and storefront_id = zuta_0030_test.id('sf_a'))
  and (select delivery_enabled and not pickup_enabled and flat_delivery_fee_kobo = 9999
    and free_delivery_threshold_kobo = 50000 from public.storefront_settings
    where vendor_id = zuta_0030_test.id('vendor_a') and storefront_id = zuta_0030_test.id('sf_archived'))
  and (select delivery_enabled and pickup_enabled and flat_delivery_fee_kobo = 700
    and free_delivery_threshold_kobo is null from public.storefront_settings
    where vendor_id = zuta_0030_test.id('vendor_b') and storefront_id = zuta_0030_test.id('sf_b')),
  'final Storefront settings match each exact Storefront mutation scope without cross-Storefront side effects'
);
select zuta_0030_test.assert(
  (select delivery_enabled and pickup_enabled and flat_delivery_fee_kobo = 4200
    and free_delivery_threshold_kobo = 120000 and reservation_expiry_minutes = 25
    from public.storefront_settings
    where vendor_id = zuta_0030_test.id('vendor_a') and storefront_id = zuta_0030_test.id('sf_a2'))
  and (select contact_phone is null and brand_primary_color is null and seo_title is null
    from public.storefronts where id = zuta_0030_test.id('sf_a2')),
  'denied same-Vendor settings and branding mutations preserve the unassigned Storefront values'
);
rollback;
\echo 'RESULT: Migration 0030 Storefront settings, branding, payment-method isolation, and public exposure regression tests passed; transaction rolled back.'
