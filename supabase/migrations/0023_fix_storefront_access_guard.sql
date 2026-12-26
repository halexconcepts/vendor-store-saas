-- Keep the 0022 Storefront write guard safe for tables that do not own a
-- storefront_id column (notably storefronts) by not referencing new.storefront_id
-- until the inventory-table branch is actually entered.

begin;

create or replace function app_private.enforce_storefront_access()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_vendor_id uuid;
  v_storefront_id uuid;
begin
  -- Inventory writes must carry an explicit Storefront. Never materialize one
  -- from Vendor ID, including through SECURITY DEFINER RPC paths.
  if tg_op <> 'DELETE'
     and tg_table_name in ('inventory_items', 'inventory_movements') then
    if new.storefront_id is null then
      raise exception 'Storefront is required for inventory records'
        using errcode = '23502';
    end if;
  end if;

  if auth.uid() is null then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    v_vendor_id := old.vendor_id;
    if tg_table_name = 'storefronts' then
      v_storefront_id := old.id;
    else
      v_storefront_id := old.storefront_id;
    end if;
  else
    v_vendor_id := new.vendor_id;
    if tg_table_name = 'storefronts' then
      v_storefront_id := new.id;
    else
      v_storefront_id := new.storefront_id;
    end if;
    if v_storefront_id is null then
      select s.id into v_storefront_id
      from public.storefronts s
      where s.vendor_id = v_vendor_id
        and s.deleted_at is null
      order by s.created_at
      limit 1;
      if v_storefront_id is null then
        raise exception 'Storefront is required for this Vendor' using errcode = '23502';
      end if;
      if tg_table_name <> 'storefronts' then
        new.storefront_id := v_storefront_id;
      end if;
    end if;
  end if;

  if not app_private.has_storefront_access(v_vendor_id, v_storefront_id) then
    raise exception 'Storefront access denied' using errcode = '42501';
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

revoke all on function app_private.enforce_storefront_access()
  from public, anon, authenticated;

commit;
