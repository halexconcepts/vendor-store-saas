\set ON_ERROR_STOP on
begin;

create schema zuta_owner_test;
create table zuta_owner_test.ids(k text primary key, v uuid not null);
create function zuta_owner_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_owner_test.ids where k=p_key $$;
create function zuta_owner_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_owner_test.expect_error(p_label text,p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise exception 'FAIL: % (expected error)',p_label using errcode='P0001';
exception when raise_exception then if sqlerrm like 'FAIL: %' then raise; end if; raise notice 'PASS: %',p_label;
when others then raise notice 'PASS: %',p_label; end;
$$;
create function zuta_owner_test.can_manage(p_vendor_id uuid,p_storefront_id uuid) returns boolean
language sql security definer set search_path = '' as $$
  select app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'storefront:manage');
$$;
create function zuta_owner_test.has_reserved_slug(p_vendor_id uuid) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from public.reserved_slugs where previous_vendor_id=p_vendor_id and reason='previous_storefront');
$$;
create function zuta_owner_test.archived(p_storefront_id uuid) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from public.storefronts where id=p_storefront_id and deleted_at is not null and status='disabled');
$$;
create function zuta_owner_test.order_preserved(p_storefront_id uuid,p_order_id uuid) returns boolean
language sql security definer set search_path = '' as $$
  select exists(select 1 from public.orders where storefront_id=p_storefront_id and id=p_order_id);
$$;
grant usage on schema zuta_owner_test to authenticated;
grant select on zuta_owner_test.ids to authenticated;
grant execute on function zuta_owner_test.id(text) to authenticated;
grant execute on function zuta_owner_test.assert(boolean,text) to authenticated;
grant execute on function zuta_owner_test.expect_error(text,text) to authenticated;
grant execute on function zuta_owner_test.can_manage(uuid,uuid) to authenticated;
grant execute on function zuta_owner_test.has_reserved_slug(uuid) to authenticated;
grant execute on function zuta_owner_test.archived(uuid),zuta_owner_test.order_preserved(uuid,uuid) to authenticated;

select zuta_owner_test.assert(
  exists(select 1 from pg_index where indexrelid='public.vendors_one_owned_vendor_per_user_idx'::regclass and indisunique and indisvalid)
  and exists(select 1 from pg_trigger where tgrelid='public.vendors'::regclass and tgname='vendors_enforce_single_owner' and not tgisinternal)
  and position('FOR UPDATE' in upper(pg_get_functiondef('app_private.enforce_single_vendor_owner()'::regprocedure)))>0,
  'database owner invariant uses a unique index and serialized owner trigger');
select zuta_owner_test.assert(exists(select 1 from pg_index where indexrelid='public.storefronts_vendor_id_key'::regclass and indisunique and indisvalid
  and pg_get_expr(indpred,indrelid) like '%deleted_at IS NULL%'),
  'one-active-Storefront-per-Vendor uniqueness remains enabled');

do $$
declare v_owner uuid:=gen_random_uuid(); v_member uuid:=gen_random_uuid(); v_other uuid:=gen_random_uuid();
  v_vendor uuid:=gen_random_uuid(); v_other_vendor uuid:=gen_random_uuid(); v_store uuid:=gen_random_uuid(); v_other_store uuid:=gen_random_uuid();
  v_payment_method uuid:=gen_random_uuid(); v_order uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m16-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member,'authenticated','authenticated','m16-member-'||v_member||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other,'authenticated','authenticated','m16-other-'||v_other||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values(v_vendor,v_owner,'0016 Owner Test','active'),(v_other_vendor,v_other,'0016 Other Vendor','active');
  insert into public.vendor_members(vendor_id,user_id,role,status,permissions)
  values(v_vendor,v_member,'manager','active','{"storefront:manage":true}');
  insert into public.storefronts(id,vendor_id,slug,display_name,status) values
    (v_store,v_vendor,'m16-store-'||substr(v_store::text,1,8),'Milestone 16 Store','draft'),
    (v_other_store,v_other_vendor,'m16-other-'||substr(v_other_store::text,1,8),'Other Store','draft');
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status) values(v_vendor,v_store,v_member,'active');
  insert into public.vendor_payment_methods(id,vendor_id,storefront_id,method_type,label,public_config)
  values(v_payment_method,v_vendor,v_store,'cash_on_delivery','Cash on delivery','{}');
  insert into public.orders(id,vendor_id,storefront_id,order_number,channel,subtotal_kobo,total_kobo,customer_name_snapshot,delivery_method,
    selected_payment_method_id,payment_method_type_snapshot,payment_method_label_snapshot)
  values(v_order,v_vendor,v_store,'M16-1','manual',100,100,'Test customer','pickup',v_payment_method,'cash_on_delivery','Cash on delivery');
  insert into zuta_owner_test.ids values('owner',v_owner),('member',v_member),('other',v_other),('vendor',v_vendor),('other_vendor',v_other_vendor),
    ('store',v_store),('other_store',v_other_store),('order',v_order);
