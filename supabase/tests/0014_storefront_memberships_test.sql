\set ON_ERROR_STOP on
begin;

create schema zuta_storefront_test;
create table zuta_storefront_test.ids (k text primary key, v uuid not null);
create table zuta_storefront_test.expected_backfill (
  vendor_id uuid not null, storefront_id uuid not null, user_id uuid not null
);
insert into zuta_storefront_test.expected_backfill(vendor_id,storefront_id,user_id)
select vm.vendor_id,s.id,vm.user_id
from public.vendor_members vm join public.storefronts s on s.vendor_id=vm.vendor_id
where vm.status='active';
create function zuta_storefront_test.id(p_key text) returns uuid
language sql stable as $$ select v from zuta_storefront_test.ids where k = p_key $$;
create function zuta_storefront_test.assert(p_ok boolean, p_label text) returns void
language plpgsql as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;
create function zuta_storefront_test.expect_error(p_label text, p_sql text) returns void
language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL: % (expected an error)', p_label using errcode = 'P0001';
exception
  when raise_exception then
    if sqlerrm like 'FAIL: %' then raise; end if;
    raise notice 'PASS: %', p_label;
  when others then
    raise notice 'PASS: %', p_label;
end;
$$;
grant usage on schema zuta_storefront_test to authenticated;
grant select, insert, update on zuta_storefront_test.ids to authenticated;
grant execute on function zuta_storefront_test.id(text) to authenticated;
grant execute on function zuta_storefront_test.assert(boolean, text) to authenticated;
grant execute on function zuta_storefront_test.expect_error(text, text) to authenticated;

select zuta_storefront_test.assert(
  (select count(*) = 3
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname in ('is_storefront_member','has_storefront_access','has_storefront_permission')
     and p.prosecdef and coalesce(p.proconfig,'{}') @> array['search_path=""']),
  'Storefront access helpers use SECURITY DEFINER with a fixed empty search_path');
select zuta_storefront_test.assert(
  not has_table_privilege('authenticated','public.storefront_members','INSERT')
  and not has_table_privilege('authenticated','public.storefront_members','UPDATE')
  and not has_table_privilege('authenticated','public.storefront_members','DELETE'),
  'authenticated users cannot directly write Storefront assignments');

do $$
declare
  v_owner uuid := gen_random_uuid();
  v_admin uuid := gen_random_uuid();
  v_staff uuid := gen_random_uuid();
  v_other_owner uuid := gen_random_uuid();
  v_vendor uuid := gen_random_uuid();
  v_other_vendor uuid := gen_random_uuid();
  v_storefront uuid := gen_random_uuid();
  v_other_storefront uuid := gen_random_uuid();
  v_product uuid := gen_random_uuid();
  v_variant uuid := gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','sf-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_admin,'authenticated','authenticated','sf-admin-'||v_admin||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_staff,'authenticated','authenticated','sf-staff-'||v_staff||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other_owner,'authenticated','authenticated','sf-other-'||v_other_owner||'@example.test','',now(),'{}','{}',now(),now());

  insert into public.vendors(id,owner_user_id,business_name,status)
  values (v_vendor,v_owner,'0014 Storefront Test','active'),
         (v_other_vendor,v_other_owner,'0014 Other Vendor','active');
  insert into public.storefronts(id,vendor_id,slug,display_name)
  values (v_storefront,v_vendor,'sf-test-'||substr(v_storefront::text,1,8),'Storefront test'),
         (v_other_storefront,v_other_vendor,'sf-other-'||substr(v_other_storefront::text,1,8),'Other Storefront');
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
  values
    (v_vendor,v_admin,'admin','active','{}'),
    (v_vendor,v_staff,'manager','active','{"catalog:manage":true,"inventory:manage":true,"orders:manage":true,"members:manage":true}');
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status)
  values (v_vendor,v_storefront,v_staff,'active');
  insert into public.products(id,vendor_id,storefront_id,name,slug,product_type,status,visibility)
  values(v_product,v_vendor,v_storefront,'0014 test product','sf-test-product','simple','draft','hidden');
  insert into public.product_variants(id,vendor_id,storefront_id,product_id,price_kobo,is_default,variant_key)
  values(v_variant,v_vendor,v_storefront,v_product,100,true,'__default__');
  update public.inventory_items set quantity_on_hand=3 where vendor_id=v_vendor and variant_id=v_variant;

  insert into zuta_storefront_test.ids values
    ('owner',v_owner),('admin',v_admin),('staff',v_staff),
    ('vendor',v_vendor),('other_vendor',v_other_vendor),
    ('storefront',v_storefront),('other_storefront',v_other_storefront),
    ('product',v_product),('variant',v_variant);
