\set ON_ERROR_STOP on
begin;

create schema zuta_0033_test;
create table zuta_0033_test.ids(k text primary key,v uuid not null);
create function zuta_0033_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0033_test.ids where k=p_key
$$;
create function zuta_0033_test.put(p_key text,p_value uuid) returns uuid language plpgsql as $$
begin insert into zuta_0033_test.ids values(p_key,p_value) on conflict(k) do update set v=excluded.v; return p_value; end;
$$;
create function zuta_0033_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0033_test.expect_sqlstate(p_label text,p_sql text,p_expected text) returns void language plpgsql as $$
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
grant usage on schema zuta_0033_test to anon,authenticated,service_role;
grant select on zuta_0033_test.ids to anon;
grant select,insert,update on zuta_0033_test.ids to authenticated,service_role;
grant execute on function zuta_0033_test.id(text),zuta_0033_test.put(text,uuid),
  zuta_0033_test.assert(boolean,text),zuta_0033_test.expect_sqlstate(text,text,text) to anon,authenticated,service_role;

do $$
declare v_admin uuid:=gen_random_uuid(); v_second uuid:=gen_random_uuid(); v_vendor_user uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_admin,'authenticated','authenticated','m33-admin-'||v_admin||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_second,'authenticated','authenticated','m33-second-'||v_second||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_vendor_user,'authenticated','authenticated','m33-vendor-'||v_vendor_user||'@example.test','',now(),'{}','{"platform_role":"super_admin"}',now(),now());
  insert into zuta_0033_test.ids values('admin',v_admin),('second',v_second),('vendor_user',v_vendor_user);
end
$$;

select (
  not exists (select 1 from public.platform_admin_bootstrap)
  and not exists (
    select 1 from auth.users
    where raw_app_meta_data->>'platform_role'='super_admin'
  )
) as clean_bootstrap_state \gset
create table zuta_0033_test.before_state as
select
  (select count(*) from public.platform_admin_bootstrap) as bootstrap_rows,
  (select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb) from public.platform_admin_bootstrap b) as bootstrap_rows_json;
grant select on zuta_0033_test.before_state to service_role;

select zuta_0033_test.assert(
  (select relrowsecurity from pg_class where oid='public.platform_admin_bootstrap'::regclass)
  and not has_table_privilege('authenticated','public.platform_admin_bootstrap','SELECT')
  and not has_table_privilege('authenticated','public.platform_admin_bootstrap','INSERT')
  and has_function_privilege('service_role','public.reserve_platform_admin_bootstrap(uuid)','EXECUTE')
  and not has_function_privilege('authenticated','public.reserve_platform_admin_bootstrap(uuid)','EXECUTE')
  and has_function_privilege('service_role','public.complete_platform_admin_bootstrap(uuid)','EXECUTE')
  and not has_function_privilege('anon','public.complete_platform_admin_bootstrap(uuid)','EXECUTE'),
  'bootstrap reservation is RLS-protected and RPC execution is service-role-only');

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0033_test.id('vendor_user'),'role','authenticated',
  'user_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0033_test.expect_sqlstate('ordinary Vendor and user_metadata cannot reserve first-admin bootstrap',format(
  'select public.reserve_platform_admin_bootstrap(%L)',zuta_0033_test.id('vendor_user')),'42501');
select zuta_0033_test.expect_sqlstate('ordinary Vendor cannot finalize first-admin bootstrap',format(
  'select public.complete_platform_admin_bootstrap(%L)',zuta_0033_test.id('vendor_user')),'42501');
select zuta_0033_test.assert(not has_table_privilege('authenticated','public.platform_admin_bootstrap','SELECT'),
  'user_metadata platform role receives no bootstrap table access');

set role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
\if :clean_bootstrap_state
select zuta_0033_test.assert(public.reserve_platform_admin_bootstrap(zuta_0033_test.id('admin')),
  'trusted operator reserves one existing Auth user for first-admin bootstrap');
