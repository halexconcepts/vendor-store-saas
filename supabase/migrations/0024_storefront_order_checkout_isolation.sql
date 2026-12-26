begin;

do $$
begin
  if exists (
    select 1
    from public.orders
    where fulfillment_status is null
       or fulfillment_status not in ('pending','confirmed','processing','shipped','delivered','completed','cancelled')
  ) then
    raise exception '0024 preflight: unexpected legacy order fulfillment status';
  end if;
end $$;

update public.order_items oi
set storefront_id = o.storefront_id
from public.orders o
where oi.storefront_id is null
  and o.vendor_id = oi.vendor_id
  and o.id = oi.order_id
  and o.storefront_id is not null;

update public.order_status_history h
set storefront_id = o.storefront_id
from public.orders o
where h.storefront_id is null
  and o.vendor_id = h.vendor_id
  and o.id = h.order_id
  and o.storefront_id is not null;

update public.order_payments p
set storefront_id = o.storefront_id
from public.orders o
where p.storefront_id is null
  and o.vendor_id = p.vendor_id
  and o.id = p.order_id
  and o.storefront_id is not null;

update public.order_payment_events e
set storefront_id = o.storefront_id
from public.orders o
where e.storefront_id is null
  and o.vendor_id = e.vendor_id
  and o.id = e.order_id
  and o.storefront_id is not null;

update public.invoices i
set storefront_id = o.storefront_id
from public.orders o
where i.storefront_id is null
  and o.vendor_id = i.vendor_id
  and o.id = i.order_id
  and o.storefront_id is not null;

update public.receipts r
set storefront_id = o.storefront_id
from public.orders o
where r.storefront_id is null
  and o.vendor_id = r.vendor_id
  and o.id = r.order_id
  and o.storefront_id is not null;

do $$
declare
  v_bad bigint;
begin
  select count(*) into v_bad
  from public.orders o
  left join public.storefronts s on s.vendor_id = o.vendor_id and s.id = o.storefront_id
  where o.storefront_id is null or s.id is null;

  if v_bad > 0 then
    raise exception '0024 preflight: % Order rows have missing or cross-Vendor Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.vendor_payment_methods pm
  left join public.storefronts s on s.vendor_id = pm.vendor_id and s.id = pm.storefront_id
  where pm.storefront_id is null or s.id is null;

  if v_bad > 0 then
    raise exception '0024 preflight: % payment method rows have missing or cross-Vendor Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.order_items c
  left join public.orders p on p.vendor_id = c.vendor_id and p.id = c.order_id
  where c.storefront_id is null or p.id is null or c.storefront_id is distinct from p.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % order item rows lack exact Order Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.order_status_history c
  left join public.orders p on p.vendor_id = c.vendor_id and p.id = c.order_id
  where c.storefront_id is null or p.id is null or c.storefront_id is distinct from p.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % Order status history rows lack exact Order Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.order_payments c
  left join public.orders p on p.vendor_id = c.vendor_id and p.id = c.order_id
  where c.storefront_id is null or p.id is null or c.storefront_id is distinct from p.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % Order payment rows lack exact Order Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.order_payment_events e
  left join public.orders o on o.vendor_id = e.vendor_id and o.id = e.order_id
  left join public.order_payments p on p.vendor_id = e.vendor_id and p.storefront_id = e.storefront_id and p.order_id = e.order_id and p.id = e.order_payment_id
  where e.storefront_id is null
     or o.id is null
     or p.id is null
     or e.storefront_id is distinct from o.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % payment event rows lack exact Order/payment Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.invoices c
  left join public.orders p on p.vendor_id = c.vendor_id and p.id = c.order_id
  where c.storefront_id is null or p.id is null or c.storefront_id is distinct from p.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % invoice rows lack exact Order Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.receipts c
  left join public.orders p on p.vendor_id = c.vendor_id and p.id = c.order_id
  where c.storefront_id is null or p.id is null or c.storefront_id is distinct from p.storefront_id;

  if v_bad > 0 then
    raise exception '0024 preflight: % receipt rows lack exact Order Storefront ownership', v_bad;
  end if;

  select count(*) into v_bad
  from public.orders o
  left join public.vendor_payment_methods pm
    on pm.vendor_id = o.vendor_id
   and pm.storefront_id = o.storefront_id
   and pm.id = o.selected_payment_method_id
  where pm.id is null;

  if v_bad > 0 then
    raise exception '0024 preflight: % Orders reference a payment method outside their Storefront', v_bad;
  end if;
end $$;

alter table public.orders alter column storefront_id set not null;
alter table public.order_items alter column storefront_id set not null;
alter table public.order_status_history alter column storefront_id set not null;
alter table public.order_payments alter column storefront_id set not null;
alter table public.order_payment_events alter column storefront_id set not null;
alter table public.invoices alter column storefront_id set not null;
alter table public.receipts alter column storefront_id set not null;
alter table public.vendor_payment_methods alter column storefront_id set not null;

alter table public.orders add column order_status text;
update public.orders
set order_status = case
  when fulfillment_status = 'pending' then 'pending'
  when fulfillment_status in ('confirmed','processing','shipped','delivered') then 'processing'
  when fulfillment_status = 'completed' then 'completed'
  when fulfillment_status = 'cancelled' then 'cancelled'
end;
alter table public.orders alter column order_status set default 'pending';
alter table public.orders alter column order_status set not null;
drop index if exists public.orders_reservation_expiry_idx;
alter table public.orders drop constraint if exists orders_fulfillment_status_check;
alter table public.orders drop column fulfillment_status;
alter table public.orders add constraint orders_order_status_check
  check (order_status in ('pending','processing','on_hold','completed','cancelled'));
create index orders_reservation_expiry_idx on public.orders(reservation_expires_at)
  where order_status = 'pending' and reservation_expires_at is not null;

alter table public.order_status_history drop constraint if exists order_status_history_status_kind_check;
alter table public.order_status_history add constraint order_status_history_status_kind_check
  check (status_kind in ('order','fulfillment','payment'));

alter table public.orders add column payment_public_config_snapshot jsonb not null default '{}'::jsonb
  constraint orders_payment_public_config_snapshot_check check (jsonb_typeof(payment_public_config_snapshot) = 'object');

update public.orders o
set payment_public_config_snapshot = case
  when pm.method_type = 'bank_transfer' then jsonb_build_object(
    'bank_name', coalesce(pm.public_config->>'bank_name',''),
    'account_name', coalesce(pm.public_config->>'account_name',''),
    'account_number', coalesce(pm.public_config->>'account_number','')
  )
  else '{}'::jsonb
end
from public.vendor_payment_methods pm
where pm.vendor_id = o.vendor_id
  and pm.storefront_id = o.storefront_id
  and pm.id = o.selected_payment_method_id
  and o.payment_public_config_snapshot = '{}'::jsonb;

drop function if exists public.create_manual_order_with_payment(uuid,jsonb,jsonb,uuid,jsonb,text,text);
drop function if exists public.transition_order_fulfillment(uuid,text,text,boolean);
drop function if exists public.cancel_order(uuid,text);
drop function if exists public.confirm_order_payment(uuid,text,text);
drop function if exists public.submit_order_payment_details(text,text,text);
drop function if exists public.submit_order_payment_details(text,text,text,text);
drop function if exists public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean);
drop function if exists public.save_vendor_payment_method(uuid,uuid,text,text,text,jsonb,boolean,boolean);
drop function if exists public.replace_order_payment_attempt(uuid,uuid);
drop function if exists public.expire_vendor_order_reservations(uuid,integer);
drop function if exists public.manage_order_access_token(uuid,text);
drop function if exists public.restore_returned_order_stock(uuid,uuid,text);
drop function if exists public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text);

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

    if auth.uid() is not null and not app_private.has_storefront_access(new.vendor_id, new.id) and tg_table_name = 'storefronts' then
      raise exception 'Storefront access denied' using errcode = '42501';
    end if;
    if auth.uid() is not null and tg_table_name <> 'storefronts' and not app_private.has_storefront_access(new.vendor_id, new.storefront_id) then
      raise exception 'Storefront access denied' using errcode = '42501';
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

