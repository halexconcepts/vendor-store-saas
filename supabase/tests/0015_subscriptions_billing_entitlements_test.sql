\set ON_ERROR_STOP on
begin;

create schema zuta_subscription_test;
create table zuta_subscription_test.ids(k text primary key,v uuid not null);
create function zuta_subscription_test.id(p_key text) returns uuid language sql stable as $$ select v from zuta_subscription_test.ids where k=p_key $$;
create function zuta_subscription_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_subscription_test.expect_error(p_label text,p_sql text) returns void language plpgsql as $$
begin execute p_sql; raise exception 'FAIL: % (expected error)',p_label using errcode='P0001';
exception when raise_exception then if sqlerrm like 'FAIL: %' then raise; end if; raise notice 'PASS: %',p_label;
when others then raise notice 'PASS: %',p_label; end;
$$;
create function zuta_subscription_test.check_capacity(p_vendor_id uuid) returns void
language plpgsql security definer set search_path = '' as $$ begin perform app_private.assert_vendor_storefront_capacity(p_vendor_id); end; $$;
create function zuta_subscription_test.is_public(p_vendor_id uuid) returns boolean
language sql security definer set search_path = '' as $$ select app_private.is_storefront_public(p_vendor_id) $$;
grant usage on schema zuta_subscription_test to authenticated;
grant usage on schema zuta_subscription_test to service_role;
grant select,insert on zuta_subscription_test.ids to authenticated;
grant select on zuta_subscription_test.ids to service_role;
grant execute on function zuta_subscription_test.id(text) to authenticated;
grant execute on function zuta_subscription_test.id(text) to service_role;
grant execute on function zuta_subscription_test.assert(boolean,text) to authenticated;
grant execute on function zuta_subscription_test.assert(boolean,text) to service_role;
grant execute on function zuta_subscription_test.expect_error(text,text) to authenticated;
grant execute on function zuta_subscription_test.check_capacity(uuid) to authenticated;
grant execute on function zuta_subscription_test.is_public(uuid) to authenticated;

select zuta_subscription_test.assert(not exists(select 1 from public.subscription_plans)
  and not exists(select 1 from public.subscription_plan_prices),
  'migration creates no commercial plan or price');
select zuta_subscription_test.assert(not exists(select 1 from public.vendors v left join public.vendor_subscriptions s on s.vendor_id=v.id where s.vendor_id is null),
  'every pre-existing Vendor has one subscription row');
select zuta_subscription_test.assert(not exists(select 1 from public.vendor_subscriptions where status='legacy' and (plan_id is not null or billing_interval is not null)),
  'legacy backfill keeps existing Vendors unpriced and unrestricted');
select zuta_subscription_test.assert(
  (select c.contype='p' from pg_constraint c where c.conrelid='public.vendor_subscriptions'::regclass and c.conname='vendor_subscriptions_pkey')
  and (select count(*)=1 from pg_trigger where tgrelid='public.vendors'::regclass and tgname='vendors_create_legacy_subscription' and not tgisinternal),
  'one-subscription key and automatic legacy onboarding trigger exist');
select zuta_subscription_test.assert(
  exists(select 1 from pg_index where indexrelid='public.storefronts_vendor_id_key'::regclass and indisunique and indisvalid
    and pg_get_expr(indpred,indrelid) like '%deleted_at IS NULL%'),
  'one active Storefront-per-Vendor uniqueness remains enforced');
select zuta_subscription_test.assert(
  not has_table_privilege('authenticated','public.subscription_payments','INSERT')
  and not has_table_privilege('authenticated','public.vendor_subscriptions','UPDATE')
  and not has_table_privilege('authenticated','public.paystack_webhook_events','SELECT'),
  'subscription and webhook writes remain server-only');

