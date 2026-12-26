create table public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  variant_id uuid not null,
  track_inventory boolean not null default true,
  quantity_on_hand integer not null default 0 check (quantity_on_hand >= 0),
  quantity_reserved integer not null default 0 check (quantity_reserved >= 0),
  low_stock_threshold integer check (
    low_stock_threshold is null or low_stock_threshold >= 0
  ),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (variant_id),
  unique (vendor_id, variant_id),
  check (quantity_reserved <= quantity_on_hand),
  foreign key (vendor_id, variant_id)
    references public.product_variants (vendor_id, id)
    on delete cascade
);

create index inventory_items_vendor_id_idx
  on public.inventory_items (vendor_id);

create table public.inventory_movements (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  variant_id uuid not null,
  order_id uuid,
  order_item_id uuid,
  movement_type text not null check (
    movement_type in (
      'opening_stock',
      'restock',
      'manual_adjustment',
      'reservation',
      'reservation_release',
      'sale_deduction',
      'cancellation_restore',
      'return_restore'
    )
  ),
  on_hand_delta integer not null default 0,
  reserved_delta integer not null default 0,
  on_hand_after integer not null check (on_hand_after >= 0),
  reserved_after integer not null check (reserved_after >= 0),
  idempotency_key text,
  reason text,
  note text,
  actor_type text not null default 'system' check (
    actor_type in ('vendor', 'system', 'gateway')
  ),
  actor_user_id uuid references auth.users(id) on delete set null,
  metadata jsonb not null default '{}'::jsonb check (
    jsonb_typeof(metadata) = 'object'
  ),
  created_at timestamptz not null default now(),
  unique (vendor_id, id),
  check (on_hand_delta <> 0 or reserved_delta <> 0),
  check (order_item_id is null or order_id is not null),
  check (reserved_after <= on_hand_after),
  foreign key (vendor_id, variant_id)
    references public.inventory_items (vendor_id, variant_id)
    on delete cascade
);

create unique index inventory_movements_idempotency_key_key
  on public.inventory_movements (idempotency_key)
  where idempotency_key is not null;

create index inventory_movements_vendor_created_idx
  on public.inventory_movements (vendor_id, created_at desc);

create index inventory_movements_variant_created_idx
  on public.inventory_movements (vendor_id, variant_id, created_at desc);

create or replace function app_private.create_inventory_item_for_variant()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_track_inventory boolean;
begin
  select p.product_type <> 'digital'
  into v_track_inventory
  from public.products p
  where p.id = new.product_id
    and p.vendor_id = new.vendor_id;

  insert into public.inventory_items (
    vendor_id,
    variant_id,
    track_inventory,
    quantity_on_hand,
    quantity_reserved
  )
  values (
    new.vendor_id,
    new.id,
    coalesce(v_track_inventory, true),
    0,
    0
  )
  on conflict (variant_id) do nothing;

  return new;
end;
$$;

create or replace function app_private.prevent_inventory_identity_change()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.vendor_id <> old.vendor_id or new.variant_id <> old.variant_id then
    raise exception 'Inventory item vendor and variation cannot be changed'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create trigger product_variants_create_inventory
after insert on public.product_variants
for each row execute function app_private.create_inventory_item_for_variant();

create trigger inventory_items_set_updated_at
before update on public.inventory_items
for each row execute function app_private.set_updated_at();

create trigger inventory_items_prevent_identity_change
before update on public.inventory_items
for each row execute function app_private.prevent_inventory_identity_change();

insert into public.inventory_items (
  vendor_id,
  variant_id,
  track_inventory,
  quantity_on_hand,
  quantity_reserved
)
select
  pv.vendor_id,
  pv.id,
  p.product_type <> 'digital',
  0,
  0
from public.product_variants pv
join public.products p
  on p.id = pv.product_id
 and p.vendor_id = pv.vendor_id
on conflict (variant_id) do nothing;

alter table public.inventory_items enable row level security;
alter table public.inventory_movements enable row level security;

create policy inventory_items_select_accessible
on public.inventory_items
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy inventory_movements_select_accessible
on public.inventory_movements
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

revoke all on table public.inventory_items from public, anon, authenticated, service_role;
revoke all on table public.inventory_movements from public, anon, authenticated, service_role;

grant select on table public.inventory_items to authenticated;
grant select on table public.inventory_movements to authenticated;
grant all on table public.inventory_items to service_role;
grant select, insert on table public.inventory_movements to service_role;

