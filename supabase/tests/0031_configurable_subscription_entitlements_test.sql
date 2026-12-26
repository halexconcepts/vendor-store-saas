\set ON_ERROR_STOP on
begin;

create schema zuta_0031_test;
create table zuta_0031_test.ids(k text primary key,v uuid not null);
create function zuta_0031_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0031_test.ids where k=p_key
$$;
create function zuta_0031_test.put(p_key text,p_value uuid) returns uuid language plpgsql as $$
begin insert into zuta_0031_test.ids values(p_key,p_value) on conflict(k) do update set v=excluded.v; return p_value; end;
$$;
create function zuta_0031_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0031_test.expect_sqlstate(p_label text,p_sql text,p_expected text) returns void language plpgsql as $$
declare v_state text;
begin
  begin execute p_sql;
  exception when others then
    get stacked diagnostics v_state=returned_sqlstate;
    if v_state=p_expected then raise notice 'PASS: % (SQLSTATE %)',p_label,v_state; return; end if;
    raise exception 'FAIL: % (expected %, got %)',p_label,p_expected,v_state using errcode='P0001';
  end;
  raise exception 'FAIL: % (expected SQLSTATE %, no error occurred)',p_label,p_expected using errcode='P0001';
end;
$$;
grant usage on schema zuta_0031_test to anon,authenticated,service_role;
grant select on zuta_0031_test.ids to anon;
grant select,insert,update on zuta_0031_test.ids to authenticated,service_role;
grant execute on function zuta_0031_test.id(text),zuta_0031_test.put(text,uuid),
  zuta_0031_test.assert(boolean,text),zuta_0031_test.expect_sqlstate(text,text,text) to anon,authenticated,service_role;

do $$
declare
  v_admin uuid:=gen_random_uuid();
  v_owner uuid:=gen_random_uuid();
  v_other_owner uuid:=gen_random_uuid();
  v_member_one uuid:=gen_random_uuid();
  v_member_two uuid:=gen_random_uuid();
  v_vendor uuid:=gen_random_uuid();
  v_other_vendor uuid:=gen_random_uuid();
  v_storefront uuid:=gen_random_uuid();
  v_other_storefront uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_admin,'authenticated','authenticated','m31-admin-'||v_admin||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m31-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_other_owner,'authenticated','authenticated','m31-other-'||v_other_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member_one,'authenticated','authenticated','m31-member1-'||v_member_one||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member_two,'authenticated','authenticated','m31-member2-'||v_member_two||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status)
    values(v_vendor,v_owner,'0031 entitlement vendor','active'),(v_other_vendor,v_other_owner,'0031 complimentary vendor','active');
  update auth.users set raw_app_meta_data='{"provider":"email","platform_role":"super_admin"}'::jsonb where id=v_admin;
  update auth.users set raw_user_meta_data='{"platform_role":"super_admin"}'::jsonb where id=v_owner;
  insert into public.storefronts(id,vendor_id,slug,display_name,status)
    values(v_storefront,v_vendor,'m31-entitlement-store','0031 entitlement Store','draft'),
      (v_other_storefront,v_other_vendor,'m31-comp-store','0031 complimentary Store','draft');
  insert into zuta_0031_test.ids values
    ('admin',v_admin),('owner',v_owner),('other_owner',v_other_owner),('member_one',v_member_one),('member_two',v_member_two),
    ('vendor',v_vendor),('other_vendor',v_other_vendor),('storefront',v_storefront),('other_storefront',v_other_storefront);
end;
$$;

select zuta_0031_test.assert(
  not has_table_privilege('authenticated','public.subscription_plans','INSERT')
  and not has_table_privilege('authenticated','public.subscription_plans','UPDATE')
  and has_function_privilege('authenticated','public.admin_save_subscription_plan(text,uuid,text,text,text,boolean,bigint,bigint,integer,jsonb)','EXECUTE')
  and not has_function_privilege('anon','public.admin_save_subscription_plan(text,uuid,text,text,text,boolean,bigint,bigint,integer,jsonb)','EXECUTE'),
  'plans are RPC-managed by authenticated callers and never directly writable or anonymous');
