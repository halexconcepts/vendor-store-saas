\set ON_ERROR_STOP on
begin;

create schema zuta_0035_test;
create table zuta_0035_test.ids(k text primary key, v uuid not null);
create function zuta_0035_test.id(p_key text) returns uuid
language sql stable as $$ select v from zuta_0035_test.ids where k = p_key $$;
create function zuta_0035_test.assert(p_ok boolean, p_label text) returns void
language plpgsql as $$
begin
  if p_ok then raise notice 'PASS: %', p_label;
  else raise exception 'FAIL: %', p_label using errcode = 'P0001'; end if;
end;
$$;
create function zuta_0035_test.capture_onboarding() returns void
language plpgsql as $$
declare v_result jsonb;
begin
  v_result := public.create_vendor_account(
    '0035 Newly Registered Vendor', 'Other', '+2348012345678', 'New Vendor Store', 'm35-new-store'
  );
  insert into zuta_0035_test.ids values ('new_vendor', (v_result->>'vendor_id')::uuid);
  insert into zuta_0035_test.ids values ('new_storefront', (v_result->>'storefront_id')::uuid);
end;
$$;

grant usage on schema zuta_0035_test to authenticated;
grant select, insert on zuta_0035_test.ids to authenticated;
grant execute on function zuta_0035_test.id(text), zuta_0035_test.assert(boolean, text),
  zuta_0035_test.capture_onboarding() to authenticated;

do $$
declare
  v_existing_owner uuid := gen_random_uuid();
  v_existing_vendor uuid := gen_random_uuid();
  v_new_owner uuid := gen_random_uuid();
  v_backfill_missing_owner uuid := gen_random_uuid();
  v_backfill_existing_owner uuid := gen_random_uuid();
  v_backfill_missing_vendor uuid := gen_random_uuid();
  v_backfill_existing_vendor uuid := gen_random_uuid();
  v_backfill_missing_storefront uuid := gen_random_uuid();
  v_backfill_existing_storefront uuid := gen_random_uuid();
  v_suffix text := substr(gen_random_uuid()::text, 1, 8);
begin
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_existing_owner, 'authenticated', 'authenticated',
      'm35-existing-' || v_existing_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_new_owner, 'authenticated', 'authenticated',
      'm35-new-' || v_new_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_backfill_missing_owner, 'authenticated', 'authenticated',
      'm35-backfill-missing-' || v_backfill_missing_owner || '@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_backfill_existing_owner, 'authenticated', 'authenticated',
      'm35-backfill-existing-' || v_backfill_existing_owner || '@example.test', '', now(), '{}', '{}', now(), now());
  insert into public.vendors(id, owner_user_id, business_name, status) values
    (v_existing_vendor, v_existing_owner, '0035 Existing Vendor', 'active'),
    (v_backfill_missing_vendor, v_backfill_missing_owner, '0035 Backfill Missing Vendor', 'active'),
    (v_backfill_existing_vendor, v_backfill_existing_owner, '0035 Backfill Existing Vendor', 'active');
  insert into zuta_0035_test.ids values
    ('existing_owner', v_existing_owner), ('existing_vendor', v_existing_vendor), ('new_owner', v_new_owner),
    ('backfill_missing_vendor', v_backfill_missing_vendor),
    ('backfill_missing_storefront', v_backfill_missing_storefront),
    ('backfill_existing_vendor', v_backfill_existing_vendor),
    ('backfill_existing_storefront', v_backfill_existing_storefront);
  insert into public.storefronts(id, vendor_id, slug, display_name, status) values
    (v_backfill_missing_storefront, v_backfill_missing_vendor,
      'm35-backfill-missing-' || v_suffix, '0035 Backfill Missing Storefront', 'draft'),
    (v_backfill_existing_storefront, v_backfill_existing_vendor,
      'm35-backfill-existing-' || v_suffix, '0035 Backfill Existing Storefront', 'draft');
  insert into public.storefront_settings(vendor_id, storefront_id, delivery_enabled, pickup_enabled,
    flat_delivery_fee_kobo, free_delivery_threshold_kobo)
  values(v_backfill_existing_vendor, v_backfill_existing_storefront, true, false, 350000, 1500000);