create or replace function app_private.has_storefront_access(p_vendor_id uuid,p_storefront_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if p_vendor_id is null or p_storefront_id is null then return false; end if;
  if not exists(select 1 from public.storefronts s where s.vendor_id = p_vendor_id and s.id = p_storefront_id) then return false; end if;
  return app_private.is_vendor_owner(p_vendor_id)
    or app_private.is_vendor_admin(p_vendor_id)
    or (app_private.has_vendor_access(p_vendor_id) and app_private.is_storefront_member(p_vendor_id,p_storefront_id));
end;
$$;

create or replace function app_private.guard_storefront_order_ownership()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if new.vendor_id is distinct from old.vendor_id or new.storefront_id is distinct from old.storefront_id then
      raise exception 'Storefront ownership cannot be reassigned' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

create or replace function app_private.guard_order_financial_scope()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
  v_storefront_id uuid;
  v_order_id uuid;
  v_payment_id uuid;
begin
  if tg_op = 'DELETE' then
    return old;
  end if;

  v_vendor_id := new.vendor_id;
  v_storefront_id := new.storefront_id;

  if v_vendor_id is null or v_storefront_id is null or not exists (
    select 1 from public.storefronts s
    where s.vendor_id = v_vendor_id and s.id = v_storefront_id and s.deleted_at is null
  ) then
    raise exception 'Active Storefront ownership is required' using errcode = '23503';
  end if;

  if tg_table_name = 'orders' then
    return new;
  end if;

  v_order_id := new.order_id;
  if v_order_id is null or not exists (
    select 1 from public.orders o
    where o.vendor_id = v_vendor_id and o.storefront_id = v_storefront_id and o.id = v_order_id
  ) then
    raise exception 'Order does not belong to this Storefront' using errcode = '23503';
  end if;

  if tg_table_name = 'order_payment_events' then
    v_payment_id := new.order_payment_id;
    if v_payment_id is null or not exists (
      select 1 from public.order_payments p
      where p.vendor_id = v_vendor_id and p.storefront_id = v_storefront_id
        and p.order_id = v_order_id and p.id = v_payment_id
    ) then
      raise exception 'Payment attempt does not belong to this Order and Storefront' using errcode = '23503';
    end if;
  end if;

  if tg_op = 'UPDATE' then
    if old.order_id is distinct from new.order_id then
      raise exception 'Order ownership cannot be reassigned' using errcode = '42501';
    end if;
    if tg_table_name = 'order_payment_events' and old.order_payment_id is distinct from new.order_payment_id then
      raise exception 'Payment attempt ownership cannot be reassigned' using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

create or replace function app_private.guard_order_status_transition()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    if new.order_status is distinct from 'pending' then
      raise exception 'New Orders must start pending' using errcode = '23514';
    end if;
    return new;
  end if;

  if tg_op = 'DELETE' then
    return old;
  end if;

  if old.order_status is not distinct from new.order_status then
    return new;
  end if;

  if old.order_status in ('completed','cancelled') then
    raise exception 'Completed or cancelled Orders are terminal' using errcode = '55000';
  end if;
  if (old.order_status, new.order_status) not in (
    ('pending','processing'),
    ('pending','on_hold'),
    ('processing','on_hold'),
    ('processing','completed'),
    ('on_hold','processing'),
    ('pending','cancelled'),
    ('processing','cancelled'),
    ('on_hold','cancelled')
  ) then
    raise exception 'Invalid Order status transition' using errcode = '22023';
  end if;

  if new.order_status = 'processing' and new.confirmed_at is null then
    raise exception 'Processing requires a confirmation timestamp' using errcode = '23514';
  end if;
  if new.order_status = 'completed' and new.completed_at is null then
    raise exception 'Completion requires a completion timestamp' using errcode = '23514';
  end if;
  if new.order_status = 'cancelled' and (new.cancelled_at is null or nullif(btrim(new.cancelled_reason),'') is null) then
    raise exception 'Cancellation requires a timestamp and reason' using errcode = '23514';
  end if;

  if new.payment_status is distinct from old.payment_status
     or new.amount_paid_kobo is distinct from old.amount_paid_kobo
     or new.paid_at is distinct from old.paid_at then
    raise exception 'Payment state changes must remain independent from Order status' using errcode = '55000';
  end if;

  return new;
end;
$$;

create or replace function public.create_vendor_order(
  p_storefront_id uuid,
  p_channel text,
  p_customer jsonb,
  p_delivery jsonb,
  p_payment_method_id uuid,
  p_lines jsonb,
  p_idempotency_key text default null,
  p_vendor_id uuid default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_vendor_id uuid := p_vendor_id;
  v_method public.vendor_payment_methods%rowtype;
  v_product public.products%rowtype;
  v_variant public.product_variants%rowtype;
  v_inv public.inventory_items%rowtype;
  v_settings public.vendor_settings%rowtype;
  v_sf_settings public.storefront_settings%rowtype;
  v_line jsonb;
  v_order_id uuid := gen_random_uuid();
  v_item_id uuid;
  v_customer_id uuid;
  v_order_no text;
  v_invoice_no text;
  v_token text;
  v_invoice_token text;
  v_subtotal bigint := 0;
  v_ship bigint := 0;
  v_total bigint;
  v_free bigint;
  v_expiry integer;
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
  v_payment_config jsonb := '{}'::jsonb;
begin
  if p_storefront_id is null then
    raise exception 'Storefront is required' using errcode = '22023';
  end if;
  if p_channel not in ('storefront','manual','whatsapp') then
    raise exception 'Invalid sales channel' using errcode = '22023';
  end if;

  if v_vendor_id is null then
    select s.vendor_id into v_vendor_id
    from public.storefronts s
    join public.vendors v on v.id = s.vendor_id
    where s.id = p_storefront_id
      and s.status = 'published' and s.deleted_at is null and v.status = 'active';
  end if;

  if v_actor is null then
    if p_channel <> 'storefront'
       or v_vendor_id is null
       or not exists (
         select 1 from public.storefronts s
         join public.vendors v on v.id = s.vendor_id
         where s.id = p_storefront_id
           and s.vendor_id = v_vendor_id
           and s.status = 'published'
           and s.deleted_at is null
           and v.status = 'active'
       ) then
      raise exception 'Published storefront unavailable' using errcode = '42501';
    end if;
  else
    if v_vendor_id is null
       or not exists (
         select 1 from public.storefronts s
         where s.id = p_storefront_id and s.vendor_id = v_vendor_id and s.deleted_at is null
       )
       or not app_private.has_storefront_permission(v_vendor_id, p_storefront_id, 'orders:manage') then
      raise exception 'Order permission required' using errcode = '42501';
    end if;
  end if;

  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Invalid order items' using errcode = '22023';
  end if;

  if p_idempotency_key is not null then
    if char_length(p_idempotency_key) not between 16 and 128 then
      raise exception 'Invalid idempotency key' using errcode = '22023';
    end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_vendor_id::text || ':' || p_idempotency_key, 0));
    if exists (
      select 1 from public.orders
      where vendor_id = v_vendor_id and storefront_id = p_storefront_id and idempotency_key = p_idempotency_key
    ) then
      return (
        select jsonb_build_object('order_id',o.id,'order_number',o.order_number,'total_kobo',o.total_kobo,'order_status',o.order_status,'payment_status',o.payment_status,'already_created',true)
        from public.orders o
        where o.vendor_id = v_vendor_id and o.storefront_id = p_storefront_id and o.idempotency_key = p_idempotency_key
      );
    end if;
    if exists (
      select 1 from public.orders
      where vendor_id = v_vendor_id and idempotency_key = p_idempotency_key
    ) then
      raise exception 'Idempotency key is already used for another Storefront' using errcode = '22023';
    end if;
  end if;

  v_name := nullif(btrim(p_customer->>'name'),'');
  v_phone := nullif(btrim(p_customer->>'phone'),'');
  v_email := nullif(lower(btrim(p_customer->>'email')),'');
  if v_name is null or (v_phone is null and v_email is null) then
    raise exception 'Customer name and phone or email are required' using errcode = '22023';
  end if;

  select * into v_method from public.vendor_payment_methods
  where id = p_payment_method_id and vendor_id = v_vendor_id and storefront_id = p_storefront_id and is_active
  for share;
  if not found then
    raise exception 'Payment method unavailable' using errcode = 'P0002';
  end if;

  select * into v_settings from public.vendor_settings where vendor_id = v_vendor_id;
  if not found then
    raise exception 'Vendor settings unavailable' using errcode = '55000';
  end if;
  select * into v_sf_settings from public.storefront_settings where vendor_id = v_vendor_id and storefront_id = p_storefront_id;
  if not found then
    raise exception 'Storefront settings unavailable' using errcode = '55000';
  end if;
  v_ship := v_sf_settings.flat_delivery_fee_kobo;
  v_free := v_sf_settings.free_delivery_threshold_kobo;
  v_expiry := v_sf_settings.reservation_expiry_minutes;

  v_delivery := coalesce(p_delivery->>'method','pickup');
  if v_delivery not in ('delivery','pickup','digital') then
    raise exception 'Invalid delivery method' using errcode = '22023';
  end if;
  if v_delivery = 'delivery' and (
    nullif(btrim(p_delivery->>'address_line1'),'') is null
    or nullif(btrim(p_delivery->>'city'),'') is null
    or nullif(btrim(p_delivery->>'state'),'') is null
  ) then
    raise exception 'Delivery address is incomplete' using errcode = '22023';
  end if;
  if v_delivery = 'delivery' and not v_sf_settings.delivery_enabled then
    raise exception 'Delivery is disabled' using errcode = '22023';
  end if;
  if v_delivery = 'pickup' and not v_sf_settings.pickup_enabled then
    raise exception 'Pickup is disabled' using errcode = '22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_quantity := (v_line->>'quantity')::integer;
    if v_quantity is null or v_quantity not between 1 and 1000 then
      raise exception 'Invalid item quantity' using errcode = '22023';
    end if;
    select * into v_product from public.products
    where id = (v_line->>'product_id')::uuid
      and vendor_id = v_vendor_id
      and storefront_id = p_storefront_id
      and status = 'published'
    for share;
    if not found then
      raise exception 'Product unavailable' using errcode = 'P0002';
    end if;
    select * into v_variant from public.product_variants
    where id = (v_line->>'variant_id')::uuid
      and vendor_id = v_vendor_id
      and storefront_id = p_storefront_id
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
    v_subtotal := v_subtotal + coalesce(v_variant.sale_price_kobo, v_variant.price_kobo)::bigint * v_quantity::bigint;
    if v_subtotal > 9000000000000000 then
      raise exception 'Order total is too large' using errcode = '22003';
    end if;
  end loop;

  if v_delivery = 'delivery' and v_free is not null and v_subtotal >= v_free then
    v_ship := 0;
  end if;
  if v_delivery <> 'delivery' then
    v_ship := 0;
  end if;
  v_total := v_subtotal + v_ship;

  if v_method.method_type = 'bank_transfer' then
    v_payment_config := jsonb_build_object(
      'bank_name', coalesce(v_method.public_config->>'bank_name',''),
      'account_name', coalesce(v_method.public_config->>'account_name',''),
      'account_number', coalesce(v_method.public_config->>'account_number','')
    );
  end if;

  if v_phone is not null then
    insert into public.customers(vendor_id,full_name,phone,phone_normalized,email)
    values(v_vendor_id,v_name,v_phone,nullif(regexp_replace(v_phone,'[^0-9+]','','g'),''),v_email)
    on conflict(vendor_id,phone_normalized) where phone_normalized is not null and deleted_at is null
    do update set full_name=excluded.full_name,phone=excluded.phone,email=coalesce(excluded.email,public.customers.email)
    returning id into v_customer_id;
  else
    insert into public.customers(vendor_id,full_name,email) values(v_vendor_id,v_name,v_email) returning id into v_customer_id;
  end if;

  insert into public.order_number_counters(vendor_id) values(v_vendor_id) on conflict do nothing;
  update public.order_number_counters set next_order_number=next_order_number+1 where vendor_id=v_vendor_id returning * into v_counter;
  v_order_no := coalesce(v_settings.order_number_prefix,'ZN') || '-' || lpad((v_counter.next_order_number-1)::text,6,'0');
  v_token := encode(extensions.gen_random_bytes(32),'hex');
  v_invoice_token := encode(extensions.gen_random_bytes(32),'hex');

  insert into public.orders(
    id,vendor_id,storefront_id,customer_id,order_number,channel,order_status,payment_status,
    subtotal_kobo,shipping_fee_kobo,total_kobo,customer_name_snapshot,customer_phone_snapshot,customer_email_snapshot,
    delivery_method,recipient_name,recipient_phone,delivery_address_line1,delivery_address_line2,delivery_city,delivery_state,
    delivery_landmark,delivery_notes,customer_note,selected_payment_method_id,payment_method_type_snapshot,
    payment_method_label_snapshot,payment_instructions_snapshot,payment_public_config_snapshot,allow_unpaid_fulfillment,
    reservation_expires_at,created_by_user_id,idempotency_key,order_access_token_hash,order_access_token_expires_at
  ) values (
    v_order_id,v_vendor_id,p_storefront_id,v_customer_id,v_order_no,p_channel,'pending',case when v_method.method_type='cash_on_delivery' then 'unpaid' else 'unpaid' end,
    v_subtotal,v_ship,v_total,v_name,v_phone,v_email,v_delivery,coalesce(p_delivery->>'recipient_name',v_name),coalesce(p_delivery->>'recipient_phone',v_phone),
    p_delivery->>'address_line1',p_delivery->>'address_line2',p_delivery->>'city',p_delivery->>'state',p_delivery->>'landmark',p_delivery->>'notes',p_customer->>'note',
    v_method.id,v_method.method_type,v_method.label,v_method.instructions,v_payment_config,v_method.allow_unpaid_fulfillment,
    now()+make_interval(mins=>greatest(coalesce(v_expiry,60),1)),v_actor,p_idempotency_key,
    encode(extensions.digest(v_token,'sha256'),'hex'),now()+interval '7 days'
  );

  insert into public.order_payments(vendor_id,storefront_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo)
  values(v_vendor_id,p_storefront_id,v_order_id,v_method.method_type,v_method.label,v_method.instructions,v_total);

  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,new_status,actor_type,actor_user_id)
  values
    (v_vendor_id,p_storefront_id,v_order_id,'order','pending',case when v_actor is null then 'customer' else 'vendor' end,v_actor),
    (v_vendor_id,p_storefront_id,v_order_id,'payment','unpaid',case when v_actor is null then 'customer' else 'vendor' end,v_actor);

  for v_line in select value from jsonb_array_elements(p_lines) loop
    select * into v_product from public.products
    where id=(v_line->>'product_id')::uuid and vendor_id=v_vendor_id and storefront_id=p_storefront_id;
    select * into v_variant from public.product_variants
    where id=(v_line->>'variant_id')::uuid and vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id;
    v_quantity := (v_line->>'quantity')::integer;
    v_unit := coalesce(v_variant.sale_price_kobo,v_variant.price_kobo);

    select coalesce(jsonb_agg(jsonb_build_object('option',pa.name,'value',pav.value,'color_hex',pav.color_hex) order by po.position,pov.position),'[]'::jsonb)
    into v_options
    from public.product_variant_option_values pvov
    join public.product_options po on po.id=pvov.product_option_id and po.vendor_id=pvov.vendor_id and po.storefront_id=pvov.storefront_id
    join public.product_attributes pa on pa.id=po.attribute_id and pa.vendor_id=po.vendor_id and pa.storefront_id=po.storefront_id
    join public.product_attribute_values pav on pav.id=pvov.attribute_value_id and pav.vendor_id=pvov.vendor_id and pav.storefront_id=pvov.storefront_id
    join public.product_option_values pov on pov.product_option_id=po.id and pov.attribute_value_id=pav.id and pov.vendor_id=po.vendor_id and pov.storefront_id=po.storefront_id
    where pvov.variant_id=v_variant.id and pvov.vendor_id=v_vendor_id and pvov.storefront_id=p_storefront_id;

    select coalesce(
      (select r2_key from public.product_images
       where vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id and variant_id=v_variant.id and deleted_at is null
       order by is_primary desc,position limit 1),
      (select r2_key from public.product_images
       where vendor_id=v_vendor_id and storefront_id=p_storefront_id and product_id=v_product.id and variant_id is null and deleted_at is null
       order by is_primary desc,position limit 1)
    ) into v_image;

    select * into v_inv from public.inventory_items
    where vendor_id=v_vendor_id and storefront_id=p_storefront_id and variant_id=v_variant.id
    for update;

    v_state := 'none';
    if found and v_inv.track_inventory then
      if v_inv.quantity_on_hand - v_inv.quantity_reserved < v_quantity then
        raise exception 'Insufficient stock for %',v_product.name using errcode='23514';
      end if;
      update public.inventory_items set quantity_reserved=quantity_reserved+v_quantity where id=v_inv.id returning * into v_inv;
      v_state := 'reserved';
    end if;

    v_item_id := gen_random_uuid();
    insert into public.order_items(
      id,vendor_id,storefront_id,order_id,product_id,variant_id,product_type_snapshot,product_name_snapshot,
      product_slug_snapshot,variant_name_snapshot,sku_snapshot,option_values_snapshot,image_object_key_snapshot,
      regular_price_kobo,sale_price_kobo,unit_price_kobo,quantity,weight_grams_snapshot,length_cm_snapshot,
      width_cm_snapshot,height_cm_snapshot,track_inventory_snapshot,inventory_state
    ) values (
      v_item_id,v_vendor_id,p_storefront_id,v_order_id,v_product.id,v_variant.id,v_product.product_type,v_product.name,
      v_product.slug,v_variant.name,v_variant.sku,v_options,v_image,v_variant.price_kobo,v_variant.sale_price_kobo,
      v_unit,v_quantity,v_variant.weight_grams,v_variant.length_cm,v_variant.width_cm,v_variant.height_cm,
      coalesce(v_inv.track_inventory,false),v_state
    );

    if v_state = 'reserved' then
      insert into public.inventory_movements(
        vendor_id,storefront_id,variant_id,order_id,order_item_id,movement_type,reserved_delta,
        on_hand_after,reserved_after,idempotency_key,actor_type,actor_user_id
      ) values (
        v_vendor_id,p_storefront_id,v_variant.id,v_order_id,v_item_id,'reservation',v_quantity,
        v_inv.quantity_on_hand,v_inv.quantity_reserved,'reserve:'||v_item_id,
        case when v_actor is null then 'system' else 'vendor' end,v_actor
      );
    end if;
  end loop;

  update public.order_number_counters set next_invoice_number=next_invoice_number+1 where vendor_id=v_vendor_id returning * into v_counter;
  v_invoice_no := coalesce(v_settings.invoice_number_prefix,'INV') || '-' || lpad((v_counter.next_invoice_number-1)::text,6,'0');
  insert into public.invoices(vendor_id,storefront_id,order_id,invoice_number,access_token_hash)
  values(v_vendor_id,p_storefront_id,v_order_id,v_invoice_no,encode(extensions.digest(v_invoice_token,'sha256'),'hex'));

  return jsonb_build_object(
    'order_id',v_order_id,
    'order_number',v_order_no,
    'order_status','pending',
    'payment_status','unpaid',
    'total_kobo',v_total,
    'order_access_token',v_token,
    'invoice_access_token',v_invoice_token
  );
