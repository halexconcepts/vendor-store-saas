\set ON_ERROR_STOP on
begin;

create schema zuta_0021_test;
create table zuta_0021_test.ids(k text primary key, v uuid not null);
create function zuta_0021_test.id(p_key text) returns uuid
language sql stable as $$ select v from zuta_0021_test.ids where k = p_key $$;
create function zuta_0021_test.assert(p_ok boolean, p_label text) returns void
language plpgsql as $$
begin
  if p_ok then raise notice 'PASS: %', p_label;
  else raise exception 'FAIL: %', p_label using errcode = 'P0001'; end if;
end;
$$;
create function zuta_0021_test.expect_sqlstate(p_label text, p_sql text, p_expected text) returns void
language plpgsql as $$
declare v_state text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_state = returned_sqlstate;
    if v_state = p_expected then
      raise notice 'PASS: % (SQLSTATE %)', p_label, v_state;
      return;
    end if;
    raise exception 'FAIL: % (expected SQLSTATE %, received %)', p_label, p_expected, v_state using errcode = 'P0001';
  end;
  raise exception 'FAIL: % (expected SQLSTATE %, no error occurred)', p_label, p_expected using errcode = 'P0001';
end;
$$;
grant usage on schema zuta_0021_test to authenticated;
grant select on zuta_0021_test.ids to authenticated;
grant execute on function zuta_0021_test.id(text), zuta_0021_test.assert(boolean, text),
  zuta_0021_test.expect_sqlstate(text, text, text) to authenticated;

select zuta_0021_test.assert(
  exists(select 1 from pg_index where indexrelid = 'public.storefronts_vendor_id_key'::regclass
    and indisunique and indisvalid and pg_get_expr(indpred, indrelid) like '%deleted_at IS NULL%'),
  'the one-active-Storefront-per-Vendor constraint remains enforced');
select zuta_0021_test.assert(
  position('FOR UPDATE' in upper(pg_get_functiondef('app_private.assert_vendor_storefront_capacity(uuid)'::regprocedure))) > 0
  and position('assert_vendor_storefront_capacity' in pg_get_functiondef('public.create_storefront(uuid,text,text)'::regprocedure)) > 0
  and position('assert_vendor_storefront_capacity' in pg_get_functiondef('public.create_vendor_account(text,text,text,text,text)'::regprocedure)) > 0,
  'replacement and onboarding creation paths use the Vendor-row-locked capacity check');
select zuta_0021_test.assert(
  not has_function_privilege('anon', 'public.create_storefront(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.create_vendor_account(text,text,text,text,text)', 'EXECUTE'),
  'Storefront creation remains unavailable to anonymous users');

do $$
declare
  v_existing_owner uuid := gen_random_uuid();
  v_new_owner uuid := gen_random_uuid();
  v_other_owner uuid := gen_random_uuid();
  v_plan_owner uuid := gen_random_uuid();
  v_override_owner uuid := gen_random_uuid();
  v_zero_owner uuid := gen_random_uuid();
  v_existing_vendor uuid := gen_random_uuid();
  v_plan_vendor uuid := gen_random_uuid();
  v_override_vendor uuid := gen_random_uuid();
  v_zero_vendor uuid := gen_random_uuid();
  v_plan uuid := gen_random_uuid();
  v_plan_price uuid := gen_random_uuid();
