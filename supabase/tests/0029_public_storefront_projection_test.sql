\set ON_ERROR_STOP on
begin;

create schema zuta_0029_test;
create table zuta_0029_test.ids(k text primary key, v uuid not null);
create table zuta_0029_test.slugs(k text primary key, v text not null);
create function zuta_0029_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_0029_test.ids where k=p_key $$;
create function zuta_0029_test.slug(p_key text) returns text language sql stable as $$ select v from zuta_0029_test.slugs where k=p_key $$;
create function zuta_0029_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then raise notice 'PASS: %', p_label;
  else raise exception 'FAIL: %', p_label using errcode='P0001';
  end if;
end;
$$;
grant usage on schema zuta_0029_test to anon, authenticated;
grant select on zuta_0029_test.ids, zuta_0029_test.slugs to anon, authenticated;
grant execute on function zuta_0029_test.id(text), zuta_0029_test.slug(text), zuta_0029_test.assert(boolean, text) to anon, authenticated;

select zuta_0029_test.assert(
  exists(select 1 from pg_catalog.pg_proc p
    where p.oid='public.get_public_storefront_settings(text)'::regprocedure
      and p.prosecdef
      and p.proconfig @> array['search_path=""']::text[]),
  'public Storefront settings projection is security definer with a fixed search path');
select zuta_0029_test.assert(
  has_function_privilege('anon', 'public.get_public_storefront_settings(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_storefront_settings(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.get_public_storefront_settings(text)', 'EXECUTE'),
  'public Storefront settings projection is executable only by anon and authenticated roles');
select zuta_0029_test.assert(
  not has_table_privilege('anon', 'public.storefront_settings', 'SELECT')
  and not has_table_privilege('anon', 'public.vendor_profiles', 'SELECT'),
  'anonymous visitors receive public settings only through the curated projection');
select zuta_0029_test.assert(
  exists(select 1 from pg_catalog.pg_proc p
    where p.oid='public.get_public_storefront_catalog(text)'::regprocedure
      and p.prosecdef
      and p.proconfig @> array['search_path=""']::text[])
  and has_function_privilege('anon', 'public.get_public_storefront_catalog(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_storefront_catalog(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.get_public_storefront_catalog(text)', 'EXECUTE'),
  'public catalogue projection remains a restricted security definer function');

