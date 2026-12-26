-- Storefront membership and access control, while retaining Vendor roles as
-- the permission source. Existing active Vendor members receive access to
-- every Storefront that exists at migration time.

do $$
begin
  if exists (
    select 1
    from public.vendors v
    left join public.storefronts s on s.vendor_id = v.id
    group by v.id
    having count(s.id) <> 1
  ) then
    raise exception '0014 preflight failed: expected exactly one existing Storefront per Vendor';
  end if;

  if exists (
    select 1
    from public.vendor_members m
    where m.status = 'active'
      and not exists (select 1 from public.storefronts s where s.vendor_id = m.vendor_id)
  ) then
    raise exception '0014 preflight failed: active Vendor member has no Storefront';
  end if;
end;
$$;

create table public.storefront_members (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null,
  storefront_id uuid not null,
  user_id uuid not null,
  status text not null default 'active' check (status in ('active', 'revoked')),
  created_by_user_id uuid references auth.users(id) on delete set null,
  updated_by_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, storefront_id, user_id),
  foreign key (vendor_id, storefront_id)
    references public.storefronts (vendor_id, id) on delete cascade,
  foreign key (vendor_id, user_id)
    references public.vendor_members (vendor_id, user_id) on delete cascade
);

create index storefront_members_user_access_idx
  on public.storefront_members (user_id, vendor_id, storefront_id)
  where status = 'active';
create index storefront_members_storefront_idx
  on public.storefront_members (vendor_id, storefront_id, status);

insert into public.storefront_members (
  vendor_id, storefront_id, user_id, status, created_at, updated_at
)
select m.vendor_id, s.id, m.user_id, 'active', now(), now()
from public.vendor_members m
join public.storefronts s on s.vendor_id = m.vendor_id
where m.status = 'active'
on conflict (vendor_id, storefront_id, user_id) do nothing;

create or replace function app_private.is_storefront_member(
  p_vendor_id uuid,
  p_storefront_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.storefront_members sm
    join public.vendor_members vm
      on vm.vendor_id = sm.vendor_id and vm.user_id = sm.user_id
    where sm.vendor_id = p_vendor_id
      and sm.storefront_id = p_storefront_id
      and sm.user_id = auth.uid()
      and sm.status = 'active'
      and vm.status = 'active'
  );
$$;

