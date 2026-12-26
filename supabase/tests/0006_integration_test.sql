-- ============================================================================
-- Zuta - SQL-only integration tests for migration 0006
-- ============================================================================
-- Scope:
--   * Static schema, constraint, function and EXECUTE grant checks
--   * create_vendor_account happy path, validation, atomicity and slug race
--   * Nigerian phone normalization matrix and stored values
--   * is_slug_available as anon and authenticated
--   * change_storefront_slug, including old-slug reservation and errors
--   * publish_storefront / unpublish_storefront state machine and visibility
--   * Owner / staff / admin permission behaviour
--   * Tenant RLS isolation and direct authenticated / anon write denial
--   * Light regressions for migrations 0001-0005
--
-- Safety:
--   * Entire script runs inside a single transaction and ends with ROLLBACK.
--   * All fixtures use the prefix zuta_it_ / zuta-it / zuta.it.0006.
--   * Migrations and non-test rows are never modified.
--   * Test auth users are inserted into auth.users only for local FK
--     satisfaction; profile rows are created by the existing auth trigger.
--
-- How to run (local Supabase; ROLLBACK guarantees no committed test data):
--   docker exec -i supabase_db_vendor-store-saas \
--     psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
--     -f - < supabase/tests/0006_integration_test.sql
--
-- Expected: many NOTICE "PASS: ..." lines and final
--   "RESULT: all 0006 integration tests passed; transaction rolled back."
-- Any failure raises "FAIL: ...", aborts the transaction, commits nothing.
-- ============================================================================

\set ON_ERROR_STOP on

begin;

-- ---------------------------------------------------------------------------
-- Section 0: helpers (inside transaction -> removed on ROLLBACK)
-- ---------------------------------------------------------------------------
drop schema if exists zuta_it cascade;
create schema zuta_it;

create table zuta_it.ids (
  k text primary key,
  v uuid not null
);

create table zuta_it.results (
  k text primary key,
  v jsonb not null
);

create function zuta_it.id(p_k text)
returns uuid
language sql
stable
as $$
  select v from zuta_it.ids where k = p_k
$$;

create function zuta_it.storefront_slug(p_storefront_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select s.slug from public.storefronts s where s.id = p_storefront_id
$$;

create function zuta_it.set_id(p_k text, p_v uuid)
returns void
language plpgsql
as $$
begin
  insert into zuta_it.ids (k, v) values (p_k, p_v)
  on conflict (k) do update set v = excluded.v;
end;
$$;

create function zuta_it.set_result(p_k text, p_v jsonb)
returns void
language plpgsql
as $$
begin
  insert into zuta_it.results (k, v) values (p_k, p_v)
  on conflict (k) do update set v = excluded.v;
end;
$$;

create function zuta_it.result(p_k text)
returns jsonb
language sql
stable
as $$
  select v from zuta_it.results where k = p_k
$$;

create function zuta_it.assert(p_ok boolean, p_label text)
returns void
language plpgsql
as $$
begin
  if p_ok then
    raise notice 'PASS: %', p_label;
  else
    raise exception 'FAIL: %', p_label using errcode = 'P0001';
  end if;
end;
$$;

create function zuta_it.assert_eq(p_expected bigint, p_actual bigint, p_label text)
returns void
language plpgsql
as $$
begin
  if p_expected is not distinct from p_actual then
    raise notice 'PASS: % (expected %, got %)', p_label, p_expected, p_actual;
  else
    raise exception 'FAIL: % - expected %, got %', p_label, p_expected, p_actual
      using errcode = 'P0001';
  end if;
end;
$$;

create function zuta_it.assert_text_eq(p_expected text, p_actual text, p_label text)
returns void
language plpgsql
as $$
begin
  if p_expected is not distinct from p_actual then
    raise notice 'PASS: % (expected %, got %)', p_label, p_expected, p_actual;
  else
    raise exception 'FAIL: % - expected %, got %', p_label, p_expected, p_actual
      using errcode = 'P0001';
  end if;
end;
$$;

-- Runs p_sql as the CURRENT role; expects any error.
create function zuta_it.expect_error(p_label text, p_sql text)
returns void
language plpgsql
as $$
begin
  execute p_sql;
  raise exception 'FAIL: % - expected an error, but the statement succeeded',
    p_label using errcode = 'P0001';
exception
  when raise_exception then
    if sqlerrm like 'FAIL: %' then
      raise;
    end if;
    raise notice 'PASS: % (%)', p_label, sqlerrm;
  when others then
    raise notice 'PASS: % (%)', p_label, sqlerrm;
end;
$$;

-- Runs p_sql as the CURRENT role; expects an exact SQLSTATE and optional message.
create function zuta_it.expect_error_code(
  p_label text,
  p_sql text,
  p_code text,
  p_message text default null
)
returns void
language plpgsql
as $$
declare
  v_state text;
  v_message text;
begin
  begin
    execute p_sql;
  exception
    when others then
      get stacked diagnostics
        v_state = returned_sqlstate,
        v_message = message_text;

      if v_state = p_code
         and (p_message is null or v_message = p_message) then
        raise notice 'PASS: % (%)', p_label, v_message;
        return;
      end if;

      raise exception 'FAIL: % - expected SQLSTATE % / message %, got % / %',
        p_label, p_code, p_message, v_state, v_message
        using errcode = 'P0001';
  end;

  raise exception 'FAIL: % - expected an error, but the statement succeeded',
    p_label using errcode = 'P0001';
end;
$$;

create function zuta_it.expect_no_error(p_label text, p_sql text)
returns void
language plpgsql
as $$
begin
  execute p_sql;
  raise notice 'PASS: %', p_label;
end;
$$;

create function zuta_it.become(p_user uuid, p_role text default 'authenticated')
returns void
language plpgsql
as $$
begin
  execute format('set role %I', p_role);
  if p_role = 'authenticated' and p_user is not null then
    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', p_user::text, 'role', 'authenticated')::text,
      true
    );
    perform set_config('request.jwt.claim.sub', p_user::text, true);
  elsif p_role = 'anon' then
    perform set_config('request.jwt.claims', '{"role":"anon"}', true);
    perform set_config('request.jwt.claim.sub', '', true);
  elsif p_role = 'service_role' then
    perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
    perform set_config('request.jwt.claim.sub', '', true);
  end if;
end;
$$;

create function zuta_it.leave_role()
returns void
language plpgsql
as $$
begin
  reset role;
end;
$$;

-- Test-only race simulator for the storefronts unique index.
create function zuta_it.simulate_unique_violation()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_constraint text;
begin
  if pg_catalog.current_setting('zuta_it.simulate_unique', true) = 'on' then
    v_constraint := coalesce(
      nullif(pg_catalog.current_setting('zuta_it.unique_constraint', true), ''),
      'storefronts_slug_key'
    );

    raise exception 'simulated unique violation'
      using errcode = '23505',
            constraint = v_constraint;
  end if;

  return new;
end;
$$;

create trigger zuta_it_simulate_unique_violation
before insert or update on public.storefronts
for each row execute function zuta_it.simulate_unique_violation();

grant usage on schema zuta_it to authenticated, anon, service_role;
grant select, insert, update, delete on table zuta_it.ids
  to authenticated, anon, service_role;
grant select, insert, update, delete on table zuta_it.results
  to authenticated, anon, service_role;

