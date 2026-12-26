-- 0005: Catalogue security hardening
-- 1) Intermediate trigger functions become SECURITY DEFINER so nested helper
--    calls run as the migration owner after EXECUTE is revoked from authenticated.
-- 2) Revoke EXECUTE on internal catalogue helpers from authenticated
--    (service_role access from 0004 is preserved).
-- 3) Replace product_variant_option_values option-value FK with the
--    vendor-qualified composite FK from docs/database-architecture.md §17.

create or replace function app_private.refresh_product_search_vector()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
begin
  if tg_op = 'DELETE' then
    v_product_id := old.product_id;
  else
    v_product_id := new.product_id;
  end if;

  perform app_private.rebuild_product_search_vector(v_product_id);

  if tg_op = 'UPDATE' and old.product_id is distinct from new.product_id then
    perform app_private.rebuild_product_search_vector(old.product_id);
  end if;

  return coalesce(new, old);
end;
$$;

create or replace function app_private.recalc_product_price_range()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
begin
  if tg_op = 'UPDATE' and old.product_id is distinct from new.product_id then
    perform app_private.recalc_product_price_for(old.product_id);
  end if;

  if tg_op = 'DELETE' then
    v_product_id := old.product_id;
  else
    v_product_id := new.product_id;
  end if;

  perform app_private.recalc_product_price_for(v_product_id);
  return coalesce(new, old);
end;
$$;

create or replace function app_private.check_catalog_completeness_trigger()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_product_id uuid;
  v_old_product_id uuid;
  v_variant_id uuid;
begin
  if tg_table_name = 'products' then
    if tg_op = 'DELETE' then
      v_product_id := old.id;
    else
      v_product_id := new.id;
    end if;
  elsif tg_table_name = 'product_options' then
    if tg_op = 'DELETE' then
      v_product_id := old.product_id;
    else
      v_product_id := new.product_id;
    end if;
  elsif tg_table_name = 'product_variants' then
    if tg_op = 'DELETE' then
      v_product_id := old.product_id;
    else
      v_product_id := new.product_id;
    end if;
  else
    if tg_op = 'DELETE' then
      v_variant_id := old.variant_id;
    else
      v_variant_id := new.variant_id;
    end if;

    if tg_op = 'UPDATE' and old.variant_id is distinct from new.variant_id then
      select v.product_id
      into v_old_product_id
      from public.product_variants v
      where v.id = old.variant_id;

      if v_old_product_id is not null then
        perform app_private.check_product_variant_completeness(v_old_product_id);
      end if;
    end if;

    select v.product_id
    into v_product_id
    from public.product_variants v
    where v.id = v_variant_id;
  end if;

  if v_product_id is not null then
    perform app_private.check_product_variant_completeness(v_product_id);
  end if;

  return coalesce(new, old);
end;
$$;

revoke execute on function app_private.rebuild_product_search_vector(uuid) from authenticated;
revoke execute on function app_private.recalc_product_price_for(uuid) from authenticated;
revoke execute on function app_private.check_product_variant_completeness(uuid) from authenticated;

alter table public.product_variant_option_values
  drop constraint product_variant_option_values_product_option_id_attribute__fkey;

alter table public.product_variant_option_values
  add constraint product_variant_option_values_vendor_option_value_fkey
  foreign key (vendor_id, product_option_id, attribute_value_id)
  references public.product_option_values (vendor_id, product_option_id, attribute_value_id);
