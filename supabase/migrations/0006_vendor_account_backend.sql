-- 0006: Vendor account backend
-- Implements the approved Migration 0006 specification:
--   * Adds vendor_profiles.business_category and the approved database-level
--     validation constraints for onboarding fields.
--   * Adds the internal Nigerian phone normalization helper.
--   * Adds the five public RPCs:
--       create_vendor_account, is_slug_available, change_storefront_slug,
--       publish_storefront, unpublish_storefront
--
-- Approved decisions:
--   1. vendor_profiles.business_category stores one of the exact 9 categories
--      used by OnboardingForm.tsx.
--   2. Onboarding phone is stored in vendor_profiles.contact_phone after
--      server-side normalization matching src/lib/phone.ts.
--   3. New vendors start with status 'active'.
--   4. New storefronts start with status 'draft' and published_at NULL.
--   5. Users may own multiple vendors.
--   6. create_vendor_account returns JSONB with vendor_id, storefront_id,
--      slug, and status.
--   7. Database-level length/format validation matches onboarding limits.
--   8. All four account inserts happen atomically in one transaction.
--   9. Five RPCs are implemented: create_vendor_account, is_slug_available,
--      change_storefront_slug, publish_storefront, unpublish_storefront.
--  10. All five RPCs are SECURITY DEFINER with fixed empty search_path and
--      explicit EXECUTE grants.
--  11. No update RPCs and no audit table are added.
--  12. Migrations 0001-0005 are not modified.
--
-- Precondition checks to run before applying if existing rows are present:
--   select count(*) from public.vendors
--    where char_length(btrim(business_name)) not between 2 and 100;
--   select count(*) from public.vendor_profiles
--    where contact_phone is not null
--      and contact_phone !~ '^\+234[789][01][0-9]{8}$';
--   select count(*) from public.storefronts
--    where char_length(slug) not between 3 and 48
--       or (display_name is not null
--           and char_length(btrim(display_name)) not between 2 and 80);
-- If any count is greater than zero, remediate existing data before applying.

-- ---------------------------------------------------------------------------
-- A. Schema additions and validation constraints
-- ---------------------------------------------------------------------------

alter table public.vendor_profiles
  add column business_category text;

alter table public.vendor_profiles
  add constraint vendor_profiles_business_category_check
  check (
    business_category is null
    or business_category in (
      'Fashion & Clothing',
      'Food & Groceries',
      'Beauty & Personal Care',
      'Electronics & Accessories',
      'Home & Living',
      'Health & Pharmacy',
      'Arts & Handmade',
      'Services',
      'Other'
    )
  );

alter table public.vendors
  add constraint vendors_business_name_length_check
  check (char_length(btrim(business_name)) between 2 and 100);

alter table public.vendor_profiles
  add constraint vendor_profiles_contact_phone_format_check
  check (
    contact_phone is null
    or contact_phone ~ '^\+234[789][01][0-9]{8}$'
  );

alter table public.storefronts
  add constraint storefronts_display_name_length_check
  check (
    display_name is null
    or char_length(btrim(display_name)) between 2 and 80
  );

alter table public.storefronts
  add constraint storefronts_slug_length_check
  check (char_length(slug) between 3 and 48);

-- ---------------------------------------------------------------------------
-- B. Internal phone normalization helper
-- ---------------------------------------------------------------------------

