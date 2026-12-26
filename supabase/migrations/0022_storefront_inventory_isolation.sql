-- Storefront inventory isolation.
--
-- Existing 0013 Storefront IDs are authoritative. This migration makes
-- inventory ownership mandatory, removes legacy Vendor-only inference for
-- inventory writes, binds inventory RPCs to an explicit authorized Storefront,
-- and keeps Order stock movements Storefront-matched.

begin;

do $$
declare
  v_bad_items bigint;
  v_bad_movements bigint;
begin
  select count(*) into v_bad_items
  from public.inventory_items ii
  left join public.storefronts s on s.vendor_id=ii.vendor_id and s.id=ii.storefront_id
  left join public.product_variants pv on pv.vendor_id=ii.vendor_id and pv.id=ii.variant_id
  left join public.products p on p.vendor_id=pv.vendor_id and p.id=pv.product_id
  where ii.storefront_id is null
     or s.id is null
     or pv.id is null
     or p.id is null
     or ii.storefront_id is distinct from pv.storefront_id
     or ii.storefront_id is distinct from p.storefront_id;

  if v_bad_items > 0 then
    raise exception '0022 preflight: % inventory item rows have missing or mismatched Storefront ownership', v_bad_items;
  end if;

  select count(*) into v_bad_movements
  from public.inventory_movements m
  left join public.storefronts s on s.vendor_id=m.vendor_id and s.id=m.storefront_id
  left join public.inventory_items ii
    on ii.vendor_id=m.vendor_id
   and ii.storefront_id=m.storefront_id
   and ii.variant_id=m.variant_id
  left join public.product_variants pv on pv.vendor_id=m.vendor_id and pv.id=m.variant_id
  left join public.products p on p.vendor_id=pv.vendor_id and p.id=pv.product_id
  left join public.orders o on o.id=m.order_id
  left join public.order_items oi on oi.id=m.order_item_id
  where m.storefront_id is null
     or s.id is null
     or ii.id is null
     or pv.id is null
     or p.id is null
     or m.storefront_id is distinct from ii.storefront_id
     or m.storefront_id is distinct from pv.storefront_id
     or m.storefront_id is distinct from p.storefront_id
     or (m.order_id is not null and (o.id is null or o.vendor_id<>m.vendor_id or o.storefront_id is distinct from m.storefront_id))
     or (m.order_item_id is not null and (oi.id is null or oi.vendor_id<>m.vendor_id
         or oi.order_id is distinct from m.order_id or oi.variant_id is distinct from m.variant_id
         or oi.storefront_id is distinct from m.storefront_id));

  if v_bad_movements > 0 then
    raise exception '0022 preflight: % inventory movement rows have missing or mismatched Storefront ownership', v_bad_movements;
  end if;
end;
$$;

-- Reuse the 0013 ownership columns and composite foreign keys.
alter table public.inventory_items
  alter column storefront_id set not null;
alter table public.inventory_movements
  alter column storefront_id set not null;

create index inventory_movements_storefront_created_idx
  on public.inventory_movements (vendor_id, storefront_id, created_at desc, id desc);

-- Storefront access must be explicit. A null Storefront is never resolved by
-- picking a Vendor's Storefront, which is ambiguous when multiple exist.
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
begin
  if p_vendor_id is null or p_storefront_id is null then
    return false;
  end if;

  if not exists (
    select 1 from public.storefronts s
    where s.vendor_id = p_vendor_id and s.id = p_storefront_id
  ) then
    return false;
  end if;

  return app_private.is_vendor_owner(p_vendor_id)
    or app_private.is_vendor_admin(p_vendor_id)
    or (
      app_private.has_vendor_access(p_vendor_id)
      and app_private.is_storefront_member(p_vendor_id, p_storefront_id)
    );
end;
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
  -- Inventory writes must carry an explicit Storefront. Never materialize one
  -- from Vendor ID, including through SECURITY DEFINER RPC paths.
  if tg_op <> 'DELETE'
     and tg_table_name in ('inventory_items', 'inventory_movements')
     and new.storefront_id is null then
    raise exception 'Storefront is required for inventory records'
      using errcode = '23502';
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

create or replace function app_private.create_inventory_item_for_variant()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_storefront_id uuid;
  v_track_inventory boolean;
