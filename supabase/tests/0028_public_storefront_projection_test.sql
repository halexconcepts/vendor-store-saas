\set ON_ERROR_STOP on
begin;

create schema zuta_0028_test;
create table zuta_0028_test.ids(k text primary key, v uuid not null);
create table zuta_0028_test.slugs(k text primary key, v text not null);
create function zuta_0028_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_0028_test.ids where k=p_key $$;
create function zuta_0028_test.slug(p_key text) returns text language sql stable as $$ select v from zuta_0028_test.slugs where k=p_key $$;
create function zuta_0028_test.assert(p_ok boolean, p_label text) returns void language plpgsql as $$
begin
  if p_ok then raise notice 'PASS: %', p_label;
  else raise exception 'FAIL: %', p_label using errcode='P0001';
  end if;
end;
$$;
grant usage on schema zuta_0028_test to anon, authenticated;
grant select on zuta_0028_test.ids, zuta_0028_test.slugs to anon, authenticated;
grant execute on function zuta_0028_test.id(text), zuta_0028_test.slug(text), zuta_0028_test.assert(boolean, text) to anon, authenticated;

select zuta_0028_test.assert(
  exists(select 1 from pg_catalog.pg_proc p
    where p.oid='public.get_public_storefront(text)'::regprocedure
      and p.prosecdef
      and p.proconfig @> array['search_path=""']::text[]),
  'public Storefront projection is security definer with a fixed search path');
select zuta_0028_test.assert(
  has_function_privilege('anon', 'public.get_public_storefront(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.get_public_storefront(text)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.get_public_storefront(text)', 'EXECUTE'),
  'public Storefront projection is executable only by anon and authenticated roles');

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
  v_slug_a text := 'm28-pub-a-' || substr(gen_random_uuid()::text, 1, 8);
  v_slug_b text := 'm28-pub-b-' || substr(gen_random_uuid()::text, 1, 8);
  v_slug_draft text := 'm28-draft-' || substr(gen_random_uuid()::text, 1, 8);
  v_slug_disabled text := 'm28-disabled-' || substr(gen_random_uuid()::text, 1, 8);
  v_slug_deleted text := 'm28-deleted-' || substr(gen_random_uuid()::text, 1, 8);
  v_slug_suspended text := 'm28-suspended-' || substr(gen_random_uuid()::text, 1, 8);
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_owner_a,'authenticated','authenticated','m28-owner-a-'||v_owner_a||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member_a,'authenticated','authenticated','m28-member-a-'||v_member_a||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_b,'authenticated','authenticated','m28-owner-b-'||v_owner_b||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_draft,'authenticated','authenticated','m28-owner-draft-'||v_owner_draft||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_disabled,'authenticated','authenticated','m28-owner-disabled-'||v_owner_disabled||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_deleted,'authenticated','authenticated','m28-owner-deleted-'||v_owner_deleted||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner_suspended,'authenticated','authenticated','m28-owner-suspended-'||v_owner_suspended||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_customer,'authenticated','authenticated','m28-customer-'||v_customer||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values
    (v_vendor_a,v_owner_a,'0028 Vendor A','active'),
    (v_vendor_b,v_owner_b,'0028 Vendor B','active'),
    (v_vendor_draft,v_owner_draft,'0028 Draft Vendor','active'),
    (v_vendor_disabled,v_owner_disabled,'0028 Disabled Vendor','active'),
    (v_vendor_deleted,v_owner_deleted,'0028 Deleted Vendor','active'),
    (v_vendor_suspended,v_owner_suspended,'0028 Suspended Vendor','suspended');
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
    values(v_vendor_a,v_member_a,'manager','active','{}');
  insert into public.storefronts(id,vendor_id,slug,display_name,tagline,about,status,deleted_at) values
    (v_sf_a,v_vendor_a,v_slug_a,'Projection Storefront A','Tagline A','About A','published',null),
    (v_sf_b,v_vendor_b,v_slug_b,'Projection Storefront B','Tagline B','About B','published',null),
    (v_sf_draft,v_vendor_draft,v_slug_draft,'Projection Draft','Tagline D','About D','draft',null),
    (v_sf_disabled,v_vendor_disabled,v_slug_disabled,'Projection Disabled','Tagline X','About X','disabled',null),
    (v_sf_deleted,v_vendor_deleted,v_slug_deleted,'Projection Deleted','Tagline Z','About Z','published',now()),
    (v_sf_suspended,v_vendor_suspended,v_slug_suspended,'Projection Suspended Vendor','Tagline S','About S','published',null);
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status)
    values(v_vendor_a,v_sf_a,v_member_a,'active');
  insert into zuta_0028_test.ids values
    ('owner_a',v_owner_a),('member_a',v_member_a),('owner_b',v_owner_b),('customer',v_customer),
    ('vendor_a',v_vendor_a),('vendor_b',v_vendor_b),
    ('sf_a',v_sf_a),('sf_b',v_sf_b),('sf_draft',v_sf_draft),('sf_disabled',v_sf_disabled),('sf_deleted',v_sf_deleted),('sf_suspended',v_sf_suspended);
  insert into zuta_0028_test.slugs values
    ('sf_a',v_slug_a),('sf_b',v_slug_b),('sf_draft',v_slug_draft),('sf_disabled',v_slug_disabled),('sf_deleted',v_slug_deleted),('sf_suspended',v_slug_suspended);