grant execute on function zuta_it.id(text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.set_id(text, uuid)
  to authenticated, anon, service_role;
grant execute on function zuta_it.set_result(text, jsonb)
  to authenticated, anon, service_role;
grant execute on function zuta_it.result(text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.assert(boolean, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.assert_eq(bigint, bigint, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.assert_text_eq(text, text, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.expect_error(text, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.expect_error_code(text, text, text, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.expect_no_error(text, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.become(uuid, text)
  to authenticated, anon, service_role;
grant execute on function zuta_it.leave_role()
  to authenticated, anon, service_role;
grant execute on function zuta_it.simulate_unique_violation()
  to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Section 1: static schema, function and grant checks (as postgres)
-- ---------------------------------------------------------------------------
do $$
declare
  v_count bigint;
  v_def text;
  v_definer boolean;
  v_volatile "char";
  v_config text[];
  v_actual boolean;
  v_oid oid;
  v_rec record;
begin
  -- 1a. business_category column and named CHECK constraints
  select count(*)
    into v_count
    from information_schema.columns
   where table_schema = 'public'
     and table_name = 'vendor_profiles'
     and column_name = 'business_category'
     and data_type = 'text'
     and is_nullable = 'YES';
  perform zuta_it.assert_eq(
    1,
    v_count,
    'SCHEMA: vendor_profiles.business_category is nullable text'
  );

  for v_rec in
    select * from (values
      ('public.vendors'::regclass, 'vendors_business_name_length_check'),
      ('public.vendor_profiles'::regclass, 'vendor_profiles_business_category_check'),
      ('public.vendor_profiles'::regclass, 'vendor_profiles_contact_phone_format_check'),
      ('public.storefronts'::regclass, 'storefronts_display_name_length_check'),
      ('public.storefronts'::regclass, 'storefronts_slug_length_check')
    ) as t(tbl, cname)
  loop
    select count(*)
      into v_count
      from pg_constraint
     where conrelid = v_rec.tbl
       and conname = v_rec.cname
       and contype = 'c';
    perform zuta_it.assert_eq(
      1,
      v_count,
      format('SCHEMA: check constraint %s exists', v_rec.cname)
    );
  end loop;

  select pg_get_constraintdef(oid)
    into v_def
    from pg_constraint
   where conrelid = 'public.vendor_profiles'::regclass
     and conname = 'vendor_profiles_business_category_check';

  perform zuta_it.assert(
    v_def like '%IS NULL%'
    and v_def like '%Fashion & Clothing%'
    and v_def like '%Food & Groceries%'
    and v_def like '%Beauty & Personal Care%'
    and v_def like '%Electronics & Accessories%'
    and v_def like '%Home & Living%'
    and v_def like '%Health & Pharmacy%'
    and v_def like '%Arts & Handmade%'
    and v_def like '%Services%'
    and v_def like '%Other%',
    format('SCHEMA: business_category CHECK contains all 9 approved categories (got: %s)', v_def)
  );

  select count(*)
    into v_count
    from pg_constraint
   where conrelid = 'public.storefronts'::regclass
     and conname = 'storefronts_slug_key'
     and contype = 'u';
  perform zuta_it.assert_eq(
    1,
    v_count,
    'SCHEMA: storefronts_slug_key unique constraint exists'
  );

  -- 1b. Internal phone normalization helper
  select p.prosecdef, p.provolatile, coalesce(p.proconfig, '{}')
    into v_definer, v_volatile, v_config
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname = 'normalize_nigerian_phone'
     and p.prokind = 'f';

  perform zuta_it.assert(
    v_definer is false,
    'PHONE: normalize_nigerian_phone is not SECURITY DEFINER'
  );
  perform zuta_it.assert(
    v_volatile = 'i',
    'PHONE: normalize_nigerian_phone is IMMUTABLE'
  );
  perform zuta_it.assert(
    v_config @> array['search_path=""'],
    'PHONE: normalize_nigerian_phone has empty search_path'
  );

  select p.oid
    into v_oid
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname = 'normalize_nigerian_phone'
     and p.prokind = 'f';

  v_actual := has_function_privilege('authenticated', v_oid, 'execute');
  perform zuta_it.assert(
    v_actual is false,
    format('GRANT: normalize_nigerian_phone authenticated=%s (expected false)', v_actual)
  );
  v_actual := has_function_privilege('anon', v_oid, 'execute');
  perform zuta_it.assert(
    v_actual is false,
    format('GRANT: normalize_nigerian_phone anon=%s (expected false)', v_actual)
  );
  v_actual := has_function_privilege('service_role', v_oid, 'execute');
  perform zuta_it.assert(
    v_actual is false,
    format('GRANT: normalize_nigerian_phone service_role=%s (expected false)', v_actual)
  );
  v_actual := has_function_privilege('public', v_oid, 'execute');
  perform zuta_it.assert(
    v_actual is false,
    format('GRANT: normalize_nigerian_phone PUBLIC=%s (expected false)', v_actual)
  );

  -- 1c. Five public RPCs: SECURITY DEFINER + fixed empty search_path + result types
  for v_rec in
    select * from (values
      ('create_vendor_account', 'jsonb'),
      ('is_slug_available', 'boolean'),
      ('change_storefront_slug', 'text'),
      ('publish_storefront', 'jsonb'),
      ('unpublish_storefront', 'jsonb')
    ) as t(fn_name, result_type)
  loop
    select p.prosecdef, coalesce(p.proconfig, '{}'), pg_get_function_result(p.oid)
      into v_definer, v_config, v_def
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = v_rec.fn_name
       and p.prokind = 'f';

    perform zuta_it.assert(
      v_definer is true,
      format('FUNCTION: public.%s is SECURITY DEFINER', v_rec.fn_name)
    );
    perform zuta_it.assert(
      v_config @> array['search_path=""'],
      format('FUNCTION: public.%s has empty search_path', v_rec.fn_name)
    );
    perform zuta_it.assert(
      v_def is not distinct from v_rec.result_type,
      format('FUNCTION: public.%s returns %s (got %s)',
        v_rec.fn_name, v_rec.result_type, v_def)
    );
  end loop;

  -- 1d. Explicit EXECUTE matrix for the five public RPCs
  for v_rec in
    select * from (values
      ('create_vendor_account', false, true, true, false),
      ('is_slug_available', true, true, true, false),
      ('change_storefront_slug', false, true, true, false),
      ('publish_storefront', false, true, false, false),
      ('unpublish_storefront', false, true, false, false)
    ) as t(fn_name, anon_ok, auth_ok, svc_ok, public_ok)
  loop
    select p.oid
      into v_oid
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname = v_rec.fn_name
       and p.prokind = 'f';

    v_actual := has_function_privilege('anon', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual = v_rec.anon_ok,
      format('GRANT: public.%s anon=%s (expected %s)',
        v_rec.fn_name, v_actual, v_rec.anon_ok)
    );
    v_actual := has_function_privilege('authenticated', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual = v_rec.auth_ok,
      format('GRANT: public.%s authenticated=%s (expected %s)',
        v_rec.fn_name, v_actual, v_rec.auth_ok)
    );
    v_actual := has_function_privilege('service_role', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual = v_rec.svc_ok,
      format('GRANT: public.%s service_role=%s (expected %s)',
        v_rec.fn_name, v_actual, v_rec.svc_ok)
    );
    v_actual := has_function_privilege('public', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual = v_rec.public_ok,
      format('GRANT: public.%s PUBLIC=%s (expected %s)',
        v_rec.fn_name, v_actual, v_rec.public_ok)
    );
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Section 2: isolated fixtures (postgres - superuser bypasses RLS)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, is_sso_user, is_anonymous, raw_user_meta_data)
values
  (gen_random_uuid(), 'zuta.it.0006.a@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Owner A"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.0006.b@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Owner B"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.0006.c@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Owner C"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.0006.d@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Staff D"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.0006.e@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Owner E"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.0006.f@example.com', false, false,
   '{"full_name":"ZUTA IT 0006 Owner F"}'::jsonb);

select zuta_it.set_id('user_a', u.id) from auth.users u
 where u.email = 'zuta.it.0006.a@example.com';
select zuta_it.set_id('user_b', u.id) from auth.users u
 where u.email = 'zuta.it.0006.b@example.com';
select zuta_it.set_id('user_c', u.id) from auth.users u
 where u.email = 'zuta.it.0006.c@example.com';
select zuta_it.set_id('user_d', u.id) from auth.users u
 where u.email = 'zuta.it.0006.d@example.com';
select zuta_it.set_id('user_e', u.id) from auth.users u
 where u.email = 'zuta.it.0006.e@example.com';
select zuta_it.set_id('user_f', u.id) from auth.users u
 where u.email = 'zuta.it.0006.f@example.com';

-- Direct fixtures owned by E and F:
--   vendor_e  has a draft storefront with display_name NULL
--   vendor_e2 has NO storefront (for denied lifecycle/slug operations)
insert into public.vendors (owner_user_id, business_name, status)
values
  (zuta_it.id('user_e'), 'ZUTA IT Echo Vendor', 'active'),
  (zuta_it.id('user_f'), 'ZUTA IT Echo No Store', 'active');

select zuta_it.set_id('vendor_e', v.id) from public.vendors v
 where v.business_name = 'ZUTA IT Echo Vendor';
select zuta_it.set_id('vendor_e2', v.id) from public.vendors v
 where v.business_name = 'ZUTA IT Echo No Store';

insert into public.storefronts (vendor_id, slug, status, display_name, published_at)
values (zuta_it.id('vendor_e'), 'zuta-it-echo-0006', 'draft', null, null);

select zuta_it.set_id('storefront_e', s.id) from public.storefronts s
 where s.slug = 'zuta-it-echo-0006';

select zuta_it.assert_eq(
  6,
  (select count(*) from public.profiles p
    where p.id in (
      zuta_it.id('user_a'), zuta_it.id('user_b'), zuta_it.id('user_c'),
      zuta_it.id('user_d'), zuta_it.id('user_e'), zuta_it.id('user_f')
    )),
  'fixtures: profiles created for all six test users'
);

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.id = zuta_it.id('storefront_e')
       and s.display_name is null
  ),
  'fixtures: E draft storefront has NULL display_name'
);

-- ---------------------------------------------------------------------------
-- Section 3: create_vendor_account
-- ---------------------------------------------------------------------------
-- 3a. No auth context (service_role has EXECUTE, but no JWT sub)
select zuta_it.become(null, 'service_role');

select zuta_it.expect_error_code(
  'CREATE: missing auth uid rejected',
  format(
    'select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT NoAuth', 'Services', '08012345678',
    'ZUTA IT NoAuth Store', 'zuta-it-noauth-0006'
  ),
  '42501',
  'Authentication required'
);

select zuta_it.leave_role();

-- 3b. User A happy path: trimming, case normalization, phone normalization
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'create_a',
  public.create_vendor_account(
    '  ZUTA IT Alpha  ',
    'Fashion & Clothing',
    '(0801) 234.5678',
    '  ZUTA IT Alpha Store  ',
    '  ZUTA-IT-ALPHA-0006  '
  )
);

select zuta_it.leave_role();

select zuta_it.set_id('vendor_a', (zuta_it.result('create_a')->>'vendor_id')::uuid);
select zuta_it.set_id('storefront_a', (zuta_it.result('create_a')->>'storefront_id')::uuid);

select zuta_it.assert(
  zuta_it.result('create_a')->>'vendor_id' is not null
  and zuta_it.result('create_a')->>'storefront_id' is not null
  and zuta_it.result('create_a')->>'slug' = 'zuta-it-alpha-0006'
  and zuta_it.result('create_a')->>'status' = 'active',
  'CREATE: A returns vendor_id, storefront_id, normalized slug, and status active'
);

select zuta_it.assert(
  exists (
    select 1
      from public.vendors v
     where v.id = zuta_it.id('vendor_a')
       and v.owner_user_id = zuta_it.id('user_a')
       and v.business_name = 'ZUTA IT Alpha'
       and v.status = 'active'
  ),
  'CREATE: A vendor row trimmed, active, owned by A'
);

select zuta_it.assert(
  exists (
    select 1
      from public.vendor_profiles vp
     where vp.vendor_id = zuta_it.id('vendor_a')
       and vp.business_category = 'Fashion & Clothing'
       and vp.contact_phone = '+2348012345678'
  ),
  'CREATE: A vendor_profile stores exact category and normalized phone'
);

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendor_settings vs
    where vs.vendor_id = zuta_it.id('vendor_a')),
  'CREATE: A vendor_settings row created'
);

select zuta_it.assert(
  exists (
    select 1
      from public.storefronts s
     where s.id = zuta_it.id('storefront_a')
       and s.vendor_id = zuta_it.id('vendor_a')
       and s.slug = 'zuta-it-alpha-0006'
       and s.display_name = 'ZUTA IT Alpha Store'
       and s.status = 'draft'
       and s.published_at is null
  ),
  'CREATE: A storefront is draft with published_at NULL and trimmed display name'
);

-- 3c. User B: second tenant, used for duplicate slug / permission tests
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.set_result(
  'create_b',
  public.create_vendor_account(
    'ZUTA IT Beta',
    'Food & Groceries',
    '2348012345678',
    'ZUTA IT Beta Store',
    'zuta-it-beta-0006'
  )
);

select zuta_it.leave_role();

select zuta_it.set_id('vendor_b', (zuta_it.result('create_b')->>'vendor_id')::uuid);
select zuta_it.set_id('storefront_b', (zuta_it.result('create_b')->>'storefront_id')::uuid);

select zuta_it.assert(
  exists (
    select 1
      from public.vendors v
      join public.vendor_profiles vp on vp.vendor_id = v.id
      join public.storefronts s on s.vendor_id = v.id
     where v.id = zuta_it.id('vendor_b')
       and v.owner_user_id = zuta_it.id('user_b')
       and vp.contact_phone = '+2348012345678'
       and s.slug = 'zuta-it-beta-0006'
       and s.status = 'draft'
  ),
  'CREATE: B account created with normalized phone and draft storefront'
);

-- 3d. User C validation failures; C must still own zero vendors
select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.expect_error_code(
  'CREATE: NULL business name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    null, 'Services', '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Business name must be 2 to 100 characters'
);

select zuta_it.expect_error_code(
  'CREATE: whitespace-trimmed 1-char business name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    '  A  ', 'Services', '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Business name must be 2 to 100 characters'
);

select zuta_it.expect_error_code(
  'CREATE: 101-char business name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    repeat('A', 101), 'Services', '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Business name must be 2 to 100 characters'
);

select zuta_it.expect_error_code(
  'CREATE: NULL category rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', null, '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Choose a valid business category'
);

select zuta_it.expect_error_code(
  'CREATE: unknown category rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Not a Category', '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Choose a valid business category'
);

select zuta_it.expect_error_code(
  'CREATE: category is exact-case',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'services', '08012345678', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Choose a valid business category'
);

select zuta_it.expect_error_code(
  'CREATE: NULL phone rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', null, 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Enter a valid Nigerian phone number'
);

select zuta_it.expect_error_code(
  'CREATE: blank phone rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '   ', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Enter a valid Nigerian phone number'
);

select zuta_it.expect_error_code(
  'CREATE: non-phone phone rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '12345', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Enter a valid Nigerian phone number'
);

select zuta_it.expect_error_code(
  'CREATE: 10-digit local phone rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '0801234567', 'ZUTA IT C Store', 'zuta-it-c-0006'),
  '22023', 'Enter a valid Nigerian phone number'
);

select zuta_it.expect_error_code(
  'CREATE: NULL display name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', null, 'zuta-it-c-0006'),
  '22023', 'Storefront name must be 2 to 80 characters'
);

select zuta_it.expect_error_code(
  'CREATE: blank display name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', '   ', 'zuta-it-c-0006'),
  '22023', 'Storefront name must be 2 to 80 characters'
);

