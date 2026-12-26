\set ON_ERROR_STOP on
begin;

create schema zuta_0018_test;
create table zuta_0018_test.ids(k text primary key,v uuid not null);
create function zuta_0018_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_0018_test.ids where k=p_key $$;
create function zuta_0018_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0018_test.expect_error(p_label text,p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise exception 'FAIL: % (expected error)',p_label using errcode='P0001';
exception when raise_exception then if sqlerrm like 'FAIL: %' then raise; end if; raise notice 'PASS: %',p_label;
when others then raise notice 'PASS: %',p_label; end;
$$;
create function zuta_0018_test.membership(p_vendor uuid,p_store uuid,p_user uuid) returns text
language sql security definer set search_path = '' as $$
  select status from public.storefront_members where vendor_id=p_vendor and storefront_id=p_store and user_id=p_user
$$;
create function zuta_0018_test.history_preserved(p_vendor uuid,p_store uuid,p_order uuid,p_invoice uuid,p_receipt uuid) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from public.storefronts s join public.orders o on o.vendor_id=s.vendor_id and o.storefront_id=s.id
    join public.invoices i on i.vendor_id=o.vendor_id and i.order_id=o.id
    join public.receipts r on r.vendor_id=o.vendor_id and r.order_id=o.id
    where s.vendor_id=p_vendor and s.id=p_store and s.deleted_at is not null and s.status='disabled'
      and o.id=p_order and i.id=p_invoice and r.id=p_receipt)
$$;
create function zuta_0018_test.active_slug(p_vendor uuid) returns text
language sql security definer set search_path = '' as $$
  select slug from public.storefronts where vendor_id=p_vendor and deleted_at is null
$$;
create function zuta_0018_test.archived_slug(p_store uuid) returns text
language sql security definer set search_path = '' as $$ select slug from public.storefronts where id=p_store $$;
create function zuta_0018_test.auth_user_exists(p_user uuid) returns boolean
language sql security definer set search_path = '' as $$ select exists(select 1 from auth.users where id=p_user) $$;
create function zuta_0018_test.storefront_access(p_vendor uuid,p_store uuid) returns boolean
language sql security definer set search_path = '' as $$ select app_private.has_storefront_access(p_vendor,p_store) $$;
create function zuta_0018_test.storefront_permission(p_vendor uuid,p_store uuid,p_permission text) returns boolean
language sql security definer set search_path = '' as $$ select app_private.has_storefront_permission(p_vendor,p_store,p_permission) $$;

grant usage on schema zuta_0018_test to authenticated;
grant select on zuta_0018_test.ids to authenticated;
grant execute on function zuta_0018_test.id(text),zuta_0018_test.assert(boolean,text),zuta_0018_test.expect_error(text,text),
  zuta_0018_test.membership(uuid,uuid,uuid),zuta_0018_test.history_preserved(uuid,uuid,uuid,uuid,uuid),
  zuta_0018_test.active_slug(uuid),zuta_0018_test.archived_slug(uuid),zuta_0018_test.auth_user_exists(uuid),
  zuta_0018_test.storefront_access(uuid,uuid),zuta_0018_test.storefront_permission(uuid,uuid,text) to authenticated;

select zuta_0018_test.assert(exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname='create_storefront' and p.prosecdef and p.proconfig @> array['search_path=""']),
  'create RPC remains SECURITY DEFINER with fixed empty search_path');
select zuta_0018_test.assert(
  exists(select 1 from pg_policies where schemaname='public' and tablename='storefronts' and policyname='storefronts_select_accessible'
    and position('has_storefront_access' in qual)>0 and position('deleted_at' in qual)>0),
  'Storefront read policy retains Storefront assignment checks');
select zuta_0018_test.assert(
  position('DELETED_AT IS NULL' in upper(pg_get_functiondef('public.change_storefront_slug(uuid,text)'::regprocedure)))>0,
  'slug RPC selects only the active Storefront');
select zuta_0018_test.assert(not has_function_privilege('anon','public.create_storefront(uuid,text,text)','EXECUTE')
  and not has_function_privilege('anon','public.change_storefront_slug(uuid,text)','EXECUTE'),
  'replacement and slug RPCs are not available to anonymous callers');