create or replace function public.adjust_inventory(
  p_variant_id uuid,
  p_on_hand_delta integer,
  p_movement_type text default null,
  p_reason text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_item public.inventory_items%rowtype;
  v_movement public.inventory_movements%rowtype;
  v_movement_type text;
  v_reason text;
  v_note text;
  v_new_on_hand bigint;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_variant_id is null then
    raise exception 'Choose a variation to adjust'
      using errcode = '22023';
  end if;

  select ii.*
  into v_item
  from public.inventory_items ii
  where ii.variant_id = p_variant_id
  for update;

  if not found then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
  end if;

  if not app_private.has_vendor_permission(v_item.vendor_id, 'inventory:manage') then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
  end if;

  if not v_item.track_inventory then
    raise exception 'Stock tracking is turned off for this variation'
      using errcode = '55000';
  end if;

  if p_on_hand_delta is null or p_on_hand_delta = 0 then
    raise exception 'Enter a non-zero whole number for the stock adjustment'
      using errcode = '22023';
  end if;

  v_movement_type := pg_catalog.lower(
    pg_catalog.btrim(coalesce(p_movement_type, ''))
  );

  if v_movement_type = '' then
    v_movement_type := case
      when p_on_hand_delta > 0 then 'restock'
      else 'manual_adjustment'
    end;
  end if;

  if v_movement_type not in ('restock', 'manual_adjustment') then
    raise exception 'Choose a valid stock adjustment type'
      using errcode = '22023';
  end if;

  if v_movement_type = 'restock' and p_on_hand_delta <= 0 then
    raise exception 'Restock quantity must be greater than zero'
      using errcode = '22023';
  end if;

  v_new_on_hand := v_item.quantity_on_hand::bigint + p_on_hand_delta::bigint;

  if v_new_on_hand < 0 then
    raise exception 'Stock cannot go below zero'
      using errcode = '23514';
  end if;

  if v_new_on_hand < v_item.quantity_reserved then
    raise exception 'Stock cannot be reduced below the reserved quantity'
      using errcode = '23514';
  end if;

  if v_new_on_hand > 2147483647 then
    raise exception 'Stock quantity is too large'
      using errcode = '22003';
  end if;

  v_reason := nullif(pg_catalog.btrim(coalesce(p_reason, '')), '');
  v_note := nullif(pg_catalog.btrim(coalesce(p_note, '')), '');

  if v_reason is not null and pg_catalog.char_length(v_reason) > 80 then
    raise exception 'Reason must be 80 characters or fewer'
      using errcode = '22023';
  end if;

  if v_note is not null and pg_catalog.char_length(v_note) > 500 then
    raise exception 'Note must be 500 characters or fewer'
      using errcode = '22023';
  end if;

  update public.inventory_items
  set quantity_on_hand = v_new_on_hand::integer
  where id = v_item.id
  returning * into v_item;

  insert into public.inventory_movements (
    vendor_id,
    variant_id,
    movement_type,
    on_hand_delta,
    reserved_delta,
    on_hand_after,
    reserved_after,
    reason,
    note,
    actor_type,
    actor_user_id
  )
  values (
    v_item.vendor_id,
    v_item.variant_id,
    v_movement_type,
    p_on_hand_delta,
    0,
    v_item.quantity_on_hand,
    v_item.quantity_reserved,
    v_reason,
    v_note,
    'vendor',
    v_user_id
  )
  returning * into v_movement;

  return pg_catalog.jsonb_build_object(
    'movement_id', v_movement.id,
    'vendor_id', v_item.vendor_id,
    'variant_id', v_item.variant_id,
    'quantity_on_hand', v_item.quantity_on_hand,
    'quantity_reserved', v_item.quantity_reserved,
    'quantity_available', v_item.quantity_on_hand - v_item.quantity_reserved,
    'movement_type', v_movement.movement_type,
    'on_hand_delta', v_movement.on_hand_delta,
    'reason', v_movement.reason,
    'note', v_movement.note,
    'created_at', v_movement.created_at
  );
end;
$$;

create or replace function public.update_inventory_settings(
  p_variant_id uuid,
  p_track_inventory boolean,
  p_low_stock_threshold integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_item public.inventory_items%rowtype;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_variant_id is null then
    raise exception 'Choose a variation to update'
      using errcode = '22023';
  end if;

  if p_track_inventory is null then
    raise exception 'Choose whether to track stock for this variation'
      using errcode = '22023';
  end if;

  if p_low_stock_threshold is not null and p_low_stock_threshold < 0 then
    raise exception 'Low-stock threshold must be zero or greater'
      using errcode = '22023';
  end if;

  select ii.*
  into v_item
  from public.inventory_items ii
  where ii.variant_id = p_variant_id
  for update;

  if not found then
    raise exception 'Inventory item not found or you do not have permission to update it'
      using errcode = 'P0002';
  end if;

  if not app_private.has_vendor_permission(v_item.vendor_id, 'inventory:manage') then
    raise exception 'Inventory item not found or you do not have permission to update it'
      using errcode = 'P0002';
  end if;

  if not p_track_inventory and v_item.quantity_reserved > 0 then
    raise exception 'Stock tracking cannot be turned off while stock is reserved for an order'
      using errcode = '55000';
  end if;

  update public.inventory_items
  set
    track_inventory = p_track_inventory,
    low_stock_threshold = p_low_stock_threshold
  where id = v_item.id
  returning * into v_item;

  return pg_catalog.jsonb_build_object(
    'vendor_id', v_item.vendor_id,
    'variant_id', v_item.variant_id,
    'track_inventory', v_item.track_inventory,
    'quantity_on_hand', v_item.quantity_on_hand,
    'quantity_reserved', v_item.quantity_reserved,
    'quantity_available', v_item.quantity_on_hand - v_item.quantity_reserved,
    'low_stock_threshold', v_item.low_stock_threshold
  );
end;
$$;

create or replace function public.bulk_adjust_inventory(p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_entry jsonb;
  v_results jsonb := '[]'::jsonb;
  v_result jsonb;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_items is null or pg_catalog.jsonb_typeof(p_items) <> 'array' then
    raise exception 'Adjustment items must be a JSON array'
      using errcode = '22023';
  end if;

  if pg_catalog.jsonb_array_length(p_items) = 0 then
    raise exception 'Add at least one stock adjustment'
      using errcode = '22023';
  end if;

  if pg_catalog.jsonb_array_length(p_items) > 100 then
    raise exception 'Adjust no more than 100 items at once'
      using errcode = '22023';
  end if;

  for v_entry in
    select value from pg_catalog.jsonb_array_elements(p_items)
  loop
    if pg_catalog.jsonb_typeof(v_entry) <> 'object' then
      raise exception 'Each stock adjustment must be a JSON object'
        using errcode = '22023';
    end if;

    v_result := public.adjust_inventory(
      (v_entry ->> 'variant_id')::uuid,
      (v_entry ->> 'on_hand_delta')::integer,
      v_entry ->> 'movement_type',
      v_entry ->> 'reason',
      v_entry ->> 'note'
    );
    v_results := v_results || pg_catalog.jsonb_build_array(v_result);
  end loop;

  return pg_catalog.jsonb_build_object(
    'count', pg_catalog.jsonb_array_length(v_results),
    'items', v_results
  );
end;
$$;

create or replace function public.get_storefront_variant_availability(p_variant_id uuid)
returns table (in_stock boolean, purchasable boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select
    case
      when ii.track_inventory then
        (ii.quantity_on_hand - ii.quantity_reserved) > 0
      else true
    end as in_stock,
    case
      when ii.track_inventory then
        (ii.quantity_on_hand - ii.quantity_reserved) > 0
      else true
    end as purchasable
  from public.product_variants pv
  join public.inventory_items ii
    on ii.vendor_id = pv.vendor_id
   and ii.variant_id = pv.id
  where pv.id = p_variant_id
    and app_private.is_public_variant(pv.id);
$$;

revoke all on function app_private.create_inventory_item_for_variant()
  from public, anon, authenticated, service_role;
revoke all on function app_private.prevent_inventory_identity_change()
  from public, anon, authenticated, service_role;

revoke all on function public.adjust_inventory(uuid, integer, text, text, text)
  from public, anon, authenticated, service_role;
revoke all on function public.update_inventory_settings(uuid, boolean, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.bulk_adjust_inventory(jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.get_storefront_variant_availability(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.adjust_inventory(uuid, integer, text, text, text)
  to authenticated;
grant execute on function public.update_inventory_settings(uuid, boolean, integer)
  to authenticated;
grant execute on function public.bulk_adjust_inventory(jsonb)
  to authenticated;
grant execute on function public.get_storefront_variant_availability(uuid)
  to anon, authenticated, service_role;