end;
$$;

create or replace function public.create_public_storefront_order(
  p_storefront_id uuid,
  p_customer jsonb,
  p_delivery jsonb,
  p_payment_method_id uuid,
  p_lines jsonb,
  p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_vendor_id uuid;
begin
  if auth.uid() is not null then
    raise exception 'Public checkout must use the service boundary' using errcode = '42501';
  end if;
  select s.vendor_id into v_vendor_id
  from public.storefronts s
  join public.vendors v on v.id = s.vendor_id
  where s.id = p_storefront_id
    and s.status = 'published'
    and s.deleted_at is null
    and v.status = 'active';
  if v_vendor_id is null then
    raise exception 'Published storefront unavailable' using errcode = '42501';
  end if;
  return public.create_vendor_order(p_storefront_id,'storefront',p_customer,p_delivery,p_payment_method_id,p_lines,p_idempotency_key,v_vendor_id);
end;
$$;

create or replace function public.save_vendor_payment_method(
  p_vendor_id uuid,p_storefront_id uuid,p_method_id uuid,p_method_type text,p_label text,p_instructions text,
  p_public_config jsonb,p_is_active boolean,p_allow_unpaid boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_row public.vendor_payment_methods%rowtype;
  v_label text;
  v_instructions text;
  v_config jsonb := '{}'::jsonb;
  v_bank text;
  v_account text;
  v_number text;
begin
  if auth.uid() is null
     or p_storefront_id is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'payment_methods:manage') then
    raise exception 'Payment method permission denied' using errcode='42501';
  end if;
  if p_method_type not in ('bank_transfer','cash_on_delivery','custom_instructions') then
    raise exception 'Invalid payment method type' using errcode='22023';
  end if;
  v_label := nullif(btrim(coalesce(p_label,'')),'');
  if v_label is null then
    v_label := case p_method_type when 'bank_transfer' then 'Bank transfer' when 'cash_on_delivery' then 'Cash on delivery' else 'Other payment method' end;
  end if;
  if char_length(v_label)>80 then raise exception 'Payment method label must be 80 characters or fewer' using errcode='22023'; end if;
  if p_allow_unpaid and p_method_type<>'cash_on_delivery' then raise exception 'Only Cash on delivery can allow unpaid fulfilment' using errcode='22023'; end if;
  v_instructions := nullif(btrim(coalesce(p_instructions,'')),'');
  if p_method_type='cash_on_delivery' and v_instructions is null then v_instructions:='Pay in cash when your order is delivered.'; end if;
  if p_method_type='custom_instructions' and v_instructions is null then v_instructions:='Follow the payment instructions provided by the Vendor.'; end if;
  if char_length(coalesce(v_instructions,''))>2000 then raise exception 'Payment instructions must be 2000 characters or fewer' using errcode='22023'; end if;
  if p_method_type='bank_transfer' then
    if jsonb_typeof(coalesce(p_public_config,'{}'::jsonb)) is distinct from 'object' then raise exception 'Bank details are required' using errcode='22023'; end if;
    v_bank:=btrim(coalesce(p_public_config->>'bank_name',''));
    v_account:=btrim(coalesce(p_public_config->>'account_name',''));
    v_number:=regexp_replace(coalesce(p_public_config->>'account_number',''),'[ -]','','g');
    if char_length(v_bank) not between 2 and 100 or char_length(v_account) not between 2 and 100 or v_number !~ '^[0-9]{10}$' then
      raise exception 'Enter a bank name, account name, and valid 10-digit account number' using errcode='22023';
    end if;
    v_config:=jsonb_build_object('bank_name',v_bank,'account_name',v_account,'account_number',v_number);
  end if;
  if p_method_id is null then
    insert into public.vendor_payment_methods(vendor_id,storefront_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment)
    values(p_vendor_id,p_storefront_id,p_method_type,v_label,v_instructions,v_config,p_is_active,coalesce(p_allow_unpaid,false)) returning * into v_row;
  else
    update public.vendor_payment_methods
    set method_type=p_method_type,label=v_label,instructions=v_instructions,public_config=v_config,
        is_active=p_is_active,allow_unpaid_fulfillment=coalesce(p_allow_unpaid,false),updated_at=now()
    where id=p_method_id and vendor_id=p_vendor_id and storefront_id=p_storefront_id
    returning * into v_row;
  end if;
  if v_row.id is null then raise exception 'Payment method not found' using errcode='P0002'; end if;
  return jsonb_build_object('id',v_row.id,'vendor_id',v_row.vendor_id,'storefront_id',v_row.storefront_id,'method_type',v_row.method_type,
    'label',v_row.label,'instructions',v_row.instructions,'public_config',v_row.public_config,
    'is_active',v_row.is_active,'allow_unpaid_fulfillment',v_row.allow_unpaid_fulfillment);
end;
$$;

create or replace function public.confirm_order_payment(
  p_storefront_id uuid,p_order_id uuid,p_reference text default null,p_note text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_actor uuid := auth.uid();
  v_receipt_token text;
  v_receipt_no text;
  v_counter public.order_number_counters%rowtype;
  v_previous text;
begin
  if char_length(coalesce(p_reference,''))>120 or char_length(coalesce(p_note,''))>500 then
    raise exception 'Payment confirmation details are too long' using errcode='22023';
  end if;
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found
     or v_actor is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'payments:confirm') then
    raise exception 'Order not found or payment permission denied' using errcode='P0002';
  end if;
  select * into v_payment from public.order_payments
  where order_id=p_order_id and storefront_id=p_storefront_id and is_current for update;
  if not found then raise exception 'Current payment attempt not found' using errcode='P0002'; end if;
  if v_payment.status='confirmed' then
    return jsonb_build_object('order_id',v_order.id,'order_status',v_order.order_status,'payment_status','paid','idempotent',true);
  end if;
  if v_payment.status not in ('pending','awaiting_confirmation') or v_order.payment_status='paid' or v_order.order_status='cancelled' then
    raise exception 'Payment attempt cannot be confirmed' using errcode='55000';
  end if;
  v_previous:=v_order.payment_status;
  perform app_private.apply_order_stock(v_order.id,'deduct',v_actor,p_note);
  update public.order_payments
  set status='confirmed',reference=nullif(btrim(p_reference),''),confirmed_by_user_id=v_actor,confirmed_at=now(),updated_at=now()
  where id=v_payment.id and storefront_id=p_storefront_id;
  update public.orders set payment_status='paid',amount_paid_kobo=total_kobo,paid_at=now(),reservation_expires_at=null where id=v_order.id returning * into v_order;
  update public.invoices set status='paid' where order_id=v_order.id and vendor_id=v_order.vendor_id and storefront_id=p_storefront_id;
  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
  values(v_order.vendor_id,p_storefront_id,v_order.id,'payment',v_previous,'paid','vendor',v_actor,nullif(btrim(p_note),''));
  insert into public.order_payment_events(vendor_id,storefront_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id,reference,note)
  values(v_order.vendor_id,p_storefront_id,v_order.id,v_payment.id,v_payment.status,'confirmed','vendor',v_actor,nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  v_receipt_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.order_number_counters(vendor_id) values(v_order.vendor_id) on conflict do nothing;
  update public.order_number_counters set next_receipt_number=next_receipt_number+1 where vendor_id=v_order.vendor_id returning * into v_counter;
  select coalesce(receipt_number_prefix,'RCP') into v_receipt_no from public.vendor_settings where vendor_id=v_order.vendor_id;
  v_receipt_no:=coalesce(v_receipt_no,'RCP')||'-'||lpad((v_counter.next_receipt_number-1)::text,6,'0');
  insert into public.receipts(vendor_id,storefront_id,order_id,receipt_number,amount_paid_kobo,access_token_hash)
  values(v_order.vendor_id,p_storefront_id,v_order.id,v_receipt_no,v_order.total_kobo,encode(extensions.digest(v_receipt_token,'sha256'),'hex'));
  return jsonb_build_object('order_id',v_order.id,'order_status',v_order.order_status,'payment_status','paid','receipt_access_token',v_receipt_token,'idempotent',false);
end;
$$;

create or replace function public.transition_order_status(
  p_storefront_id uuid,p_order_id uuid,p_action text,p_reason text default null,p_unpaid_override boolean default false
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_actor uuid := auth.uid();
  v_reason text := nullif(btrim(coalesce(p_reason,'')),'');
  v_previous text;
  v_gate boolean;
  v_override boolean := false;
begin
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found
     or v_actor is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'orders:manage') then
    raise exception 'Order not found or permission denied' using errcode='P0002';
  end if;
  if v_reason is not null and char_length(v_reason)>500 then
    raise exception 'Order status reason must be 500 characters or fewer' using errcode='22023';
  end if;
  v_previous := v_order.order_status;
  v_gate := v_order.payment_status='paid' or v_order.allow_unpaid_fulfillment;

  if p_action='start_processing' then
    if v_order.order_status<>'pending' then raise exception 'Only pending Orders can start processing' using errcode='55000'; end if;
    if not v_gate then
      if p_unpaid_override
         and app_private.has_vendor_permission(v_order.vendor_id,'orders:fulfill_unpaid')
         and v_reason is not null then
        v_override := true;
      else
        raise exception 'Confirm payment before accepting this order' using errcode='42501';
      end if;
    end if;
    update public.orders
    set order_status='processing',confirmed_at=coalesce(confirmed_at,now()),reservation_expires_at=null
    where id=v_order.id returning * into v_order;
  elsif p_action='put_on_hold' then
    if v_order.order_status not in ('pending','processing') then raise exception 'Only pending or processing Orders can be put on hold' using errcode='55000'; end if;
    if v_reason is null then raise exception 'A hold reason is required' using errcode='22023'; end if;
    update public.orders
    set order_status='on_hold',reservation_expires_at=null
    where id=v_order.id returning * into v_order;
  elsif p_action='resume_processing' then
    if v_order.order_status<>'on_hold' then raise exception 'Only on-hold Orders can resume processing' using errcode='55000'; end if;
    if v_order.confirmed_at is null and not v_gate then
      if p_unpaid_override
         and app_private.has_vendor_permission(v_order.vendor_id,'orders:fulfill_unpaid')
         and v_reason is not null then
        v_override := true;
      else
        raise exception 'Confirm payment before processing this order' using errcode='42501';
      end if;
    end if;
    update public.orders
    set order_status='processing',confirmed_at=coalesce(confirmed_at,now()),reservation_expires_at=null
    where id=v_order.id returning * into v_order;
  elsif p_action='complete' then
    if v_order.order_status<>'processing' then raise exception 'Only processing Orders can be completed' using errcode='55000'; end if;
    if not v_gate then raise exception 'Confirm payment before completing this order' using errcode='42501'; end if;
    update public.orders
    set order_status='completed',completed_at=now(),reservation_expires_at=null
    where id=v_order.id returning * into v_order;
  else
    raise exception 'Invalid Order status action' using errcode='22023';
  end if;

  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
  values(v_order.vendor_id,p_storefront_id,v_order.id,'order',v_previous,v_order.order_status,'vendor',v_actor,v_reason);
  return jsonb_build_object('order_id',v_order.id,'order_status',v_order.order_status,'payment_status',v_order.payment_status,'unpaid_override',v_override);
end;
$$;

create or replace function public.cancel_order(p_storefront_id uuid,p_order_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_actor uuid := auth.uid();
  v_previous text;
  v_payment_previous text;
  v_reason text := btrim(coalesce(p_reason,''));
  v_actor_type text;
begin
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found then raise exception 'Order not found' using errcode='P0002'; end if;
  if v_actor is not null then
    if not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
       or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'orders:manage') then
      raise exception 'Order not found or permission denied' using errcode='P0002';
    end if;
  end if;
  if v_order.order_status not in ('pending','processing','on_hold') then
    raise exception 'Orders cannot be cancelled after completion or cancellation' using errcode='55000';
  end if;
  if v_order.shipped_at is not null then
    raise exception 'Orders cannot be cancelled after dispatch' using errcode='55000';
  end if;
  if v_reason is null or char_length(v_reason)>500 then
    raise exception 'A cancellation reason is required' using errcode='22023';
  end if;

  v_previous := v_order.order_status;
  v_payment_previous := v_order.payment_status;
  v_actor_type := case when v_actor is null then 'system' else 'vendor' end;

  if v_order.payment_status='paid' then
    perform app_private.apply_order_stock(v_order.id,'cancel_restore',v_actor,v_reason);
  else
    perform app_private.apply_order_stock(v_order.id,'release',v_actor,v_reason);
  end if;

  update public.order_payments
  set status='cancelled',is_current=false,updated_at=now()
  where order_id=v_order.id and storefront_id=p_storefront_id and is_current and status in ('pending','awaiting_confirmation');

  if v_order.payment_status='pending_confirmation' then
    update public.orders set payment_status='unpaid' where id=v_order.id and storefront_id=p_storefront_id;
    insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,p_storefront_id,v_order.id,'payment','pending_confirmation','unpaid',v_actor_type,v_actor,v_reason);
  end if;

  update public.orders
  set order_status='cancelled',cancelled_at=now(),cancelled_reason=v_reason,reservation_expires_at=null
  where id=v_order.id and storefront_id=p_storefront_id returning * into v_order;

  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
  values(v_order.vendor_id,p_storefront_id,v_order.id,'order',v_previous,'cancelled',v_actor_type,v_actor,v_reason);

  return jsonb_build_object('order_id',v_order.id,'order_status','cancelled','payment_status',v_order.payment_status);
end;
$$;

create or replace function public.replace_order_payment_attempt(p_storefront_id uuid,p_order_id uuid,p_payment_method_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_old public.order_payments%rowtype;
  v_method public.vendor_payment_methods%rowtype;
  v_actor uuid := auth.uid();
  v_new uuid;
  v_config jsonb := '{}'::jsonb;
begin
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found
     or v_actor is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'orders:manage') then
    raise exception 'Order not found or permission denied' using errcode='P0002';
  end if;
  if v_order.order_status<>'pending' or v_order.payment_status not in ('unpaid','pending_confirmation') then
    raise exception 'Payment method is frozen for this Order' using errcode='55000';
  end if;
  select * into v_old from public.order_payments where order_id=p_order_id and storefront_id=p_storefront_id and is_current for update;
  if not found or v_old.status='confirmed' then raise exception 'Current payment attempt cannot be replaced' using errcode='55000'; end if;
  select * into v_method from public.vendor_payment_methods
  where id=p_payment_method_id and vendor_id=v_order.vendor_id and storefront_id=p_storefront_id and is_active for share;
  if not found then raise exception 'Payment method unavailable' using errcode='P0002'; end if;
  if v_method.method_type='bank_transfer' then
    v_config:=jsonb_build_object('bank_name',coalesce(v_method.public_config->>'bank_name',''),
      'account_name',coalesce(v_method.public_config->>'account_name',''),
      'account_number',coalesce(v_method.public_config->>'account_number',''));
  end if;
  update public.order_payments set is_current=false,status='cancelled',updated_at=now() where id=v_old.id and storefront_id=p_storefront_id;
  insert into public.order_payments(vendor_id,storefront_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo)
  values(v_order.vendor_id,p_storefront_id,v_order.id,v_method.method_type,v_method.label,v_method.instructions,v_order.total_kobo)
  returning id into v_new;
  update public.orders
  set selected_payment_method_id=v_method.id,payment_method_type_snapshot=v_method.method_type,
      payment_method_label_snapshot=v_method.label,payment_instructions_snapshot=v_method.instructions,
      payment_public_config_snapshot=v_config,allow_unpaid_fulfillment=v_method.allow_unpaid_fulfillment,payment_status='unpaid'
  where id=v_order.id and storefront_id=p_storefront_id;
  insert into public.order_payment_events(vendor_id,storefront_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id)
  values(v_order.vendor_id,p_storefront_id,v_order.id,v_old.id,v_old.status,'cancelled','vendor',v_actor),
    (v_order.vendor_id,p_storefront_id,v_order.id,v_new,null,'pending','vendor',v_actor);
  if v_order.payment_status='pending_confirmation' then
    insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,p_storefront_id,v_order.id,'payment','pending_confirmation','unpaid','vendor',v_actor,'Payment method replaced');
  end if;
  return jsonb_build_object('order_id',v_order.id,'payment_status','unpaid','order_payment_id',v_new);