select zuta_0033_test.assert(public.reserve_platform_admin_bootstrap(zuta_0033_test.id('admin')),
  'a pending bootstrap can be safely retried only for its reserved target');
select zuta_0033_test.expect_sqlstate('a concurrent/different target cannot reserve a second first admin',format(
  'select public.reserve_platform_admin_bootstrap(%L)',zuta_0033_test.id('second')),'23514');
select zuta_0033_test.expect_sqlstate('unconfirmed Auth role cannot complete bootstrap',format(
  'select public.complete_platform_admin_bootstrap(%L)',zuta_0033_test.id('admin')),'23514');
\else
select zuta_0033_test.expect_sqlstate('existing bootstrap or trusted Super Admin state refuses a new reservation',format(
  'select public.reserve_platform_admin_bootstrap(%L)',zuta_0033_test.id('admin')),'23514');
select zuta_0033_test.expect_sqlstate('existing bootstrap state rejects finalizing an unrelated test user',format(
  'select public.complete_platform_admin_bootstrap(%L)',zuta_0033_test.id('admin')),'42501');
select zuta_0033_test.assert(
  (select count(*) from public.platform_admin_bootstrap) = (select bootstrap_rows from zuta_0033_test.before_state)
  and (select coalesce(jsonb_agg(to_jsonb(b) order by b.started_at, b.target_user_id), '[]'::jsonb)
       from public.platform_admin_bootstrap b)
      = (select bootstrap_rows_json from zuta_0033_test.before_state),
  'existing first-admin bootstrap state was preserved unchanged');
\endif
reset role;
update auth.users set raw_app_meta_data='{"provider":"email","platform_role":"super_admin"}'::jsonb
  where id=zuta_0033_test.id('admin');
set role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
\if :clean_bootstrap_state
select zuta_0033_test.assert(public.complete_platform_admin_bootstrap(zuta_0033_test.id('admin')),
  'bootstrap finalization requires the target trusted app_metadata claim');
select zuta_0033_test.expect_sqlstate('completed one-time bootstrap cannot nominate another first admin',format(
  'select public.reserve_platform_admin_bootstrap(%L)',zuta_0033_test.id('second')),'23514');
\else
select zuta_0033_test.expect_sqlstate('trusted metadata cannot bypass the existing bootstrap reservation',format(
  'select public.complete_platform_admin_bootstrap(%L)',zuta_0033_test.id('admin')),'42501');
select zuta_0033_test.assert(
  (select count(*) from public.platform_admin_bootstrap) = (select bootstrap_rows from zuta_0033_test.before_state)
  and (select coalesce(jsonb_agg(to_jsonb(b) order by b.started_at, b.target_user_id), '[]'::jsonb)
       from public.platform_admin_bootstrap b)
      = (select bootstrap_rows_json from zuta_0033_test.before_state),
  'failed bootstrap calls left the existing reservation unchanged');
\endif

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0033_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0033_test.assert(public.admin_save_subscription_plan(
  p_action=>'create',p_plan_key=>'m33-bootstrap-auth-check',p_name=>'0033 Authorization fixture',
  p_is_active=>false,p_trial_days=>0,p_entitlements=>'{}'::jsonb) is not null,
  'the signed trusted app_metadata claim authorizes plan administration');
reset role;
update auth.users set raw_app_meta_data='{"provider":"email"}'::jsonb where id=zuta_0033_test.id('admin');
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0033_test.id('admin'),'role','authenticated',
  'user_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0033_test.expect_sqlstate('revoked trusted claim and user_metadata cannot call plan administration',format(
  'select public.admin_save_subscription_plan(''activate'',%L)',gen_random_uuid()),'42501');

reset role;
rollback;
\echo 'RESULT: first Super Admin bootstrap, ordinary-user denial, trusted authorization/revocation, and concurrency guard passed; transaction rolled back.'