end;
$$;

select zuta_owner_test.assert((select count(*)=1 from public.vendor_subscriptions s where s.vendor_id=zuta_owner_test.id('vendor') and s.status='legacy'),
  'existing legacy subscription access is preserved');
select zuta_owner_test.expect_error('duplicate Vendor owner is rejected by database invariant',format(
  'insert into public.vendors(owner_user_id,business_name,status) values (%L,''Duplicate owner'',''active'')',zuta_owner_test.id('owner')));

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_owner_test.id('owner'),'role','authenticated')::text,true);
select zuta_owner_test.expect_error('onboarding RPC rejects a second owned Vendor',format(
  'select public.create_vendor_account(''Duplicate owner'',''Other'',''08012345678'',''Duplicate Store'',''m16-duplicate-store'')'));
select zuta_owner_test.assert(zuta_owner_test.can_manage(zuta_owner_test.id('vendor'),zuta_owner_test.id('store')),
  'Vendor owner retains Storefront management permission');
select public.update_storefront_details(zuta_owner_test.id('vendor'),zuta_owner_test.id('store'),'{"display_name":"Updated Store","tagline":"A clear tagline"}'::jsonb);
select zuta_owner_test.assert((select display_name='Updated Store' and tagline='A clear tagline' from public.storefronts where id=zuta_owner_test.id('store')),
  'authorized owner can update allowed Storefront details');
select zuta_owner_test.expect_error('details RPC rejects protected fields',format(
  'select public.update_storefront_details(%L,%L,''{"vendor_id":"00000000-0000-0000-0000-000000000000"}'')',zuta_owner_test.id('vendor'),zuta_owner_test.id('store')));
select public.change_storefront_slug(zuta_owner_test.id('vendor'),'m16-updated-'||substr(zuta_owner_test.id('store')::text,1,8));
select zuta_owner_test.assert(zuta_owner_test.has_reserved_slug(zuta_owner_test.id('vendor')),
  'slug changes reserve the previous address');
select public.publish_storefront(zuta_owner_test.id('vendor'));
select zuta_owner_test.assert((select status='published' from public.storefronts where id=zuta_owner_test.id('store')),
  'authorized owner can publish Storefront');
select public.unpublish_storefront(zuta_owner_test.id('vendor'));
select public.set_storefront_status(zuta_owner_test.id('vendor'),'disabled');
select zuta_owner_test.assert((select status='disabled' from public.storefronts where id=zuta_owner_test.id('store')),
  'authorized owner can temporarily disable Storefront');
select public.set_storefront_status(zuta_owner_test.id('vendor'),'draft');
select zuta_owner_test.expect_error('Vendor cannot use platform-only suspension status',format(
  'select public.set_storefront_status(%L,''suspended'')',zuta_owner_test.id('vendor')));

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_owner_test.id('member'),'role','authenticated')::text,true);
select zuta_owner_test.assert(zuta_owner_test.can_manage(zuta_owner_test.id('vendor'),zuta_owner_test.id('store')),
  'active assigned Vendor member retains explicitly granted Storefront management');
select public.set_storefront_status(zuta_owner_test.id('vendor'),'disabled');

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_owner_test.id('other'),'role','authenticated')::text,true);
select zuta_owner_test.expect_error('another Vendor owner cannot manage this Storefront',format(
  'select public.set_storefront_status(%L,''disabled'')',zuta_owner_test.id('vendor')));
select zuta_owner_test.expect_error('cross-Vendor slug operation is denied',format(
  'select public.change_storefront_slug(%L,''m16-cross-vendor'')',zuta_owner_test.id('vendor')));

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_owner_test.id('owner'),'role','authenticated')::text,true);
select public.soft_delete_storefront(zuta_owner_test.id('vendor'));
select zuta_owner_test.assert(zuta_owner_test.archived(zuta_owner_test.id('store')),
  'Storefront soft deletion disables public status and records deletion timestamp');
select zuta_owner_test.assert(zuta_owner_test.order_preserved(zuta_owner_test.id('store'),zuta_owner_test.id('order')),
  'soft deletion preserves historical Order and Storefront association');
select zuta_owner_test.expect_error('deleted Storefront cannot be edited',format(
  'select public.update_storefront_details(%L,%L,''{"display_name":"Nope"}'')',zuta_owner_test.id('vendor'),zuta_owner_test.id('store')));

rollback;