end;
$$;

create or replace function public.restore_returned_order_stock(
  p_storefront_id uuid,p_order_id uuid,p_order_item_id uuid,p_reason text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_item public.order_items%rowtype;
  v_actor uuid := auth.uid();
begin
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found
     or v_actor is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'orders:manage') then
    raise exception 'Order not found or permission denied' using errcode='P0002';
  end if;
  if v_order.order_status<>'completed' or v_order.payment_status<>'paid' then
    raise exception 'Only paid completed Orders can have returned stock restored' using errcode='55000';
  end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason)>500 then
    raise exception 'A return confirmation reason is required' using errcode='22023';
  end if;
  select * into v_item from public.order_items
  where id=p_order_item_id and order_id=p_order_id and vendor_id=v_order.vendor_id and storefront_id=p_storefront_id
  for update;
  if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
  if v_item.inventory_state='restored' then
    return jsonb_build_object('order_id',p_order_id,'order_item_id',p_order_item_id,'restored',true,'idempotent',true);
  end if;
  if v_item.inventory_state<>'deducted' then
    raise exception 'This item has no deducted stock to restore' using errcode='55000';
  end if;
  perform app_private.apply_order_item_stock(p_order_id,'return_restore',v_actor,btrim(p_reason),v_item.id);
  return jsonb_build_object('order_id',p_order_id,'order_item_id',p_order_item_id,'restored',true,'idempotent',false);