select zuta_0031_test.assert(
  exists(select 1 from pg_index where indexrelid='public.storefronts_vendor_id_key'::regclass and indisunique
    and pg_get_expr(indpred,indrelid) like '%deleted_at IS NULL%'),
  'one active Storefront per Vendor remains installed');

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0031_test.put('plan',public.admin_save_subscription_plan(
  p_action=>'create',p_plan_key=>'m31-configurable-plan',p_name=>'0031 Configurable Plan',p_description=>'Rollback fixture',
  p_is_active=>true,p_monthly_amount_kobo=>12500,p_annual_amount_kobo=>125000,p_trial_days=>14,
  p_entitlements=>'{"catalogue":{"enabled":true,"limits":{"storefronts":1,"products":1}},
    "team":{"enabled":true,"limits":{"team_members":1}},"storage":{"enabled":true,"limits":{"storage_bytes":1024}}}'::jsonb));
select zuta_0031_test.assert(
  (select count(*)=2 from public.subscription_plan_prices where plan_id=zuta_0031_test.id('plan')
    and is_active and billing_interval in ('monthly','annual'))
  and (select trial_days=14 and is_active and archived_at is null from public.subscription_plans where id=zuta_0031_test.id('plan'))
  and (select count(*)=3 from public.subscription_plan_entitlements where plan_id=zuta_0031_test.id('plan')),
  'Super Admin creates an unseeded plan with monthly/annual prices, trial duration, feature flags, and limits');
select zuta_0031_test.assert(
  (select count(*)=1 from public.subscription_admin_audit where actor_user_id=zuta_0031_test.id('admin')
    and action='plan_create' and subject_id=zuta_0031_test.id('plan')),
  'plan creation records an actor-attributed audit event');

select zuta_0031_test.put('plan',public.admin_save_subscription_plan(
  p_action=>'update',p_plan_id=>zuta_0031_test.id('plan'),p_plan_key=>'m31-configurable-plan',p_name=>'0031 Edited Plan',
  p_description=>'Edited rollback fixture',p_is_active=>true,p_monthly_amount_kobo=>15000,p_annual_amount_kobo=>150000,
  p_trial_days=>7,p_entitlements=>'{"catalogue":{"enabled":true,"limits":{"storefronts":1,"products":2}},
    "team":{"enabled":true,"limits":{"team_members":1}},"storage":{"enabled":true,"limits":{"storage_bytes":2048}}}'::jsonb));
select zuta_0031_test.assert(
  (select name='0031 Edited Plan' and trial_days=7 from public.subscription_plans where id=zuta_0031_test.id('plan'))
  and (select amount_kobo=15000 from public.subscription_plan_prices where plan_id=zuta_0031_test.id('plan') and billing_interval='monthly')
  and (select limits->>'products'='2' from public.subscription_plan_entitlements
    where plan_id=zuta_0031_test.id('plan') and feature_key='catalogue')
  and (select count(*)=2 from public.subscription_admin_audit where subject_id=zuta_0031_test.id('plan')),
  'Super Admin edits plan prices and entitlements with before/after audit');

select zuta_0031_test.assert(
  (select count(*)=1 from public.subscription_plans where id=zuta_0031_test.id('plan')),
  'trusted Auth app_metadata grants the Super Admin plan read scope');
select public.admin_grant_vendor_subscription(
  zuta_0031_test.id('vendor'),zuta_0031_test.id('plan'),'trialing','Approved evaluation fixture');

select zuta_0031_test.assert(
  (select status='trialing' and trial_ends_at>now() and plan_id=zuta_0031_test.id('plan')
    from public.vendor_subscriptions where vendor_id=zuta_0031_test.id('vendor'))
  and exists(select 1 from public.subscription_history where vendor_id=zuta_0031_test.id('vendor')
    and actor_type='super_admin' and event_type='trial_granted'),
  'Super Admin trial uses the configured duration and preserves an attributed history record');
select zuta_0031_test.assert(
  exists(select 1 from public.vendor_subscriptions where vendor_id=zuta_0031_test.id('vendor')),
  'Super Admin RLS can inspect Vendor subscription state without Vendor membership');

select zuta_0031_test.put('override',public.admin_set_vendor_entitlement_override(
  p_action=>'grant',p_vendor_id=>zuta_0031_test.id('vendor'),p_feature_key=>'catalogue',p_is_enabled=>true,
  p_limits=>'{"products":3}'::jsonb,p_grant_type=>'temporary',p_reason=>'Rollback override fixture',
  p_ends_at=>now()+interval '1 day'));
select zuta_0031_test.assert(
  (select count(*)=1 from public.vendor_entitlement_overrides where id=zuta_0031_test.id('override')
    and created_by_user_id=zuta_0031_test.id('admin')),
  'Vendor-specific entitlement overrides are created by Super Admin with actor attribution');

select public.admin_set_global_entitlement('analytics',true,'{"analytics_reports":2}'::jsonb,now(),null);
select zuta_0031_test.assert(
  exists(select 1 from public.subscription_global_entitlement_controls where feature_key='analytics' and is_enabled)
  and exists(select 1 from public.subscription_admin_audit where action='global_entitlement_set'),
  'global feature controls are configurable and audited');

select zuta_0031_test.assert(
  has_table_privilege('authenticated','public.subscription_admin_audit','SELECT')
  and (select count(*)>=4 from public.subscription_admin_audit),
  'Super Admin can read the audit events generated by plan and entitlement RPCs');

select public.admin_set_vendor_entitlement_override('revoke',null,zuta_0031_test.id('override'));
select zuta_0031_test.assert(
  (select revoked_at is not null from public.vendor_entitlement_overrides where id=zuta_0031_test.id('override'))
  and exists(select 1 from public.subscription_admin_audit where action='vendor_override_revoke'
    and subject_id=zuta_0031_test.id('override')),
  'Vendor-specific overrides can be revoked without deleting their history');

select public.admin_save_subscription_plan('deactivate',zuta_0031_test.id('plan'));
set role anon;
select set_config('request.jwt.claims','{"role":"anon"}',true);
select zuta_0031_test.assert(not exists(select 1 from public.subscription_plans where id=zuta_0031_test.id('plan')),
  'inactive plans are hidden from anonymous plan selection');
reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('owner'),'role','authenticated')::text,true);
select zuta_0031_test.expect_sqlstate('Vendor users cannot manage platform plans',
  format('select public.admin_save_subscription_plan(''activate'',%L)',zuta_0031_test.id('plan')),'42501');