do $$
declare v_owner uuid:=gen_random_uuid(); v_manager uuid:=gen_random_uuid(); v_staff uuid:=gen_random_uuid(); v_other uuid:=gen_random_uuid();
  v_vendor uuid:=gen_random_uuid(); v_other_vendor uuid:=gen_random_uuid(); v_store uuid:=gen_random_uuid(); v_other_store uuid:=gen_random_uuid();
  v_method uuid:=gen_random_uuid(); v_order uuid:=gen_random_uuid(); v_invoice uuid:=gen_random_uuid(); v_receipt uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m18-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_manager,'authenticated','authenticated','m18-manager-'||v_manager||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_staff,'authenticated','authenticated','m18-staff-'||v_staff||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other,'authenticated','authenticated','m18-other-'||v_other||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status)
    values(v_vendor,v_owner,'0018 Storefront Test','active'),(v_other_vendor,v_other,'0018 Other Vendor','active');
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
    values(v_vendor,v_manager,'manager','active','{"storefront:manage":true}'),
      (v_vendor,v_staff,'staff','active','{"catalog:manage":true}');
  insert into public.storefronts(id,vendor_id,slug,display_name,status)
    values(v_store,v_vendor,'m18-old-'||substr(v_store::text,1,8),'Old Storefront','draft'),
      (v_other_store,v_other_vendor,'m18-other-'||substr(v_other_store::text,1,8),'Other Storefront','draft');
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status)
    values(v_vendor,v_store,v_manager,'active'),(v_vendor,v_store,v_staff,'revoked');
  insert into public.storefront_settings(vendor_id,storefront_id) values(v_vendor,v_store),(v_other_vendor,v_other_store);
  insert into public.vendor_payment_methods(id,vendor_id,storefront_id,method_type,label,public_config)
    values(v_method,v_vendor,v_store,'cash_on_delivery','Cash on delivery','{}');
  insert into public.orders(id,vendor_id,storefront_id,order_number,channel,subtotal_kobo,total_kobo,customer_name_snapshot,delivery_method,
    selected_payment_method_id,payment_method_type_snapshot,payment_method_label_snapshot)
    values(v_order,v_vendor,v_store,'M18-'||substr(v_order::text,1,8),'manual',500,500,'Historical customer','pickup',v_method,'cash_on_delivery','Cash on delivery');
  insert into public.invoices(id,vendor_id,storefront_id,order_id,invoice_number,access_token_hash)
    values(v_invoice,v_vendor,v_store,v_order,'INV-M18-'||substr(v_order::text,1,8),encode(extensions.digest(v_invoice::text,'sha256'),'hex'));
  insert into public.receipts(id,vendor_id,storefront_id,order_id,receipt_number,amount_paid_kobo,access_token_hash)
    values(v_receipt,v_vendor,v_store,v_order,'REC-M18-'||substr(v_order::text,1,8),500,encode(extensions.digest(v_receipt::text,'sha256'),'hex'));
  insert into public.vendor_entitlement_overrides(vendor_id,feature_key,limits,grant_type,reason,created_by_user_id)
    values(v_vendor,'storefronts','{"storefronts":1}'::jsonb,'custom','Migration 0018 test entitlement',v_owner),
      (v_other_vendor,'storefronts','{"storefronts":1}'::jsonb,'custom','Migration 0018 owner replacement test entitlement',v_other);
  insert into zuta_0018_test.ids values('owner',v_owner),('manager',v_manager),('staff',v_staff),('other',v_other),
    ('vendor',v_vendor),('other_vendor',v_other_vendor),('store',v_store),('other_store',v_other_store),
    ('method',v_method),('order',v_order),('invoice',v_invoice),('receipt',v_receipt);
end;
$$;

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('owner'),'role','authenticated')::text,true);
select public.delete_storefront(zuta_0018_test.id('vendor'),zuta_0018_test.id('store'));
select zuta_0018_test.assert(zuta_0018_test.history_preserved(zuta_0018_test.id('vendor'),zuta_0018_test.id('store'),
  zuta_0018_test.id('order'),zuta_0018_test.id('invoice'),zuta_0018_test.id('receipt')),
  'archival preserves Storefront ID, Order, invoice and receipt relationships');
select zuta_0018_test.assert(zuta_0018_test.membership(zuta_0018_test.id('vendor'),zuta_0018_test.id('store'),zuta_0018_test.id('manager'))='active'
  and zuta_0018_test.membership(zuta_0018_test.id('vendor'),zuta_0018_test.id('store'),zuta_0018_test.id('staff'))='revoked',
  'archival preserves existing active and revoked Storefront assignments');
select zuta_0018_test.assert(zuta_0018_test.auth_user_exists(zuta_0018_test.id('owner'))
  and zuta_0018_test.auth_user_exists(zuta_0018_test.id('manager'))
  and zuta_0018_test.auth_user_exists(zuta_0018_test.id('staff'))
  and zuta_0018_test.auth_user_exists(zuta_0018_test.id('other')),
  'Storefront lifecycle operations preserve all Auth users');

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('manager'),'role','authenticated')::text,true);
select public.create_storefront(zuta_0018_test.id('vendor'),'Replacement for team','m18-new-team-store');
select zuta_0018_test.assert((select count(*)=1 from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null),
  'Vendor manager sees only the one active Storefront');
select zuta_0018_test.assert(zuta_0018_test.membership(zuta_0018_test.id('vendor'),
    (select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null),zuta_0018_test.id('manager'))='active'
  and zuta_0018_test.membership(zuta_0018_test.id('vendor'),
    (select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null),zuta_0018_test.id('staff'))='active',
  'all active Vendor members are assigned to the replacement Storefront');
