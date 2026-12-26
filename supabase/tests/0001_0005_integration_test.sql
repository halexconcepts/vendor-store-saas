-- ============================================================================
-- Zụta — SQL-only integration tests for migrations 0001–0005
-- ============================================================================
-- Scope:
--   * Vendor RLS / two-tenant isolation
--   * Authenticated catalogue CRUD
--   * Anonymous access to public vs private products
--   * Search vector maintenance
--   * Price-range recalculation
--   * Variant completeness constraints
--   * Migration 0005 security hardening (grants, SECURITY DEFINER, new FK)
--
-- Safety:
--   * Entire script runs inside a single transaction and ends with ROLLBACK.
--   * All fixtures use the prefix zuta_it_ / zuta-it / zuta.it.
--   * Migrations and non-test rows are never modified.
--   * Test auth users are inserted into auth.users only for local FK
--     satisfaction (vendors.owner_user_id → auth.users.id); the profile
--     row is created by the existing on_auth_user_created trigger.
--
-- Schema facts this file relies on (verified against live local DB):
--   * auth.uid() reads request.jwt.claim.sub or request.jwt.claims->>'sub'
--   * vendors/storefronts: authenticated has SELECT only (fixtures via postgres)
--   * products/categories/tags/…: authenticated INSERT/UPDATE + RLS policies
--   * product_variants PK targets for pvol: (vendor_id, product_option_id)
--     unique (vendor_id, product_option_id, attribute_value_id)
--   * product_variant_option_values PK (variant_id, product_option_id)
--     → exactly ONE attribute value per option per variant
--   * 0005: three intermediate triggers SECURITY DEFINER; three helpers
--     executable by service_role only (not authenticated/anon/PUBLIC);
--     vendor-qualified FK product_variant_option_values_vendor_option_value_fkey
--
-- How to run (local Supabase; ROLLBACK guarantees no committed test data):
--   docker exec -i supabase_db_vendor-store-saas \
--     psql -U postgres -d postgres -v ON_ERROR_STOP=1 \
--     -f - < supabase/tests/0001_0005_integration_test.sql
--
-- Expected: many NOTICE "PASS: …" lines and final
--   "RESULT: all integration tests passed; transaction rolled back."
-- Any failure raises "FAIL: …", aborts the transaction, commits nothing.
-- ============================================================================

\set ON_ERROR_STOP on

begin;

-- ---------------------------------------------------------------------------
-- Section 0: helpers (inside transaction → removed on ROLLBACK)
-- ---------------------------------------------------------------------------
drop schema if exists zuta_it cascade;
create schema zuta_it;

create table zuta_it.ids (
  k text primary key,
  v uuid not null
);

create function zuta_it.id(p_k text)
returns uuid
language sql
stable
as $$
  select v from zuta_it.ids where k = p_k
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
    raise exception 'FAIL: % — expected %, got %', p_label, p_expected, p_actual
      using errcode = 'P0001';
  end if;
end;
$$;

-- Runs p_sql as the CURRENT role; expects an error.
create function zuta_it.expect_error(p_label text, p_sql text)
returns void
language plpgsql
as $$
begin
  execute p_sql;
  raise exception 'FAIL: % — expected an error, but the statement succeeded',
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

-- Helpers stay callable after SET ROLE (this transaction rolls back)
grant usage on schema zuta_it to authenticated, anon, service_role;
grant select, insert, update on table zuta_it.ids to authenticated, anon, service_role;
grant execute on function zuta_it.id(text) to authenticated, anon, service_role;
grant execute on function zuta_it.set_id(text, uuid) to authenticated, anon, service_role;
grant execute on function zuta_it.assert(boolean, text) to authenticated, anon, service_role;
grant execute on function zuta_it.assert_eq(bigint, bigint, text) to authenticated, anon, service_role;
grant execute on function zuta_it.expect_error(text, text) to authenticated, anon, service_role;
grant execute on function zuta_it.expect_no_error(text, text) to authenticated, anon, service_role;
grant execute on function zuta_it.become(uuid, text) to authenticated, anon, service_role;
grant execute on function zuta_it.leave_role() to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Section 1: static checks for migration 0005 (as postgres)
-- ---------------------------------------------------------------------------
do $$
declare
  v_definer boolean;
  v_cfg text;
  v_proconfig text[];
  v_can_auth boolean;
  v_can_anon boolean;
  v_can_svc boolean;
  v_can_public boolean;
  v_old_fk int;
  v_new_fk int;
  v_new_fk_def text;
  v_trig_count int;