begin
  select p.storefront_id, p.product_type <> 'digital'
  into v_storefront_id, v_track_inventory
  from public.products p
  join public.product_variants pv
    on pv.vendor_id = p.vendor_id
   and pv.storefront_id = p.storefront_id
   and pv.product_id = p.id
  where p.id = new.product_id
    and p.vendor_id = new.vendor_id
    and pv.id = new.id
    and pv.storefront_id = new.storefront_id;

  if not found then
    raise exception 'Product and variation Storefront ownership mismatch'
      using errcode = '23514';
  end if;

  insert into public.inventory_items (
    vendor_id,
    storefront_id,
    variant_id,
    track_inventory,
    quantity_on_hand,
    quantity_reserved
  )
  values (
    new.vendor_id,
    v_storefront_id,
    new.id,
    v_track_inventory,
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
  if new.vendor_id <> old.vendor_id
     or new.storefront_id <> old.storefront_id
     or new.variant_id <> old.variant_id then
    raise exception 'Inventory item vendor, Storefront and variation cannot be changed'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

-- Internal adjustment helper. Callers must authorize the Storefront and lock
-- the inventory item first. The helper keeps update + ledger insertion atomic.
create or replace function app_private.apply_inventory_adjustment(
  p_inventory_item_id uuid,
  p_on_hand_delta integer,
  p_movement_type text,
  p_reason text,
  p_note text,
  p_actor_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_item public.inventory_items%rowtype;
  v_movement public.inventory_movements%rowtype;
  v_movement_type text;
  v_reason text;
  v_note text;
  v_new_on_hand bigint;
begin
  if p_actor_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  select ii.*
  into v_item
  from public.inventory_items ii
  where ii.id = p_inventory_item_id
  for update;

  if not found then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
  end if;

  if v_item.storefront_id is null then
    raise exception 'Storefront is required for inventory records'
      using errcode = '23502';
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
    storefront_id,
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
    v_item.storefront_id,
    v_item.variant_id,
    v_movement_type,
    p_on_hand_delta,
    0,
    v_item.quantity_on_hand,
    v_item.quantity_reserved,
    v_reason,
    v_note,
    'vendor',
    p_actor_user_id
  )
  returning * into v_movement;

  return pg_catalog.jsonb_build_object(
    'movement_id', v_movement.id,
    'vendor_id', v_item.vendor_id,
    'storefront_id', v_item.storefront_id,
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

-- Replace the legacy Vendor-only RPC overloads.
drop function if exists public.adjust_inventory(uuid, integer, text, text, text);
drop function if exists public.update_inventory_settings(uuid, boolean, integer);
drop function if exists public.bulk_adjust_inventory(jsonb);

create or replace function public.adjust_inventory(
  p_storefront_id uuid,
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
  v_vendor_id uuid;
  v_item_id uuid;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_storefront_id is null then
    raise exception 'Choose a Storefront to adjust stock'
      using errcode = '22023';
  end if;

  if p_variant_id is null then
    raise exception 'Choose a variation to adjust'
      using errcode = '22023';
  end if;

  select s.vendor_id into v_vendor_id
  from public.storefronts s
  where s.id = p_storefront_id and s.deleted_at is null
  for share;

  if v_vendor_id is null
     or not app_private.has_storefront_permission(v_vendor_id, p_storefront_id, 'inventory:manage') then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
  end if;

  select ii.id into v_item_id
  from public.inventory_items ii
  where ii.vendor_id = v_vendor_id
    and ii.storefront_id = p_storefront_id
    and ii.variant_id = p_variant_id
  for update;

  if not found then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
  end if;

  return app_private.apply_inventory_adjustment(
    v_item_id,
    p_on_hand_delta,
    p_movement_type,
    p_reason,
    p_note,
    v_user_id
  );
end;
$$;

create or replace function public.update_inventory_settings(
  p_storefront_id uuid,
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
  v_vendor_id uuid;
  v_item public.inventory_items%rowtype;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_storefront_id is null then
    raise exception 'Choose a Storefront to update stock settings'
      using errcode = '22023';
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

  select s.vendor_id into v_vendor_id
  from public.storefronts s
  where s.id = p_storefront_id and s.deleted_at is null
  for share;

  if v_vendor_id is null
     or not app_private.has_storefront_permission(v_vendor_id, p_storefront_id, 'inventory:manage') then
    raise exception 'Inventory item not found or you do not have permission to update it'
      using errcode = 'P0002';
  end if;

  select ii.*
  into v_item
  from public.inventory_items ii
  where ii.vendor_id = v_vendor_id
    and ii.storefront_id = p_storefront_id
    and ii.variant_id = p_variant_id
  for update;

  if not found then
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
    'storefront_id', v_item.storefront_id,
    'variant_id', v_item.variant_id,
    'track_inventory', v_item.track_inventory,
    'quantity_on_hand', v_item.quantity_on_hand,
    'quantity_reserved', v_item.quantity_reserved,
    'quantity_available', v_item.quantity_on_hand - v_item.quantity_reserved,
    'low_stock_threshold', v_item.low_stock_threshold
  );
end;
$$;

create or replace function public.bulk_adjust_inventory(
  p_storefront_id uuid,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_vendor_id uuid;
  v_entry jsonb;
  v_variant_id uuid;
  v_variant_ids uuid[] := array[]::uuid[];
  v_item_id uuid;
  v_expected integer;
  v_locked integer := 0;
  v_results jsonb := '[]'::jsonb;
  v_result jsonb;
begin
  if v_user_id is null then
    raise exception 'Authentication required'
      using errcode = '42501';
  end if;

  if p_storefront_id is null then
    raise exception 'Choose a Storefront to adjust stock'
      using errcode = '22023';
  end if;

  select s.vendor_id into v_vendor_id
  from public.storefronts s
  where s.id = p_storefront_id and s.deleted_at is null
  for share;

  if v_vendor_id is null
     or not app_private.has_storefront_permission(v_vendor_id, p_storefront_id, 'inventory:manage') then
    raise exception 'Inventory item not found or you do not have permission to adjust it'
      using errcode = 'P0002';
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

    if nullif(v_entry ->> 'variant_id', '') is null then
      raise exception 'Each stock adjustment requires a variation'
        using errcode = '22023';
    end if;

    begin
      v_variant_id := (v_entry ->> 'variant_id')::uuid;
    exception when invalid_text_representation then
      raise exception 'Each stock adjustment requires a valid variation ID'
        using errcode = '22023';
    end;

    v_variant_ids := pg_catalog.array_append(v_variant_ids, v_variant_id);
  end loop;

  v_expected := pg_catalog.array_length(v_variant_ids, 1);

  if v_expected <> (
    select count(distinct id)::integer
    from pg_catalog.unnest(v_variant_ids) as ids(id)
  ) then
    raise exception 'Duplicate variation in bulk stock adjustment'
      using errcode = '22023';
  end if;

  -- Acquire inventory row locks deterministically before changing anything.
  for v_item_id in
    select ii.id
    from public.inventory_items ii
    where ii.vendor_id = v_vendor_id
      and ii.storefront_id = p_storefront_id
      and ii.variant_id = any(v_variant_ids)
    order by ii.variant_id
    for update
  loop
    v_locked := v_locked + 1;
  end loop;

  if v_locked <> v_expected then
    raise exception 'One or more variations are not available in the selected Storefront'
      using errcode = 'P0002';
  end if;

  -- Apply in payload order; all target rows are already locked.
  for v_entry in
    select value from pg_catalog.jsonb_array_elements(p_items)
  loop
    select ii.id into v_item_id
    from public.inventory_items ii
    where ii.vendor_id = v_vendor_id
      and ii.storefront_id = p_storefront_id
      and ii.variant_id = (v_entry ->> 'variant_id')::uuid;

    if not found then
      raise exception 'One or more variations are not available in the selected Storefront'
        using errcode = 'P0002';
    end if;

    v_result := app_private.apply_inventory_adjustment(
      v_item_id,
      (v_entry ->> 'on_hand_delta')::integer,
      v_entry ->> 'movement_type',
      v_entry ->> 'reason',
      v_entry ->> 'note',
      v_user_id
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
returns table(in_stock boolean, purchasable boolean)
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
   and ii.storefront_id = pv.storefront_id
   and ii.variant_id = pv.id
  where pv.id = p_variant_id
    and app_private.is_public_variant(pv.id);
$$;

-- Update Order stock procedures to use the exact Order/Item Storefront.
create or replace function app_private.apply_order_stock(
  p_order_id uuid,
  p_action text,
  p_actor_id uuid,
  p_reason text default null,
  p_only_item uuid default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_line public.order_items%rowtype;
  v_inv public.inventory_items%rowtype;
  v_move text;
  v_on_delta integer;
  v_reserved_delta integer;
  v_key text;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  if v_order.storefront_id is null then
    raise exception 'Order Storefront is missing' using errcode = '23502';
  end if;

  for v_line in
    select * from public.order_items
    where order_id = p_order_id
      and track_inventory_snapshot
      and (p_only_item is null or id = p_only_item)
    order by variant_id
    for update
  loop
    if v_line.storefront_id is distinct from v_order.storefront_id then
      raise exception 'Order item Storefront mismatch' using errcode = '23514';
    end if;

    select * into v_inv
    from public.inventory_items
    where vendor_id = v_order.vendor_id
      and storefront_id = v_order.storefront_id
      and variant_id = v_line.variant_id
    for update;

    if not found then
      raise exception 'Order inventory record is missing' using errcode = '23503';
    end if;

    v_move := null;
    v_on_delta := 0;
    v_reserved_delta := 0;

    if p_action = 'deduct' and v_line.inventory_state = 'reserved' then
      v_move := 'sale_deduction';
      v_on_delta := -v_line.quantity;
      v_reserved_delta := -v_line.quantity;
      update public.inventory_items
      set quantity_on_hand = quantity_on_hand - v_line.quantity,
          quantity_reserved = quantity_reserved - v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'deducted' where id = v_line.id;
    elsif p_action = 'release' and v_line.inventory_state = 'reserved' then
      v_move := 'reservation_release';
      v_reserved_delta := -v_line.quantity;
      update public.inventory_items
      set quantity_reserved = quantity_reserved - v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'released' where id = v_line.id;
    elsif p_action in ('cancel_restore', 'return_restore') and v_line.inventory_state = 'deducted' then
      v_move := case when p_action = 'return_restore' then 'return_restore' else 'cancellation_restore' end;
      v_on_delta := v_line.quantity;
      update public.inventory_items
      set quantity_on_hand = quantity_on_hand + v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'restored' where id = v_line.id;
    end if;

    if v_move is not null then
      v_key := p_action || ':' || v_line.id;
      insert into public.inventory_movements(
        vendor_id,
        storefront_id,
        variant_id,
        order_id,
        order_item_id,
        movement_type,
        on_hand_delta,
        reserved_delta,
        on_hand_after,
        reserved_after,
        idempotency_key,
        reason,
        actor_type,
        actor_user_id
      )
      values(
        v_order.vendor_id,
        v_order.storefront_id,
        v_line.variant_id,
        p_order_id,
        v_line.id,
        v_move,
        v_on_delta,
        v_reserved_delta,
        v_inv.quantity_on_hand,
        v_inv.quantity_reserved,
        v_key,
        p_reason,
        case when p_actor_id is null then 'system' else 'vendor' end,
        p_actor_id
      )
      on conflict (idempotency_key) where idempotency_key is not null do nothing;
    end if;
  end loop;
end;
$$;

create or replace function app_private.apply_order_item_stock(
  p_order_id uuid,
  p_action text,
  p_actor_id uuid,
  p_reason text,
  p_only_item uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_line public.order_items%rowtype;
  v_inv public.inventory_items%rowtype;
  v_move text;
  v_on integer;
  v_reserved integer;
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  if v_order.storefront_id is null then
    raise exception 'Order Storefront is missing' using errcode = '23502';
  end if;

  for v_line in
    select * from public.order_items
    where order_id = p_order_id
      and track_inventory_snapshot
      and (p_only_item is null or id = p_only_item)
    order by variant_id
    for update
  loop
    if v_line.storefront_id is distinct from v_order.storefront_id then
      raise exception 'Order item Storefront mismatch' using errcode = '23514';
    end if;

    select * into v_inv
    from public.inventory_items
    where vendor_id = v_order.vendor_id
      and storefront_id = v_order.storefront_id
      and variant_id = v_line.variant_id
    for update;

    if not found then
      raise exception 'Order inventory record is missing' using errcode = '23503';
    end if;

    v_move := null;
    v_on := 0;
    v_reserved := 0;

    if p_action = 'return_restore' and v_line.inventory_state = 'deducted' then
      v_move := 'return_restore';
      v_on := v_line.quantity;
      update public.inventory_items
      set quantity_on_hand = quantity_on_hand + v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'restored' where id = v_line.id;
    elsif p_action = 'cancel_restore' and v_line.inventory_state = 'deducted' then
      v_move := 'cancellation_restore';
      v_on := v_line.quantity;
      update public.inventory_items
      set quantity_on_hand = quantity_on_hand + v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'restored' where id = v_line.id;
    elsif p_action = 'release' and v_line.inventory_state = 'reserved' then
      v_move := 'reservation_release';
      v_reserved := -v_line.quantity;
      update public.inventory_items
      set quantity_reserved = quantity_reserved - v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'released' where id = v_line.id;
    elsif p_action = 'deduct' and v_line.inventory_state = 'reserved' then
      v_move := 'sale_deduction';
      v_on := -v_line.quantity;
      v_reserved := -v_line.quantity;
      update public.inventory_items
      set quantity_on_hand = quantity_on_hand - v_line.quantity,
          quantity_reserved = quantity_reserved - v_line.quantity
      where id = v_inv.id
      returning * into v_inv;
      update public.order_items set inventory_state = 'deducted' where id = v_line.id;
    end if;

    if v_move is not null then
      insert into public.inventory_movements(
        vendor_id,
        storefront_id,
        variant_id,
        order_id,
        order_item_id,
        movement_type,
        on_hand_delta,
        reserved_delta,
        on_hand_after,
        reserved_after,
        idempotency_key,
        reason,
        actor_type,
        actor_user_id
      )
      values(
        v_order.vendor_id,
        v_order.storefront_id,
        v_line.variant_id,
        p_order_id,
        v_line.id,
        v_move,
        v_on,
        v_reserved,
        v_inv.quantity_on_hand,
        v_inv.quantity_reserved,
        p_action || ':' || v_line.id,
        p_reason,
        case when p_actor_id is null then 'system' else 'vendor' end,
        p_actor_id
      )
      on conflict (idempotency_key) where idempotency_key is not null do nothing;
    end if;
  end loop;
end;
$$;

create or replace function public.create_vendor_order(
  p_vendor_id uuid,
  p_channel text,
  p_customer jsonb,
  p_delivery jsonb,
  p_payment_method_id uuid,
  p_lines jsonb,
  p_idempotency_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_method public.vendor_payment_methods%rowtype;
  v_product public.products%rowtype;
  v_variant public.product_variants%rowtype;
  v_inv public.inventory_items%rowtype;
  v_storefront_id uuid;
  v_line jsonb;
  v_order_id uuid := gen_random_uuid();
  v_customer_id uuid;
  v_order_no text;
  v_invoice_no text;
  v_item_id uuid;
  v_token text;
  v_invoice_token text;
  v_subtotal bigint := 0;
  v_ship bigint := 0;
  v_total bigint;
  v_free bigint;
  v_expiry integer := 60;
  v_quantity integer;
  v_unit bigint;
  v_counter public.order_number_counters%rowtype;
  v_name text;
  v_phone text;
  v_email text;
  v_delivery text;
  v_options jsonb;
  v_image text;
  v_state text;
begin
  if p_channel not in ('storefront', 'manual', 'whatsapp') then
    raise exception 'Invalid sales channel' using errcode = '22023';
  end if;

  if v_actor is null then
    if p_channel <> 'storefront'
       or not exists(
         select 1 from public.storefronts s
         join public.vendors v on v.id = s.vendor_id
         where s.vendor_id = p_vendor_id
           and s.status = 'published'
           and s.deleted_at is null
           and v.status = 'active'
       ) then
      raise exception 'Published storefront unavailable' using errcode = '42501';
    end if;
  elsif not app_private.has_vendor_permission(p_vendor_id, 'orders:manage') then
    raise exception 'Order permission required' using errcode = '42501';
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Invalid order items' using errcode = '22023';
  end if;

  if p_idempotency_key is not null then
    if char_length(p_idempotency_key) not between 16 and 128 then
      raise exception 'Invalid idempotency key' using errcode = '22023';
    end if;
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(p_vendor_id::text || ':' || p_idempotency_key, 0)
    );
    if exists(
      select 1 from public.orders
      where vendor_id = p_vendor_id and idempotency_key = p_idempotency_key
    ) then
      return (
        select jsonb_build_object(
          'order_id', id,
          'order_number', order_number,
          'total_kobo', total_kobo,
          'already_created', true
        )
        from public.orders
        where vendor_id = p_vendor_id and idempotency_key = p_idempotency_key
      );
    end if;
  end if;

  v_name := nullif(btrim(p_customer ->> 'name'), '');
  v_phone := nullif(btrim(p_customer ->> 'phone'), '');
  v_email := nullif(lower(btrim(p_customer ->> 'email')), '');
  if v_name is null or (v_phone is null and v_email is null) then
    raise exception 'Customer name and phone or email are required' using errcode = '22023';
  end if;

  select * into v_method
  from public.vendor_payment_methods
  where id = p_payment_method_id
    and vendor_id = p_vendor_id
    and is_active
  for share;
  if not found then
    raise exception 'Payment method unavailable' using errcode = 'P0002';
  end if;

  v_delivery := coalesce(p_delivery ->> 'method', 'pickup');
  if v_delivery not in ('delivery', 'pickup', 'digital') then
    raise exception 'Invalid delivery method' using errcode = '22023';
  end if;

  if v_delivery = 'delivery'
     and (
       nullif(btrim(p_delivery ->> 'address_line1'), '') is null
       or nullif(btrim(p_delivery ->> 'city'), '') is null
       or nullif(btrim(p_delivery ->> 'state'), '') is null
     ) then
    raise exception 'Delivery address is incomplete' using errcode = '22023';
  end if;

  select flat_delivery_fee_kobo, free_delivery_threshold_kobo, reservation_expiry_minutes
  into v_ship, v_free, v_expiry
  from public.vendor_settings
  where vendor_id = p_vendor_id;

  if v_delivery = 'delivery' then
    if not coalesce((select delivery_enabled from public.vendor_settings where vendor_id = p_vendor_id), false) then
      raise exception 'Delivery is disabled' using errcode = '22023';
    end if;
  else
    v_ship := 0;
  end if;

  if v_delivery = 'pickup'
     and not coalesce((select pickup_enabled from public.vendor_settings where vendor_id = p_vendor_id), false) then
    raise exception 'Pickup is disabled' using errcode = '22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_quantity := (v_line ->> 'quantity')::integer;
    if v_quantity not between 1 and 1000 then
      raise exception 'Invalid item quantity' using errcode = '22023';
    end if;

    select * into v_product
    from public.products
    where id = (v_line ->> 'product_id')::uuid
      and vendor_id = p_vendor_id
      and status = 'published'
    for share;
    if not found then
      raise exception 'Product unavailable' using errcode = 'P0002';
    end if;

    select * into v_variant
    from public.product_variants
    where id = (v_line ->> 'variant_id')::uuid
      and vendor_id = p_vendor_id
      and storefront_id = v_product.storefront_id
      and product_id = v_product.id
      and is_active
      and deleted_at is null
    for share;
    if not found
       or (v_product.product_type = 'variable' and v_variant.is_default)
       or (v_product.product_type <> 'variable' and not v_variant.is_default)
       or v_variant.sku is null then
      raise exception 'Variation unavailable' using errcode = 'P0002';
    end if;

    if v_storefront_id is null then
      v_storefront_id := v_variant.storefront_id;
    elsif v_storefront_id <> v_variant.storefront_id then
      raise exception 'All order items must belong to the same Storefront' using errcode = '22023';
    end if;

    v_subtotal := v_subtotal + coalesce(v_variant.sale_price_kobo, v_variant.price_kobo)::bigint * v_quantity::bigint;
    if v_subtotal > 9000000000000000 then
      raise exception 'Order total is too large' using errcode = '22003';
    end if;
  end loop;

  if v_storefront_id is null or v_method.storefront_id is distinct from v_storefront_id then
    raise exception 'Payment method unavailable' using errcode = 'P0002';
  end if;

  if v_actor is null
     and not exists(
       select 1 from public.storefronts s
       join public.vendors v on v.id = s.vendor_id
       where s.id = v_storefront_id
         and s.vendor_id = p_vendor_id
         and s.status = 'published'
         and s.deleted_at is null
         and v.status = 'active'
     ) then
    raise exception 'Published storefront unavailable' using errcode = '42501';
  end if;

  if v_free is not null and v_delivery = 'delivery' and v_subtotal >= v_free then
    v_ship := 0;
  end if;
  v_total := v_subtotal + v_ship;

  if v_phone is not null then
    insert into public.customers(vendor_id, full_name, phone, phone_normalized, email)
    values (p_vendor_id, v_name, v_phone, nullif(regexp_replace(v_phone, '[^0-9+]', '', 'g'), ''), v_email)
    on conflict (vendor_id, phone_normalized) where phone_normalized is not null and deleted_at is null
    do update set full_name = excluded.full_name, phone = excluded.phone, email = coalesce(excluded.email, public.customers.email)
    returning id into v_customer_id;
  else
    insert into public.customers(vendor_id, full_name, email)
    values (p_vendor_id, v_name, v_email)
    returning id into v_customer_id;
  end if;

  insert into public.order_number_counters(vendor_id) values(p_vendor_id) on conflict do nothing;
  update public.order_number_counters
  set next_order_number = next_order_number + 1
  where vendor_id = p_vendor_id
  returning * into v_counter;

  select coalesce(order_number_prefix, 'ZN') into v_order_no
  from public.vendor_settings where vendor_id = p_vendor_id;
  v_order_no := coalesce(v_order_no, 'ZN') || '-' || lpad((v_counter.next_order_number - 1)::text, 6, '0');

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_invoice_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.orders(
    id, vendor_id, storefront_id, customer_id, order_number, channel,
    subtotal_kobo, shipping_fee_kobo, total_kobo,
    customer_name_snapshot, customer_phone_snapshot, customer_email_snapshot,
    delivery_method, recipient_name, recipient_phone,
    delivery_address_line1, delivery_address_line2, delivery_city, delivery_state,
    delivery_landmark, delivery_notes, customer_note,
    selected_payment_method_id, payment_method_type_snapshot,
    payment_method_label_snapshot, payment_instructions_snapshot,
    allow_unpaid_fulfillment, reservation_expires_at, created_by_user_id,
    idempotency_key, order_access_token_hash, order_access_token_expires_at
  )
  values(
    v_order_id, p_vendor_id, v_storefront_id, v_customer_id, v_order_no, p_channel,
    v_subtotal, v_ship, v_total,
    v_name, v_phone, v_email,
    v_delivery, coalesce(p_delivery ->> 'recipient_name', v_name), coalesce(p_delivery ->> 'recipient_phone', v_phone),
    p_delivery ->> 'address_line1', p_delivery ->> 'address_line2', p_delivery ->> 'city', p_delivery ->> 'state',
    p_delivery ->> 'landmark', p_delivery ->> 'notes', p_customer ->> 'note',
    v_method.id, v_method.method_type,
    v_method.label, v_method.instructions,
    v_method.allow_unpaid_fulfillment, now() + make_interval(mins => greatest(coalesce(v_expiry, 60), 1)), v_actor,
    p_idempotency_key, encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + interval '7 days'
  );

  insert into public.order_payments(
    vendor_id, storefront_id, order_id, method_type, method_label_snapshot,
    instructions_snapshot, amount_kobo
  )
  values(p_vendor_id, v_storefront_id, v_order_id, v_method.method_type, v_method.label, v_method.instructions, v_total);

  insert into public.order_status_history(
    vendor_id, storefront_id, order_id, status_kind, new_status, actor_type, actor_user_id
  )
  values
    (p_vendor_id, v_storefront_id, v_order_id, 'fulfillment', 'pending',
      case when v_actor is null then 'customer' else 'vendor' end, v_actor),
    (p_vendor_id, v_storefront_id, v_order_id, 'payment', 'unpaid',
      case when v_actor is null then 'customer' else 'vendor' end, v_actor);

  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_product
    from public.products
    where id = (v_line ->> 'product_id')::uuid
      and vendor_id = p_vendor_id
      and storefront_id = v_storefront_id;
    select * into v_variant
    from public.product_variants
    where id = (v_line ->> 'variant_id')::uuid
      and vendor_id = p_vendor_id
      and storefront_id = v_storefront_id;
    v_quantity := (v_line ->> 'quantity')::integer;
    v_unit := coalesce(v_variant.sale_price_kobo, v_variant.price_kobo);

    select coalesce(
      jsonb_agg(
        jsonb_build_object('option', pa.name, 'value', pav.value, 'color_hex', pav.color_hex)
        order by po.position, pov.position
      ),
      '[]'::jsonb
    ) into v_options
    from public.product_variant_option_values pvov
    join public.product_options po on po.id = pvov.product_option_id
    join public.product_attributes pa on pa.id = po.attribute_id
    join public.product_attribute_values pav on pav.id = pvov.attribute_value_id
    join public.product_option_values pov
      on pov.product_option_id = po.id and pov.attribute_value_id = pav.id
    where pvov.variant_id = v_variant.id;

    select coalesce(
      (
        select r2_key from public.product_images
        where vendor_id = p_vendor_id and product_id = v_product.id
          and variant_id = v_variant.id and deleted_at is null
        order by is_primary desc, position limit 1
      ),
      (
        select r2_key from public.product_images
        where vendor_id = p_vendor_id and product_id = v_product.id
          and variant_id is null and deleted_at is null
        order by is_primary desc, position limit 1
      )
    ) into v_image;

    select * into v_inv
    from public.inventory_items
    where vendor_id = p_vendor_id
      and storefront_id = v_storefront_id
      and variant_id = v_variant.id
    for update;

    v_state := 'none';
    if found and v_inv.track_inventory then
      if v_inv.quantity_on_hand - v_inv.quantity_reserved < v_quantity then
        raise exception 'Insufficient stock for %', v_product.name using errcode = '23514';
      end if;
      update public.inventory_items
      set quantity_reserved = quantity_reserved + v_quantity
      where id = v_inv.id
      returning * into v_inv;
      v_state := 'reserved';
    end if;

    v_item_id := gen_random_uuid();
    insert into public.order_items(
      id, vendor_id, storefront_id, order_id, product_id, variant_id,
      product_type_snapshot, product_name_snapshot, product_slug_snapshot,
      variant_name_snapshot, sku_snapshot, option_values_snapshot,
      image_object_key_snapshot, regular_price_kobo, sale_price_kobo,
      unit_price_kobo, quantity, weight_grams_snapshot, length_cm_snapshot,
      width_cm_snapshot, height_cm_snapshot, track_inventory_snapshot, inventory_state
    )
    values(
      v_item_id, p_vendor_id, v_storefront_id, v_order_id, v_product.id, v_variant.id,
      v_product.product_type, v_product.name, v_product.slug,
      v_variant.name, v_variant.sku, v_options,
      v_image, v_variant.price_kobo, v_variant.sale_price_kobo,
      v_unit, v_quantity, v_variant.weight_grams, v_variant.length_cm,
      v_variant.width_cm, v_variant.height_cm, coalesce(v_inv.track_inventory, false), v_state
    );

    if v_state = 'reserved' then
      insert into public.inventory_movements(
        vendor_id, storefront_id, variant_id, order_id, order_item_id,
        movement_type, reserved_delta, on_hand_after, reserved_after,
        idempotency_key, actor_type, actor_user_id
      )
      values(
        p_vendor_id, v_storefront_id, v_variant.id, v_order_id, v_item_id,
        'reservation', v_quantity, v_inv.quantity_on_hand, v_inv.quantity_reserved,
        'reserve:' || v_item_id,
        case when v_actor is null then 'system' else 'vendor' end,
        v_actor
      );
    end if;
  end loop;

  update public.order_number_counters
  set next_invoice_number = next_invoice_number + 1
  where vendor_id = p_vendor_id
  returning * into v_counter;

  select coalesce(invoice_number_prefix, 'INV') into v_invoice_no
  from public.vendor_settings where vendor_id = p_vendor_id;
  v_invoice_no := coalesce(v_invoice_no, 'INV') || '-' || lpad((v_counter.next_invoice_number - 1)::text, 6, '0');

  insert into public.invoices(vendor_id, storefront_id, order_id, invoice_number, access_token_hash)
  values(
    p_vendor_id, v_storefront_id, v_order_id, v_invoice_no,
    encode(extensions.digest(v_invoice_token, 'sha256'), 'hex')
  );

  return jsonb_build_object(
    'order_id', v_order_id,
    'order_number', v_order_no,
    'total_kobo', v_total,
    'order_access_token', v_token,
    'invoice_access_token', v_invoice_token
  );
end;
$$;

revoke all on function app_private.create_inventory_item_for_variant()
  from public, anon, authenticated, service_role;
revoke all on function app_private.prevent_inventory_identity_change()
  from public, anon, authenticated, service_role;
revoke all on function app_private.apply_inventory_adjustment(uuid, integer, text, text, text, uuid)
  from public, anon, authenticated, service_role;
revoke all on function app_private.apply_order_stock(uuid, text, uuid, text, uuid)
  from public, anon, authenticated, service_role;
revoke all on function app_private.apply_order_item_stock(uuid, text, uuid, text, uuid)
  from public, anon, authenticated, service_role;
revoke all on function app_private.has_storefront_access(uuid, uuid)
  from public, anon, authenticated;
grant execute on function app_private.has_storefront_access(uuid, uuid)
  to authenticated;
revoke all on function app_private.enforce_storefront_access()
  from public, anon, authenticated;

revoke all on function public.adjust_inventory(uuid, uuid, integer, text, text, text)
  from public, anon, authenticated, service_role;
revoke all on function public.update_inventory_settings(uuid, uuid, boolean, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.bulk_adjust_inventory(uuid, jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.get_storefront_variant_availability(uuid)
  from public, anon, authenticated, service_role;

grant execute on function public.adjust_inventory(uuid, uuid, integer, text, text, text)
  to authenticated;
grant execute on function public.update_inventory_settings(uuid, uuid, boolean, integer)
  to authenticated;
grant execute on function public.bulk_adjust_inventory(uuid, jsonb)
  to authenticated;
grant execute on function public.get_storefront_variant_availability(uuid)
  to anon, authenticated, service_role;

commit;