do $$
declare
  v_owner_a uuid := gen_random_uuid();
  v_member_a uuid := gen_random_uuid();
  v_owner_b uuid := gen_random_uuid();
  v_owner_draft uuid := gen_random_uuid();
  v_owner_disabled uuid := gen_random_uuid();
  v_owner_deleted uuid := gen_random_uuid();
  v_owner_suspended uuid := gen_random_uuid();
  v_customer uuid := gen_random_uuid();
  v_vendor_a uuid := gen_random_uuid();
  v_vendor_b uuid := gen_random_uuid();
  v_vendor_draft uuid := gen_random_uuid();
  v_vendor_disabled uuid := gen_random_uuid();
  v_vendor_deleted uuid := gen_random_uuid();
  v_vendor_suspended uuid := gen_random_uuid();
  v_sf_a uuid := gen_random_uuid();
  v_sf_b uuid := gen_random_uuid();
  v_sf_draft uuid := gen_random_uuid();
  v_sf_disabled uuid := gen_random_uuid();
  v_sf_deleted uuid := gen_random_uuid();
  v_sf_suspended uuid := gen_random_uuid();
  v_product_in uuid := gen_random_uuid();
  v_product_out uuid := gen_random_uuid();
  v_product_digital uuid := gen_random_uuid();
  v_product_b uuid := gen_random_uuid();
  v_variant_in uuid := gen_random_uuid();
  v_variant_out uuid := gen_random_uuid();
  v_variant_digital uuid := gen_random_uuid();
  v_variant_b uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
  v_slug_a text := 'm29-pub-a-' || v_suffix;
  v_slug_b text := 'm29-pub-b-' || v_suffix;
  v_slug_draft text := 'm29-draft-' || v_suffix;
  v_slug_disabled text := 'm29-disabled-' || v_suffix;
  v_slug_deleted text := 'm29-deleted-' || v_suffix;
  v_slug_suspended text := 'm29-suspended-' || v_suffix;
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_owner_a,'authenticated','authenticated','m29-owner-a-'||v_owner_a||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member_a,'authenticated','authenticated','m29-member-a-'||v_member_a||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_b,'authenticated','authenticated','m29-owner-b-'||v_owner_b||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_draft,'authenticated','authenticated','m29-owner-draft-'||v_owner_draft||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_disabled,'authenticated','authenticated','m29-owner-disabled-'||v_owner_disabled||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_deleted,'authenticated','authenticated','m29-owner-deleted-'||v_owner_deleted||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_suspended,'authenticated','authenticated','m29-owner-suspended-'||v_owner_suspended||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_customer,'authenticated','authenticated','m29-customer-'||v_customer||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values
    (v_vendor_a,v_owner_a,'0029 Vendor A','active'),
    (v_vendor_b,v_owner_b,'0029 Vendor B','active'),
    (v_vendor_draft,v_owner_draft,'0029 Draft Vendor','active'),
    (v_vendor_disabled,v_owner_disabled,'0029 Disabled Vendor','active'),
    (v_vendor_deleted,v_owner_deleted,'0029 Deleted Vendor','active'),
    (v_vendor_suspended,v_owner_suspended,'0029 Suspended Vendor','suspended');
  insert into public.vendor_profiles(vendor_id,whatsapp_number) values
    (v_vendor_a,'+2348000000001'),
    (v_vendor_b,'+2348000000002')
  on conflict (vendor_id) do update set whatsapp_number = excluded.whatsapp_number;
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
    values(v_vendor_a,v_member_a,'manager','active','{}');
  insert into public.storefronts(
    id,vendor_id,slug,display_name,tagline,about,logo_storage_key,banner_storage_key,
    brand_primary_color,brand_accent_color,theme_key,whatsapp_number,contact_email,contact_phone,
    social_links,announcement,shipping_policy,return_policy,seo_title,seo_description,status,deleted_at
  ) values
    (v_sf_a,v_vendor_a,v_slug_a,'Public Storefront A','Tagline A','About A','private/logo-a.png','private/banner-a.png',
      '#112233','#445566','modern',null,'shop-a@example.test','+2348000000100',
      '{"instagram":"https://instagram.com/zuta-a"}'::jsonb,'A announcement','A shipping policy','A return policy','A SEO title','A SEO description','published',null),
    (v_sf_b,v_vendor_b,v_slug_b,'Public Storefront B','Tagline B','About B',null,null,
      null,null,null,'+2348000000999',null,null,
      '{}'::jsonb,null,null,null,null,null,'published',null),
    (v_sf_draft,v_vendor_draft,v_slug_draft,'Settings Draft','Tagline D','About D',null,null,
      null,null,null,null,null,null,'{}'::jsonb,null,null,null,null,null,'draft',null),
    (v_sf_disabled,v_vendor_disabled,v_slug_disabled,'Settings Disabled','Tagline X','About X',null,null,
      null,null,null,null,null,null,'{}'::jsonb,null,null,null,null,null,'disabled',null),
    (v_sf_deleted,v_vendor_deleted,v_slug_deleted,'Settings Deleted','Tagline Z','About Z',null,null,
      null,null,null,null,null,null,'{}'::jsonb,null,null,null,null,null,'published',now()),
    (v_sf_suspended,v_vendor_suspended,v_slug_suspended,'Settings Suspended','Tagline S','About S',null,null,
      null,null,null,null,null,null,'{}'::jsonb,null,null,null,null,null,'published',null);
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status)
    values(v_vendor_a,v_sf_a,v_member_a,'active');
  insert into public.storefront_settings(
    vendor_id,storefront_id,timezone,reservation_expiry_minutes,default_low_stock_threshold,
    flat_delivery_fee_kobo,free_delivery_threshold_kobo,delivery_enabled,pickup_enabled,
    invoice_due_days,invoice_terms,notification_preferences
  ) values
    (v_vendor_a,v_sf_a,'Africa/Lagos',15,2,1500,10000,true,true,2,'Private invoice terms','{"email":"owner@example.test","internal":true}'::jsonb),
    (v_vendor_b,v_sf_b,'Africa/Lagos',60,5,0,null,false,true,7,null,'{}'::jsonb);
  insert into public.products(id,vendor_id,storefront_id,name,slug,product_type,status,visibility,currency) values
    (v_product_in,v_vendor_a,v_sf_a,'0029 In Stock Product','m29-in-stock-'||v_suffix,'simple','published','public','NGN'),
    (v_product_out,v_vendor_a,v_sf_a,'0029 Out of Stock Product','m29-out-stock-'||v_suffix,'simple','published','public','NGN'),
    (v_product_digital,v_vendor_a,v_sf_a,'0029 Digital Product','m29-digital-'||v_suffix,'digital','published','public','NGN'),
    (v_product_b,v_vendor_b,v_sf_b,'0029 Public Product B','m29-b-product-'||v_suffix,'simple','published','public','NGN');
  insert into public.product_variants(id,vendor_id,storefront_id,product_id,name,sku,price_kobo,is_default,variant_key,is_active) values
    (v_variant_in,v_vendor_a,v_sf_a,v_product_in,'Default','M29-IN-'||v_suffix,2500,true,'__default__',true),
    (v_variant_out,v_vendor_a,v_sf_a,v_product_out,'Default','M29-OUT-'||v_suffix,3500,true,'__default__',true),
    (v_variant_digital,v_vendor_a,v_sf_a,v_product_digital,'Default','M29-DIG-'||v_suffix,5000,true,'__default__',true),
    (v_variant_b,v_vendor_b,v_sf_b,v_product_b,'Default','M29-B-'||v_suffix,1200,true,'__default__',true);
  update public.inventory_items set quantity_on_hand=5,quantity_reserved=0,track_inventory=true where variant_id=v_variant_in;
  update public.inventory_items set quantity_on_hand=0,quantity_reserved=0,track_inventory=true where variant_id=v_variant_out;
  update public.inventory_items set quantity_on_hand=9,track_inventory=false where variant_id=v_variant_digital;
  update public.inventory_items set quantity_on_hand=1,quantity_reserved=0,track_inventory=true where variant_id=v_variant_b;
  insert into zuta_0029_test.ids values
    ('owner_a',v_owner_a),('member_a',v_member_a),('owner_b',v_owner_b),('customer',v_customer),
    ('vendor_a',v_vendor_a),('vendor_b',v_vendor_b),
    ('sf_a',v_sf_a),('sf_b',v_sf_b),('sf_draft',v_sf_draft),('sf_disabled',v_sf_disabled),('sf_deleted',v_sf_deleted),('sf_suspended',v_sf_suspended),
    ('product_in',v_product_in),('product_out',v_product_out),('product_digital',v_product_digital),('product_b',v_product_b),
    ('variant_in',v_variant_in),('variant_out',v_variant_out),('variant_digital',v_variant_digital),('variant_b',v_variant_b);
  insert into zuta_0029_test.slugs values
    ('sf_a',v_slug_a),('sf_b',v_slug_b),('sf_draft',v_slug_draft),('sf_disabled',v_slug_disabled),('sf_deleted',v_slug_deleted),('sf_suspended',v_slug_suspended);
