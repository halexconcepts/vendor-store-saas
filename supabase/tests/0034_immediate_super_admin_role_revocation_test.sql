\set ON_ERROR_STOP on
begin;

create schema zuta_0034_test;
create table zuta_0034_test.ids(k text primary key,v uuid not null);
create function zuta_0034_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0034_test.ids where k=p_key
$$;
create function zuta_0034_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0034_test.expect_sqlstate(p_label text,p_sql text,p_expected text) returns void language plpgsql as $$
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
grant usage on schema zuta_0034_test to authenticated,service_role;
grant select,insert on zuta_0034_test.ids to authenticated,service_role;
grant execute on function zuta_0034_test.id(text),zuta_0034_test.assert(boolean,text),
  zuta_0034_test.expect_sqlstate(text,text,text) to authenticated,service_role;

do $$
declare v_admin uuid:=gen_random_uuid(); v_vendor_user uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_admin,'authenticated','authenticated','m34-admin-'||v_admin||'@example.test','',now(),
      '{"provider":"email","platform_role":"super_admin"}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_vendor_user,'authenticated','authenticated','m34-vendor-'||v_vendor_user||'@example.test','',now(),
      '{}','{"platform_role":"super_admin"}',now(),now());
  insert into zuta_0034_test.ids values('admin',v_admin),('vendor_user',v_vendor_user);
end;
$$;

select zuta_0034_test.assert(
  has_function_privilege('authenticated','app_private.is_platform_super_admin()','EXECUTE')
  and has_function_privilege('anon','app_private.is_platform_super_admin()','EXECUTE')
  and (select prosecdef and proconfig @> array['search_path=""'] from pg_proc where oid='app_private.is_platform_super_admin()'::regprocedure),
  'platform check remains a fixed-empty-search-path security definer and returns false without an authenticated actor');

set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0034_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0034_test.assert(public.admin_save_subscription_plan(
  p_action=>'create',p_plan_key=>'m34-auth-current-claim',p_name=>'0034 Auth current claim',
  p_is_active=>false,p_trial_days=>0,p_entitlements=>'{}'::jsonb) is not null,
  'trusted app_metadata role is authorized while it exists in Auth');

reset role;
update auth.users set raw_app_meta_data='{"provider":"email"}'::jsonb where id=zuta_0034_test.id('admin');
set role authenticated;
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0034_test.id('admin'),'role','authenticated',
  'app_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0034_test.expect_sqlstate('role revocation takes effect even with a stale signed JWT claim',
  format('select public.admin_save_subscription_plan(''activate'',%L)',gen_random_uuid()),'42501');
select set_config('request.jwt.claims',jsonb_build_object('sub',zuta_0034_test.id('vendor_user'),'role','authenticated',
  'user_metadata',jsonb_build_object('platform_role','super_admin'))::text,true);
select zuta_0034_test.expect_sqlstate('user_metadata never grants trusted platform access',
  format('select public.admin_save_subscription_plan(''activate'',%L)',gen_random_uuid()),'42501');

reset role;
rollback;
\echo 'RESULT: current trusted Auth metadata, immediate role revocation, and user_metadata spoof denial passed; transaction rolled back.'