create or replace function app_private.has_storefront_access(
  p_vendor_id uuid,
  p_storefront_id uuid
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_storefront_id uuid := p_storefront_id;
begin
  -- Migration 0014 retains the one-Storefront-per-Vendor constraint. Resolve
  -- legacy writes that omit the new nullable scope column until the app is
  -- made Storefront-aware in a later milestone.
  if v_storefront_id is null then
    select s.id into v_storefront_id
    from public.storefronts s
    where s.vendor_id = p_vendor_id;
  end if;

  if v_storefront_id is null or not exists (
    select 1 from public.storefronts s
    where s.vendor_id = p_vendor_id and s.id = v_storefront_id
  ) then
    return false;
  end if;

  return app_private.is_vendor_owner(p_vendor_id)
    or app_private.is_vendor_admin(p_vendor_id)
    or (
      app_private.has_vendor_access(p_vendor_id)
      and app_private.is_storefront_member(p_vendor_id, v_storefront_id)
    );
end;
$$;

create or replace function app_private.has_storefront_permission(
  p_vendor_id uuid,
  p_storefront_id uuid,
  p_permission text
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select app_private.has_storefront_access(p_vendor_id, p_storefront_id)
    and app_private.has_vendor_permission(p_vendor_id, p_permission);
$$;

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
      where s.vendor_id = v_vendor_id;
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

create or replace function public.set_storefront_member_access(
  p_vendor_id uuid,
  p_storefront_id uuid,
  p_user_id uuid,
  p_enabled boolean
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null
     or not app_private.has_vendor_permission(p_vendor_id, 'members:manage') then
    raise exception 'Vendor member management permission required' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.storefronts s
    where s.vendor_id = p_vendor_id and s.id = p_storefront_id
  ) then
    raise exception 'Storefront not found for Vendor' using errcode = '23503';
  end if;

  if p_enabled then
    if not exists (
      select 1 from public.vendor_members vm
      where vm.vendor_id = p_vendor_id
        and vm.user_id = p_user_id
        and vm.status = 'active'
    ) then
      raise exception 'An active Vendor member is required' using errcode = '23514';
    end if;

    insert into public.storefront_members (
      vendor_id, storefront_id, user_id, status,
      created_by_user_id, updated_by_user_id
    ) values (
      p_vendor_id, p_storefront_id, p_user_id, 'active',
      auth.uid(), auth.uid()
    )
    on conflict (vendor_id, storefront_id, user_id) do update
      set status = 'active', updated_by_user_id = auth.uid(), updated_at = now();
  else
    update public.storefront_members sm
    set status = 'revoked', updated_by_user_id = auth.uid(), updated_at = now()
    where sm.vendor_id = p_vendor_id
      and sm.storefront_id = p_storefront_id
      and sm.user_id = p_user_id;
  end if;
end;
$$;

alter table public.storefront_members enable row level security;
create policy storefront_members_select_accessible
  on public.storefront_members for select to authenticated
  using (
    user_id = auth.uid()
    or app_private.has_vendor_permission(vendor_id, 'members:manage')
  );
revoke all on table public.storefront_members from public, anon, authenticated, service_role;
grant select on table public.storefront_members to authenticated;
grant all on table public.storefront_members to service_role;

revoke all on function app_private.is_storefront_member(uuid, uuid) from public, anon, authenticated;
revoke all on function app_private.has_storefront_access(uuid, uuid) from public, anon, authenticated;
revoke all on function app_private.has_storefront_permission(uuid, uuid, text) from public, anon, authenticated;
revoke all on function app_private.enforce_storefront_access() from public, anon, authenticated;
grant execute on function app_private.is_storefront_member(uuid, uuid) to authenticated;
grant execute on function app_private.has_storefront_access(uuid, uuid) to authenticated;
grant execute on function app_private.has_storefront_permission(uuid, uuid, text) to authenticated;

revoke all on function public.set_storefront_member_access(uuid, uuid, uuid, boolean) from public, anon, authenticated;
grant execute on function public.set_storefront_member_access(uuid, uuid, uuid, boolean) to authenticated;
grant execute on function public.set_storefront_member_access(uuid, uuid, uuid, boolean) to service_role;

-- Storefront rows use their primary key as the Storefront ID.
drop policy storefronts_select_accessible on public.storefronts;
create policy storefronts_select_accessible on public.storefronts
  for select to authenticated using (app_private.has_storefront_access(vendor_id, id));

drop policy storefront_settings_select_accessible on public.storefront_settings;
create policy storefront_settings_select_accessible on public.storefront_settings
  for select to authenticated using (app_private.has_storefront_access(vendor_id, storefront_id));

-- Restrict all existing Vendor-scoped catalogue policies to the assigned
-- Storefront, while retaining each existing Vendor permission requirement.
drop policy categories_select_accessible on public.categories;
create policy categories_select_accessible on public.categories for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy categories_insert_catalog on public.categories;
create policy categories_insert_catalog on public.categories for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy categories_update_catalog on public.categories;
create policy categories_update_catalog on public.categories for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy tags_select_accessible on public.tags;
create policy tags_select_accessible on public.tags for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy tags_insert_catalog on public.tags;
create policy tags_insert_catalog on public.tags for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy tags_update_catalog on public.tags;
create policy tags_update_catalog on public.tags for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_attributes_select_accessible on public.product_attributes;
create policy product_attributes_select_accessible on public.product_attributes for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_attributes_insert_catalog on public.product_attributes;
create policy product_attributes_insert_catalog on public.product_attributes for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_attributes_update_catalog on public.product_attributes;
create policy product_attributes_update_catalog on public.product_attributes for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_attributes_delete_catalog on public.product_attributes;
create policy product_attributes_delete_catalog on public.product_attributes for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_attribute_values_select_accessible on public.product_attribute_values;
create policy product_attribute_values_select_accessible on public.product_attribute_values for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_attribute_values_insert_catalog on public.product_attribute_values;
create policy product_attribute_values_insert_catalog on public.product_attribute_values for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_attribute_values_update_catalog on public.product_attribute_values;
create policy product_attribute_values_update_catalog on public.product_attribute_values for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_attribute_values_delete_catalog on public.product_attribute_values;
create policy product_attribute_values_delete_catalog on public.product_attribute_values for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy products_select_accessible on public.products;
create policy products_select_accessible on public.products for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy products_insert_catalog on public.products;
create policy products_insert_catalog on public.products for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy products_update_catalog on public.products;
create policy products_update_catalog on public.products for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_tags_select_accessible on public.product_tags;
create policy product_tags_select_accessible on public.product_tags for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_tags_insert_catalog on public.product_tags;
create policy product_tags_insert_catalog on public.product_tags for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_tags_update_catalog on public.product_tags;
create policy product_tags_update_catalog on public.product_tags for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_tags_delete_catalog on public.product_tags;
create policy product_tags_delete_catalog on public.product_tags for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_options_select_accessible on public.product_options;
create policy product_options_select_accessible on public.product_options for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_options_insert_catalog on public.product_options;
create policy product_options_insert_catalog on public.product_options for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_options_update_catalog on public.product_options;
create policy product_options_update_catalog on public.product_options for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_options_delete_catalog on public.product_options;
create policy product_options_delete_catalog on public.product_options for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_option_values_select_accessible on public.product_option_values;
create policy product_option_values_select_accessible on public.product_option_values for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_option_values_insert_catalog on public.product_option_values;
create policy product_option_values_insert_catalog on public.product_option_values for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_option_values_update_catalog on public.product_option_values;
create policy product_option_values_update_catalog on public.product_option_values for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_option_values_delete_catalog on public.product_option_values;
create policy product_option_values_delete_catalog on public.product_option_values for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_variants_select_accessible on public.product_variants;
create policy product_variants_select_accessible on public.product_variants for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_variants_insert_catalog on public.product_variants;
create policy product_variants_insert_catalog on public.product_variants for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_variants_update_catalog on public.product_variants;
create policy product_variants_update_catalog on public.product_variants for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_variant_option_values_select_accessible on public.product_variant_option_values;
create policy product_variant_option_values_select_accessible on public.product_variant_option_values for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_variant_option_values_insert_catalog on public.product_variant_option_values;
create policy product_variant_option_values_insert_catalog on public.product_variant_option_values for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_variant_option_values_update_catalog on public.product_variant_option_values;
create policy product_variant_option_values_update_catalog on public.product_variant_option_values for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_variant_option_values_delete_catalog on public.product_variant_option_values;
create policy product_variant_option_values_delete_catalog on public.product_variant_option_values for delete to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy product_images_select_accessible on public.product_images;
create policy product_images_select_accessible on public.product_images for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy product_images_insert_catalog on public.product_images;
create policy product_images_insert_catalog on public.product_images for insert to authenticated
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));
drop policy product_images_update_catalog on public.product_images;
create policy product_images_update_catalog on public.product_images for update to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'))
  with check (app_private.has_storefront_permission(vendor_id, storefront_id, 'catalog:manage'));

