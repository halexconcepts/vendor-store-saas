create or replace function public.update_storefront_settings(
  p_vendor_id uuid,
  p_storefront_id uuid,
  p_patch jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_store public.storefronts%rowtype;
  v_settings public.storefront_settings%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;
  if p_patch is null or jsonb_typeof(p_patch) is distinct from 'object' or p_patch = '{}'::jsonb then
    raise exception 'Storefront settings changes are required' using errcode='22023';
  end if;
  if exists (
    select 1
    from jsonb_object_keys(p_patch) as k(key)
    where k.key <> all (array[
      'delivery_enabled',
      'pickup_enabled',
      'flat_delivery_fee_kobo',
      'free_delivery_threshold_kobo'
    ])
  ) then
    raise exception 'Unsupported Storefront settings field' using errcode='22023';
  end if;

  select * into v_store
  from public.storefronts
  where vendor_id = p_vendor_id and id = p_storefront_id
  for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id, p_storefront_id, 'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  if v_store.deleted_at is not null then
    raise exception 'Deleted Storefronts cannot be changed' using errcode='23514';
  end if;

  if p_patch ? 'delivery_enabled' and jsonb_typeof(p_patch->'delivery_enabled') is distinct from 'boolean' then
    raise exception 'Delivery enabled must be true or false' using errcode='22023';
  end if;
  if p_patch ? 'pickup_enabled' and jsonb_typeof(p_patch->'pickup_enabled') is distinct from 'boolean' then
    raise exception 'Pickup enabled must be true or false' using errcode='22023';
  end if;
  if p_patch ? 'flat_delivery_fee_kobo' then
    if jsonb_typeof(p_patch->'flat_delivery_fee_kobo') is distinct from 'number' then
      raise exception 'Flat delivery fee must be a whole naira amount' using errcode='22023';
    end if;
    if (p_patch->>'flat_delivery_fee_kobo')::numeric < 0
      or (p_patch->>'flat_delivery_fee_kobo')::numeric > 2147483647
      or trunc((p_patch->>'flat_delivery_fee_kobo')::numeric) <> (p_patch->>'flat_delivery_fee_kobo')::numeric then
      raise exception 'Flat delivery fee must be a non-negative whole kobo amount' using errcode='22023';
    end if;
  end if;
  if p_patch ? 'free_delivery_threshold_kobo'
    and jsonb_typeof(p_patch->'free_delivery_threshold_kobo') not in ('null', 'number') then
    raise exception 'Free delivery threshold must be a whole naira amount or null' using errcode='22023';
  end if;
  if p_patch ? 'free_delivery_threshold_kobo'
    and jsonb_typeof(p_patch->'free_delivery_threshold_kobo') = 'number' then
    if (p_patch->>'free_delivery_threshold_kobo')::numeric < 0
      or (p_patch->>'free_delivery_threshold_kobo')::numeric > 2147483647
      or trunc((p_patch->>'free_delivery_threshold_kobo')::numeric) <> (p_patch->>'free_delivery_threshold_kobo')::numeric then
      raise exception 'Free delivery threshold must be a non-negative whole kobo amount or null' using errcode='22023';
    end if;
  end if;

  update public.storefront_settings
  set
    delivery_enabled = case
      when p_patch ? 'delivery_enabled' then (p_patch->>'delivery_enabled')::boolean
      else delivery_enabled
    end,
    pickup_enabled = case
      when p_patch ? 'pickup_enabled' then (p_patch->>'pickup_enabled')::boolean
      else pickup_enabled
    end,
    flat_delivery_fee_kobo = case
      when p_patch ? 'flat_delivery_fee_kobo' then (p_patch->>'flat_delivery_fee_kobo')::integer
      else flat_delivery_fee_kobo
    end,
    free_delivery_threshold_kobo = case
      when p_patch ? 'free_delivery_threshold_kobo' then
        case
          when jsonb_typeof(p_patch->'free_delivery_threshold_kobo') = 'null' then null
          else (p_patch->>'free_delivery_threshold_kobo')::integer
        end
      else free_delivery_threshold_kobo
    end,
    updated_at = now()
  where vendor_id = p_vendor_id and storefront_id = p_storefront_id
  returning * into v_settings;

  if not found then
    raise exception 'Storefront settings not found' using errcode='P0002';
  end if;

  return pg_catalog.jsonb_build_object(
    'vendor_id', v_settings.vendor_id,
    'storefront_id', v_settings.storefront_id,
    'delivery_enabled', v_settings.delivery_enabled,
    'pickup_enabled', v_settings.pickup_enabled,
    'flat_delivery_fee_kobo', v_settings.flat_delivery_fee_kobo,
    'free_delivery_threshold_kobo', v_settings.free_delivery_threshold_kobo,
    'updated', true
  );
end;
$$;

revoke all on function public.update_storefront_settings(uuid, uuid, jsonb) from public, anon, authenticated, service_role;
grant execute on function public.update_storefront_settings(uuid, uuid, jsonb) to authenticated;

-- Published Storefronts are read through curated public RPCs only. Keeping the
-- legacy anonymous table policy would expose private storage-key columns.
revoke select on table public.storefronts from anon;
drop policy if exists storefronts_select_public on public.storefronts;