end;
$$;

create or replace function public.expire_vendor_order_reservations(
  p_vendor_id uuid,p_storefront_id uuid,p_limit integer default 100
) returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_actor uuid := auth.uid();
  v_count integer := 0;
begin
  if p_storefront_id is null then raise exception 'Storefront is required' using errcode='22023'; end if;
  if v_actor is not null then
    if not exists(select 1 from public.storefronts s where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null)
       or not app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'orders:manage') then
      raise exception 'Order permission denied' using errcode='42501';
    end if;
  end if;
  if p_limit not between 1 and 500 then raise exception 'Invalid expiry batch size' using errcode='22023'; end if;
  for v_order in
    select * from public.orders
    where vendor_id=p_vendor_id and storefront_id=p_storefront_id
      and order_status='pending' and payment_status<>'paid'
      and reservation_expires_at is not null and reservation_expires_at<=now()
    order by reservation_expires_at,id
    limit p_limit
    for update skip locked
  loop
    perform public.cancel_order(p_storefront_id,v_order.id,'reservation_expired');
    v_count:=v_count+1;
  end loop;
  return v_count;
end;
$$;

create or replace function public.manage_order_access_token(
  p_storefront_id uuid,p_order_id uuid,p_action text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_actor uuid := auth.uid();
  v_token text;
begin
  if p_action not in ('rotate','revoke') then raise exception 'Invalid token action' using errcode='22023'; end if;
  select * into v_order from public.orders where id=p_order_id and storefront_id=p_storefront_id for update;
  if not found
     or v_actor is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=v_order.vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(v_order.vendor_id,p_storefront_id,'documents:manage') then
    raise exception 'Order not found or permission denied' using errcode='P0002';
  end if;
  if p_action='rotate' then v_token:=encode(extensions.gen_random_bytes(32),'hex'); end if;
  update public.orders
  set order_access_token_hash=case when p_action='rotate' then encode(extensions.digest(v_token,'sha256'),'hex') else order_access_token_hash end,
      order_access_token_expires_at=case when p_action='rotate' then now()+interval '7 days' else order_access_token_expires_at end,
      order_access_token_revoked_at=case when p_action='revoke' then now() else null end,
      order_access_token_rotated_at=case when p_action='rotate' then now() else order_access_token_rotated_at end
  where id=p_order_id and storefront_id=p_storefront_id;
  return jsonb_build_object('action',p_action,'access_token',v_token);
end;
$$;

create or replace function public.create_manual_order_with_payment(
  p_vendor_id uuid,p_storefront_id uuid,p_customer jsonb,p_delivery jsonb,p_payment_method_id uuid,
  p_lines jsonb,p_reference text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_result jsonb;
  v_payment jsonb;
begin
  if auth.uid() is null
     or not exists(select 1 from public.storefronts s where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null)
     or not app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'payments:confirm') then
    raise exception 'Payment permission required' using errcode='42501';
  end if;
  v_result := public.create_vendor_order(p_storefront_id,'manual',p_customer,p_delivery,p_payment_method_id,p_lines,p_idempotency_key,p_vendor_id);
  v_payment := public.confirm_order_payment(p_storefront_id,(v_result->>'order_id')::uuid,p_reference,'Immediate vendor-recorded payment');
  return v_result || v_payment;
end;
$$;

create or replace function public.submit_order_payment_details(
  p_access_token text,p_reference text,p_note text,p_client_ip text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_payment public.order_payments%rowtype;
  v_token_hash text;
  v_client_hash text;
  v_window timestamptz;
  v_count integer;
begin
  if p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$'
     or char_length(coalesce(p_reference,'')) not between 1 and 120
     or char_length(coalesce(p_note,''))>500
     or char_length(coalesce(p_client_ip,''))>64 then
    raise exception 'Invalid payment submission' using errcode='22023';
  end if;
  v_token_hash:=encode(extensions.digest(p_access_token,'sha256'),'hex');
  v_client_hash:=encode(extensions.digest(coalesce(p_client_ip,''),'sha256'),'hex');
  v_window:=to_timestamp(floor(extract(epoch from now())/600)*600);
  insert into public.order_payment_submission_limits(token_hash,client_hash,window_start)
  values(v_token_hash,v_client_hash,v_window)
  on conflict(token_hash,client_hash,window_start) do update
    set attempt_count=public.order_payment_submission_limits.attempt_count+1
    where public.order_payment_submission_limits.attempt_count<8
  returning attempt_count into v_count;
  delete from public.order_payment_submission_limits where window_start<now()-interval '1 day';
  if v_count is null then return jsonb_build_object('submitted',false,'rate_limited',true); end if;
  select * into v_order from public.orders
  where order_access_token_hash=v_token_hash
    and order_access_token_revoked_at is null
    and order_access_token_expires_at>now()
  for update;
  if not found or v_order.order_status='cancelled' then
    raise exception 'Order access expired or invalid' using errcode='P0002';
  end if;
  select * into v_payment from public.order_payments
  where order_id=v_order.id and storefront_id=v_order.storefront_id and is_current for update;
  if not found
     or v_payment.status not in ('pending','awaiting_confirmation')
     or v_payment.method_type not in ('bank_transfer','custom_instructions') then
    raise exception 'Payment submission is unavailable' using errcode='55000';
  end if;
  if v_payment.status='awaiting_confirmation' then
    update public.order_payments set reference=nullif(btrim(p_reference),''),updated_at=now() where id=v_payment.id;
    return jsonb_build_object('submitted',true,'already_pending',true);
  end if;
  update public.order_payments
  set status='awaiting_confirmation',reference=nullif(btrim(p_reference),''),updated_at=now() where id=v_payment.id;
  update public.orders set payment_status='pending_confirmation' where id=v_order.id and payment_status='unpaid';
  insert into public.order_payment_events(vendor_id,storefront_id,order_id,order_payment_id,previous_status,new_status,actor_type,reference,note)
  values(v_order.vendor_id,v_order.storefront_id,v_order.id,v_payment.id,v_payment.status,'awaiting_confirmation','customer',nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  insert into public.order_status_history(vendor_id,storefront_id,order_id,status_kind,previous_status,new_status,actor_type)
  values(v_order.vendor_id,v_order.storefront_id,v_order.id,'payment',v_order.payment_status,'pending_confirmation','customer');
  return jsonb_build_object('submitted',true,'already_pending',false);
end;
$$;

create or replace function public.get_public_order(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'order_number',o.order_number,
    'order_status',o.order_status,
    'payment_status',o.payment_status,
    'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,
    'shipping_fee_kobo',o.shipping_fee_kobo,
    'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,
    'delivery_method',o.delivery_method,
    'delivery_address_line1',o.delivery_address_line1,
    'delivery_city',o.delivery_city,
    'delivery_state',o.delivery_state,
    'payment_method_label',o.payment_method_label_snapshot,
    'payment_instructions',o.payment_instructions_snapshot,
    'payment_public_config',o.payment_public_config_snapshot,
    'placed_at',o.placed_at,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,
        'options',oi.option_values_snapshot,'quantity',oi.quantity,
        'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo
      ) order by oi.id)
      from public.order_items oi
      where oi.vendor_id=o.vendor_id and oi.storefront_id=o.storefront_id and oi.order_id=o.id
    ),'[]'::jsonb)
  )
  from public.orders o
  join public.vendor_payment_methods pm
    on pm.vendor_id=o.vendor_id and pm.storefront_id=o.storefront_id and pm.id=o.selected_payment_method_id
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null
    and o.order_access_token_expires_at>now()