select zuta_0031_test.expect_sqlstate('Vendor users cannot grant trial access',format(
  'select public.admin_grant_vendor_subscription(%L,%L,''trialing'',''not authorized'')',
  zuta_0031_test.id('vendor'),zuta_0031_test.id('plan')),'42501');
select zuta_0031_test.assert(
  (select status='trialing' from public.vendor_subscriptions where vendor_id=zuta_0031_test.id('vendor')),
  'user_metadata and Vendor ownership do not grant Super Admin RPC access or alter subscription state');
select zuta_0031_test.assert(
  public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor')) #>> '{limits,storefronts}'='1'
  and public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor')) #>> '{limits,products}'='2'
  and public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor')) #>> '{limits,team_members}'='1'
  and public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor')) #>> '{limits,storage_bytes}'='2048',
  'Vendor-side resolver returns configured trial plan limits while retaining the one-Storefront fallback');

reset role;
set role service_role;
update public.vendor_subscriptions set trial_ends_at=now()-interval '1 second'
  where vendor_id=zuta_0031_test.id('vendor');
reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('owner'),'role','authenticated')::text,true);
select zuta_0031_test.assert(
  public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor'))->>'subscription_status'='expired'
  and not (public.get_effective_vendor_entitlements(zuta_0031_test.id('vendor'))->'limits' ? 'products'),
  'expired trial access no longer returns plan features or plan-specific limits');

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select public.admin_save_subscription_plan('activate',zuta_0031_test.id('plan'));
select public.admin_grant_vendor_subscription(
  zuta_0031_test.id('other_vendor'),zuta_0031_test.id('plan'),'complimentary','Approved complimentary fixture',now()+interval '30 days');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('other_owner'),'role','authenticated')::text,true);
select zuta_0031_test.assert(
  (select status='complimentary' and expires_at>now() and plan_id=zuta_0031_test.id('plan')
    from public.vendor_subscriptions where vendor_id=zuta_0031_test.id('other_vendor'))
  and public.get_effective_vendor_entitlements(zuta_0031_test.id('other_vendor')) #>> '{limits,storage_bytes}'='2048'
  and public.get_effective_vendor_entitlements(zuta_0031_test.id('other_vendor')) #>> '{features,analytics}'='true',
  'complimentary subscription access is time-bounded and resolves the configured plan entitlements');