end;
$$;

insert into public.storefront_settings(vendor_id, storefront_id)
select s.vendor_id, s.id
from public.storefronts s
where not exists (
  select 1
  from public.storefront_settings ss
  where ss.storefront_id = s.id
)
on conflict (storefront_id) do nothing;

select zuta_0035_test.assert(
  exists(select 1 from public.storefront_settings ss
    where ss.vendor_id = zuta_0035_test.id('backfill_missing_vendor')
      and ss.storefront_id = zuta_0035_test.id('backfill_missing_storefront')
      and ss.delivery_enabled = false and ss.pickup_enabled = true
      and ss.flat_delivery_fee_kobo = 0 and ss.free_delivery_threshold_kobo is null),
  'Migration 0035 backfill creates a missing Storefront settings row with safe defaults');
select zuta_0035_test.assert(
  exists(select 1 from public.storefront_settings ss
    where ss.vendor_id = zuta_0035_test.id('backfill_existing_vendor')
      and ss.storefront_id = zuta_0035_test.id('backfill_existing_storefront')
      and ss.delivery_enabled = true and ss.pickup_enabled = false
      and ss.flat_delivery_fee_kobo = 350000 and ss.free_delivery_threshold_kobo = 1500000),
  'Migration 0035 backfill does not overwrite an existing Storefront settings row');

set role authenticated;
select set_config('request.jwt.claims',
  jsonb_build_object('sub', zuta_0035_test.id('existing_owner'), 'role', 'authenticated')::text, true);
select zuta_0035_test.assert(
  (public.create_storefront(zuta_0035_test.id('existing_vendor'), 'Existing Vendor Store', 'm35-existing-store')->>'storefront_id') is not null,
  'existing Vendor Storefront creation still succeeds');
select zuta_0035_test.assert(
  (select count(*) from public.storefront_settings ss
    where ss.vendor_id = zuta_0035_test.id('existing_vendor')
      and ss.delivery_enabled = false and ss.pickup_enabled = true
      and ss.flat_delivery_fee_kobo = 0 and ss.free_delivery_threshold_kobo is null) = 1,
  'existing Vendor settings remain readable through owner RLS with their established defaults');

select set_config('request.jwt.claims',
  jsonb_build_object('sub', zuta_0035_test.id('new_owner'), 'role', 'authenticated')::text, true);
select zuta_0035_test.capture_onboarding();

select zuta_0035_test.assert(
  (select count(*) from public.storefront_settings ss
    where ss.vendor_id = zuta_0035_test.id('new_vendor')
      and ss.storefront_id = zuta_0035_test.id('new_storefront')
      and ss.delivery_enabled = false and ss.pickup_enabled = true
      and ss.flat_delivery_fee_kobo = 0 and ss.free_delivery_threshold_kobo is null) = 1,
  'new Vendor onboarding exposes exactly one owner-readable settings row through the normal Storefront settings read path');

select set_config('request.jwt.claims',
  jsonb_build_object('sub', zuta_0035_test.id('existing_owner'), 'role', 'authenticated')::text, true);
select zuta_0035_test.assert(
  not exists(select 1 from public.storefront_settings ss
    where ss.vendor_id = zuta_0035_test.id('new_vendor')
      and ss.storefront_id = zuta_0035_test.id('new_storefront')),
  'another authenticated Vendor owner cannot read the new Storefront settings through RLS');

reset role;
select zuta_0035_test.assert(
  not exists(
    select 1 from public.storefronts s
    where not exists (
      select 1 from public.storefront_settings ss
      where ss.vendor_id = s.vendor_id and ss.storefront_id = s.id
    )
  ),
  'the Migration 0035 backfill leaves no existing Storefront without its settings row');
rollback;
\echo 'RESULT: Migration 0035 onboarding settings, backfill preservation, owner read, and RLS assertions passed; transaction rolled back.'