create or replace function app_private.normalize_nigerian_phone(p_phone text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when v_clean ~ '^0[789][01][0-9]{8}$'
      then '+234' || pg_catalog.substr(v_clean, 2)
    when v_clean ~ '^\+234[789][01][0-9]{8}$'
      then v_clean
    when v_clean ~ '^234[789][01][0-9]{8}$'
      then '+' || v_clean
    else null
  end
  from (
    select pg_catalog.regexp_replace(
      coalesce(p_phone, ''),
      '[[:space:]().-]',
      '',
      'g'
    ) as v_clean
  ) normalized;
$$;

revoke all on function app_private.normalize_nigerian_phone(text)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- C. create_vendor_account
-- ---------------------------------------------------------------------------

create or replace function public.create_vendor_account(
  p_business_name text,
  p_category text,
  p_phone text,
  p_display_name text,
  p_slug text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_business_name text;
  v_phone text;
  v_display_name text;
  v_slug text;
  v_vendor_id uuid;
  v_storefront_id uuid;
  v_constraint text;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  v_business_name := pg_catalog.btrim(coalesce(p_business_name, ''));

  if pg_catalog.char_length(v_business_name) not between 2 and 100 then
    raise exception 'Business name must be 2 to 100 characters'
      using errcode = '22023';
  end if;

  if p_category is null or p_category not in (
    'Fashion & Clothing',
    'Food & Groceries',
    'Beauty & Personal Care',
    'Electronics & Accessories',
    'Home & Living',
    'Health & Pharmacy',
    'Arts & Handmade',
    'Services',
    'Other'
  ) then
    raise exception 'Choose a valid business category'
      using errcode = '22023';
  end if;

  v_phone := app_private.normalize_nigerian_phone(p_phone);

  if v_phone is null then
    raise exception 'Enter a valid Nigerian phone number'
      using errcode = '22023';
  end if;

  v_display_name := pg_catalog.btrim(coalesce(p_display_name, ''));

  if pg_catalog.char_length(v_display_name) not between 2 and 80 then
    raise exception 'Storefront name must be 2 to 80 characters'
      using errcode = '22023';
  end if;

  v_slug := pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, '')));

  if pg_catalog.char_length(v_slug) not between 3 and 48 then
    raise exception 'Storefront address must be 3 to 48 characters'
      using errcode = '22023';
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use lowercase letters, numbers, and hyphens only'
      using errcode = '22023';
  end if;

  if exists (
    select 1
    from public.reserved_slugs rs
    where rs.slug = v_slug
  ) then
    raise exception 'This address is reserved'
      using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.storefronts s
    where s.slug = v_slug
  ) then
    raise exception 'This address is already taken'
      using errcode = '23505';
  end if;

  insert into public.vendors (owner_user_id, business_name, status)
  values (v_user_id, v_business_name, 'active')
  returning id into v_vendor_id;

  insert into public.vendor_profiles (vendor_id, business_category, contact_phone)
  values (v_vendor_id, p_category, v_phone);

  insert into public.vendor_settings (vendor_id)
  values (v_vendor_id);

  begin
    insert into public.storefronts (
      vendor_id,
      slug,
      display_name,
      status,
      published_at
    )
    values (v_vendor_id, v_slug, v_display_name, 'draft', null)
    returning id into v_storefront_id;
  exception
    when unique_violation then
      get stacked diagnostics v_constraint = constraint_name;

      if v_constraint = 'storefronts_slug_key' then
        raise exception 'This address is already taken'
          using errcode = '23505';
      end if;

      raise;
  end;

  return pg_catalog.jsonb_build_object(
    'vendor_id', v_vendor_id,
    'storefront_id', v_storefront_id,
    'slug', v_slug,
    'status', 'active'
  );
end;
$$;

revoke all on function public.create_vendor_account(
  text, text, text, text, text
) from public, anon, authenticated, service_role;

grant execute on function public.create_vendor_account(
  text, text, text, text, text
) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- D. is_slug_available
-- ---------------------------------------------------------------------------

create or replace function public.is_slug_available(p_slug text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when pg_catalog.char_length(v_slug) not between 3 and 48 then false
    when v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then false
    when exists (
      select 1
      from public.reserved_slugs rs
      where rs.slug = v_slug
    ) then false
    when exists (
      select 1
      from public.storefronts s
      where s.slug = v_slug
    ) then false
    else true
  end
  from (
    select pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, ''))) as v_slug
  ) normalized;
$$;

revoke all on function public.is_slug_available(text)
  from public, anon, authenticated, service_role;

grant execute on function public.is_slug_available(text)
  to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- E. change_storefront_slug
-- ---------------------------------------------------------------------------