select zuta_it.expect_error_code(
  'CREATE: whitespace-trimmed 1-char display name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', ' A ', 'zuta-it-c-0006'),
  '22023', 'Storefront name must be 2 to 80 characters'
);

select zuta_it.expect_error_code(
  'CREATE: 81-char display name rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', repeat('Z', 81), 'zuta-it-c-0006'),
  '22023', 'Storefront name must be 2 to 80 characters'
);

select zuta_it.expect_error_code(
  'CREATE: NULL slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', null),
  '22023', 'Storefront address must be 3 to 48 characters'
);

select zuta_it.expect_error_code(
  'CREATE: empty slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', ''),
  '22023', 'Storefront address must be 3 to 48 characters'
);

select zuta_it.expect_error_code(
  'CREATE: 2-char slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'ab'),
  '22023', 'Storefront address must be 3 to 48 characters'
);

select zuta_it.expect_error_code(
  'CREATE: 49-char slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', repeat('a', 49)),
  '22023', 'Storefront address must be 3 to 48 characters'
);

select zuta_it.expect_error_code(
  'CREATE: slug with underscore rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'bad_slug'),
  '22023', 'Use lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CREATE: slug with double hyphen rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'bad--slug'),
  '22023', 'Use lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CREATE: slug with leading hyphen rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', '-bad'),
  '22023', 'Use lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CREATE: slug with trailing hyphen rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'bad-'),
  '22023', 'Use lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CREATE: slug with internal space rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'bad slug'),
  '22023', 'Use lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CREATE: reserved slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'admin'),
  '23514', 'This address is reserved'
);

select zuta_it.expect_error_code(
  'CREATE: reserved slug normalized before check',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', '  ADMIN  '),
  '23514', 'This address is reserved'
);

select zuta_it.expect_error_code(
  'CREATE: taken slug rejected',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', 'zuta-it-alpha-0006'),
  '23505', 'This address is already taken'
);

select zuta_it.expect_error_code(
  'CREATE: taken slug normalized before check',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C', 'Services', '08012345678', 'ZUTA IT C Store', '  ZUTA-IT-BETA-0006  '),
  '23505', 'This address is already taken'
);

select zuta_it.leave_role();

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v
    where v.owner_user_id = zuta_it.id('user_c')),
  'CREATE: validation failures left C owning zero vendors'
);

-- 3e. Atomicity + race translation: fail on storefronts_slug_key
select set_config('zuta_it.simulate_unique', 'on', true);
select set_config('zuta_it.unique_constraint', 'storefronts_slug_key', true);