end $$;

set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
do $$
declare
  v_settings jsonb;
  v_settings_b jsonb;
  v_catalog jsonb;
  v_catalog_b jsonb;
  v_keys text[];
begin
  v_settings := public.get_public_storefront_settings(zuta_0029_test.slug('sf_a'));
  perform zuta_0029_test.assert(v_settings is not null, 'anonymous visitor reads public settings for a published Storefront');
  select array_agg(k order by k) into v_keys from jsonb_object_keys(v_settings) k;
  perform zuta_0029_test.assert(
    v_keys = array['announcement','brand_accent_color','brand_primary_color','contact_email','contact_phone','delivery_enabled','flat_delivery_fee_kobo','free_delivery_threshold_kobo','pickup_enabled','return_policy','seo_description','seo_title','shipping_policy','social_links','storefront_id','theme_key','vendor_id','whatsapp_number']::text[],
    'public settings projection exposes only approved public fields');
  perform zuta_0029_test.assert(
    v_settings->>'storefront_id' = zuta_0029_test.id('sf_a')::text
    and v_settings->>'vendor_id' = zuta_0029_test.id('vendor_a')::text
    and v_settings->>'contact_email' = 'shop-a@example.test'
    and v_settings->>'contact_phone' = '+2348000000100'
    and v_settings->'social_links'->>'instagram' = 'https://instagram.com/zuta-a'
    and v_settings->>'brand_primary_color' = '#112233'
    and v_settings->>'brand_accent_color' = '#445566'
    and v_settings->>'theme_key' = 'modern'
    and v_settings->>'announcement' = 'A announcement'
    and v_settings->>'shipping_policy' = 'A shipping policy'
    and v_settings->>'return_policy' = 'A return policy'
    and v_settings->>'seo_title' = 'A SEO title'
    and v_settings->>'seo_description' = 'A SEO description',
    'public settings projection returns approved Storefront content and contact values');
  perform zuta_0029_test.assert(
    v_settings->>'whatsapp_number' = '+2348000000001',
    'public settings projection falls back to Vendor WhatsApp when the Storefront override is blank');
  perform zuta_0029_test.assert(
    v_settings->'delivery_enabled' = 'true'::jsonb
    and v_settings->'pickup_enabled' = 'true'::jsonb
    and v_settings->'flat_delivery_fee_kobo' = '1500'::jsonb
    and v_settings->'free_delivery_threshold_kobo' = '10000'::jsonb,
    'public settings projection returns exact delivery and pickup configuration');
  perform zuta_0029_test.assert(
    not (v_settings ?| array['timezone','reservation_expiry_minutes','default_low_stock_threshold','invoice_due_days','invoice_terms','notification_preferences','logo_storage_key','banner_storage_key','display_name','slug']),
    'public settings projection omits private Storefront, settings, and storage fields');

  v_settings_b := public.get_public_storefront_settings(zuta_0029_test.slug('sf_b'));
  perform zuta_0029_test.assert(
    v_settings_b->>'whatsapp_number' = '+2348000000999'
    and v_settings_b->'delivery_enabled' = 'false'::jsonb
    and v_settings_b->'pickup_enabled' = 'true'::jsonb
    and v_settings_b->'flat_delivery_fee_kobo' = '0'::jsonb
    and v_settings_b->'free_delivery_threshold_kobo' = 'null'::jsonb,
    'public settings projection honors Storefront WhatsApp override and independent delivery/pickup values');
  perform zuta_0029_test.assert(
    public.get_public_storefront_settings('  ' || upper(zuta_0029_test.slug('sf_a')) || '  ')->>'storefront_id' = zuta_0029_test.id('sf_a')::text,
    'public settings projection normalizes slug input');
  perform zuta_0029_test.assert(
    public.get_public_storefront_settings(zuta_0029_test.slug('sf_draft')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_disabled')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_deleted')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_suspended')) is null
    and public.get_public_storefront_settings('') is null
    and public.get_public_storefront_settings(null) is null,
    'anonymous visitor cannot read draft, disabled, deleted, or suspended-Vendor public settings');

  v_catalog := public.get_public_storefront_catalog(zuta_0029_test.slug('sf_a'));
  perform zuta_0029_test.assert(v_catalog->>'storefront_id' = zuta_0029_test.id('sf_a')::text, 'public catalogue remains scoped to the exact Storefront');
  perform zuta_0029_test.assert(
    (select count(*) = 2 from jsonb_array_elements(v_catalog->'products')),
    'public catalogue returns only the two published non-digital products');
  perform zuta_0029_test.assert(
    not exists(select 1 from jsonb_array_elements(v_catalog->'products') p
      where p->>'id' = zuta_0029_test.id('product_digital')::text or p->>'product_type' = 'digital'),
    'digital products are excluded server-side from the public catalogue');
  perform zuta_0029_test.assert(
    exists(
      select 1 from jsonb_array_elements(v_catalog->'products') p
      cross join lateral jsonb_array_elements(p->'product_variants') v
      where p->>'id' = zuta_0029_test.id('product_in')::text
        and v->>'id' = zuta_0029_test.id('variant_in')::text
        and v->'in_stock' = 'true'::jsonb
        and v->'purchasable' = 'true'::jsonb
    ),
    'public catalogue reports an in-stock purchasable variant with booleans only');
  perform zuta_0029_test.assert(
    exists(
      select 1 from jsonb_array_elements(v_catalog->'products') p
      cross join lateral jsonb_array_elements(p->'product_variants') v
      where p->>'id' = zuta_0029_test.id('product_out')::text
        and v->>'id' = zuta_0029_test.id('variant_out')::text
        and v->'in_stock' = 'false'::jsonb
        and v->'purchasable' = 'false'::jsonb
    ),
    'public catalogue reports an out-of-stock variant with boolean flags only');
  perform zuta_0029_test.assert((
    select array_agg(k order by k)
    from jsonb_array_elements(v_catalog->'products') p
    cross join lateral jsonb_array_elements(p->'product_variants') v
    cross join lateral jsonb_object_keys(v) k
    where p->>'id' = zuta_0029_test.id('product_in')::text
  ) = array['deleted_at','id','in_stock','is_active','is_default','name','price_kobo','purchasable','sale_price_kobo','sku']::text[],
    'public catalogue variant projection exposes only allowed fields and availability booleans');
  perform zuta_0029_test.assert(
    not exists(select 1 from public.get_storefront_variant_availability(zuta_0029_test.id('variant_digital'))),
    'digital variants are not exposed through the public availability RPC');

  v_catalog_b := public.get_public_storefront_catalog(zuta_0029_test.slug('sf_b'));
  perform zuta_0029_test.assert(
    (select count(*) = 1 from jsonb_array_elements(v_catalog_b->'products'))
    and exists(select 1 from jsonb_array_elements(v_catalog_b->'products') p
      where p->>'id' = zuta_0029_test.id('product_b')::text)
    and not exists(select 1 from jsonb_array_elements(v_catalog_b->'products') p
      where p->>'id' = zuta_0029_test.id('product_in')::text),
    'public catalogue remains isolated between Vendors and Storefronts');
