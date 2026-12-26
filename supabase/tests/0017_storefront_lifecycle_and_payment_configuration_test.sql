\set ON_ERROR_STOP on
begin;

create schema zuta_0017_test;
create table zuta_0017_test.ids(k text primary key,v uuid not null);
create function zuta_0017_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_0017_test.ids where k=p_key $$;
create function zuta_0017_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0017_test.expect_error(p_label text,p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise exception 'FAIL: % (expected error)',p_label using errcode='P0001';
exception when raise_exception then if sqlerrm like 'FAIL: %' then raise; end if; raise notice 'PASS: %',p_label;
when others then raise notice 'PASS: %',p_label; end;
$$;
create function zuta_0017_test.auth_user_exists(p_user_id uuid) returns boolean
language sql security definer set search_path = '' as $$ select exists(select 1 from auth.users where id=p_user_id) $$;
create function zuta_0017_test.archived_order_pair(p_storefront_id uuid,p_order_id uuid) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from public.storefronts s join public.orders o on o.storefront_id=s.id
    where s.id=p_storefront_id and s.deleted_at is not null and s.status='disabled' and o.id=p_order_id)
$$;
grant usage on schema zuta_0017_test to authenticated;
grant select on zuta_0017_test.ids to authenticated;
grant execute on function zuta_0017_test.id(text),zuta_0017_test.assert(boolean,text),zuta_0017_test.expect_error(text,text),zuta_0017_test.auth_user_exists(uuid),zuta_0017_test.archived_order_pair(uuid,uuid) to authenticated;

select zuta_0017_test.assert(
  (select pg_get_constraintdef(oid) like '%draft%published%disabled%' and pg_get_constraintdef(oid) not like '%suspended%'
   from pg_constraint where conrelid='public.storefronts'::regclass and conname='storefronts_status_check'),
  'Vendor Storefront status constraint contains only draft, published, and disabled');
select zuta_0017_test.assert(
  exists(select 1 from pg_index where indexrelid='public.storefronts_vendor_id_key'::regclass and indisunique and indisvalid
    and pg_get_expr(indpred,indrelid) like '%deleted_at IS NULL%'),
  'partial unique index allows one active Storefront and replacement after archive');
select zuta_0017_test.assert(
  position('assert_vendor_storefront_capacity' in pg_get_functiondef('public.create_storefront(uuid,text,text)'::regprocedure))>0
  and position('FOR UPDATE' in upper(pg_get_functiondef('app_private.assert_vendor_storefront_capacity(uuid)'::regprocedure)))>0,
  'replacement creation locks the Vendor and enforces effective entitlement capacity');
select zuta_0017_test.assert(not has_function_privilege('anon','public.create_storefront(uuid,text,text)','EXECUTE')
  and not has_function_privilege('anon','public.delete_storefront(uuid,uuid)','EXECUTE'),
  'creation and deletion RPCs are unavailable to anonymous callers');

do $$
declare v_owner uuid:=gen_random_uuid(); v_other uuid:=gen_random_uuid(); v_vendor uuid:=gen_random_uuid();
  v_other_vendor uuid:=gen_random_uuid(); v_store uuid:=gen_random_uuid(); v_category uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m17-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other,'authenticated','authenticated','m17-other-'||v_other||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status)
    values(v_vendor,v_owner,'0017 Storefront Test','active'),(v_other_vendor,v_other,'0017 Other Vendor','active');
  insert into public.storefronts(id,vendor_id,slug,display_name,status)
    values(v_store,v_vendor,'m17-old-'||substr(v_store::text,1,8),'Old Storefront','draft');
  insert into public.storefront_settings(vendor_id,storefront_id) values(v_vendor,v_store);
  insert into public.vendor_entitlement_overrides(vendor_id,feature_key,limits,grant_type,reason,created_by_user_id)
    values(v_vendor,'storefronts','{"storefronts":1}'::jsonb,'custom','Migration 0017 regression entitlement',v_owner);
  insert into public.categories(id,vendor_id,storefront_id,name,slug)
    values(v_category,v_vendor,v_store,'Disposable category','m17-disposable-'||substr(v_category::text,1,8));
  insert into zuta_0017_test.ids values('owner',v_owner),('other',v_other),('vendor',v_vendor),('other_vendor',v_other_vendor),('store',v_store),('category',v_category);
end;
$$;

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0017_test.id('owner'),'role','authenticated')::text,true);
select zuta_0017_test.expect_error('second simultaneous active Storefront is denied',format(
  'select public.create_storefront(%L,''Second Store'',''m17-second-store'')',zuta_0017_test.id('vendor')));
select zuta_0017_test.expect_error('cross-Vendor replacement creation is denied',format(
  'select public.create_storefront(%L,''Cross Vendor'',''m17-cross-store'')',zuta_0017_test.id('other_vendor')));

select zuta_0017_test.assert((public.delete_storefront(zuta_0017_test.id('vendor'),zuta_0017_test.id('store'))->>'archived')='false',
  'Storefront with no protected history is permanently deleted');
select zuta_0017_test.assert(not exists(select 1 from public.storefronts where id=zuta_0017_test.id('store'))
  and not exists(select 1 from public.storefront_settings where storefront_id=zuta_0017_test.id('store'))
  and not exists(select 1 from public.categories where id=zuta_0017_test.id('category')),
  'permanent deletion removes safe Storefront settings and catalogue dependencies');