select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.expect_error_code(
  'CREATE: simulated unique race on storefronts_slug_key maps to taken message',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C Race', 'Services', '08012345678',
    'ZUTA IT C Race Store', 'zuta-it-c-race-0006'),
  '23505', 'This address is already taken'
);

select zuta_it.leave_role();

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v
    where v.owner_user_id = zuta_it.id('user_c')),
  'CREATE: storefront insert failure rolled back vendor/profile/settings inserts'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts s
    where s.slug = 'zuta-it-c-race-0006'),
  'CREATE: failed race storefront row does not exist'
);

-- A different unique constraint must be re-raised untouched.
select set_config('zuta_it.unique_constraint', 'zuta_it_other_key', true);

select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.expect_error_code(
  'CREATE: non-slug unique violation is re-raised untouched',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C Race Other', 'Services', '08012345678',
    'ZUTA IT C Race Other Store', 'zuta-it-c-race-other-0006'),
  '23505', 'simulated unique violation'
);

select zuta_it.leave_role();

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v
    where v.owner_user_id = zuta_it.id('user_c')),
  'CREATE: non-slug unique failure also rolled back all account inserts'
);

select set_config('zuta_it.simulate_unique', 'off', true);
select set_config('zuta_it.unique_constraint', '', true);

-- 3f. User C valid creation after all failures
select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.set_result(
  'create_c',
  public.create_vendor_account(
    'ZUTA IT Gamma',
    'Services',
    '08012345678',
    'ZUTA IT Gamma Store',
    'zuta-it-gamma-0006'
  )
);

select zuta_it.leave_role();

select zuta_it.set_id('vendor_c', (zuta_it.result('create_c')->>'vendor_id')::uuid);
select zuta_it.set_id('storefront_c', (zuta_it.result('create_c')->>'storefront_id')::uuid);

select zuta_it.assert(
  exists (
    select 1
      from public.vendors v
      join public.storefronts s on s.vendor_id = v.id
     where v.id = zuta_it.id('vendor_c')
       and v.owner_user_id = zuta_it.id('user_c')
       and s.slug = 'zuta-it-gamma-0006'
       and s.status = 'draft'
  ),
  'CREATE: C valid creation succeeds after validation and race failures'
);

-- ---------------------------------------------------------------------------
-- Section 4: dynamic CHECK constraint behaviour (as postgres)
-- ---------------------------------------------------------------------------
-- Constraint probes target Vendor A's Storefront. Keep the simulated JWT
-- consistent with that tenant so Migration 0014's Storefront access trigger
-- permits the owner-context update to reach the CHECK constraint.
select set_config('request.jwt.claims', jsonb_build_object(
  'sub', zuta_it.id('user_a'), 'role', 'authenticated'
)::text, true);
select set_config('request.jwt.claim.sub', zuta_it.id('user_a')::text, true);

