begin;

-- Keep the configured plan, global-control and Vendor-override merge intact.
-- The platform default is applied only when no configured source supplied the
-- key, so an explicit zero remains a real zero entitlement.
create or replace function public.get_effective_vendor_entitlements(p_vendor_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_sub public.vendor_subscriptions%rowtype;
  v_features jsonb := '{}'::jsonb;
  v_limits jsonb := '{}'::jsonb;
  r record;
begin
  if auth.uid() is null or not app_private.has_vendor_access(p_vendor_id) then
    raise exception 'Vendor access required' using errcode = '42501';
  end if;

  select * into v_sub
  from public.vendor_subscriptions
  where vendor_id = p_vendor_id;

  if found and v_sub.status = 'active' and v_sub.plan_id is not null then
    for r in
      select feature_key, is_enabled, limits
      from public.subscription_plan_entitlements
      where plan_id = v_sub.plan_id
      order by feature_key
    loop
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
      v_limits := v_limits || r.limits;
    end loop;
  end if;

  for r in
    select feature_key, is_enabled, limits
    from public.subscription_global_entitlement_controls
    where starts_at <= now() and (ends_at is null or ends_at > now())
    order by feature_key
  loop
    if r.is_enabled is not null then
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
    end if;
    v_limits := v_limits || r.limits;
  end loop;

  for r in
    select feature_key, is_enabled, limits
    from public.vendor_entitlement_overrides
    where vendor_id = p_vendor_id
      and revoked_at is null
      and starts_at <= now()
      and (ends_at is null or ends_at > now())
    order by starts_at, created_at, id
  loop
    if r.is_enabled is not null then
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
    end if;
    v_limits := v_limits || r.limits;
  end loop;

  if not (v_limits ? 'storefronts') then
    v_limits := pg_catalog.jsonb_set(v_limits, '{storefronts}', '1'::jsonb, true);
  end if;

  return pg_catalog.jsonb_build_object(
    'subscription_status', coalesce(v_sub.status, 'legacy'),
    'policy_pending', coalesce(v_sub.status, 'legacy') = 'legacy',
    'features', v_features,
    'limits', v_limits
  );
end;
$$;

-- Capacity remains checked under a Vendor-row lock for every replacement and
-- onboarding Storefront creation path. Archived/deleted Storefronts do not
-- count toward active capacity.
create or replace function app_private.assert_vendor_storefront_capacity(p_vendor_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ent jsonb;
  v_text text;
  v_limit integer;
  v_used bigint;
begin
  if auth.uid() is null or not app_private.has_vendor_permission(p_vendor_id, 'storefront:manage') then
    raise exception 'Storefront management permission required' using errcode = '42501';
  end if;

  perform 1 from public.vendors where id = p_vendor_id for update;
  if not found then
    raise exception 'Vendor not found' using errcode = '23503';
  end if;

  v_ent := public.get_effective_vendor_entitlements(p_vendor_id);
  if not ((v_ent -> 'limits') ? 'storefronts') then
    raise exception 'Storefront entitlement policy is not configured' using errcode = '55000';
  end if;

  v_text := v_ent #>> '{limits,storefronts}';
  if v_text is null or v_text !~ '^[0-9]+$' then
    raise exception 'Storefront entitlement limit is invalid' using errcode = '23514';
  end if;

  begin
    v_limit := v_text::integer;
  exception when numeric_value_out_of_range then
    raise exception 'Storefront entitlement limit is invalid' using errcode = '23514';
  end;

  if v_limit < 1 then
    raise exception 'Storefront entitlement limit is invalid' using errcode = '23514';
  end if;

  select count(*) into v_used
  from public.storefronts
  where vendor_id = p_vendor_id and deleted_at is null;

  if v_used >= v_limit then
    raise exception 'Storefront subscription limit reached' using errcode = '23514';
  end if;
end;
$$;

-- Onboarding creates the Vendor and its first Storefront in one RPC rather
-- than calling create_storefront. Run the same mandatory capacity guard after
-- the Vendor subscription trigger has created the legacy subscription row.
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
    raise exception 'Authentication required' using errcode = '42501';
  end if;

  perform 1 from auth.users where id = v_user_id for update;
  if not found then
    raise exception 'Authenticated account not found' using errcode = '42501';
  end if;

  if exists(select 1 from public.vendors where owner_user_id = v_user_id) then
    raise exception 'This account already owns a Vendor. Open your existing dashboard.' using errcode = '23505';
  end if;

  v_business_name := pg_catalog.btrim(coalesce(p_business_name, ''));
  if pg_catalog.char_length(v_business_name) not between 2 and 100 then
    raise exception 'Business name must be 2 to 100 characters' using errcode = '22023';
  end if;

  if p_category is null or p_category not in (
    'Fashion & Clothing', 'Food & Groceries', 'Beauty & Personal Care',
    'Electronics & Accessories', 'Home & Living', 'Health & Pharmacy',
    'Arts & Handmade', 'Services', 'Other'
  ) then
    raise exception 'Choose a valid business category' using errcode = '22023';
  end if;

  v_phone := app_private.normalize_nigerian_phone(p_phone);
  if v_phone is null then
    raise exception 'Enter a valid Nigerian phone number' using errcode = '22023';
  end if;

  v_display_name := pg_catalog.btrim(coalesce(p_display_name, ''));
  if pg_catalog.char_length(v_display_name) not between 2 and 80 then
    raise exception 'Storefront name must be 2 to 80 characters' using errcode = '22023';
  end if;

  v_slug := pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, '')));
  if pg_catalog.char_length(v_slug) not between 3 and 48 then
    raise exception 'Storefront address must be 3 to 48 characters' using errcode = '22023';
  end if;
  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use lowercase letters, numbers, and hyphens only' using errcode = '22023';
  end if;
  if exists(select 1 from public.reserved_slugs where slug = v_slug) then
    raise exception 'This address is reserved' using errcode = '23514';
  end if;
  if exists(select 1 from public.storefronts where slug = v_slug) then
    raise exception 'This address is already taken' using errcode = '23505';
  end if;

  insert into public.vendors(owner_user_id, business_name, status)
  values(v_user_id, v_business_name, 'active')
  returning id into v_vendor_id;

  insert into public.vendor_profiles(vendor_id, business_category, contact_phone)
  values(v_vendor_id, p_category, v_phone);
  insert into public.vendor_settings(vendor_id) values(v_vendor_id);

  perform app_private.assert_vendor_storefront_capacity(v_vendor_id);

  begin
    insert into public.storefronts(vendor_id, slug, display_name, status, published_at)
    values(v_vendor_id, v_slug, v_display_name, 'draft', null)
    returning id into v_storefront_id;
  exception when unique_violation then
    get stacked diagnostics v_constraint = constraint_name;
    if v_constraint = 'storefronts_slug_key' then
      raise exception 'This address is already taken' using errcode = '23505';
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

revoke all on function public.get_effective_vendor_entitlements(uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_effective_vendor_entitlements(uuid) to authenticated;
revoke all on function app_private.assert_vendor_storefront_capacity(uuid) from public, anon, authenticated, service_role;
grant execute on function app_private.assert_vendor_storefront_capacity(uuid) to authenticated;
revoke all on function public.create_vendor_account(text, text, text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.create_vendor_account(text, text, text, text, text) to authenticated, service_role;

comment on function public.get_effective_vendor_entitlements(uuid) is
  'Resolves active plan, global control, and Vendor override limits, then applies the platform fallback of one Storefront only when the storefronts limit key is absent.';
comment on function app_private.assert_vendor_storefront_capacity(uuid) is
  'Serializes Storefront creation on the Vendor row and enforces the effective active Storefront limit.';

commit;