do $$
declare v_owner uuid:=gen_random_uuid(); v_other uuid:=gen_random_uuid(); v_vendor uuid:=gen_random_uuid();
  v_other_vendor uuid:=gen_random_uuid(); v_store uuid:=gen_random_uuid(); v_plan uuid:=gen_random_uuid();
  v_price uuid:=gen_random_uuid(); v_override uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','sub-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other,'authenticated','authenticated','sub-other-'||v_other||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status) values(v_vendor,v_owner,'0015 Subscription Test','active'),(v_other_vendor,v_other,'0015 Other Vendor','active');
  insert into public.storefronts(id,vendor_id,slug,display_name) values(v_store,v_vendor,'sub-test-'||substr(v_store::text,1,8),'Subscription test');
  perform set_config('request.jwt.claims',jsonb_build_object('sub',v_other,'role','authenticated')::text,true);
  perform zuta_subscription_test.assert(
    public.get_effective_vendor_entitlements(v_other_vendor)#>>'{limits,storefronts}'='1',
    'Vendor without configured Storefront entitlement receives the platform default');
  perform zuta_subscription_test.check_capacity(v_other_vendor);
  insert into public.subscription_plans(id,plan_key,name,is_active) values(v_plan,'0015-test-plan','0015 Test Plan',true);
  insert into public.subscription_plan_prices(id,plan_id,billing_interval,amount_kobo,is_active) values(v_price,v_plan,'monthly',12500,true);
  insert into public.subscription_plan_entitlements(plan_id,feature_key,is_enabled,limits)
  values(v_plan,'analytics',true,'{"storefronts":2,"storage_bytes":1000}'::jsonb);
  insert into public.subscription_global_entitlement_controls(feature_key,is_enabled,limits)
  values('analytics',false,'{"storefronts":1}'::jsonb);
  insert into public.vendor_entitlement_overrides(id,vendor_id,feature_key,is_enabled,limits,grant_type,reason,created_by_user_id)
  values(v_override,v_vendor,'analytics',true,'{"storefronts":3}'::jsonb,'temporary','approved test grant',v_owner);
  insert into zuta_subscription_test.ids values('owner',v_owner),('other',v_other),('vendor',v_vendor),('other_vendor',v_other_vendor),('store',v_store),('plan',v_plan),('price',v_price),('override',v_override);
end;
$$;

select zuta_subscription_test.assert(
  (select status='legacy' and plan_id is null from public.vendor_subscriptions where vendor_id=zuta_subscription_test.id('vendor')),
  'new Vendor automatically receives legacy access without a plan');
select zuta_subscription_test.assert(
  (select current_setting('server_version_num')::integer>0) and position('FOR UPDATE' in upper(pg_get_functiondef('app_private.assert_vendor_storefront_capacity(uuid)'::regprocedure)))>0,
  'Storefront capacity helper serializes callers on the Vendor row');

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('owner'),'role','authenticated')::text,true);
select zuta_subscription_test.assert((select count(*)=1 from public.vendor_subscriptions where vendor_id=zuta_subscription_test.id('vendor')),
  'Vendor owner can read their subscription');
select zuta_subscription_test.expect_error('Vendor owner cannot create a subscription attempt for another Vendor',format(
  'select public.create_subscription_payment_attempt(%L,%L,%L,%L)',zuta_subscription_test.id('other_vendor'),zuta_subscription_test.id('price'),gen_random_uuid(),'zuta_cross_vendor_001'));

select zuta_subscription_test.assert(
  (public.create_subscription_payment_attempt(zuta_subscription_test.id('vendor'),zuta_subscription_test.id('price'),'11111111-1111-4111-8111-111111111111','zuta_subscription_001')->>'created')='true',
  'authorized owner can create a configured subscription payment attempt');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('owner'),'role','authenticated')::text,true);
select zuta_subscription_test.assert(
  (public.create_subscription_payment_attempt(zuta_subscription_test.id('vendor'),zuta_subscription_test.id('price'),'11111111-1111-4111-8111-111111111111','zuta_different_ref_001')->>'reference')='zuta_subscription_001'
  and (select count(*)=1 from public.subscription_payments where vendor_id=zuta_subscription_test.id('vendor')),
  'repeated idempotency key returns the original payment and creates no duplicate');
select zuta_subscription_test.expect_error('one Vendor cannot have more than one subscription row',format(
  'insert into public.vendor_subscriptions(vendor_id,status) values(%L,''legacy'')',zuta_subscription_test.id('vendor')));