select zuta_it.expect_error_code(
  'CONSTRAINT: vendors.business_name trimmed length rejects 1 char',
  format('update public.vendors set business_name = %L where id = %L',
    '  A  ', zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: vendors.business_name length rejects 101 chars',
  format('update public.vendors set business_name = %L where id = %L',
    repeat('A', 101), zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: vendor_profiles.business_category rejects unknown value',
  format('update public.vendor_profiles set business_category = %L where vendor_id = %L',
    'Invalid Category', zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: vendor_profiles.contact_phone rejects non-normalized local format',
  format('update public.vendor_profiles set contact_phone = %L where vendor_id = %L',
    '08012345678', zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: storefronts.display_name trimmed length rejects 1 char',
  format('update public.storefronts set display_name = %L where vendor_id = %L',
    '  X  ', zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: storefronts.slug length rejects 2 chars',
  format('update public.storefronts set slug = %L where vendor_id = %L',
    'ab', zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_error_code(
  'CONSTRAINT: storefronts.slug length rejects 49 chars',
  format('update public.storefronts set slug = %L where vendor_id = %L',
    repeat('a', 49), zuta_it.id('vendor_a')),
  '23514'
);

select zuta_it.expect_no_error(
  'CONSTRAINT: vendor_profiles.business_category remains nullable',
  format('update public.vendor_profiles set business_category = null where vendor_id = %L',
    zuta_it.id('vendor_a'))
);

select zuta_it.expect_no_error(
  'CONSTRAINT: vendor_profiles.business_category accepts valid value after NULL',
  format('update public.vendor_profiles set business_category = %L where vendor_id = %L',
    'Fashion & Clothing', zuta_it.id('vendor_a'))
);

-- ---------------------------------------------------------------------------
-- Section 5: Nigerian phone normalization matrix
-- ---------------------------------------------------------------------------
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('08012345678'),
  'PHONE: normalizes local 080 format'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('+2348012345678'),
  'PHONE: preserves E.164 +234 format'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('2348012345678'),
  'PHONE: normalizes 234 prefix'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('0801 234 5678'),
  'PHONE: strips spaces'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('0801-234-5678'),
  'PHONE: strips hyphens'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('(0801) 234.5678'),
  'PHONE: strips parentheses and dots'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone('+234 (801) 234-5678'),
  'PHONE: strips punctuation from +234 format'
);
select zuta_it.assert_text_eq(
  '+2348012345678',
  app_private.normalize_nigerian_phone(' 08012345678 '),
  'PHONE: strips leading/trailing spaces'
);

select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone(null),
  'PHONE: NULL is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone(''),
  'PHONE: empty string is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('   '),
  'PHONE: whitespace-only string is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('12345'),
  'PHONE: short numeric string is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('0801234567'),
  'PHONE: 10-digit local number is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('080123456789'),
  'PHONE: 12-digit local number is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('+447911123456'),
  'PHONE: non-Nigerian country code is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('05012345678'),
  'PHONE: unsupported Nigerian prefix is invalid'
);
select zuta_it.assert_text_eq(
  null,
  app_private.normalize_nigerian_phone('0801234567a'),
  'PHONE: trailing letter is invalid'
);

-- Exercise six phone formats with six owners. The one-owned-Vendor invariant
-- means this fixture cannot reuse one account for six Vendor creations.
insert into auth.users (id,email,is_sso_user,is_anonymous,raw_user_meta_data)
values
  (gen_random_uuid(),'zuta.it.0006.phone1@example.com',false,false,'{}'),
  (gen_random_uuid(),'zuta.it.0006.phone2@example.com',false,false,'{}'),
  (gen_random_uuid(),'zuta.it.0006.phone3@example.com',false,false,'{}'),
  (gen_random_uuid(),'zuta.it.0006.phone4@example.com',false,false,'{}'),
  (gen_random_uuid(),'zuta.it.0006.phone5@example.com',false,false,'{}'),
  (gen_random_uuid(),'zuta.it.0006.phone6@example.com',false,false,'{}');
select zuta_it.set_id('phone_user_1',id) from auth.users where email='zuta.it.0006.phone1@example.com';
select zuta_it.set_id('phone_user_2',id) from auth.users where email='zuta.it.0006.phone2@example.com';
select zuta_it.set_id('phone_user_3',id) from auth.users where email='zuta.it.0006.phone3@example.com';
select zuta_it.set_id('phone_user_4',id) from auth.users where email='zuta.it.0006.phone4@example.com';
select zuta_it.set_id('phone_user_5',id) from auth.users where email='zuta.it.0006.phone5@example.com';
select zuta_it.set_id('phone_user_6',id) from auth.users where email='zuta.it.0006.phone6@example.com';

select zuta_it.become(zuta_it.id('phone_user_1'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 1', 'Other', '08012345678',
  'ZUTA IT Phone 1 Store', 'zuta-it-phone-1'
);
select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('phone_user_2'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 2', 'Other', '+2348012345678',
  'ZUTA IT Phone 2 Store', 'zuta-it-phone-2'
);
select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('phone_user_3'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 3', 'Other', '2348012345678',
  'ZUTA IT Phone 3 Store', 'zuta-it-phone-3'
);
select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('phone_user_4'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 4', 'Other', '0801 234 5678',
  'ZUTA IT Phone 4 Store', 'zuta-it-phone-4'
);
select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('phone_user_5'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 5', 'Other', '0801-234-5678',
  'ZUTA IT Phone 5 Store', 'zuta-it-phone-5'
);
select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('phone_user_6'), 'authenticated');
select public.create_vendor_account(
  'ZUTA IT Phone 6', 'Other', '(0801) 234.5678',
  'ZUTA IT Phone 6 Store', 'zuta-it-phone-6'
);

select zuta_it.leave_role();

select zuta_it.assert_eq(
  6,
  (select count(*) from public.vendors v
    where v.owner_user_id in (zuta_it.id('phone_user_1'),zuta_it.id('phone_user_2'),zuta_it.id('phone_user_3'),zuta_it.id('phone_user_4'),zuta_it.id('phone_user_5'),zuta_it.id('phone_user_6'))),
  'PHONE: six distinct owners create one Vendor each'
);

select zuta_it.assert_eq(
  6,
  (select count(*)
     from public.vendors v
     join public.vendor_profiles vp on vp.vendor_id = v.id
     where v.owner_user_id in (zuta_it.id('phone_user_1'),zuta_it.id('phone_user_2'),zuta_it.id('phone_user_3'),zuta_it.id('phone_user_4'),zuta_it.id('phone_user_5'),zuta_it.id('phone_user_6'))
      and vp.contact_phone = '+2348012345678'),
  'PHONE: all six RPC-created profiles store normalized contact_phone'
);

select zuta_it.assert_eq(
  6,
  (select count(*)
     from public.vendors v
     join public.storefronts s on s.vendor_id = v.id
     where v.owner_user_id in (zuta_it.id('phone_user_1'),zuta_it.id('phone_user_2'),zuta_it.id('phone_user_3'),zuta_it.id('phone_user_4'),zuta_it.id('phone_user_5'),zuta_it.id('phone_user_6'))
      and v.status = 'active'
      and s.status = 'draft'
      and s.published_at is null),
  'PHONE: all six single-owner Vendors active with draft storefronts'
);

-- ---------------------------------------------------------------------------
-- Section 6: is_slug_available (anon and authenticated)
-- ---------------------------------------------------------------------------
select zuta_it.become(null, 'anon');

select zuta_it.assert(
  public.is_slug_available('zuta-it-free-0006') is true,
  'SLUG AVAILABLE: free slug is true (anon)'
);
select zuta_it.assert(
  public.is_slug_available('  ZUTA-IT-FREE-0006  ') is true,
  'SLUG AVAILABLE: slug normalized before check (anon)'
);
select zuta_it.assert(
  public.is_slug_available('q9z') is true,
  'SLUG AVAILABLE: 3-char minimum valid slug is true (anon)'
);
select zuta_it.assert(
  public.is_slug_available('a' || repeat('b', 47)) is true,
  'SLUG AVAILABLE: 48-char maximum valid slug is true (anon)'
);
select zuta_it.assert(
  public.is_slug_available('a' || repeat('b', 48)) is false,
  'SLUG AVAILABLE: 49-char slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('ab') is false,
  'SLUG AVAILABLE: 2-char slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('admin') is false,
  'SLUG AVAILABLE: reserved slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('  ADMIN  ') is false,
  'SLUG AVAILABLE: reserved slug normalized before check (anon)'
);
select zuta_it.assert(
  public.is_slug_available('zuta-it-alpha-0006') is false,
  'SLUG AVAILABLE: taken slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('bad_slug') is false,
  'SLUG AVAILABLE: invalid underscore slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('bad--slug') is false,
  'SLUG AVAILABLE: invalid double-hyphen slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('-bad') is false,
  'SLUG AVAILABLE: invalid leading-hyphen slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('bad-') is false,
  'SLUG AVAILABLE: invalid trailing-hyphen slug is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available(null) is false,
  'SLUG AVAILABLE: NULL is false, never raises (anon)'
);
select zuta_it.assert(
  public.is_slug_available('') is false,
  'SLUG AVAILABLE: empty string is false (anon)'
);
select zuta_it.assert(
  public.is_slug_available('   ') is false,
  'SLUG AVAILABLE: whitespace-only string is false (anon)'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.assert(
  public.is_slug_available('zuta-it-free-0006') is true,
  'SLUG AVAILABLE: free slug is true (authenticated)'
);
select zuta_it.assert(
  public.is_slug_available('zuta-it-alpha-0006') is false,
  'SLUG AVAILABLE: taken slug is false (authenticated)'
);
select zuta_it.assert(
  public.is_slug_available('admin') is false,
  'SLUG AVAILABLE: reserved slug is false (authenticated)'
);
select zuta_it.assert(
  public.is_slug_available('bad_slug') is false,
  'SLUG AVAILABLE: invalid slug is false (authenticated)'
);
select zuta_it.assert(
  public.is_slug_available(null) is false,
  'SLUG AVAILABLE: NULL is false, never raises (authenticated)'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 7: change_storefront_slug
-- ---------------------------------------------------------------------------
-- 7a. No auth context
select zuta_it.become(null, 'service_role');

select zuta_it.expect_error_code(
  'CHANGE: missing auth uid rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-rogue-0006'),
  '42501', 'Authentication required'
);

select zuta_it.leave_role();

-- 7b. Unrelated tenant denied
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.expect_error_code(
  'CHANGE: unrelated tenant denied',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-rogue-0006'),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- 7c. Validation errors as owner A
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error_code(
  'CHANGE: NULL new slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), null),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: 2-char new slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'ab'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: 49-char new slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), repeat('a', 49)),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: invalid underscore slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'Bad_Slug'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: invalid double-hyphen slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'bad--slug'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: invalid leading-hyphen slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), '-bad'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: invalid trailing-hyphen slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'bad-'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: invalid internal-space slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'bad slug'),
  '22023', 'Use 3 to 48 lowercase letters, numbers, and hyphens only'
);

select zuta_it.expect_error_code(
  'CHANGE: reserved slug rejected',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'admin'),
  '23514', 'This address is reserved'
);

select zuta_it.expect_error_code(
  'CHANGE: slug owned by another vendor rejected as taken',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-beta-0006'),
  '23505', 'This address is already taken'
);

-- 7d. Idempotent same slug (normalized) must not reserve the current slug
select zuta_it.set_result(
  'change_same',
  to_jsonb(public.change_storefront_slug(
    zuta_it.id('vendor_a'),
    '  ZUTA-IT-ALPHA-0006  '
  ))
);

select zuta_it.leave_role();

select zuta_it.assert(
  zuta_it.result('change_same') = to_jsonb('zuta-it-alpha-0006'::text),
  'CHANGE: same slug (after normalization) returns current slug'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from public.reserved_slugs rs
    where rs.slug = 'zuta-it-alpha-0006'),
  'CHANGE: idempotent change does not reserve the current slug'
);

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.vendor_id = zuta_it.id('vendor_a')
       and s.slug = 'zuta-it-alpha-0006'
  ),
  'CHANGE: idempotent change leaves current slug unchanged'
);

-- 7e. Simulated unique race while updating storefronts
select set_config('zuta_it.simulate_unique', 'on', true);
select set_config('zuta_it.unique_constraint', 'storefronts_slug_key', true);

select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error_code(
  'CHANGE: simulated unique race maps to address taken',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-alpha-race-0006'),
  '23505', 'This address is already taken'
);

select zuta_it.leave_role();

select set_config('zuta_it.simulate_unique', 'off', true);
select set_config('zuta_it.unique_constraint', '', true);

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.vendor_id = zuta_it.id('vendor_a')
       and s.slug = 'zuta-it-alpha-0006'
  ),
  'CHANGE: failed race leaves current slug unchanged'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from public.reserved_slugs rs
    where rs.slug in ('zuta-it-alpha-0006', 'zuta-it-alpha-race-0006')),
  'CHANGE: failed race rolled back old-slug reservation'
);

-- Race tooling is no longer needed after these tests.
drop trigger if exists zuta_it_simulate_unique_violation on public.storefronts;
drop function if exists zuta_it.simulate_unique_violation();

-- 7f. 0003 trigger backstop rejects reserved slugs on direct UPDATE
select zuta_it.expect_error_code(
  'CHANGE: 0003 trigger backstop rejects reserved slug on direct update',
  format('update public.storefronts set slug = %L where vendor_id = %L',
    'admin', zuta_it.id('vendor_a')),
  '23514', 'storefront slug is reserved'
);

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.vendor_id = zuta_it.id('vendor_a')
       and s.slug = 'zuta-it-alpha-0006'
  ),
  'CHANGE: backstop failure leaves current slug unchanged'
);

-- 7g. Successful change reserves the previous slug permanently
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'change_new',
  to_jsonb(public.change_storefront_slug(
    zuta_it.id('vendor_a'),
    '  ZUTA-IT-ALPHA-NEW  '
  ))
);

select zuta_it.leave_role();