begin
  insert into auth.users(instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  values
    ('00000000-0000-0000-0000-000000000000', v_existing_owner, 'authenticated', 'authenticated', 'ent-existing-'||v_existing_owner||'@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_new_owner, 'authenticated', 'authenticated', 'ent-new-'||v_new_owner||'@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_other_owner, 'authenticated', 'authenticated', 'ent-other-'||v_other_owner||'@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_plan_owner, 'authenticated', 'authenticated', 'ent-plan-'||v_plan_owner||'@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_override_owner, 'authenticated', 'authenticated', 'ent-override-'||v_override_owner||'@example.test', '', now(), '{}', '{}', now(), now()),
    ('00000000-0000-0000-0000-000000000000', v_zero_owner, 'authenticated', 'authenticated', 'ent-zero-'||v_zero_owner||'@example.test', '', now(), '{}', '{}', now(), now());

  insert into public.vendors(id, owner_user_id, business_name, status)
  values
    (v_existing_vendor, v_existing_owner, '0021 Existing Vendor', 'active'),
    (v_plan_vendor, v_plan_owner, '0021 Plan Vendor', 'active'),
    (v_override_vendor, v_override_owner, '0021 Override Vendor', 'active'),
    (v_zero_vendor, v_zero_owner, '0021 Zero Vendor', 'active');

  insert into public.subscription_plans(id, plan_key, name, is_active)
  values(v_plan, '0021-configured-plan', '0021 Configured Plan', true);
  insert into public.subscription_plan_entitlements(plan_id, feature_key, is_enabled, limits)
  values(v_plan, 'storefronts', true, '{"storefronts":2}'::jsonb);
  insert into public.subscription_plan_prices(id, plan_id, billing_interval, amount_kobo, is_active)
  values(v_plan_price, v_plan, 'monthly', 0, true);
  update public.vendor_subscriptions set status = 'active', plan_id = v_plan, billing_interval = 'monthly',
    current_period_started_at = now(), next_renewal_at = now() + interval '1 month' where vendor_id in (v_plan_vendor, v_override_vendor);

  insert into public.vendor_entitlement_overrides(vendor_id, feature_key, limits, grant_type, reason, created_by_user_id)
  values
    (v_override_vendor, 'storefronts', '{"storefronts":3}'::jsonb, 'custom', '0021 precedence test', v_override_owner),
    (v_zero_vendor, 'storefronts', '{"storefronts":0}'::jsonb, 'custom', '0021 explicit zero test', v_zero_owner);

  insert into zuta_0021_test.ids(k, v)
  values
    ('existing_owner', v_existing_owner), ('new_owner', v_new_owner), ('other_owner', v_other_owner),
    ('plan_owner', v_plan_owner), ('override_owner', v_override_owner), ('zero_owner', v_zero_owner),
    ('existing_vendor', v_existing_vendor), ('plan_vendor', v_plan_vendor),
    ('override_vendor', v_override_vendor), ('zero_vendor', v_zero_vendor), ('plan', v_plan);
end;
$$;

set role authenticated;
select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('existing_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  public.get_effective_vendor_entitlements(zuta_0021_test.id('existing_vendor')) #>> '{limits,storefronts}' = '1',
  'an existing Vendor without a configured Storefront limit resolves to the default of one');
select zuta_0021_test.assert(
  (public.create_storefront(zuta_0021_test.id('existing_vendor'), 'Existing Vendor Store', 'm21-existing-vendor')->>'status') = 'draft',
  'an existing Vendor without a configured limit can create its first Storefront');
select zuta_0021_test.expect_sqlstate('a second active Storefront is denied at default limit one', format(
  'select public.create_storefront(%L, ''Second Existing Store'', ''m21-existing-vendor-two'')', zuta_0021_test.id('existing_vendor')), '23514');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('plan_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  public.get_effective_vendor_entitlements(zuta_0021_test.id('plan_vendor')) #>> '{limits,storefronts}' = '2',
  'a configured subscription plan limit takes precedence over the platform fallback');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('override_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  public.get_effective_vendor_entitlements(zuta_0021_test.id('override_vendor')) #>> '{limits,storefronts}' = '3',
  'an explicit Vendor override takes precedence over the configured plan limit');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('zero_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  public.get_effective_vendor_entitlements(zuta_0021_test.id('zero_vendor')) #>> '{limits,storefronts}' = '0',
  'an explicit zero override is preserved instead of receiving the fallback');
select zuta_0021_test.expect_sqlstate('explicit zero blocks Storefront creation', format(
  'select public.create_storefront(%L, ''Zero Limit Store'', ''m21-zero-limit'')', zuta_0021_test.id('zero_vendor')), '23514');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('existing_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  (public.delete_storefront(zuta_0021_test.id('existing_vendor'),
    (select id from public.storefronts where vendor_id = zuta_0021_test.id('existing_vendor') and deleted_at is null))->>'archived') = 'false',
  'a Storefront with no protected history is permanently deleted');
select zuta_0021_test.assert(
  (public.create_storefront(zuta_0021_test.id('existing_vendor'), 'Replacement Store', 'm21-existing-replacement')->>'status') = 'draft',
  'a Vendor can create a replacement after safe permanent deletion');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('other_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.expect_sqlstate('an unauthorized user cannot create for another Vendor', format(
  'select public.create_storefront(%L, ''Unauthorized Store'', ''m21-unauthorized'')', zuta_0021_test.id('existing_vendor')), '42501');

select set_config('request.jwt.claims', jsonb_build_object('sub', zuta_0021_test.id('new_owner'), 'role', 'authenticated')::text, true);
select zuta_0021_test.assert(
  (public.create_vendor_account('0021 Newly Registered', 'Other', '+2348012345678', 'New Vendor Store', 'm21-new-vendor')->>'storefront_id') is not null,
  'a newly registered Vendor receives the default and creates its initial Storefront through onboarding');
select zuta_0021_test.assert(
  (select status = 'legacy' and plan_id is null from public.vendor_subscriptions
    where vendor_id = (select id from public.vendors where owner_user_id = zuta_0021_test.id('new_owner')))
  and public.get_effective_vendor_entitlements((select id from public.vendors where owner_user_id = zuta_0021_test.id('new_owner'))) #>> '{limits,storefronts}' = '1',
  'new Vendor subscription trigger and effective entitlement both retain legacy status and platform default');

reset role;
rollback;
\echo 'RESULT: Migration 0021 platform Storefront default, precedence, onboarding, capacity, authorization, and replacement assertions passed; transaction rolled back.'