select zuta_0017_test.assert(zuta_0017_test.auth_user_exists(zuta_0017_test.id('owner')),
  'Storefront deletion preserves the existing Auth user');
select zuta_0017_test.assert((public.create_storefront(zuta_0017_test.id('vendor'),'Replacement Store','m17-replacement-store')->>'storefront_id')::uuid<>zuta_0017_test.id('store'),
  'replacement creation returns a fresh Storefront ID');
select zuta_0017_test.assert(exists(select 1 from public.storefront_settings where storefront_id=(
  select id from public.storefronts where vendor_id=zuta_0017_test.id('vendor') and deleted_at is null)),
  'replacement Storefront and settings are created transactionally');
select zuta_0017_test.expect_error('subscription Storefront limit blocks another active Storefront',format(
  'select public.create_storefront(%L,''Over Limit Store'',''m17-over-limit'')',zuta_0017_test.id('vendor')));

select zuta_0017_test.expect_error('Bank Transfer requires all structured fields and a valid account number',format(
  'select public.save_vendor_payment_method(%L,(select id from public.storefronts where vendor_id=%L and deleted_at is null),null,''bank_transfer'',''Transfer'','''',''{"bank_name":"Access Bank","account_name":"Test Shop","account_number":"123"}'',true,false)',zuta_0017_test.id('vendor'),zuta_0017_test.id('vendor')));
select public.save_vendor_payment_method(zuta_0017_test.id('vendor'),(select id from public.storefronts where vendor_id=zuta_0017_test.id('vendor') and deleted_at is null),null,'bank_transfer','Transfer to my bank',null,
  '{"bank_name":"Access Bank","account_name":"Test Shop","account_number":"1234567890","secret":"must_not_be_stored"}'::jsonb,true,false);
select zuta_0017_test.assert((select label='Transfer to my bank' and public_config='{"bank_name":"Access Bank","account_name":"Test Shop","account_number":"1234567890"}'::jsonb
  from public.vendor_payment_methods where vendor_id=zuta_0017_test.id('vendor') and method_type='bank_transfer'),
  'Bank Transfer saves structured fields, custom label, and no extra configuration keys');
select public.save_vendor_payment_method(zuta_0017_test.id('vendor'),(select id from public.storefronts where vendor_id=zuta_0017_test.id('vendor') and deleted_at is null),null,'cash_on_delivery','',null,'{}'::jsonb,true,true);
select zuta_0017_test.assert((select label='Cash on delivery' and instructions='Pay in cash when your order is delivered.'
  from public.vendor_payment_methods where vendor_id=zuta_0017_test.id('vendor') and method_type='cash_on_delivery'),
  'Cash on delivery receives a customer-facing default label and instructions');

reset role;
do $$
declare v_store uuid; v_bank uuid; v_order uuid:=gen_random_uuid();
begin
  select id into v_store from public.storefronts where vendor_id=zuta_0017_test.id('vendor') and deleted_at is null;
  select id into v_bank from public.vendor_payment_methods where vendor_id=zuta_0017_test.id('vendor') and method_type='bank_transfer';
  insert into public.orders(id,vendor_id,storefront_id,order_number,channel,subtotal_kobo,total_kobo,customer_name_snapshot,delivery_method,
    selected_payment_method_id,payment_method_type_snapshot,payment_method_label_snapshot)
  values(v_order,zuta_0017_test.id('vendor'),v_store,'M17-'||substr(v_order::text,1,8),'manual',100,100,'Test customer','pickup',v_bank,'bank_transfer','Transfer to my bank');
  insert into zuta_0017_test.ids values('active_store',v_store),('bank_method',v_bank),('order',v_order);
end;
$$;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0017_test.id('owner'),'role','authenticated')::text,true);
select public.publish_storefront(zuta_0017_test.id('vendor'));
select zuta_0017_test.assert((select public_config->>'bank_name'='Access Bank' and public_config->>'account_name'='Test Shop'
  and public_config->>'account_number'='1234567890' and not (public_config ? 'secret')
  from public.storefront_payment_methods_public where id=zuta_0017_test.id('bank_method')),
  'public checkout projection exposes only the required Bank Transfer details');
select zuta_0017_test.assert((select label='Cash on delivery' and instructions='Pay in cash when your order is delivered.'
  from public.storefront_payment_methods_public where method_type='cash_on_delivery' and vendor_id=zuta_0017_test.id('vendor')),
  'public checkout projection displays the saved COD label and instructions');

select zuta_0017_test.assert((public.delete_storefront(zuta_0017_test.id('vendor'),zuta_0017_test.id('active_store'))->>'archived')='true',
  'Storefront with an Order is archived instead of deleted');
select zuta_0017_test.assert(zuta_0017_test.archived_order_pair(zuta_0017_test.id('active_store'),zuta_0017_test.id('order')),
  'archival preserves the original Storefront ID and Order relationship');
select zuta_0017_test.assert(not exists(select 1 from public.storefronts where id=zuta_0017_test.id('active_store')),
  'archived Storefront is hidden from ordinary Vendor RLS reads');
select zuta_0017_test.assert((public.create_storefront(zuta_0017_test.id('vendor'),'After Archive','m17-after-archive')->>'status')='draft',
  'archived history releases active capacity for a private replacement draft');

reset role;
rollback;
\echo 'RESULT: Migration 0017 Storefront lifecycle, deletion, replacement, entitlement, payment configuration, and checkout regressions passed; transaction rolled back.'