$$;

create or replace function public.get_public_invoice(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'invoice_number',i.invoice_number,'status',i.status,'order_number',o.order_number,'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'discount_kobo',o.discount_kobo,'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,'vendor_name',i.vendor_name_snapshot,'vendor_phone',i.vendor_phone_snapshot,
    'due_at',i.due_at,'terms',i.terms_snapshot,'created_at',i.created_at,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,
        'options',oi.option_values_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo
      ) order by oi.id)
      from public.order_items oi
      where oi.vendor_id=o.vendor_id and oi.storefront_id=o.storefront_id and oi.order_id=o.id
    ),'[]'::jsonb)
  )
  from public.invoices i
  join public.orders o on o.id=i.order_id and o.vendor_id=i.vendor_id and o.storefront_id=i.storefront_id
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where i.access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and i.token_revoked_at is null and (i.token_expires_at is null or i.token_expires_at>now())
$$;

create or replace function public.get_public_receipt(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'receipt_number',r.receipt_number,'amount_paid_kobo',r.amount_paid_kobo,'order_number',o.order_number,
    'currency',o.currency,'customer_name',o.customer_name_snapshot,'created_at',r.created_at
  )
  from public.receipts r
  join public.orders o on o.id=r.order_id and o.vendor_id=r.vendor_id and o.storefront_id=r.storefront_id
  join public.storefronts s on s.vendor_id=o.vendor_id and s.id=o.storefront_id
  where r.access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and r.token_revoked_at is null and (r.token_expires_at is null or r.token_expires_at>now())
