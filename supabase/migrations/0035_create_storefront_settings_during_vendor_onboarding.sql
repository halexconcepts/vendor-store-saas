begin;

-- Onboarding creates the Vendor's first Storefront directly instead of using
-- create_storefront. Keep its required Storefront settings row in that same
-- transaction so authenticated owners can read delivery/pickup configuration.
-- Backfill only absent rows. Existing settings are never overwritten, and the
-- parent Vendor ID is copied from each Storefront's same-tenant relationship.
insert into public.storefront_settings(vendor_id, storefront_id)
select s.vendor_id, s.id
from public.storefronts s
where not exists (
  select 1
  from public.storefront_settings ss
  where ss.storefront_id = s.id
)
on conflict (storefront_id) do nothing;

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

  insert into public.storefront_settings(vendor_id, storefront_id)
  values(v_vendor_id, v_storefront_id);

  return pg_catalog.jsonb_build_object(
    'vendor_id', v_vendor_id,
    'storefront_id', v_storefront_id,
    'slug', v_slug,
    'status', 'active'
  );
end;
$$;

revoke all on function public.create_vendor_account(text, text, text, text, text)
  from public, anon, authenticated, service_role;
grant execute on function public.create_vendor_account(text, text, text, text, text)
  to authenticated, service_role;

commit;