select zuta_it.assert(
  zuta_it.result('change_new') = to_jsonb('zuta-it-alpha-new'::text),
  'CHANGE: successful change returns normalized new slug'
);

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.vendor_id = zuta_it.id('vendor_a')
       and s.slug = 'zuta-it-alpha-new'
  ),
  'CHANGE: storefront slug updated in database'
);

select zuta_it.assert(
  exists (
    select 1
      from public.reserved_slugs rs
     where rs.slug = 'zuta-it-alpha-0006'
       and rs.reason = 'previous_storefront'
       and rs.previous_vendor_id = zuta_it.id('vendor_a')
  ),
  'CHANGE: previous slug reserved with reason previous_storefront and vendor id'
);

select zuta_it.assert(
  public.is_slug_available('zuta-it-alpha-0006') is false
  and public.is_slug_available('zuta-it-alpha-new') is false,
  'CHANGE: old and new slugs both unavailable after change'
);

select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'change_new_same',
  to_jsonb(public.change_storefront_slug(
    zuta_it.id('vendor_a'),
    '  ZUTA-IT-ALPHA-NEW  '
  ))
);

select zuta_it.leave_role();

select zuta_it.assert(
  zuta_it.result('change_new_same') = to_jsonb('zuta-it-alpha-new'::text),
  'CHANGE: repeat of new slug returns current slug'
);

select zuta_it.assert_eq(
  1,
  (select count(*) from public.reserved_slugs rs
    where rs.previous_vendor_id = zuta_it.id('vendor_a')),
  'CHANGE: repeat of new slug does not add another reservation for vendor A'
);

-- 7h. Another vendor cannot reuse previous slug (change or create)
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.expect_error_code(
  'CHANGE: another vendor cannot change to previous slug',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_b'), 'zuta-it-alpha-0006'),
  '23514', 'This address is reserved'
);

select zuta_it.leave_role();

select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.expect_error_code(
  'CREATE: team member can own one Vendor but cannot reuse previous slug',
  format('select public.create_vendor_account(%L, %L, %L, %L, %L)',
    'ZUTA IT C Reuse', 'Services', '08012345678',
    'ZUTA IT C Reuse Store', 'zuta-it-alpha-0006'),
  '23514', 'This address is reserved'
);

select zuta_it.leave_role();

-- 7i. Vendor without storefront
select zuta_it.become(zuta_it.id('user_f'), 'authenticated');

select zuta_it.expect_error_code(
  'CHANGE: Vendor with no Storefront cannot change its slug',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_e2'), 'zuta-it-not-found-0006'),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 8: publish_storefront / unpublish_storefront
-- ---------------------------------------------------------------------------
-- 8a. Privileged workers cannot bypass authenticated lifecycle checks.
select zuta_it.become(null, 'service_role');

select zuta_it.assert(
  not has_function_privilege('service_role','public.publish_storefront(uuid)','execute')
  and not has_function_privilege('service_role','public.unpublish_storefront(uuid)','execute'),
  'PUBLISH: lifecycle RPCs are not granted to service_role'
);

select zuta_it.leave_role();

-- 8b. Unrelated tenant denied
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: unrelated tenant denied',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'UNPUBLISH: unrelated tenant denied',
  format('select public.unpublish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- 8c. Owner A: idempotent unpublish on draft, publish, idempotent publish
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: NULL vendor id denied',
  'select public.publish_storefront(null::uuid)',
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.set_result(
  'unpub_draft',
  public.unpublish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  (zuta_it.result('unpub_draft')->>'vendor_id')::uuid = zuta_it.id('vendor_a')
  and zuta_it.result('unpub_draft')->>'status' = 'draft'
  and not (zuta_it.result('unpub_draft') ? 'published_at'),
  'UNPUBLISH: draft storefront returns idempotent draft payload'
);

select zuta_it.set_result(
  'pub_a',
  public.publish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  (zuta_it.result('pub_a')->>'vendor_id')::uuid = zuta_it.id('vendor_a')
  and zuta_it.result('pub_a')->>'status' = 'published'
  and (zuta_it.result('pub_a') ? 'published_at')
  and (zuta_it.result('pub_a')->>'published_at') is not null,
  'PUBLISH: draft storefront returns published payload with published_at'
);

select zuta_it.leave_role();

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.id = zuta_it.id('storefront_a')
       and s.status = 'published'
       and s.published_at is not null
       and s.published_at = (zuta_it.result('pub_a')->>'published_at')::timestamptz
  ),
  'PUBLISH: returned published_at matches stored storefront row'
);

-- 8d. Idempotent publish preserves the original published_at
update public.storefronts
   set published_at = timestamptz '2020-01-01 00:00:00+00'
 where id = zuta_it.id('storefront_a');

select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'pub_a_repeat',
  public.publish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('pub_a_repeat')->>'status' = 'published'
  and (zuta_it.result('pub_a_repeat')->>'published_at')::timestamptz
      = timestamptz '2020-01-01 00:00:00+00',
  'PUBLISH: already-published storefront is idempotent and keeps published_at'
);

select zuta_it.leave_role();

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.id = zuta_it.id('storefront_a')
       and s.published_at = timestamptz '2020-01-01 00:00:00+00'
  ),
  'PUBLISH: idempotent publish did not rewrite stored published_at'
);

-- 8e. Anonymous RLS visibility: active + published, hidden when vendor suspended
select zuta_it.become(null, 'anon');

select zuta_it.assert(
  (public.get_public_storefront(zuta_it.storefront_slug(zuta_it.id('storefront_a')))->>'id')::uuid = zuta_it.id('storefront_a'),
  'PUBLISH: anon sees published storefront of active vendor through curated projection'
);

select zuta_it.leave_role();

update public.vendors set status = 'suspended' where id = zuta_it.id('vendor_a');

select zuta_it.become(null, 'anon');

select zuta_it.assert(
  public.get_public_storefront(zuta_it.storefront_slug(zuta_it.id('storefront_a'))) is null,
  'PUBLISH: anon cannot see published storefront of suspended vendor through curated projection'
);

select zuta_it.leave_role();

update public.vendors set status = 'active' where id = zuta_it.id('vendor_a');

select zuta_it.become(null, 'anon');

select zuta_it.assert(
  (public.get_public_storefront(zuta_it.storefront_slug(zuta_it.id('storefront_a')))->>'id')::uuid = zuta_it.id('storefront_a'),
  'PUBLISH: anon sees storefront again after vendor reactivated through curated projection'
);

select zuta_it.leave_role();

-- 8f. Unpublish clears published_at and hides from anon
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'unpub_a',
  public.unpublish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  (zuta_it.result('unpub_a')->>'vendor_id')::uuid = zuta_it.id('vendor_a')
  and zuta_it.result('unpub_a')->>'status' = 'draft'
  and not (zuta_it.result('unpub_a') ? 'published_at'),
  'UNPUBLISH: published storefront returns draft payload without published_at'
);

select zuta_it.leave_role();

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.id = zuta_it.id('storefront_a')
       and s.status = 'draft'
       and s.published_at is null
  ),
  'UNPUBLISH: stored status draft and published_at cleared'
);

select zuta_it.become(null, 'anon');

select zuta_it.assert(
  public.get_public_storefront(zuta_it.storefront_slug(zuta_it.id('storefront_a'))) is null,
  'UNPUBLISH: anon no longer sees draft storefront through curated projection'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.set_result(
  'unpub_a_repeat',
  public.unpublish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('unpub_a_repeat')->>'status' = 'draft'
  and not (zuta_it.result('unpub_a_repeat') ? 'published_at'),
  'UNPUBLISH: already-draft storefront is idempotent'
);

select zuta_it.leave_role();

select zuta_it.assert(
  exists (
    select 1 from public.storefronts s
     where s.id = zuta_it.id('storefront_a')
       and s.status = 'draft'
       and s.published_at is null
  ),
  'UNPUBLISH: idempotent unpublish keeps draft and NULL published_at'
);

-- 8g. Publish/unpublish error paths using vendor E fixtures
select zuta_it.become(zuta_it.id('user_e'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: missing display_name rejected',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_e')),
  '22023', 'Storefront name is required before publishing'
);

select zuta_it.leave_role();

update public.storefronts
   set display_name = 'ZUTA IT Echo Store'
 where id = zuta_it.id('storefront_e');
update public.vendors
   set status = 'suspended'
 where id = zuta_it.id('vendor_e');

select zuta_it.become(zuta_it.id('user_e'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: non-active vendor rejected',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_e')),
  '22023', 'Vendor is not active'
);

select zuta_it.leave_role();

update public.vendors
   set status = 'active'
 where id = zuta_it.id('vendor_e');