$$;

create or replace function app_private.snapshot_invoice_details()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_vendor public.vendors%rowtype;
  v_profile public.vendor_profiles%rowtype;
  v_storefront public.storefronts%rowtype;
  v_sf_settings public.storefront_settings%rowtype;
begin
  select * into v_order from public.orders
  where id=new.order_id and vendor_id=new.vendor_id and storefront_id=new.storefront_id;
  if not found then raise exception 'Invoice Order Storefront mismatch' using errcode='23514'; end if;
  select * into v_vendor from public.vendors where id=new.vendor_id;
  select * into v_profile from public.vendor_profiles where vendor_id=new.vendor_id;
  select * into v_storefront from public.storefronts where vendor_id=new.vendor_id and id=new.storefront_id;
  select * into v_sf_settings from public.storefront_settings where vendor_id=new.vendor_id and storefront_id=new.storefront_id;
  if v_storefront.id is null or v_sf_settings.storefront_id is null then
    raise exception 'Storefront settings unavailable for invoice' using errcode='23503';
  end if;
  new.due_at := now()+make_interval(days=>greatest(coalesce(v_sf_settings.invoice_due_days,7),0));
  new.terms_snapshot := v_sf_settings.invoice_terms;
  new.vendor_name_snapshot := v_vendor.business_name;
  new.vendor_phone_snapshot := coalesce(
    nullif(btrim(v_storefront.whatsapp_number),''),
    nullif(btrim(v_storefront.contact_phone),''),
    nullif(btrim(v_profile.whatsapp_number),''),
    nullif(btrim(v_profile.contact_phone),'')
  );
  return new;