set role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into public.vendor_members(vendor_id,user_id,role,status)
  values(zuta_0031_test.id('other_vendor'),zuta_0031_test.id('member_one'),'staff','invited');
select zuta_0031_test.expect_sqlstate('configured team member limit blocks a second invited seat',format(
  'insert into public.vendor_members(vendor_id,user_id,role,status) values (%L,%L,''staff'',''invited'')',
  zuta_0031_test.id('other_vendor'),zuta_0031_test.id('member_two')),'23514');
insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency)
  values(zuta_0031_test.id('other_vendor'),zuta_0031_test.id('other_storefront'),
    '0031 first limited product','m31-first-limited-product','simple','draft','public','NGN');
insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency)
  values(zuta_0031_test.id('other_vendor'),zuta_0031_test.id('other_storefront'),
    '0031 second allowed product','m31-second-allowed-product','simple','draft','public','NGN');
select zuta_0031_test.expect_sqlstate('configured product limit blocks a third product',format(
  'insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency) '
  'values (%L,%L,'
  '''0031 third limited product'',''m31-third-limited-product'',''simple'',''draft'',''public'',''NGN'')',
  zuta_0031_test.id('other_vendor'),zuta_0031_test.id('other_storefront')),'23514');
select zuta_0031_test.put('reservation',public.reserve_vendor_storage_upload(
  zuta_0031_test.id('other_vendor'),gen_random_uuid(),'vendors/m31/object-one',1500));
select zuta_0031_test.assert(public.complete_vendor_storage_upload(zuta_0031_test.id('reservation'),1000)
  and public.complete_vendor_storage_upload(zuta_0031_test.id('reservation'),1000),
  'service-only storage reservation completion records actual bytes idempotently');
select zuta_0031_test.expect_sqlstate('server-side storage reservation includes committed usage',format(
  'select public.reserve_vendor_storage_upload(%L,%L,''vendors/m31/object-two'',1049)',
  zuta_0031_test.id('other_vendor'),gen_random_uuid()),'23514');
select zuta_0031_test.assert(
  not has_function_privilege('authenticated','public.reserve_vendor_storage_upload(uuid,uuid,text,bigint)','EXECUTE')
  and not has_table_privilege('authenticated','public.vendor_storage_objects','SELECT')
  and (select count(*)=1 from public.vendor_storage_objects where vendor_id=zuta_0031_test.id('other_vendor')
    and size_bytes=1000),
  'storage quota ledger is hidden from clients and its reservation RPC is service-role-only');

update public.vendor_subscriptions set expires_at=now()-interval '1 second'
  where vendor_id=zuta_0031_test.id('other_vendor');
reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('other_owner'),'role','authenticated')::text,true);
select zuta_0031_test.assert(
  public.get_effective_vendor_entitlements(zuta_0031_test.id('other_vendor'))->>'subscription_status'='expired'
  and not (public.get_effective_vendor_entitlements(zuta_0031_test.id('other_vendor'))->'limits' ? 'products'),
  'expired complimentary access no longer returns plan features or plan-specific limits');

reset role;
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select public.admin_save_subscription_plan('deactivate',zuta_0031_test.id('plan'));
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('owner'),'role','authenticated')::text,true);
select zuta_0031_test.expect_sqlstate('deactivated plan cannot start a Paystack subscription attempt',format(
  'select public.create_subscription_payment_attempt(%L,%L,%L,''zuta_m31_deactivated'')',
  zuta_0031_test.id('vendor'),(select id from public.subscription_plan_prices
    where plan_id=zuta_0031_test.id('plan') and billing_interval='monthly'),gen_random_uuid()),'23514');

select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0031_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select public.admin_save_subscription_plan('archive',zuta_0031_test.id('plan'));
select zuta_0031_test.assert(
  (select archived_at is not null and not is_active from public.subscription_plans where id=zuta_0031_test.id('plan'))
  and exists(select 1 from public.subscription_plan_prices where plan_id=zuta_0031_test.id('plan'))
  and exists(select 1 from public.subscription_history where vendor_id=zuta_0031_test.id('vendor') and event_type='trial_granted'),
  'archiving deactivates plan selection while preserving price and subscription history rows');

reset role;
rollback;
\echo 'RESULT: Migration 0031 configurable plans, Super Admin access, trials, complimentary access, overrides, quota enforcement and preservation checks passed; transaction rolled back.'