end;
$$;

reset role;
set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0029_test.id('customer'), 'role', 'authenticated')::text, true);
do $$
begin
  perform zuta_0029_test.assert(
    (public.get_public_storefront_settings(zuta_0029_test.slug('sf_a'))->>'storefront_id') = zuta_0029_test.id('sf_a')::text,
    'authenticated non-member can read the public settings projection');
  perform zuta_0029_test.assert(
    (select count(*) = 0 from public.storefront_settings),
    'authenticated non-member still cannot read raw Storefront settings rows');
  perform zuta_0029_test.assert(
    public.get_public_storefront_settings(zuta_0029_test.slug('sf_draft')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_disabled')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_deleted')) is null
    and public.get_public_storefront_settings(zuta_0029_test.slug('sf_suspended')) is null,
    'authenticated non-member cannot read hidden Storefront settings through the projection');
end;
$$;

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0029_test.id('member_a'), 'role', 'authenticated')::text, true);
do $$
begin
  perform zuta_0029_test.assert(
    (select count(*) = 1 from public.storefront_settings),
    'assigned Vendor member retains raw Storefront settings access only for their Storefront');
  perform zuta_0029_test.assert(
    (public.get_public_storefront_settings(zuta_0029_test.slug('sf_a'))->>'storefront_id') = zuta_0029_test.id('sf_a')::text,
    'assigned Vendor member can use the public settings projection');
end;
$$;

reset role;
select set_config('request.jwt.claims', '', true);
update public.storefronts set status = 'draft' where id = zuta_0029_test.id('sf_b');
set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select zuta_0029_test.assert(
  public.get_public_storefront_settings(zuta_0029_test.slug('sf_b')) is null
  and public.get_public_storefront_catalog(zuta_0029_test.slug('sf_b'))->>'storefront_id' is null
  and jsonb_array_length(public.get_public_storefront_catalog(zuta_0029_test.slug('sf_b'))->'products') = 0,
  'unpublishing a Storefront immediately removes its public settings and catalogue projections');
reset role;

rollback;
\echo 'RESULT: Migration 0029 public Storefront settings and catalogue projection access, digital exclusion, availability, delivery configuration, and isolation regression tests passed; transaction rolled back.'