select zuta_0018_test.assert(exists(select 1 from public.storefront_settings ss
  where ss.vendor_id=zuta_0018_test.id('vendor')
    and ss.storefront_id=(select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null)),
  'replacement settings are created after assignment and remain tenant-scoped');
select zuta_0018_test.assert(zuta_0018_test.storefront_permission(zuta_0018_test.id('vendor'),
  (select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null),'storefront:manage'),
  'replacement manager retains Storefront management permission');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('staff'),'role','authenticated')::text,true);
select zuta_0018_test.assert(zuta_0018_test.storefront_access(zuta_0018_test.id('vendor'),
  (select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null))
  and not zuta_0018_test.storefront_permission(zuta_0018_test.id('vendor'),
    (select id from public.storefronts where vendor_id=zuta_0018_test.id('vendor') and deleted_at is null),'storefront:manage'),
  'active staff can access assigned Storefront but does not gain Storefront management permission');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('manager'),'role','authenticated')::text,true);
select public.change_storefront_slug(zuta_0018_test.id('vendor'),'m18-updated-active-store');
select zuta_0018_test.assert(zuta_0018_test.active_slug(zuta_0018_test.id('vendor'))='m18-updated-active-store'
  and zuta_0018_test.archived_slug(zuta_0018_test.id('store'))='m18-old-'||substr(zuta_0018_test.id('store')::text,1,8),
  'slug change targets the active replacement and never changes the archived Storefront');
select zuta_0018_test.expect_error('custom duplicate address is rejected by server validation',format(
  'select public.change_storefront_slug(%L,%L)',zuta_0018_test.id('vendor'),
  zuta_0018_test.archived_slug(zuta_0018_test.id('other_store'))));
select zuta_0018_test.expect_error('one active Storefront limit still blocks concurrent second creation',format(
  'select public.create_storefront(%L,''Too many Storefronts'',''m18-second-store'')',zuta_0018_test.id('vendor')));
select zuta_0018_test.expect_error('manager cannot create a Storefront for another Vendor',format(
  'select public.create_storefront(%L,''Cross Vendor'',''m18-cross-vendor-store'')',zuta_0018_test.id('other_vendor')));
select zuta_0018_test.expect_error('manager cannot change another Vendor Storefront slug',format(
  'select public.change_storefront_slug(%L,''m18-cross-vendor-slug'')',zuta_0018_test.id('other_vendor')));

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('staff'),'role','authenticated')::text,true);
select zuta_0018_test.assert((select count(*)=1 from public.storefronts where vendor_id=zuta_0018_test.id('vendor')),
  'assigned staff retains tenant Storefront read access');
select zuta_0018_test.expect_error('staff without storefront:manage cannot create a replacement',format(
  'select public.create_storefront(%L,''Staff Storefront'',''m18-staff-store'')',zuta_0018_test.id('vendor')));
select zuta_0018_test.expect_error('staff without storefront:manage cannot change the slug',format(
  'select public.change_storefront_slug(%L,''m18-staff-slug'')',zuta_0018_test.id('vendor')));

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0018_test.id('other'),'role','authenticated')::text,true);
select zuta_0018_test.assert(not exists(select 1 from public.storefronts where vendor_id=zuta_0018_test.id('vendor')),
  'other Vendor member cannot read either archived or active Storefront');
select zuta_0018_test.assert(not exists(select 1 from public.storefront_settings where vendor_id=zuta_0018_test.id('vendor')),
  'other Vendor member cannot read replacement settings');
select zuta_0018_test.expect_error('other Vendor cannot create on the first Vendor',format(
  'select public.create_storefront(%L,''Tenant escape'',''m18-tenant-escape'')',zuta_0018_test.id('vendor')));
select public.delete_storefront(zuta_0018_test.id('other_vendor'),zuta_0018_test.id('other_store'));
select zuta_0018_test.expect_error('create RPC rejects a duplicate custom address',format(
  'select public.create_storefront(%L,''Duplicate custom address'',%L)',zuta_0018_test.id('other_vendor'),'m18-new-team-store'));
select public.create_storefront(zuta_0018_test.id('other_vendor'),'Owner Replacement','m18-owner-replacement');
select zuta_0018_test.assert((select count(*)=1 from public.storefronts
  where vendor_id=zuta_0018_test.id('other_vendor') and deleted_at is null)
  and exists(select 1 from public.storefront_settings ss join public.storefronts s
    on s.vendor_id=ss.vendor_id and s.id=ss.storefront_id
    where ss.vendor_id=zuta_0018_test.id('other_vendor') and s.slug='m18-owner-replacement'),
  'Vendor owner can create a replacement with tenant-scoped settings after safe deletion');

reset role;
rollback;
\echo 'RESULT: Migration 0018 replacement membership, permissions, tenant isolation, history, settings and active-slug regression tests passed; transaction rolled back.'