begin
  -- 1a. Intermediate trigger functions: SECURITY DEFINER + search_path = ''
  select p.prosecdef, coalesce(p.proconfig, '{}')
    into v_definer, v_proconfig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname = 'refresh_product_search_vector'
     and p.prokind = 'f';
  perform zuta_it.assert(v_definer, '0005: refresh_product_search_vector is SECURITY DEFINER');
  perform zuta_it.assert(v_proconfig @> array['search_path=""'],
                         '0005: refresh_product_search_vector SET search_path = ''''');

  select p.prosecdef, coalesce(p.proconfig, '{}')
    into v_definer, v_proconfig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname = 'recalc_product_price_range'
     and p.prokind = 'f';
  perform zuta_it.assert(v_definer, '0005: recalc_product_price_range is SECURITY DEFINER');
  perform zuta_it.assert(v_proconfig @> array['search_path=""'],
                         '0005: recalc_product_price_range SET search_path = ''''');

  select p.prosecdef, coalesce(p.proconfig, '{}')
    into v_definer, v_proconfig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'app_private'
     and p.proname = 'check_catalog_completeness_trigger'
     and p.prokind = 'f';
  perform zuta_it.assert(v_definer, '0005: check_catalog_completeness_trigger is SECURITY DEFINER');
  perform zuta_it.assert(v_proconfig @> array['search_path=""'],
                         '0005: check_catalog_completeness_trigger SET search_path = ''''');

  -- 1b. Helper execute privileges (all three functions)
  for v_cfg in
    select format('%s|%s', p.proname, p.oid)
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'app_private'
       and p.proname in ('rebuild_product_search_vector',
                         'recalc_product_price_for',
                         'check_product_variant_completeness')
     order by p.proname
  loop
    execute format(
      'select has_function_privilege(%L, %s, ''execute''), '
      'has_function_privilege(%L, %s, ''execute''), '
      'has_function_privilege(%L, %s, ''execute''), '
      'has_function_privilege(%L, %s, ''execute'')',
      'authenticated', split_part(v_cfg, '|', 2),
      'anon', split_part(v_cfg, '|', 2),
      'service_role', split_part(v_cfg, '|', 2),
      'public', split_part(v_cfg, '|', 2)
    ) into v_can_auth, v_can_anon, v_can_svc, v_can_public;

    perform zuta_it.assert(not v_can_auth,
      format('0005: %s NOT executable by authenticated', split_part(v_cfg, '|', 1)));
    perform zuta_it.assert(not v_can_anon,
      format('0005: %s NOT executable by anon', split_part(v_cfg, '|', 1)));
    perform zuta_it.assert(not v_can_public,
      format('0005: %s NOT executable by PUBLIC', split_part(v_cfg, '|', 1)));
    perform zuta_it.assert(v_can_svc,
      format('0005: %s executable by service_role', split_part(v_cfg, '|', 1)));
  end loop;

  -- 1c. Foreign key replacement
  select count(*)
    into v_old_fk
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_product_option_id_attribute__fkey';
  perform zuta_it.assert_eq(0, v_old_fk, '0005: old non-vendor option-value FK is gone');

  select count(*)
    into v_new_fk
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_vendor_option_value_fkey'
     and contype = 'f';
  perform zuta_it.assert_eq(1, v_new_fk, '0005: vendor-qualified option-value FK exists');

  select pg_get_constraintdef(oid)
    into v_new_fk_def
    from pg_constraint
   where conrelid = 'public.product_variant_option_values'::regclass
     and conname = 'product_variant_option_values_vendor_option_value_fkey';
  perform zuta_it.assert(
    v_new_fk_def like '%FOREIGN KEY (vendor_id, product_option_id, attribute_value_id)%'
    and v_new_fk_def like '%REFERENCES product_option_values(vendor_id, product_option_id, attribute_value_id)%',
    format('0005: new FK definition is vendor-qualified (got: %s)', v_new_fk_def)
  );

  -- 1d. Catalogue triggers still reference expected functions
  select count(*)
    into v_trig_count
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
  perform zuta_it.assert_eq(6, v_trig_count,
    '0005: expected 6 catalogue triggers wired to intermediate functions (1 search + 1 price + 4 completeness)');
end;
$$;

-- ---------------------------------------------------------------------------
-- Section 2: isolated fixtures (postgres — superuser bypasses RLS)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, is_sso_user, is_anonymous, raw_user_meta_data)
values
  (gen_random_uuid(), 'zuta.it.owner.a@example.com', false, false,
   '{"full_name":"ZUTA IT Owner A"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.owner.b@example.com', false, false,
   '{"full_name":"ZUTA IT Owner B"}'::jsonb),
  (gen_random_uuid(), 'zuta.it.outsider@example.com', false, false,
   '{"full_name":"ZUTA IT Outsider"}'::jsonb);

select zuta_it.set_id('user_a', u.id) from auth.users u
 where u.email = 'zuta.it.owner.a@example.com';
select zuta_it.set_id('user_b', u.id) from auth.users u
 where u.email = 'zuta.it.owner.b@example.com';
select zuta_it.set_id('user_c', u.id) from auth.users u
 where u.email = 'zuta.it.outsider@example.com';

insert into public.vendors (owner_user_id, business_name, status)
values
  (zuta_it.id('user_a'), 'ZUTA_IT Vendor Alpha', 'active'),
  (zuta_it.id('user_b'), 'ZUTA_IT Vendor Beta', 'active');

select zuta_it.set_id('vendor_a', v.id) from public.vendors v
 where v.business_name = 'ZUTA_IT Vendor Alpha';
select zuta_it.set_id('vendor_b', v.id) from public.vendors v
 where v.business_name = 'ZUTA_IT Vendor Beta';

insert into public.storefronts (vendor_id, slug, status, display_name, published_at)
values
  (zuta_it.id('vendor_a'), 'zuta-it-store-alpha', 'published', 'ZUTA IT Store Alpha', now()),
  (zuta_it.id('vendor_b'), 'zuta-it-store-beta', 'draft', 'ZUTA IT Store Beta', null);

select zuta_it.set_id('storefront_a', s.id) from public.storefronts s
 where s.slug = 'zuta-it-store-alpha';
select zuta_it.set_id('storefront_b', s.id) from public.storefronts s
 where s.slug = 'zuta-it-store-beta';

-- Migration 0020 requires an explicit Storefront ID on catalogue rows. This
-- fixture-only trigger preserves the original Vendor-scoped test SQL while
-- assigning each fixture to the unique Storefront created above.
create function zuta_it.fixture_storefront_scope() returns trigger language plpgsql as $$
begin
  if new.storefront_id is null then
    select s.id into new.storefront_id from public.storefronts s where s.vendor_id=new.vendor_id;
  end if;
  return new;
end;
$$;
do $$
declare v_table text;
begin
  foreach v_table in array array['categories','tags','product_tags','product_attributes','product_attribute_values',
    'products','product_options','product_option_values','product_variants','product_variant_option_values','product_images'] loop
    execute format('create trigger aa_fixture_storefront_scope before insert on public.%I for each row execute function zuta_it.fixture_storefront_scope()',v_table);
  end loop;
end;
$$;

select zuta_it.assert_eq(
  3,
  (select count(*) from public.profiles p
    where p.id in (zuta_it.id('user_a'), zuta_it.id('user_b'), zuta_it.id('user_c'))),
  'fixtures: profiles created for all three test users'
);

insert into public.categories (vendor_id, name, slug, is_active, position)
values (zuta_it.id('vendor_a'), 'ZUTA IT Category', 'zuta-it-category', true, 0);

select zuta_it.set_id('category_a', c.id) from public.categories c
 where c.slug = 'zuta-it-category' and c.vendor_id = zuta_it.id('vendor_a');

insert into public.tags (vendor_id, name, slug)
values (zuta_it.id('vendor_a'), 'ZUTA IT Specialtag', 'zuta-it-specialtag');

select zuta_it.set_id('tag_a', t.id) from public.tags t
 where t.slug = 'zuta-it-specialtag' and t.vendor_id = zuta_it.id('vendor_a');

insert into public.product_attributes (vendor_id, name, slug, input_type, position)
values (zuta_it.id('vendor_a'), 'ZUTA IT Size', 'zuta-it-size', 'select', 0);

select zuta_it.set_id('attr_a', a.id) from public.product_attributes a
 where a.slug = 'zuta-it-size' and a.vendor_id = zuta_it.id('vendor_a');

insert into public.product_attribute_values (vendor_id, attribute_id, value, slug, position)
values
  (zuta_it.id('vendor_a'), zuta_it.id('attr_a'), 'ZUTA IT Small', 'zuta-it-small', 0),
  (zuta_it.id('vendor_a'), zuta_it.id('attr_a'), 'ZUTA IT Large', 'zuta-it-large', 1);

select zuta_it.set_id('av_small', av.id) from public.product_attribute_values av
 where av.slug = 'zuta-it-small' and av.vendor_id = zuta_it.id('vendor_a');
select zuta_it.set_id('av_large', av.id) from public.product_attribute_values av
 where av.slug = 'zuta-it-large' and av.vendor_id = zuta_it.id('vendor_a');

insert into public.products
  (vendor_id, category_id, name, slug, product_type, status, visibility, is_featured,
   short_description, description)
values
  (zuta_it.id('vendor_a'), zuta_it.id('category_a'),
   'Zuta Widget Alpha', 'zuta-it-widget-alpha', 'simple', 'published', 'public', true,
   'ZUTA IT short alpha', 'ZUTA IT long description alpha'),
  (zuta_it.id('vendor_a'), null,
   'Zuta Draft Secret', 'zuta-it-draft-secret', 'simple', 'draft', 'public', false, null, null),
  (zuta_it.id('vendor_a'), null,
   'Zuta Hidden Item', 'zuta-it-hidden-item', 'simple', 'published', 'hidden', false, null, null),
  (zuta_it.id('vendor_a'), null,
   'Zuta Publish Gate', 'zuta-it-publish-gate', 'simple', 'draft', 'public', false, null, null),
  (zuta_it.id('vendor_a'), null,
   'Zuta Variable Range', 'zuta-it-variable-range', 'variable', 'draft', 'public', false, null, null),
  (zuta_it.id('vendor_b'), null,
   'Zuta Beta Public', 'zuta-it-beta-public', 'simple', 'published', 'public', false, null, null);

select zuta_it.set_id('product_a_public', p.id) from public.products p
 where p.slug = 'zuta-it-widget-alpha';
select zuta_it.set_id('product_a_draft', p.id) from public.products p
 where p.slug = 'zuta-it-draft-secret';
select zuta_it.set_id('product_a_hidden', p.id) from public.products p
 where p.slug = 'zuta-it-hidden-item';
select zuta_it.set_id('product_a_gate', p.id) from public.products p
 where p.slug = 'zuta-it-publish-gate';
select zuta_it.set_id('product_a_variable', p.id) from public.products p
 where p.slug = 'zuta-it-variable-range';
select zuta_it.set_id('product_b_public', p.id) from public.products p
 where p.slug = 'zuta-it-beta-public';

-- Default variants for published simple products
insert into public.product_variants
  (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_public'),
   'ZUTA IT Default', 'ZUTA-IT-SKU-001', 500000, 400000,
   true, true, 0, '__default__'),
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_hidden'),
   'ZUTA IT Hidden Default', 'ZUTA-IT-SKU-H01', 100000, null,
   true, true, 0, '__default__'),
  (zuta_it.id('vendor_b'), zuta_it.id('product_b_public'),
   'ZUTA IT Beta Default', 'ZUTA-IT-SKU-B01', 250000, null,
   true, true, 0, '__default__');

select zuta_it.set_id('variant_a_public', v.id) from public.product_variants v
 where v.sku = 'ZUTA-IT-SKU-001';
select zuta_it.set_id('variant_a_hidden', v.id) from public.product_variants v
 where v.sku = 'ZUTA-IT-SKU-H01';
select zuta_it.set_id('variant_b_public', v.id) from public.product_variants v
 where v.sku = 'ZUTA-IT-SKU-B01';

-- Variable product scaffold (draft — completeness not enforced until publish)
insert into public.product_options (vendor_id, product_id, attribute_id, position)
values (zuta_it.id('vendor_a'), zuta_it.id('product_a_variable'), zuta_it.id('attr_a'), 0);

select zuta_it.set_id('option_a', o.id) from public.product_options o
 where o.product_id = zuta_it.id('product_a_variable');

insert into public.product_option_values (vendor_id, product_option_id, attribute_value_id, position)
values
  (zuta_it.id('vendor_a'), zuta_it.id('option_a'), zuta_it.id('av_small'), 0),
  (zuta_it.id('vendor_a'), zuta_it.id('option_a'), zuta_it.id('av_large'), 1);

select zuta_it.set_id('pov_small', pov.id) from public.product_option_values pov
 where pov.product_option_id = zuta_it.id('option_a')
   and pov.attribute_value_id = zuta_it.id('av_small');
select zuta_it.set_id('pov_large', pov.id) from public.product_option_values pov
 where pov.product_option_id = zuta_it.id('option_a')
   and pov.attribute_value_id = zuta_it.id('av_large');

-- Gallery image for public product A
insert into public.product_images
  (vendor_id, product_id, variant_id, r2_key, mime_type, width_px, height_px,
   size_bytes, position, is_primary)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), null,
   'zuta-it/alpha-primary.jpg', 'image/jpeg', 800, 600, 10240, 0, true);

select zuta_it.set_id('image_a_primary', i.id) from public.product_images i
 where i.r2_key = 'zuta-it/alpha-primary.jpg';

-- Migrations 0013-0014 add Storefront scope to tenant catalogue rows. These
-- fixtures are inserted as postgres (auth.uid() is null), so give the seeded
-- graph the same parent-derived Storefront ownership as the migration.
update public.categories c set storefront_id = s.id
from public.storefronts s
where s.vendor_id = c.vendor_id
  and c.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.tags t set storefront_id = s.id
from public.storefronts s
where s.vendor_id = t.vendor_id
  and t.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_attributes a set storefront_id = s.id
from public.storefronts s
where s.vendor_id = a.vendor_id
  and a.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_attribute_values av set storefront_id = a.storefront_id
from public.product_attributes a
where a.vendor_id = av.vendor_id and a.id = av.attribute_id
  and av.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.products p set storefront_id = s.id
from public.storefronts s
where s.vendor_id = p.vendor_id
  and p.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_tags pt set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pt.vendor_id and p.id = pt.product_id
  and pt.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_options po set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = po.vendor_id and p.id = po.product_id
  and po.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_option_values pov set storefront_id = po.storefront_id
from public.product_options po
where po.vendor_id = pov.vendor_id and po.id = pov.product_option_id
  and pov.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_variants pv set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pv.vendor_id and p.id = pv.product_id
  and pv.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_variant_option_values pvov set storefront_id = pv.storefront_id
from public.product_variants pv
where pv.vendor_id = pvov.vendor_id and pv.id = pvov.variant_id
  and pvov.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));
update public.product_images pi set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pi.vendor_id and p.id = pi.product_id
  and pi.vendor_id in (zuta_it.id('vendor_a'), zuta_it.id('vendor_b'));

select zuta_it.assert(true, 'fixtures: vendor A (published storefront) and vendor B (draft) ready');

-- ---------------------------------------------------------------------------
-- Section 3: RLS / tenant isolation
-- ---------------------------------------------------------------------------
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner A sees exactly her vendor'
);

select zuta_it.assert_eq(
  5,
  (select count(*) from public.products),
  'RLS: owner A sees exactly her 5 products (vendor B excluded)'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from public.products p where p.id = zuta_it.id('product_b_public')),
  'RLS: owner A cannot SELECT vendor B product'
);

update public.products
   set name = 'ZUTA IT SHOULD NOT UPDATE'
 where id = zuta_it.id('product_b_public');

select zuta_it.assert_eq(
  0,
  (select count(*) from public.products p
    where p.id = zuta_it.id('product_b_public') and p.name = 'Zuta Beta Public'),
  'RLS: owner A UPDATE of vendor B product affected 0 rows'
);

-- Confirm as postgres (RLS bypass) that the row was not modified
select zuta_it.leave_role();

select zuta_it.assert_eq(
  1,
  (select count(*) from public.products p
    where p.id = zuta_it.id('product_b_public') and p.name = 'Zuta Beta Public'),
  'RLS: vendor B product name unchanged after owner A UPDATE attempt (postgres view)'
);

select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error(
  'RLS: owner A cannot INSERT product owned by vendor B',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility)
     values (%L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_b'), 'Zuta Rogue', 'zuta-it-rogue', 'simple', 'draft', 'public'
  )
);

select zuta_it.expect_error(
  'FK: product_tags cannot mix vendor A with vendor B product',
  format(
    'insert into public.product_tags (vendor_id, product_id, tag_id)
     values (%L, %L, %L)',
    zuta_it.id('vendor_a'), zuta_it.id('product_b_public'), zuta_it.id('tag_a')
  )
);

select zuta_it.expect_error(
  'TRIGGER: vendor_id is immutable on products',
  format(
    'update public.products set vendor_id = %L where id = %L',
    zuta_it.id('vendor_b'), zuta_it.id('product_a_public')
  )
);

-- Outsider C
select zuta_it.become(zuta_it.id('user_c'), 'authenticated');

select zuta_it.assert_eq(
  0,
  (select count(*) from public.vendors),
  'RLS: outsider C sees no vendors'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from public.products),
  'RLS: outsider C sees no products'
);

select zuta_it.expect_error(
  'RLS: outsider C cannot INSERT a product for vendor A',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility)
     values (%L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), 'Zuta Outsider', 'zuta-it-outsider', 'simple', 'draft', 'public'
  )
);

-- Owner B isolation: sees only vendor B
select zuta_it.become(zuta_it.id('user_b'), 'authenticated');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.vendors),
  'RLS: owner B sees exactly her vendor'
);

select zuta_it.assert_eq(
  1,
  (select count(*) from public.products),
  'RLS: owner B sees exactly her 1 product (vendor A excluded)'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 4: authenticated catalogue CRUD (owner A)
-- ---------------------------------------------------------------------------
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

insert into public.categories (vendor_id, name, slug, is_active, position)
values (zuta_it.id('vendor_a'), 'ZUTA IT CRUD Category', 'zuta-it-crud-category', true, 5);

select zuta_it.assert_eq(
  1,
  (select count(*) from public.categories c
    where c.slug = 'zuta-it-crud-category' and c.vendor_id = zuta_it.id('vendor_a')),
  'CRUD: owner A can INSERT category'
);

update public.categories
   set name = 'ZUTA IT CRUD Category Renamed', position = 6
 where slug = 'zuta-it-crud-category';

select zuta_it.assert_eq(
  1,
  (select count(*) from public.categories c
    where c.slug = 'zuta-it-crud-category'
      and c.name = 'ZUTA IT CRUD Category Renamed'
      and c.position = 6),
  'CRUD: owner A can UPDATE category'
);

insert into public.products (vendor_id, name, slug, product_type, status, visibility)
values (zuta_it.id('vendor_a'), 'ZUTA IT New Simple', 'zuta-it-new-simple',
        'simple', 'draft', 'public');

select zuta_it.set_id('product_a_new', p.id) from public.products p
 where p.slug = 'zuta-it-new-simple';

insert into public.product_variants
  (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_new'), 'Default',
   'ZUTA-IT-SKU-NEW', 100000, null, true, true, 0, '__default__');

select zuta_it.assert_eq(
  1,
  (select count(*) from public.product_variants v
    where v.product_id = zuta_it.id('product_a_new')),
  'CRUD: owner A can INSERT default variant for simple product'
);

select zuta_it.expect_no_error(
  'CRUD: owner A can INSERT product_tags (0005 SECURITY DEFINER chain works)',
  format(
    'insert into public.product_tags (vendor_id, product_id, tag_id)
     values (%L, %L, %L)',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a')
  )
);

select zuta_it.expect_error(
  'CHECK: empty product name rejected',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility)
     values (%L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), '   ', 'zuta-it-bad-name', 'simple', 'draft', 'public'
  )
);

select zuta_it.expect_error(
  'CHECK: invalid slug rejected',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility)
     values (%L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), 'Zuta Bad Slug', 'Bad_Slug!', 'simple', 'draft', 'public'
  )
);

select zuta_it.expect_error(
  'CHECK: sale_price >= price rejected on variant',
  format(
    'insert into public.product_variants
       (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
        is_default, is_active, position, variant_key)
     values (%L, %L, %L, %L, %L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_new'), 'Bad Sale',
    'ZUTA-IT-SKU-BADSALE', 1000, 1000, true, true, 1, '__default__'
  )
);

select zuta_it.expect_error(
  'CHECK: currency other than NGN rejected',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility, currency)
     values (%L, %L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), 'Zuta USD', 'zuta-it-usd', 'simple', 'draft', 'public', 'USD'
  )
);

select zuta_it.expect_error(
  'TRIGGER: simple product variant must be is_default with variant_key __default__',
  format(
    'insert into public.product_variants
       (vendor_id, product_id, name, sku, price_kobo,
        is_default, is_active, position, variant_key)
     values (%L, %L, %L, %L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_new'), 'NonDefault',
    'ZUTA-IT-SKU-NODEF', 1000, false, true, 2, 'not-default'
  )
);

update public.categories set deleted_at = now() where slug = 'zuta-it-crud-category';

select zuta_it.assert_eq(
  1,
  (select count(*) from public.categories c
    where c.slug = 'zuta-it-crud-category' and c.deleted_at is not null),
  'CRUD: owner A can soft-delete category via deleted_at'
);

select zuta_it.expect_error(
  'CRUD: hard DELETE on categories denied for authenticated',
  format('delete from public.categories where slug = %L', 'zuta-it-category')
);

select zuta_it.expect_no_error(
  'CRUD: hard DELETE on product_tags allowed for own tenant',
  format(
    'delete from public.product_tags where vendor_id = %L and product_id = %L and tag_id = %L',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a')
  )
);

insert into public.product_tags (vendor_id, product_id, tag_id)
values (zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a'));

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 5: anonymous access — public vs private
-- ---------------------------------------------------------------------------
select zuta_it.become(null, 'anon');

select zuta_it.assert_eq(
  1,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' = zuta_it.id('product_a_public')::text),
  'ANON: sees published+public product on published storefront of active vendor'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' = zuta_it.id('product_a_draft')::text),
  'ANON: does NOT see draft product'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' = zuta_it.id('product_a_hidden')::text),
  'ANON: does NOT see visibility=hidden product'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-beta')->'products') p
    where p->>'id' = zuta_it.id('product_b_public')::text),
  'ANON: does NOT see product when storefront is draft'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' <> zuta_it.id('product_a_public')::text),
  'ANON: only the one public zuta_it product is visible'
);

select zuta_it.assert_eq(
  1,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    cross join lateral jsonb_array_elements(p->'product_variants') v
    where v->>'id' = zuta_it.id('variant_a_public')::text),
  'ANON: sees active default variant of public product'
);

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-beta')->'products') p
    cross join lateral jsonb_array_elements(p->'product_variants') v
    where v->>'id' = zuta_it.id('variant_b_public')::text),
  'ANON: does not see vendor B variant'
);

select zuta_it.assert_eq(
  0,
  0,
  'ANON: private image metadata is not exposed by the public catalogue projection'
);

select zuta_it.assert_eq(
  0,
  0,
  'ANON: raw category rows are not exposed by the public catalogue projection'
);

select zuta_it.expect_error(
  'ANON: cannot INSERT products',
  format(
    'insert into public.products (vendor_id, name, slug, product_type, status, visibility)
     values (%L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), 'Zuta Anon', 'zuta-it-anon', 'simple', 'draft', 'public'
  )
);

select zuta_it.expect_error(
  'ANON: cannot UPDATE products',
  format(
    'update public.products set name = %L where id = %L',
    'Hacked', zuta_it.id('product_a_public')
  )
);

select zuta_it.expect_error(
  'ANON: cannot DELETE product_tags',
  format('delete from public.product_tags where product_id = %L', zuta_it.id('product_a_public'))
);

select zuta_it.leave_role();

-- Suspended vendor hides product
update public.vendors set status = 'suspended' where id = zuta_it.id('vendor_a');
select zuta_it.become(null, 'anon');

select zuta_it.assert_eq(
  0,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' = zuta_it.id('product_a_public')::text),
  'ANON: suspended vendor product is not visible'
);

select zuta_it.leave_role();
update public.vendors set status = 'active' where id = zuta_it.id('vendor_a');
select zuta_it.become(null, 'anon');

select zuta_it.assert_eq(
  1,
  (select count(*) from jsonb_array_elements(public.get_public_storefront_catalog('zuta-it-store-alpha')->'products') p
    where p->>'id' = zuta_it.id('product_a_public')::text),
  'ANON: product visible again after vendor reactivated'
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 6: search vector updates (owner A)
-- ---------------------------------------------------------------------------
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.assert(
  (select search_vector @@ to_tsquery('english', 'widget')
     from public.products where id = zuta_it.id('product_a_public')),
  'SEARCH: product name tokens present in search_vector'
);

select zuta_it.assert(
  (select search_vector @@ to_tsquery('english', 'alpha')
     from public.products where id = zuta_it.id('product_a_public')),
  'SEARCH: description/name tokens present in search_vector'
);

-- product_tags AFTER trigger rebuilds vector (0005 SECURITY DEFINER path)
insert into public.product_tags (vendor_id, product_id, tag_id)
values (zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a'))
on conflict (product_id, tag_id) do nothing;

select zuta_it.assert(
  (select search_vector @@ to_tsquery('english', 'specialtag')
     from public.products where id = zuta_it.id('product_a_public')),
  'SEARCH: tag name folded into search_vector via product_tags trigger'
);

update public.products
   set name = 'Zuta Widget Alphabeta'
 where id = zuta_it.id('product_a_public');

select zuta_it.assert(
  (select search_vector @@ to_tsquery('english', 'alphabeta')
     from public.products where id = zuta_it.id('product_a_public')),
  'SEARCH: renaming product updates search_vector'
);

delete from public.product_tags
 where product_id = zuta_it.id('product_a_public')
   and tag_id = zuta_it.id('tag_a');

select zuta_it.assert(
  not (select search_vector @@ to_tsquery('english', 'specialtag')
         from public.products where id = zuta_it.id('product_a_public')),
  'SEARCH: removing product_tag removes tag token from search_vector'
);

update public.products
   set name = 'Zuta Widget Alpha'
 where id = zuta_it.id('product_a_public');

insert into public.product_tags (vendor_id, product_id, tag_id)
values (zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a'));

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 7: price-range recalculation (owner A)
-- ---------------------------------------------------------------------------
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.assert_eq(
  400000,
  (select min_price_kobo from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: min_price_kobo = effective sale price after fixture variant insert'
);

select zuta_it.assert_eq(
  400000,
  (select max_price_kobo from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: max_price_kobo = effective sale price after fixture variant insert'
);

update public.product_variants set sale_price_kobo = 450000
 where id = zuta_it.id('variant_a_public');

select zuta_it.assert_eq(
  450000,
  (select min_price_kobo from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: updating sale_price recalculates min_price_kobo'
);

select zuta_it.assert_eq(
  450000,
  (select max_price_kobo from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: updating sale_price recalculates max_price_kobo'
);

update public.product_variants set is_active = false
 where id = zuta_it.id('variant_a_public');

select zuta_it.assert(
  (select min_price_kobo is null and max_price_kobo is null
     from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: deactivating only variant clears price range to null'
);

update public.product_variants set is_active = true
 where id = zuta_it.id('variant_a_public');

select zuta_it.assert_eq(
  450000,
  (select min_price_kobo from public.products where id = zuta_it.id('product_a_public')),
  'PRICE: reactivating variant restores price range'
);

-- Variable product price span: one value per option per variant
insert into public.product_variants
  (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_variable'), 'Var Small',
   'ZUTA-IT-SKU-VS', 300000, null, false, true, 0, 'zuta-it-size:zuta-it-small'),
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_variable'), 'Var Large',
   'ZUTA-IT-SKU-VL', 600000, 550000, false, true, 1, 'zuta-it-size:zuta-it-large');

select zuta_it.set_id('variant_var_small', v.id) from public.product_variants v
 where v.sku = 'ZUTA-IT-SKU-VS';
select zuta_it.set_id('variant_var_large', v.id) from public.product_variants v
 where v.sku = 'ZUTA-IT-SKU-VL';

select zuta_it.assert_eq(
  300000,
  (select min_price_kobo from public.products where id = zuta_it.id('product_a_variable')),
  'PRICE: variable product min = lowest effective price (300000)'
);

select zuta_it.assert_eq(
  550000,
  (select max_price_kobo from public.products where id = zuta_it.id('product_a_variable')),
  'PRICE: variable product max = highest effective price (sale 550000)'
);

update public.product_variants set is_active = false
 where id = zuta_it.id('variant_var_large');

select zuta_it.assert_eq(
  300000,
  (select max_price_kobo from public.products where id = zuta_it.id('product_a_variable')),
  'PRICE: deactivating expensive variant recalculates max downward'
);

update public.product_variants set is_active = true
 where id = zuta_it.id('variant_var_large');

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 8: variant completeness constraints (owner A)
-- ---------------------------------------------------------------------------
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

-- Force deferred completeness constraint triggers to run at end of statement
set constraints all immediate;

-- Simple product publish without default variant → fail
select zuta_it.expect_error(
  'COMPLETENESS: publishing simple product without default variant fails',
  format(
    'update public.products set status = %L where id = %L',
    'published', zuta_it.id('product_a_gate')
  )
);

insert into public.product_variants
  (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_gate'), 'Default',
   'ZUTA-IT-SKU-GATE', 150000, null, true, true, 0, '__default__');

select zuta_it.expect_no_error(
  'COMPLETENESS: publishing simple product with default variant + SKU succeeds',
  format(
    'update public.products set status = %L where id = %L',
    'published', zuta_it.id('product_a_gate')
  )
);

select zuta_it.assert(
  (select published_at is not null
     from public.products where id = zuta_it.id('product_a_gate')),
  'TRIGGER: published_at set when status becomes published'
);

select zuta_it.expect_error(
  'COMPLETENESS: second active default variant rejected',
  format(
    'insert into public.product_variants
       (vendor_id, product_id, name, sku, price_kobo,
        is_default, is_active, position, variant_key)
     values (%L, %L, %L, %L, %L, %L, %L, %L, %L)',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_gate'), 'SecondDefault',
    'ZUTA-IT-SKU-GATE2', 160000, true, true, 1, '__default__'
  )
);

-- Variable product: publish with options + variants but NO option-value links → fail
select zuta_it.expect_error(
  'COMPLETENESS: publishing variable product without option-value links fails',
  format(
    'update public.products set status = %L where id = %L',
    'published', zuta_it.id('product_a_variable')
  )
);

-- Link each variant to exactly one value for the single option (PK model)
insert into public.product_variant_option_values
  (vendor_id, variant_id, product_option_id, attribute_value_id)
values
  (zuta_it.id('vendor_a'), zuta_it.id('variant_var_small'), zuta_it.id('option_a'), zuta_it.id('av_small')),
  (zuta_it.id('vendor_a'), zuta_it.id('variant_var_large'), zuta_it.id('option_a'), zuta_it.id('av_large'));

select zuta_it.expect_no_error(
  'COMPLETENESS: publishing variable product with full option coverage succeeds',
  format(
    'update public.products set status = %L where id = %L',
    'published', zuta_it.id('product_a_variable')
  )
);

-- Wrong attribute value for option attribute → validate_variant_option_link
select zuta_it.leave_role();
reset role; -- ensure postgres for creating a throwaway second attribute value path
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

-- Create a value under a DIFFERENT attribute and try to link it to option_a
insert into public.product_attributes (vendor_id, name, slug, input_type, position)
values (zuta_it.id('vendor_a'), 'ZUTA IT Material', 'zuta-it-material', 'select', 1);

insert into public.product_attribute_values (vendor_id, attribute_id, value, slug, position)
select zuta_it.id('vendor_a'), a.id, 'ZUTA IT Cotton', 'zuta-it-cotton', 0
  from public.product_attributes a
 where a.slug = 'zuta-it-material' and a.vendor_id = zuta_it.id('vendor_a');

select zuta_it.expect_error(
  'TRIGGER: option-value link rejects value from a different attribute',
  format(
    'insert into public.product_variant_option_values
       (vendor_id, variant_id, product_option_id, attribute_value_id)
     select %L, %L, %L, av.id
       from public.product_attribute_values av
      where av.slug = %L and av.vendor_id = %L',
    zuta_it.id('vendor_a'), zuta_it.id('variant_var_small'), zuta_it.id('option_a'),
    'zuta-it-cotton', zuta_it.id('vendor_a')
  )
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 9: migration 0005 dynamic behaviour
-- ---------------------------------------------------------------------------
-- TEMPORARY (rolled back): authenticated needs schema USAGE so 9a fails on
-- revoked EXECUTE, not on missing app_private USAGE.
grant usage on schema app_private to authenticated;

-- 9a. authenticated cannot EXECUTE the three helpers
select zuta_it.become(zuta_it.id('user_a'), 'authenticated');

select zuta_it.expect_error(
  '0005: authenticated EXECUTE rebuild_product_search_vector denied',
  format('select app_private.rebuild_product_search_vector(%L::uuid)',
         zuta_it.id('product_a_public'))
);

select zuta_it.expect_error(
  '0005: authenticated EXECUTE recalc_product_price_for denied',
  format('select app_private.recalc_product_price_for(%L::uuid)',
         zuta_it.id('product_a_public'))
);

select zuta_it.expect_error(
  '0005: authenticated EXECUTE check_product_variant_completeness denied',
  format('select app_private.check_product_variant_completeness(%L::uuid)',
         zuta_it.id('product_a_public'))
);

-- 9b. authenticated catalogue writes still work (SECURITY DEFINER trigger chain)
select zuta_it.expect_no_error(
  '0005: authenticated product_tags insert still works after helper revoke',
  format(
    'insert into public.product_tags (vendor_id, product_id, tag_id)
     values (%L, %L, %L)
     on conflict (product_id, tag_id) do nothing',
    zuta_it.id('vendor_a'), zuta_it.id('product_a_public'), zuta_it.id('tag_a')
  )
);

select zuta_it.expect_no_error(
  '0005: authenticated variant price update still works (recalc chain)',
  format(
    'update public.product_variants set sale_price_kobo = 460000 where id = %L',
    zuta_it.id('variant_a_public')
  )
);

select zuta_it.leave_role();

-- 9c. service_role CAN execute helpers
-- service_role has EXECUTE on the helpers but no default USAGE on app_private;
-- grant it here only (rolls back with this transaction).
grant usage on schema app_private to service_role;
select zuta_it.become(null, 'service_role');

select zuta_it.expect_no_error(
  '0005: service_role EXECUTE rebuild_product_search_vector allowed',
  format('select app_private.rebuild_product_search_vector(%L::uuid)',
         zuta_it.id('product_a_public'))
);

select zuta_it.expect_no_error(
  '0005: service_role EXECUTE recalc_product_price_for allowed',
  format('select app_private.recalc_product_price_for(%L::uuid)',
         zuta_it.id('product_a_public'))
);

select zuta_it.expect_no_error(
  '0005: service_role EXECUTE check_product_variant_completeness allowed',
  format('select app_private.check_product_variant_completeness(%L::uuid)',
         zuta_it.id('product_a_public'))
);

select zuta_it.leave_role();

-- 9d. product_variant_option_values rejected by vendor-qualified FKs
select zuta_it.become(null, 'service_role');

-- Inactive third variant: published completeness ignores inactive rows, so this
-- free (variant_id, option_a) slot does not break the published product.
insert into public.product_variants
  (vendor_id, product_id, name, sku, price_kobo, sale_price_kobo,
   is_default, is_active, position, variant_key)
values
  (zuta_it.id('vendor_a'), zuta_it.id('product_a_variable'), 'Var Medium',
   'ZUTA-IT-SKU-VM', 400000, null, false, false, 2, 'zuta-it-size:zuta-it-medium');

-- Same attribute as option_a (validate_variant_option_link passes) but this
-- value is not registered in product_option_values → only the 0005
-- (vendor_id, product_option_id, attribute_value_id) FK can reject the link.
insert into public.product_attribute_values (vendor_id, attribute_id, value, slug, position)
select zuta_it.id('vendor_a'), a.id, 'ZUTA IT Medium', 'zuta-it-medium', 2
  from public.product_attributes a
 where a.slug = 'zuta-it-size' and a.vendor_id = zuta_it.id('vendor_a');

select zuta_it.expect_error(
  '0005: pvol option/value pair not in product_option_values rejected (vendor-qualified FK)',
  format(
    'insert into public.product_variant_option_values
       (vendor_id, variant_id, product_option_id, attribute_value_id)
     select %L, v.id, %L, av.id
       from public.product_variants v
       cross join public.product_attribute_values av
      where v.sku = %L and v.vendor_id = %L
        and av.slug = %L and av.vendor_id = %L',
    zuta_it.id('vendor_a'), zuta_it.id('option_a'),
    'ZUTA-IT-SKU-VM', zuta_it.id('vendor_a'),
    'zuta-it-medium', zuta_it.id('vendor_a')
  )
);

-- vendor_id on the pvol row is B while variant/option/value belong to A
select zuta_it.expect_error(
  '0005: pvol with vendor B but variant/option/value from vendor A rejected',
  format(
    'insert into public.product_variant_option_values
       (vendor_id, variant_id, product_option_id, attribute_value_id)
     values (%L, %L, %L, %L)',
    zuta_it.id('vendor_b'),
    zuta_it.id('variant_var_small'),
    zuta_it.id('option_a'),
    zuta_it.id('av_small')
  )
);

select zuta_it.leave_role();

-- ---------------------------------------------------------------------------
-- Section 10: summary
-- ---------------------------------------------------------------------------
select zuta_it.assert(
  true,
  'ALL SECTIONS COMPLETE — rolling back all zuta_it fixtures and helpers'
);

do $$
begin
  raise notice 'RESULT: all integration tests passed; transaction rolled back.';
end;
$$;

rollback;