drop policy inventory_items_select_accessible on public.inventory_items;
create policy inventory_items_select_accessible on public.inventory_items for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));
drop policy inventory_movements_select_accessible on public.inventory_movements;
create policy inventory_movements_select_accessible on public.inventory_movements for select to authenticated
  using (app_private.has_storefront_access(vendor_id, storefront_id));

drop policy orders_select_vendor on public.orders;
create policy orders_select_vendor on public.orders for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy order_items_select_vendor on public.order_items;
create policy order_items_select_vendor on public.order_items for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy order_status_history_select_vendor on public.order_status_history;
create policy order_status_history_select_vendor on public.order_status_history for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy order_payments_select_vendor on public.order_payments;
create policy order_payments_select_vendor on public.order_payments for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy order_payment_events_select_vendor on public.order_payment_events;
create policy order_payment_events_select_vendor on public.order_payment_events for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy invoices_select_vendor on public.invoices;
create policy invoices_select_vendor on public.invoices for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy receipts_select_vendor on public.receipts;
create policy receipts_select_vendor on public.receipts for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy payment_methods_select_vendor on public.vendor_payment_methods;
create policy payment_methods_select_vendor on public.vendor_payment_methods for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'payment_methods:manage'));
drop policy orders_select_products on public.products;
create policy orders_select_products on public.products for select to authenticated
  using (status = 'published' and app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy orders_select_variants on public.product_variants;
create policy orders_select_variants on public.product_variants for select to authenticated
  using (is_active and deleted_at is null and app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));
drop policy orders_select_payment_methods on public.vendor_payment_methods;
create policy orders_select_payment_methods on public.vendor_payment_methods for select to authenticated
  using (app_private.has_storefront_permission(vendor_id, storefront_id, 'orders:manage'));

-- RLS guards direct writes. Triggers also guard SECURITY DEFINER RPC writes,
-- which bypass RLS, and materialize the legacy single-Storefront scope when a
-- pre-0014 application write omits storefront_id.
do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'categories', 'tags', 'product_attributes', 'product_attribute_values',
    'products', 'product_tags', 'product_options', 'product_option_values',
    'product_variants', 'product_variant_option_values', 'product_images',
    'inventory_items', 'inventory_movements', 'vendor_payment_methods',
    'orders', 'order_items', 'order_status_history', 'order_payments',
    'order_payment_events', 'invoices', 'receipts'
  ] loop
    execute format(
      'create trigger %I before insert or update or delete on public.%I '
      'for each row execute function app_private.enforce_storefront_access()',
      v_table || '_enforce_storefront_access', v_table
    );
  end loop;
end;
$$;

create trigger storefront_settings_enforce_access
before insert or update or delete on public.storefront_settings
for each row execute function app_private.enforce_storefront_access();

create trigger storefronts_enforce_access
before update or delete on public.storefronts
for each row execute function app_private.enforce_storefront_access();

create trigger storefront_members_set_updated_at
before update on public.storefront_members
for each row execute function app_private.set_updated_at();

-- Final consistency checks: every active Vendor member has exactly one
-- backfilled assignment per existing Storefront; every assignment is in-tenant.
do $$
begin
  if exists (
    select 1
    from public.vendor_members vm
    join public.storefronts s on s.vendor_id = vm.vendor_id
    where vm.status = 'active'
      and not exists (
        select 1 from public.storefront_members sm
        where sm.vendor_id = vm.vendor_id
          and sm.storefront_id = s.id
          and sm.user_id = vm.user_id
          and sm.status = 'active'
      )
  ) then
    raise exception '0014 backfill validation failed: active Vendor member lacks Storefront access';
  end if;
end;
$$;