reset role;
set role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.process_subscription_paystack_webhook(
  encode(extensions.digest('0015 webhook accepted','sha256'),'hex'),'charge.success','zuta_subscription_001',
  '{"event":"charge.success","data":{"reference":"zuta_subscription_001"}}'::jsonb,true,
  'success','zuta_subscription_001',12500,'NGN',987654321,null);
select zuta_subscription_test.assert(
  (select status='success' and verified_at is not null and paid_at is not null from public.subscription_payments where paystack_reference='zuta_subscription_001')
  and (select status='active' and plan_id=zuta_subscription_test.id('plan') and billing_interval='monthly' from public.vendor_subscriptions where vendor_id=zuta_subscription_test.id('vendor')),
  'verified Paystack payment activates the selected plan and records timestamps');
select public.process_subscription_paystack_webhook(
  encode(extensions.digest('0015 webhook accepted','sha256'),'hex'),'charge.success','zuta_subscription_001',
  '{"event":"charge.success","data":{"reference":"zuta_subscription_001"}}'::jsonb,true,
  'success','zuta_subscription_001',12500,'NGN',987654321,null);
select zuta_subscription_test.assert((select count(*)=1 from public.subscription_history where vendor_id=zuta_subscription_test.id('vendor') and event_type='payment_verified'),
  'duplicate webhook does not duplicate subscription history');

select public.process_subscription_paystack_webhook(
  encode(extensions.digest('0015 webhook mismatch','sha256'),'hex'),'charge.success','zuta_subscription_001',
  '{"event":"charge.success","data":{"reference":"zuta_subscription_001"}}'::jsonb,true,
  'success','zuta_subscription_001',12501,'NGN',987654322,null);
select zuta_subscription_test.assert((select count(*)=1 from public.subscription_history where vendor_id=zuta_subscription_test.id('vendor') and event_type='payment_verified'),
  'mismatched Paystack amount does not activate or renew a subscription');

reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('owner'),'role','authenticated')::text,true);
select zuta_subscription_test.assert(
  public.get_effective_vendor_entitlements(zuta_subscription_test.id('vendor'))->'features'->>'analytics'='true'
  and public.get_effective_vendor_entitlements(zuta_subscription_test.id('vendor'))->'limits'->>'storefronts'='3',
  'effective entitlements merge active plan, global controls, and Vendor overrides');
select zuta_subscription_test.expect_error('Vendor owner cannot resolve another Vendor entitlements',format(
  'select public.get_effective_vendor_entitlements(%L)',zuta_subscription_test.id('other_vendor')));
reset role;
update public.vendor_entitlement_overrides set limits='{"storefronts":1}'::jsonb where id=zuta_subscription_test.id('override');
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('owner'),'role','authenticated')::text,true);
select zuta_subscription_test.expect_error('capacity helper rejects creation at the configured Storefront limit',format(
  'select zuta_subscription_test.check_capacity(%L)',zuta_subscription_test.id('vendor')));
reset role;
update public.storefronts set deleted_at=now() where id=zuta_subscription_test.id('store');
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('owner'),'role','authenticated')::text,true);
select zuta_subscription_test.check_capacity(zuta_subscription_test.id('vendor'));
select zuta_subscription_test.assert(not zuta_subscription_test.is_public(zuta_subscription_test.id('vendor')),
  'deleted Storefront does not publish publicly');

reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_subscription_test.id('other'),'role','authenticated')::text,true);
select zuta_subscription_test.assert((select count(*)=0 from public.vendor_subscriptions where vendor_id=zuta_subscription_test.id('vendor')),
  'another Vendor owner cannot read the first Vendor subscription');
select zuta_subscription_test.expect_error('another Vendor owner cannot resolve private entitlements',format(
  'select public.get_effective_vendor_entitlements(%L)',zuta_subscription_test.id('vendor')));

reset role;
rollback;
\echo 'RESULT: 0015 subscription, billing, entitlement, isolation, idempotency, and capacity regressions passed; transaction rolled back.'