end $$;

set role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select zuta_0028_test.assert(
  (public.get_public_storefront(zuta_0028_test.slug('sf_a'))->>'id') = zuta_0028_test.id('sf_a')::text
  and (public.get_public_storefront(zuta_0028_test.slug('sf_a'))->>'vendor_id') = zuta_0028_test.id('vendor_a')::text
  and (public.get_public_storefront(zuta_0028_test.slug('sf_a'))->>'display_name') = 'Projection Storefront A',
  'anonymous visitor reads the approved public projection of a published Storefront');
select zuta_0028_test.assert(
  (select array_agg(k order by k) from jsonb_object_keys(public.get_public_storefront(zuta_0028_test.slug('sf_a'))) k)
  = array['about','display_name','id','status','tagline','vendor_id'],
  'public Storefront projection exposes only approved Storefront fields');
select zuta_0028_test.assert(
  public.get_public_storefront('  ' || upper(zuta_0028_test.slug('sf_a')) || '  ') is not null,
  'public Storefront projection normalizes slug input');
select zuta_0028_test.assert(
  public.get_public_storefront(zuta_0028_test.slug('sf_draft')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_disabled')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_deleted')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_suspended')) is null
  and public.get_public_storefront('') is null
  and public.get_public_storefront(null) is null,
  'anonymous visitor cannot read draft, disabled, deleted or suspended-Vendor Storefronts');

reset role;
set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0028_test.id('customer'), 'role', 'authenticated')::text, true);
select zuta_0028_test.assert(
  (public.get_public_storefront(zuta_0028_test.slug('sf_a'))->>'id') = zuta_0028_test.id('sf_a')::text,
  'authenticated non-member can read the public projection of a published Storefront');
select zuta_0028_test.assert(
  (select count(*) = 0 from public.storefronts where id in (zuta_0028_test.id('sf_a'), zuta_0028_test.id('sf_b'))),
  'authenticated non-member still cannot read raw Storefront rows');
select zuta_0028_test.assert(
  public.get_public_storefront(zuta_0028_test.slug('sf_draft')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_disabled')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_deleted')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_suspended')) is null,
  'authenticated non-member cannot read unauthorized Storefronts through the projection');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0028_test.id('member_a'), 'role', 'authenticated')::text, true);
select zuta_0028_test.assert(
  (select count(*) = 1 from public.storefronts where id = zuta_0028_test.id('sf_a'))
  and (select count(*) = 0 from public.storefronts where id in (zuta_0028_test.id('sf_b'), zuta_0028_test.id('sf_draft'))),
  'Vendor member retains only their own Storefront raw-table access');
select zuta_0028_test.assert(
  (public.get_public_storefront(zuta_0028_test.slug('sf_b'))->>'id') = zuta_0028_test.id('sf_b')::text
  and public.get_public_storefront(zuta_0028_test.slug('sf_draft')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_disabled')) is null
  and public.get_public_storefront(zuta_0028_test.slug('sf_deleted')) is null,
  'Vendor member can use the public projection for published Storefronts but not unpublished ones');

reset role;
select set_config('request.jwt.claims', '', true);
update public.storefronts set status = 'draft' where id = zuta_0028_test.id('sf_b');
set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0028_test.id('member_a'), 'role', 'authenticated')::text, true);
select zuta_0028_test.assert(
  public.get_public_storefront(zuta_0028_test.slug('sf_b')) is null,
  'unpublishing another Vendor Storefront immediately removes its public projection');
reset role;

rollback;
\echo 'RESULT: Migration 0028 public Storefront projection access, unauthorized Storefront and cross-Vendor isolation regression tests passed; transaction rolled back.'