end;
$$;

-- Migration backfill must cover every active Vendor membership that existed
-- before 0014 was applied.
select zuta_storefront_test.assert(not exists (
  select 1 from zuta_storefront_test.expected_backfill e
  where not exists (
      select 1 from public.storefront_members sm
      where sm.vendor_id=e.vendor_id and sm.storefront_id=e.storefront_id
        and sm.user_id=e.user_id and sm.status='active'
    )
), 'active existing Vendor members were backfilled to their Storefronts');

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub',zuta_storefront_test.id('owner'),'role','authenticated')::text,true);
select zuta_storefront_test.assert((select count(*)=1 from public.products where id=zuta_storefront_test.id('product')),
  'Vendor owner retains Storefront access and can read the catalogue');

select set_config('request.jwt.claims', jsonb_build_object('sub',zuta_storefront_test.id('admin'),'role','authenticated')::text,true);
select zuta_storefront_test.assert((select count(*)=1 from public.products where id=zuta_storefront_test.id('product')),
  'Vendor administrator retains Storefront access and can read the catalogue');

select set_config('request.jwt.claims', jsonb_build_object('sub',zuta_storefront_test.id('staff'),'role','authenticated')::text,true);
select zuta_storefront_test.assert((select count(*)=1 from public.products where id=zuta_storefront_test.id('product')),
  'active assigned Vendor member can access the Storefront');
update public.products set short_description='authorized update'
where id=zuta_storefront_test.id('product');
select zuta_storefront_test.assert((select short_description='authorized update' from public.products where id=zuta_storefront_test.id('product')),
  'assigned member can write when the existing Vendor permission allows it');

-- Assignment writes are exposed only through the authorized RPC. Revoke this
-- member's assignment, then verify RLS and a SECURITY DEFINER inventory RPC.
select public.set_storefront_member_access(zuta_storefront_test.id('vendor'),zuta_storefront_test.id('storefront'),zuta_storefront_test.id('staff'),false);
select zuta_storefront_test.assert((select count(*)=0 from public.products where id=zuta_storefront_test.id('product')),
  'revoked member loses access and cannot read restricted Storefront data');
with changed as (
  update public.products set short_description='unauthorized update'
  where id=zuta_storefront_test.id('product') returning id
)
select zuta_storefront_test.assert((select count(*)=0 from changed),
  'revoked member cannot write restricted Storefront data');
select zuta_storefront_test.expect_error('revoked member cannot bypass Storefront access through inventory RPC',
  format('select public.adjust_inventory(%L,%L,1,''restock'',''test'',null)',zuta_storefront_test.id('storefront'),zuta_storefront_test.id('variant')));

select zuta_storefront_test.expect_error('cross-Vendor Storefront assignment is rejected', format(
  'insert into public.storefront_members(vendor_id,storefront_id,user_id) values (%L,%L,%L)',
  zuta_storefront_test.id('vendor'),zuta_storefront_test.id('other_storefront'),zuta_storefront_test.id('staff')));
select zuta_storefront_test.expect_error('cross-Vendor user membership assignment is rejected', format(
  'insert into public.storefront_members(vendor_id,storefront_id,user_id) values (%L,%L,%L)',
  zuta_storefront_test.id('other_vendor'),zuta_storefront_test.id('other_storefront'),zuta_storefront_test.id('staff')));
select zuta_storefront_test.expect_error('inactive/non-member assignment is rejected by the Vendor membership foreign key', format(
  'insert into public.storefront_members(vendor_id,storefront_id,user_id) values (%L,%L,%L)',
  zuta_storefront_test.id('vendor'),zuta_storefront_test.id('storefront'),zuta_storefront_test.id('other_owner')));
select zuta_storefront_test.expect_error('direct assignment writes are denied', format(
  'insert into public.storefront_members(vendor_id,storefront_id,user_id) values (%L,%L,%L)',
  zuta_storefront_test.id('vendor'),zuta_storefront_test.id('storefront'),zuta_storefront_test.id('admin')));

reset role;
select zuta_storefront_test.assert(
  (select short_description='authorized update' from public.products where id=zuta_storefront_test.id('product')),
  'unauthorized writes leave the catalogue unchanged');
select zuta_storefront_test.assert(
  (select status='revoked' from public.storefront_members
   where vendor_id=zuta_storefront_test.id('vendor') and storefront_id=zuta_storefront_test.id('storefront')
     and user_id=zuta_storefront_test.id('staff')),
  'membership revocation is persisted by the protected RPC');

rollback;
\echo 'RESULT: 0014 Storefront membership regression passed; transaction rolled back.'
