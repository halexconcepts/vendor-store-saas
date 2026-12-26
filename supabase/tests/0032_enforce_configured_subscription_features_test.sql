\set ON_ERROR_STOP on
begin;
create schema zuta_0032_test;
create table zuta_0032_test.ids(k text primary key,v uuid not null);
create function zuta_0032_test.id(p_key text) returns uuid language sql stable as $$
  select v from zuta_0032_test.ids where k=p_key
$$;
create function zuta_0032_test.put(p_key text,p_value uuid) returns uuid language plpgsql as $$
begin insert into zuta_0032_test.ids values(p_key,p_value) on conflict(k) do update set v=excluded.v; return p_value; end;
$$;
create function zuta_0032_test.assert(p_ok boolean,p_label text) returns void language plpgsql as $$
begin if p_ok then raise notice 'PASS: %',p_label; else raise exception 'FAIL: %',p_label using errcode='P0001'; end if; end;
$$;
create function zuta_0032_test.expect_sqlstate(p_label text,p_sql text,p_expected text) returns void language plpgsql as $$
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
grant usage on schema zuta_0032_test to service_role;
grant select,insert,update on zuta_0032_test.ids to service_role;
grant execute on function zuta_0032_test.id(text),zuta_0032_test.put(text,uuid),
  zuta_0032_test.assert(boolean,text),zuta_0032_test.expect_sqlstate(text,text,text) to service_role;

do $$
declare
  v_owner uuid:=gen_random_uuid();
  v_member uuid:=gen_random_uuid();
  v_vendor uuid:=gen_random_uuid();
  v_storefront uuid:=gen_random_uuid();
  v_plan uuid:=gen_random_uuid();
  v_price uuid:=gen_random_uuid();
begin
  insert into auth.users(instance_id,id,aud,role,email,encrypted_password,email_confirmed_at,
    raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
  values
    ('00000000-0000-0000-0000-000000000000',v_owner,'authenticated','authenticated','m32-owner-'||v_owner||'@example.test','',now(),'{}','{}',now(),now()),
    ('00000000-0000-0000-0000-000000000000',v_member,'authenticated','authenticated','m32-member-'||v_member||'@example.test','',now(),'{}','{}',now(),now());
  insert into public.vendors(id,owner_user_id,business_name,status)
    values(v_vendor,v_owner,'0032 feature vendor','active');
  insert into public.storefronts(id,vendor_id,slug,display_name,status)
    values(v_storefront,v_vendor,'m32-feature-store','0032 feature Store','draft');
  insert into public.subscription_plans(id,plan_key,name,is_active)
    values(v_plan,'m32-feature-plan','0032 Feature Plan',true);
  insert into public.subscription_plan_prices(id,plan_id,billing_interval,amount_kobo,is_active)
    values(v_price,v_plan,'monthly',12345,true);
  insert into public.subscription_plan_entitlements(plan_id,feature_key,is_enabled,limits)
    values(v_plan,'catalogue',false,'{"products":10}'),(v_plan,'team',false,'{"team_members":4}'),
      (v_plan,'storage',false,'{"storage_bytes":4096}');
  update public.vendor_subscriptions set status='active',plan_id=v_plan,billing_interval='monthly',
    current_period_started_at=now(),next_renewal_at=now()+interval '1 month' where vendor_id=v_vendor;
  insert into zuta_0032_test.ids values('owner',v_owner),('member',v_member),('vendor',v_vendor),
    ('storefront',v_storefront),('plan',v_plan);
end;
$$;

set role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select zuta_0032_test.expect_sqlstate('explicitly disabled catalogue feature blocks direct product insert',format(
  'insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency) '
  'values (%L,%L,''0032 blocked product'',''m32-blocked-product'',''simple'',''draft'',''public'',''NGN'')',
  zuta_0032_test.id('vendor'),zuta_0032_test.id('storefront')),'23514');
select zuta_0032_test.expect_sqlstate('explicitly disabled team feature blocks member invitation',format(
  'insert into public.vendor_members(vendor_id,user_id,role,status) values (%L,%L,''staff'',''invited'')',
  zuta_0032_test.id('vendor'),zuta_0032_test.id('member')),'23514');
select zuta_0032_test.expect_sqlstate('explicitly disabled storage feature blocks service upload reservation',format(
  'select public.reserve_vendor_storage_upload(%L,%L,''vendors/m32/blocked'',100)',
  zuta_0032_test.id('vendor'),gen_random_uuid()),'23514');

update public.subscription_plan_entitlements set is_enabled=true where plan_id=zuta_0032_test.id('plan');
insert into public.products(vendor_id,storefront_id,name,slug,product_type,status,visibility,currency)
  values(zuta_0032_test.id('vendor'),zuta_0032_test.id('storefront'),
    '0032 allowed product','m32-allowed-product','simple','draft','public','NGN');
insert into public.vendor_members(vendor_id,user_id,role,status)
  values(zuta_0032_test.id('vendor'),zuta_0032_test.id('member'),'staff','invited');
select zuta_0032_test.put('reservation',public.reserve_vendor_storage_upload(
  zuta_0032_test.id('vendor'),gen_random_uuid(),'vendors/m32/allowed',100));
select zuta_0032_test.assert(
  public.complete_vendor_storage_upload(zuta_0032_test.id('reservation'),100)
  and exists(select 1 from public.products where vendor_id=zuta_0032_test.id('vendor') and slug='m32-allowed-product')
  and exists(select 1 from public.vendor_members where vendor_id=zuta_0032_test.id('vendor')
    and user_id=zuta_0032_test.id('member') and status='invited'),
  'explicitly enabled catalogue, team, and storage features permit writes within configured limits');

select zuta_0032_test.assert(
  exists(select 1 from pg_index where indexrelid='public.storefronts_vendor_id_key'::regclass and indisunique
    and pg_get_expr(indpred,indrelid) like '%deleted_at IS NULL%'),
  'feature enforcement does not change the one-active-Storefront constraint');
reset role;
rollback;
\echo 'RESULT: Migration 0032 server-side disabled-feature and enabled-feature regressions passed; transaction rolled back.'