end;
$$;

create or replace function app_private.serialize_vendor_order_creation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('zuta-order-create:'||new.vendor_id::text||':'||new.storefront_id::text,0)
  );
  return new;
end;
$$;

drop trigger if exists orders_order_status_guard on public.orders;
create trigger orders_order_status_guard before insert or update or delete on public.orders
for each row execute function app_private.guard_order_status_transition();

drop trigger if exists orders_order_financial_scope on public.orders;
create trigger orders_order_financial_scope before insert or update on public.orders
for each row execute function app_private.guard_order_financial_scope();

do $$
declare
  v_table text;
begin
  foreach v_table in array array[
    'orders','order_items','order_status_history','order_payments','order_payment_events','invoices','receipts','vendor_payment_methods'
  ] loop
    execute format('drop trigger if exists %I on public.%I',v_table||'_storefront_ownership_guard',v_table);
    execute format('create trigger %I before update on public.%I for each row execute function app_private.guard_storefront_order_ownership()',v_table||'_storefront_ownership_guard',v_table);
  end loop;

  foreach v_table in array array[
    'order_items','order_status_history','order_payments','order_payment_events','invoices','receipts'
  ] loop
    execute format('drop trigger if exists %I on public.%I',v_table||'_order_financial_scope',v_table);
    execute format('create trigger %I before insert or update on public.%I for each row execute function app_private.guard_order_financial_scope()',v_table||'_order_financial_scope',v_table);
  end loop;
end $$;

create or replace view public.storefront_payment_methods_public as
select pm.id,pm.vendor_id,pm.method_type,pm.label,pm.instructions,
  case when pm.method_type='bank_transfer' then jsonb_build_object(
    'bank_name',pm.public_config->>'bank_name','account_name',pm.public_config->>'account_name',
    'account_number',pm.public_config->>'account_number') else '{}'::jsonb end as public_config,
  pm.storefront_id
from public.vendor_payment_methods pm
join public.storefronts s on s.vendor_id=pm.vendor_id and s.id=pm.storefront_id
join public.vendors v on v.id=pm.vendor_id and v.status='active'
where pm.is_active and s.status='published' and s.deleted_at is null;

revoke all on function public.get_public_order(text),public.get_public_invoice(text),public.get_public_receipt(text) from public,anon,authenticated,service_role;
grant execute on function public.get_public_order(text),public.get_public_invoice(text),public.get_public_receipt(text) to anon,authenticated,service_role;

revoke all on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text,uuid) to authenticated;

revoke all on function public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text) from public,anon,authenticated,service_role;
grant execute on function public.create_public_storefront_order(uuid,jsonb,jsonb,uuid,jsonb,text) to service_role;

revoke all on function public.save_vendor_payment_method(uuid,uuid,uuid,text,text,text,jsonb,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.save_vendor_payment_method(uuid,uuid,uuid,text,text,text,jsonb,boolean,boolean) to authenticated;

revoke all on function public.confirm_order_payment(uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.confirm_order_payment(uuid,uuid,text,text) to authenticated;

revoke all on function public.transition_order_status(uuid,uuid,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.transition_order_status(uuid,uuid,text,text,boolean) to authenticated;

revoke all on function public.cancel_order(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.cancel_order(uuid,uuid,text) to authenticated,service_role;

revoke all on function public.replace_order_payment_attempt(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.replace_order_payment_attempt(uuid,uuid,uuid) to authenticated;

revoke all on function public.restore_returned_order_stock(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.restore_returned_order_stock(uuid,uuid,uuid,text) to authenticated;

revoke all on function public.expire_vendor_order_reservations(uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.expire_vendor_order_reservations(uuid,uuid,integer) to authenticated,service_role;

revoke all on function public.manage_order_access_token(uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.manage_order_access_token(uuid,uuid,text) to authenticated;

revoke all on function public.create_manual_order_with_payment(uuid,uuid,jsonb,jsonb,uuid,jsonb,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_manual_order_with_payment(uuid,uuid,jsonb,jsonb,uuid,jsonb,text,text) to authenticated;

revoke all on function public.submit_order_payment_details(text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.submit_order_payment_details(text,text,text,text) to service_role;

revoke all on function app_private.guard_storefront_order_ownership(),app_private.guard_order_financial_scope(),app_private.guard_order_status_transition() from public,anon,authenticated,service_role;
revoke all on function app_private.enforce_storefront_access() from public,anon,authenticated,service_role;
revoke all on function app_private.has_storefront_access(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function app_private.has_storefront_access(uuid,uuid) to authenticated;

revoke all on public.storefront_payment_methods_public from public,anon,authenticated,service_role;
grant select on public.storefront_payment_methods_public to anon,authenticated,service_role;

commit;