update public.storefronts
   set status = 'disabled', published_at = null
 where id = zuta_it.id('storefront_e');

select zuta_it.become(zuta_it.id('user_e'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: disabled storefront must be enabled first',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_e')),
  '55000', 'Enable this Storefront before publishing'
);

select zuta_it.set_result('enable_disabled',public.unpublish_storefront(zuta_it.id('vendor_e')));
select zuta_it.assert(zuta_it.result('enable_disabled')->>'status'='draft',
  'UNPUBLISH: disabled Storefront can be enabled privately as a draft');

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_f'), 'authenticated');

select zuta_it.expect_error_code(
  'PUBLISH: Vendor with no Storefront cannot publish',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_e2')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'UNPUBLISH: Vendor with no Storefront cannot unpublish',
  format('select public.unpublish_storefront(%L::uuid)', zuta_it.id('vendor_e2')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 9: staff / admin storefront permissions
-- ---------------------------------------------------------------------------
insert into public.vendor_members (vendor_id, user_id, role, status, permissions)
values (
  zuta_it.id('vendor_a'),
  zuta_it.id('user_d'),
  'staff',
  'active',
  '{}'::jsonb
);
-- This member is created after Migration 0014, so seed the Storefront
-- assignment explicitly instead of relying on the one-time migration backfill.
insert into public.storefront_members (vendor_id, storefront_id, user_id, status)
values (zuta_it.id('vendor_a'), zuta_it.id('storefront_a'), zuta_it.id('user_d'), 'active');

-- 9a. Active staff can see tenant rows via RLS but has no default permission
select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'PERMISSIONS: active staff sees vendor A via RLS'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.storefronts),
  'PERMISSIONS: active staff sees storefront A via RLS'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendor_profiles),
  'PERMISSIONS: active staff sees vendor profile A via RLS'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendor_settings),
  'PERMISSIONS: active staff sees vendor settings A via RLS'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: staff without storefront:manage cannot change slug',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-d-denied-0006'),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: staff without storefront:manage cannot publish',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: staff without storefront:manage cannot unpublish',
  format('select public.unpublish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- 9b. Explicit storefront:manage permission allows change, publish, unpublish
update public.vendor_members
   set permissions = jsonb_build_object('storefront:manage', true)
 where vendor_id = zuta_it.id('vendor_a')
   and user_id = zuta_it.id('user_d');

select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.set_result(
  'staff_change',
  to_jsonb(public.change_storefront_slug(
    zuta_it.id('vendor_a'),
    '  ZUTA-IT-STAFF-NEW-0006  '
  ))
);

select zuta_it.assert(
  zuta_it.result('staff_change') = to_jsonb('zuta-it-staff-new-0006'::text),
  'PERMISSIONS: explicit storefront:manage allows staff slug change'
);

select zuta_it.set_result(
  'staff_pub',
  public.publish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('staff_pub')->>'status' = 'published',
  'PERMISSIONS: explicit storefront:manage allows staff publish'
);

select zuta_it.set_result(
  'staff_unpub',
  public.unpublish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('staff_unpub')->>'status' = 'draft',
  'PERMISSIONS: explicit storefront:manage allows staff unpublish'
);

select zuta_it.leave_role();

-- 9c. Role admin implies permission even with empty permissions JSON
update public.vendor_members
   set role = 'admin',
       permissions = '{}'::jsonb
 where vendor_id = zuta_it.id('vendor_a')
   and user_id = zuta_it.id('user_d');

select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.set_result(
  'admin_pub',
  public.publish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('admin_pub')->>'status' = 'published',
  'PERMISSIONS: active admin publish allowed without explicit permission key'
);

select zuta_it.set_result(
  'admin_unpub',
  public.unpublish_storefront(zuta_it.id('vendor_a'))
);

select zuta_it.assert(
  zuta_it.result('admin_unpub')->>'status' = 'draft',
  'PERMISSIONS: active admin unpublish allowed without explicit permission key'
);

select zuta_it.leave_role();

-- 9d. Suspended staff/admin loses RLS access and all storefront permissions
update public.vendor_members
   set status = 'suspended'
 where vendor_id = zuta_it.id('vendor_a')
   and user_id = zuta_it.id('user_d');

select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors),
  'PERMISSIONS: suspended staff loses vendor RLS visibility'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts),
  'PERMISSIONS: suspended staff loses storefront RLS visibility'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: suspended admin cannot change slug',
  format('select public.change_storefront_slug(%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-d-suspended-0006'),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: suspended admin cannot publish',
  format('select public.publish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.expect_error_code(
  'PERMISSIONS: suspended admin cannot unpublish',
  format('select public.unpublish_storefront(%L::uuid)', zuta_it.id('vendor_a')),
  '42501', 'You do not have permission to manage this Storefront'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 10: tenant RLS isolation and direct write restrictions
-- ---------------------------------------------------------------------------
-- 10a. Tenant isolation
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner A sees exactly vendor A'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.storefronts),
  'RLS: owner A sees exactly storefront A'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendor_profiles),
  'RLS: owner A sees exactly profile A'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendor_settings),
  'RLS: owner A sees exactly settings A'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v where v.id = zuta_it.id('vendor_b')),
  'RLS: owner A cannot SELECT vendor B'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts s where s.id = zuta_it.id('storefront_b')),
  'RLS: owner A cannot SELECT storefront B'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_profiles vp
    where vp.vendor_id = zuta_it.id('vendor_b')),
  'RLS: owner A cannot SELECT profile B'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_settings vs
    where vs.vendor_id = zuta_it.id('vendor_b')),
  'RLS: owner A cannot SELECT settings B'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner B sees exactly vendor B'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.storefronts),
  'RLS: owner B sees exactly storefront B'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v where v.id = zuta_it.id('vendor_a')),
  'RLS: owner B cannot SELECT vendor A'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts s where s.id = zuta_it.id('storefront_a')),
  'RLS: owner B cannot SELECT storefront A'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_profiles vp
    where vp.vendor_id = zuta_it.id('vendor_a')),
  'RLS: owner B cannot SELECT profile A'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner C sees exactly vendor C'
);
select zuta_it.assert_eq(
  1,
  (select count(*) from public.storefronts),
  'RLS: owner C sees exactly storefront C'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors v where v.id = zuta_it.id('vendor_a')),
  'RLS: owner C cannot SELECT vendor A'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts s where s.id = zuta_it.id('storefront_a')),
  'RLS: owner C cannot SELECT storefront A'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_f'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner F sees only her one Vendor'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts),
  'RLS: owner F sees no Storefront for her deliberately incomplete fixture'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_profiles),
  'RLS: owner F sees no profile row for her deliberately incomplete fixture'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_settings),
  'RLS: owner F sees no settings row for her deliberately incomplete fixture'
);

select zuta_it.leave_role();
select zuta_it.become(zuta_it.id('user_d'), 'authenticated');

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors),
  'RLS: suspended staff D sees no vendors'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.storefronts),
  'RLS: suspended staff D sees no storefronts'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_profiles),
  'RLS: suspended staff D sees no vendor profiles'
);
select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendor_settings),
  'RLS: suspended staff D sees no vendor settings'
);

select zuta_it.leave_role();