create or replace function public.change_storefront_slug(
  p_vendor_id uuid,
  p_new_slug text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_old_slug text;
  v_new_slug text;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_vendor_id is null
    or not app_private.has_vendor_permission(
      p_vendor_id,
      'storefront:manage'
    ) then
    raise exception 'You do not have permission to manage this storefront'
      using errcode = '42501';
  end if;

  select s.slug
  into v_old_slug
  from public.storefronts s
  where s.vendor_id = p_vendor_id
  for update;

  if not found then
    raise exception 'Storefront not found'
      using errcode = '22023';
  end if;

  v_new_slug := pg_catalog.lower(pg_catalog.btrim(coalesce(p_new_slug, '')));

  if pg_catalog.char_length(v_new_slug) not between 3 and 48 then
    raise exception 'Storefront address must be 3 to 48 characters'
      using errcode = '22023';
  end if;

  if v_new_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use lowercase letters, numbers, and hyphens only'
      using errcode = '22023';
  end if;

  if v_new_slug = v_old_slug then
    return v_new_slug;
  end if;

  if exists (
    select 1
    from public.reserved_slugs rs
    where rs.slug = v_new_slug
  ) then
    raise exception 'This address is reserved'
      using errcode = '23514';
  end if;

  if exists (
    select 1
    from public.storefronts s
    where s.slug = v_new_slug
      and s.vendor_id <> p_vendor_id
  ) then
    raise exception 'This address is already taken'
      using errcode = '23505';
  end if;

  begin
    insert into public.reserved_slugs (slug, reason, previous_vendor_id)
    values (v_old_slug, 'previous_storefront', p_vendor_id);

    update public.storefronts
    set slug = v_new_slug
    where vendor_id = p_vendor_id;
  exception
    when unique_violation then
      raise exception 'This address is already taken'
        using errcode = '23505';
  end;

  return v_new_slug;
end;
$$;

revoke all on function public.change_storefront_slug(uuid, text)
  from public, anon, authenticated, service_role;

grant execute on function public.change_storefront_slug(uuid, text)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- F. publish_storefront
-- ---------------------------------------------------------------------------

create or replace function public.publish_storefront(p_vendor_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_status text;
  v_display_name text;
  v_published_at timestamptz;
  v_vendor_status text;
  v_now timestamptz;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_vendor_id is null
    or not app_private.has_vendor_permission(
      p_vendor_id,
      'storefront:manage'
    ) then
    raise exception 'You do not have permission to manage this storefront'
      using errcode = '42501';
  end if;

  select s.status, s.display_name, s.published_at
  into v_status, v_display_name, v_published_at
  from public.storefronts s
  where s.vendor_id = p_vendor_id
  for update;

  if not found then
    raise exception 'Storefront not found'
      using errcode = '22023';
  end if;

  if v_status = 'published' then
    return pg_catalog.jsonb_build_object(
      'vendor_id', p_vendor_id,
      'status', 'published',
      'published_at', v_published_at
    );
  end if;

  if v_status <> 'draft' then
    raise exception 'Storefront cannot be published in its current state'
      using errcode = '22023';
  end if;

  if v_display_name is null or pg_catalog.btrim(v_display_name) = '' then
    raise exception 'Storefront name is required before publishing'
      using errcode = '22023';
  end if;

  select v.status
  into v_vendor_status
  from public.vendors v
  where v.id = p_vendor_id;

  if v_vendor_status is null or v_vendor_status <> 'active' then
    raise exception 'Vendor is not active'
      using errcode = '22023';
  end if;

  v_now := pg_catalog.now();

  update public.storefronts
  set status = 'published',
      published_at = v_now
  where vendor_id = p_vendor_id;

  return pg_catalog.jsonb_build_object(
    'vendor_id', p_vendor_id,
    'status', 'published',
    'published_at', v_now
  );
end;
$$;

revoke all on function public.publish_storefront(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.publish_storefront(uuid)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- G. unpublish_storefront
-- ---------------------------------------------------------------------------

create or replace function public.unpublish_storefront(p_vendor_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_status text;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_vendor_id is null
    or not app_private.has_vendor_permission(
      p_vendor_id,
      'storefront:manage'
    ) then
    raise exception 'You do not have permission to manage this storefront'
      using errcode = '42501';
  end if;

  select s.status
  into v_status
  from public.storefronts s
  where s.vendor_id = p_vendor_id
  for update;

  if not found then
    raise exception 'Storefront not found'
      using errcode = '22023';
  end if;

  if v_status = 'draft' then
    return pg_catalog.jsonb_build_object(
      'vendor_id', p_vendor_id,
      'status', 'draft'
    );
  end if;

  if v_status <> 'published' then
    raise exception 'Storefront cannot be unpublished in its current state'
      using errcode = '22023';
  end if;

  update public.storefronts
  set status = 'draft',
      published_at = null
  where vendor_id = p_vendor_id;

  return pg_catalog.jsonb_build_object(
    'vendor_id', p_vendor_id,
    'status', 'draft'
  );
end;
$$;

revoke all on function public.unpublish_storefront(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.unpublish_storefront(uuid)
  to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- H. Function documentation
-- ---------------------------------------------------------------------------

comment on function public.create_vendor_account(
  text, text, text, text, text
) is 'Atomically creates a vendor account, private profile, settings, and draft storefront for the authenticated user.';

comment on function public.is_slug_available(text) is
  'Returns whether a normalized storefront slug has valid format and is unused and unreserved. Never raises.';

comment on function public.change_storefront_slug(uuid, text) is
  'Changes a vendor storefront slug and permanently reserves the previous slug.';

comment on function public.publish_storefront(uuid) is
  'Publishes a draft storefront for an active vendor. Idempotent when already published.';

comment on function public.unpublish_storefront(uuid) is
  'Returns a published storefront to draft and clears published_at. Idempotent when already draft.';
