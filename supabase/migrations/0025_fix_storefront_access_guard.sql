create or replace function app_private.enforce_storefront_access()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
  v_storefront_id uuid;
begin
  if tg_op <> 'DELETE' then
    v_vendor_id := new.vendor_id;
    if tg_table_name = 'storefronts' then
      v_storefront_id := new.id;
    else
      v_storefront_id := new.storefront_id;
    end if;
    if v_storefront_id is null then
      raise exception 'Storefront is required for this record' using errcode = '23502';
    end if;

    if tg_table_name = 'storefronts' and tg_op = 'UPDATE' and old.vendor_id is distinct from new.vendor_id then
      raise exception 'Storefront ownership cannot be reassigned' using errcode = '42501';
    end if;

    if tg_table_name <> 'storefronts' then
      if tg_op = 'UPDATE' and (old.vendor_id is distinct from new.vendor_id or old.storefront_id is distinct from new.storefront_id) then
        raise exception 'Storefront ownership cannot be reassigned' using errcode = '42501';
      end if;
      if not exists (
        select 1 from public.storefronts s
        where s.vendor_id = new.vendor_id and s.id = new.storefront_id
      ) then
        raise exception 'Storefront ownership is invalid' using errcode = '23503';
      end if;
    end if;

    if auth.uid() is not null then
      if tg_table_name = 'storefronts' then
        if not app_private.has_storefront_access(new.vendor_id, new.id) then
          raise exception 'Storefront access denied' using errcode = '42501';
        end if;
      elsif not app_private.has_storefront_access(new.vendor_id, new.storefront_id) then
        raise exception 'Storefront access denied' using errcode = '42501';
      end if;
    end if;
  else
    if auth.uid() is not null then
      if tg_table_name = 'storefronts' then
        if not app_private.has_storefront_access(old.vendor_id, old.id) then
          raise exception 'Storefront access denied' using errcode = '42501';
        end if;
      else
        if old.storefront_id is null then
          raise exception 'Storefront is required for this record' using errcode = '23502';
        end if;
        if not app_private.has_storefront_access(old.vendor_id, old.storefront_id) then
          raise exception 'Storefront access denied' using errcode = '42501';
        end if;
      end if;
    end if;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;