-- 10b. Authenticated direct writes on protected tables are denied
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated INSERT vendors denied',
  format('insert into public.vendors (owner_user_id, business_name) values (%L::uuid, %L)',
    zuta_it.id('user_a'), 'ZUTA IT Rogue Vendor'),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated UPDATE vendors denied',
  format('update public.vendors set status = %L where id = %L',
    'suspended', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated DELETE vendors denied',
  format('delete from public.vendors where id = %L', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated INSERT vendor_profiles denied',
  format('insert into public.vendor_profiles (vendor_id, business_category) values (%L::uuid, %L)',
    zuta_it.id('vendor_a'), 'Other'),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated UPDATE vendor_profiles denied',
  format('update public.vendor_profiles set contact_phone = %L where vendor_id = %L',
    '+2348012345678', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated INSERT vendor_settings denied',
  format('insert into public.vendor_settings (vendor_id) values (%L::uuid)',
    zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated UPDATE vendor_settings denied',
  format('update public.vendor_settings set timezone = %L where vendor_id = %L',
    'UTC', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated INSERT storefronts denied',
  format('insert into public.storefronts (vendor_id, slug, display_name) values (%L::uuid, %L, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-rogue-0006', 'Rogue Store'),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated UPDATE storefronts denied',
  format('update public.storefronts set slug = %L where vendor_id = %L',
    'zuta-it-hacked-0006', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated DELETE storefronts denied',
  format('delete from public.storefronts where vendor_id = %L', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated INSERT reserved_slugs denied',
  'insert into public.reserved_slugs (slug, reason) values (''zuta-it-rogue-reserved'', ''manual'')',
  '42501'
);

select zuta_it.expect_error_code(
  'RLS WRITE: authenticated SELECT reserved_slugs denied',
  'select count(*) from public.reserved_slugs',
  '42501'
);

select zuta_it.leave_role();

-- 10c. Anonymous read/write restrictions
select zuta_it.become(null, 'anon');

select zuta_it.assert(
  public.get_public_storefront(zuta_it.storefront_slug(zuta_it.id('storefront_a'))) is null,
  'RLS: anon cannot read draft storefront A through curated projection'
);

select zuta_it.expect_error_code(
  'ANON: SELECT vendors denied',
  'select count(*) from public.vendors',
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: SELECT vendor_profiles denied',
  'select count(*) from public.vendor_profiles',
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: SELECT vendor_settings denied',
  'select count(*) from public.vendor_settings',
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: SELECT reserved_slugs denied',
  'select count(*) from public.reserved_slugs',
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: INSERT storefronts denied',
  format('insert into public.storefronts (vendor_id, slug, display_name) values (%L::uuid, %L, %L)',
    zuta_it.id('vendor_a'), 'zuta-it-anon-0006', 'Anon Store'),
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: UPDATE storefronts denied',
  format('update public.storefronts set display_name = %L where vendor_id = %L',
    'Hacked', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.expect_error_code(
  'ANON: DELETE storefronts denied',
  format('delete from public.storefronts where vendor_id = %L', zuta_it.id('vendor_a')),
  '42501'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 11: light regressions for migrations 0001-0005
-- ---------------------------------------------------------------------------
-- 11a. Static 0005 helper properties, EXECUTE grants, FK and trigger wiring
do $$
declare
  v_count bigint;
  v_def text;
  v_definer boolean;
  v_config text[];
  v_actual boolean;
  v_oid oid;
  v_rec record;
begin
  for v_rec in
    select * from (values
      ('refresh_product_search_vector'),
      ('recalc_product_price_range'),
      ('check_catalog_completeness_trigger')
    ) as t(fn_name)
  loop
    select p.prosecdef, coalesce(p.proconfig, '{}')
      into v_definer, v_config
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'app_private'
       and p.proname = v_rec.fn_name
       and p.prokind = 'f';

    perform zuta_it.assert(
      v_definer is true,
      format('0005 REGRESSION: app_private.%s is SECURITY DEFINER', v_rec.fn_name)
    );
    perform zuta_it.assert(
      v_config @> array['search_path=""'],
      format('0005 REGRESSION: app_private.%s has empty search_path', v_rec.fn_name)
    );
  end loop;

  for v_rec in
    select * from (values
      ('rebuild_product_search_vector'),
      ('recalc_product_price_for'),
      ('check_product_variant_completeness')
    ) as t(fn_name)
  loop
    select p.oid
      into v_oid
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'app_private'
       and p.proname = v_rec.fn_name
       and p.prokind = 'f';

    v_actual := has_function_privilege('authenticated', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual is false,
      format('0005 REGRESSION: %s authenticated=%s (expected false)',
        v_rec.fn_name, v_actual)
    );
    v_actual := has_function_privilege('anon', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual is false,
      format('0005 REGRESSION: %s anon=%s (expected false)',
        v_rec.fn_name, v_actual)
    );
    v_actual := has_function_privilege('public', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual is false,
      format('0005 REGRESSION: %s PUBLIC=%s (expected false)',
        v_rec.fn_name, v_actual)
    );
    v_actual := has_function_privilege('service_role', v_oid, 'execute');
    perform zuta_it.assert(
      v_actual is true,
      format('0005 REGRESSION: %s service_role=%s (expected true)',
        v_rec.fn_name, v_actual)
    );
  end loop;

  select count(*)
    into v_count
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_product_option_id_attribute__fkey';
  perform zuta_it.assert_eq(
    0,
    v_count,
    '0005 REGRESSION: old non-vendor option-value FK is gone'
  );

  select count(*)
    into v_count
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_vendor_option_value_fkey'
     and contype = 'f';
  perform zuta_it.assert_eq(
    1,
    v_count,
    '0005 REGRESSION: vendor-qualified option-value FK exists'
  );

  select pg_get_constraintdef(oid)
    into v_def
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_vendor_option_value_fkey';
  perform zuta_it.assert(
    v_def like '%FOREIGN KEY (vendor_id, product_option_id, attribute_value_id)%'
    and v_def like '%REFERENCES product_option_values(vendor_id, product_option_id, attribute_value_id)%',
    format('0005 REGRESSION: new FK definition is vendor-qualified (got: %s)', v_def)
  );

  select count(*)
    into v_count
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    join pg_proc p on p.oid = t.tgfoid
    join pg_namespace pn on pn.oid = p.pronamespace
   where n.nspname = 'public'
     and not t.tgisinternal
     and (
       (c.relname = 'product_tags'
         and t.tgname = 'product_tags_refresh_search_vector'
         and pn.nspname = 'app_private'
         and p.proname = 'refresh_product_search_vector')
       or (c.relname = 'product_variants'
         and t.tgname = 'product_variants_recalc_price_range'
         and pn.nspname = 'app_private'
         and p.proname = 'recalc_product_price_range')
       or (t.tgname in ('products_check_completeness',
                        'product_variants_check_completeness',
                        'product_options_check_completeness',
                        'product_variant_option_values_check_completeness')
         and pn.nspname = 'app_private'
         and p.proname = 'check_catalog_completeness_trigger')
     );
  perform zuta_it.assert_eq(
    6,
    v_count,
    '0005 REGRESSION: 6 catalogue triggers wired to intermediate functions'
  );
end;
$$;

-- 11b. Dynamic catalogue trigger chain still works as authenticated owner A
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

insert into public.categories (vendor_id, storefront_id, name, slug, is_active, position)
values (zuta_it.id('vendor_a'), zuta_it.id('storefront_a'), 'ZUTA IT 0006 Regression Category',
        'zuta-it-0006-regression-cat', true, 0);

insert into public.tags (vendor_id, storefront_id, name, slug)
values (zuta_it.id('vendor_a'), zuta_it.id('storefront_a'), 'ZUTA IT Regsearchtag',
        'zuta-it-0006-regression-tag');

insert into public.products
  (vendor_id, storefront_id, category_id, name, slug, product_type, status, visibility)
select
  zuta_it.id('vendor_a'),
  zuta_it.id('storefront_a'),
  c.id,
  'Zuta Regsearchword',
  'zuta-it-0006-regression',
  'simple',
  'draft',
  'public'
from public.categories c
where c.vendor_id = zuta_it.id('vendor_a')
  and c.slug = 'zuta-it-0006-regression-cat';

select zuta_it.set_id('reg_product', p.id)
  from public.products p
 where p.vendor_id = zuta_it.id('vendor_a')
   and p.slug = 'zuta-it-0006-regression';

insert into public.product_variants
  (vendor_id, storefront_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('storefront_a'), zuta_it.id('reg_product'),
   'ZUTA IT Regression Default', 'ZUTA-IT-0006-REG',
   100000, null, true, true, 0, '__default__');

select zuta_it.assert(
  (select min_price_kobo = 100000 and max_price_kobo = 100000
     from public.products
    where id = zuta_it.id('reg_product')) is true,
  '0005 REGRESSION: variant trigger recalculates product price range'
);

insert into public.product_tags (vendor_id, storefront_id, product_id, tag_id)
select zuta_it.id('vendor_a'), zuta_it.id('storefront_a'), zuta_it.id('reg_product'), t.id
from public.tags t
where t.vendor_id = zuta_it.id('vendor_a')
  and t.slug = 'zuta-it-0006-regression-tag';

select zuta_it.assert(
  (
    (select search_vector @@ to_tsquery('english', 'regsearchword')
       from public.products
      where id = zuta_it.id('reg_product')) is true
    and
    (select search_vector @@ to_tsquery('english', 'regsearchtag')
       from public.products
      where id = zuta_it.id('reg_product')) is true
  ),
  '0005 REGRESSION: product + product_tags triggers maintain search_vector'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 12: summary
-- ---------------------------------------------------------------------------
select zuta_it.assert(
  true,
  'ALL SECTIONS COMPLETE - rolling back all zuta_it fixtures and helpers'
);

do $$
begin
  raise notice 'RESULT: all 0006 integration tests passed; transaction rolled back.';
end;
$$;

rollback;
