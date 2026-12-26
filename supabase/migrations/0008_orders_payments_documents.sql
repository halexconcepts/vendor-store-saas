-- Orders, offline customer payments, and token-protected invoices/receipts.
-- Forward-only migration: migrations 0001-0007 are intentionally unchanged.

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  full_name text not null check (btrim(full_name) <> ''),
  phone text,
  phone_normalized text,
  email text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (vendor_id, id),
  check (phone_normalized is not null or nullif(btrim(email), '') is not null)
);
create unique index customers_vendor_phone_key
  on public.customers (vendor_id, phone_normalized)
  where phone_normalized is not null and deleted_at is null;

create table public.order_number_counters (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  next_order_number bigint not null default 1 check (next_order_number > 0),
  next_invoice_number bigint not null default 1 check (next_invoice_number > 0),
  next_receipt_number bigint not null default 1 check (next_receipt_number > 0)
);

create table public.vendor_payment_methods (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  method_type text not null check (method_type in ('bank_transfer','cash_on_delivery','custom_instructions')),
  label text not null check (char_length(btrim(label)) between 1 and 80),
  instructions text,
  public_config jsonb not null default '{}'::jsonb check (jsonb_typeof(public_config) = 'object'),
  is_active boolean not null default true,
  requires_confirmation boolean not null default true,
  allow_unpaid_fulfillment boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  check (not allow_unpaid_fulfillment or method_type = 'cash_on_delivery')
);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  customer_id uuid,
  order_number text not null,
  channel text not null check (channel in ('storefront','whatsapp','manual')),
  fulfillment_status text not null default 'pending' check (fulfillment_status in ('pending','confirmed','processing','shipped','delivered','completed','cancelled')),
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','pending_confirmation','paid')),
  currency text not null default 'NGN' check (currency = 'NGN'),
  subtotal_kobo bigint not null check (subtotal_kobo >= 0),
  shipping_fee_kobo bigint not null default 0 check (shipping_fee_kobo >= 0),
  discount_kobo bigint not null default 0 check (discount_kobo >= 0 and discount_kobo <= subtotal_kobo),
  tax_kobo bigint not null default 0 check (tax_kobo >= 0),
  total_kobo bigint not null check (total_kobo = subtotal_kobo + shipping_fee_kobo + tax_kobo - discount_kobo and total_kobo >= 0),
  amount_paid_kobo bigint not null default 0 check (amount_paid_kobo >= 0),
  customer_name_snapshot text not null,
  customer_phone_snapshot text,
  customer_email_snapshot text,
  delivery_method text not null check (delivery_method in ('delivery','pickup','digital')),
  recipient_name text,
  recipient_phone text,
  delivery_address_line1 text,
  delivery_address_line2 text,
  delivery_city text,
  delivery_state text,
  delivery_country_code text not null default 'NG',
  delivery_landmark text,
  delivery_notes text,
  customer_note text,
  vendor_note text,
  selected_payment_method_id uuid not null,
  payment_method_type_snapshot text not null check (payment_method_type_snapshot in ('bank_transfer','cash_on_delivery','custom_instructions')),
  payment_method_label_snapshot text not null,
  payment_instructions_snapshot text,
  allow_unpaid_fulfillment boolean not null default false,
  reservation_expires_at timestamptz,
  placed_at timestamptz not null default now(),
  paid_at timestamptz,
  confirmed_at timestamptz,
  shipped_at timestamptz,
  delivered_at timestamptz,
  completed_at timestamptz,
  cancelled_at timestamptz,
  cancelled_reason text,
  created_by_user_id uuid references auth.users(id) on delete set null,
  idempotency_key text,
  order_access_token_hash text,
  order_access_token_expires_at timestamptz,
  order_access_token_revoked_at timestamptz,
  order_access_token_rotated_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (vendor_id, order_number),
  foreign key (vendor_id, customer_id) references public.customers(vendor_id, id),
  foreign key (vendor_id, selected_payment_method_id) references public.vendor_payment_methods(vendor_id, id),
  check (not allow_unpaid_fulfillment or payment_method_type_snapshot = 'cash_on_delivery'),
  check (order_access_token_hash is null or order_access_token_hash ~ '^[0-9a-f]{64}$'),
  check (delivery_method <> 'delivery' or (nullif(btrim(delivery_address_line1), '') is not null and nullif(btrim(delivery_city), '') is not null and nullif(btrim(delivery_state), '') is not null))
);
create unique index orders_vendor_idempotency_key_key on public.orders(vendor_id, idempotency_key) where idempotency_key is not null;
create unique index orders_access_token_hash_key on public.orders(order_access_token_hash) where order_access_token_hash is not null;
create index orders_vendor_placed_idx on public.orders(vendor_id, placed_at desc, id desc);
create index orders_reservation_expiry_idx on public.orders(reservation_expires_at) where fulfillment_status = 'pending' and reservation_expires_at is not null;

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null,
  order_id uuid not null,
  product_id uuid not null,
  variant_id uuid not null,
  product_type_snapshot text not null check (product_type_snapshot in ('simple','variable','digital')),
  product_name_snapshot text not null,
  product_slug_snapshot text,
  variant_name_snapshot text,
  sku_snapshot text not null,
  option_values_snapshot jsonb not null default '[]'::jsonb check (jsonb_typeof(option_values_snapshot) = 'array'),
  image_object_key_snapshot text,
  regular_price_kobo bigint not null check (regular_price_kobo >= 0),
  sale_price_kobo bigint check (sale_price_kobo is null or (sale_price_kobo >= 0 and sale_price_kobo < regular_price_kobo)),
  unit_price_kobo bigint not null check (unit_price_kobo >= 0),
  quantity integer not null check (quantity > 0),
  line_total_kobo bigint generated always as (unit_price_kobo * quantity) stored,
  weight_grams_snapshot integer,
  length_cm_snapshot numeric(8,2), width_cm_snapshot numeric(8,2), height_cm_snapshot numeric(8,2),
  track_inventory_snapshot boolean not null,
  inventory_state text not null default 'none' check (inventory_state in ('none','reserved','deducted','released','restored')),
  created_at timestamptz not null default now(),
  unique (vendor_id, id), unique (vendor_id, order_id, id), unique (vendor_id, id, variant_id),
  unique (order_id, variant_id),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete cascade,
  foreign key (vendor_id, product_id, variant_id) references public.product_variants(vendor_id, product_id, id) on delete restrict
);
create index order_items_order_idx on public.order_items(vendor_id, order_id);

create table public.order_status_history (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null, order_id uuid not null,
  status_kind text not null check (status_kind in ('fulfillment','payment')),
  previous_status text, new_status text not null,
  actor_type text not null check (actor_type in ('vendor','system','customer','gateway')),
  actor_user_id uuid references auth.users(id) on delete set null,
  reason text, created_at timestamptz not null default now(),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete cascade
);
create index order_status_history_order_idx on public.order_status_history(vendor_id, order_id, created_at desc);

create table public.order_payments (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null, order_id uuid not null,
  method_type text not null check (method_type in ('bank_transfer','cash_on_delivery','custom_instructions')),
  method_label_snapshot text not null, instructions_snapshot text,
  status text not null default 'pending' check (status in ('pending','awaiting_confirmation','confirmed','failed','cancelled')),
  is_current boolean not null default true,
  amount_kobo bigint not null check (amount_kobo >= 0),
  reference text, confirmed_by_user_id uuid references auth.users(id) on delete set null,
  confirmed_at timestamptz, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete cascade,
  unique (vendor_id, id)
);
create unique index order_payments_one_current_idx on public.order_payments(order_id) where is_current;
create unique index order_payments_one_confirmed_idx on public.order_payments(order_id) where status = 'confirmed';

create table public.order_payment_events (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null, order_id uuid not null, order_payment_id uuid not null,
  previous_status text, new_status text not null, actor_type text not null check (actor_type in ('vendor','system','customer')),
  actor_user_id uuid references auth.users(id) on delete set null, reference text, note text,
  created_at timestamptz not null default now(),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete cascade,
  foreign key (vendor_id, order_payment_id) references public.order_payments(vendor_id, id) on delete cascade
);

create table public.invoices (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null, order_id uuid not null,
  invoice_number text not null, status text not null default 'unpaid' check (status in ('unpaid','paid','cancelled')),
  access_token_hash text not null check (access_token_hash ~ '^[0-9a-f]{64}$'),
  token_expires_at timestamptz, token_revoked_at timestamptz, token_rotated_at timestamptz,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (vendor_id, id), unique (vendor_id, order_id), unique (vendor_id, invoice_number), unique (access_token_hash),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete restrict
);
create table public.receipts (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null, order_id uuid not null,
  receipt_number text not null, amount_paid_kobo bigint not null check (amount_paid_kobo >= 0),
  access_token_hash text not null check (access_token_hash ~ '^[0-9a-f]{64}$'),
  token_expires_at timestamptz, token_revoked_at timestamptz, token_rotated_at timestamptz,
  created_at timestamptz not null default now(),
  unique (vendor_id, id), unique (vendor_id, order_id), unique (vendor_id, receipt_number), unique (access_token_hash),
  foreign key (vendor_id, order_id) references public.orders(vendor_id, id) on delete restrict
);

create trigger customers_set_updated_at before update on public.customers for each row execute function app_private.set_updated_at();
create trigger orders_set_updated_at before update on public.orders for each row execute function app_private.set_updated_at();
create trigger order_payments_set_updated_at before update on public.order_payments for each row execute function app_private.set_updated_at();
create trigger invoices_set_updated_at before update on public.invoices for each row execute function app_private.set_updated_at();

alter table public.customers enable row level security;
alter table public.vendor_payment_methods enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_status_history enable row level security;
alter table public.order_payments enable row level security;
alter table public.order_payment_events enable row level security;
alter table public.invoices enable row level security;
alter table public.receipts enable row level security;

create policy customers_select_vendor on public.customers for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy orders_select_vendor on public.orders for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy order_items_select_vendor on public.order_items for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy order_status_history_select_vendor on public.order_status_history for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy order_payments_select_vendor on public.order_payments for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy order_payment_events_select_vendor on public.order_payment_events for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy invoices_select_vendor on public.invoices for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy receipts_select_vendor on public.receipts for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'orders:manage'));
create policy payment_methods_select_vendor on public.vendor_payment_methods for select to authenticated using (app_private.has_vendor_permission(vendor_id, 'payment_methods:manage'));

revoke all on public.customers, public.order_number_counters, public.vendor_payment_methods, public.orders, public.order_items,
  public.order_status_history, public.order_payments, public.order_payment_events, public.invoices, public.receipts from public, anon, authenticated;
grant select on public.customers, public.orders, public.order_items, public.order_status_history, public.order_payments,
  public.order_payment_events, public.invoices, public.receipts, public.vendor_payment_methods to authenticated;
grant all on public.customers, public.order_number_counters, public.vendor_payment_methods, public.orders, public.order_items,
  public.order_status_history, public.order_payments, public.order_payment_events, public.invoices, public.receipts to service_role;

-- Direct writes are denied. Order creation and state changes must use these security-definer functions.
create or replace function public.create_vendor_order(
  p_vendor_id uuid, p_channel text, p_customer jsonb, p_delivery jsonb,
  p_payment_method_id uuid, p_lines jsonb, p_idempotency_key text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid(); v_method public.vendor_payment_methods%rowtype;
  v_customer_id uuid; v_order_id uuid := gen_random_uuid(); v_order_no text;
  v_subtotal bigint := 0; v_ship bigint := 0; v_total bigint; v_expiry_minutes integer := 60;
  v_line jsonb; v_product public.products%rowtype; v_variant public.product_variants%rowtype;
  v_inv public.inventory_items%rowtype; v_qty integer; v_unit bigint; v_state text;
  v_name text; v_phone text; v_email text; v_token text; v_invoice_token text;
  v_invoice_no text; v_item_id uuid; v_delivery text; v_counter public.order_number_counters%rowtype;
  v_options jsonb; v_image_key text; v_free_threshold bigint;
begin
  if p_channel not in ('storefront','manual','whatsapp') then raise exception 'Invalid sales channel' using errcode='22023'; end if;
  if v_actor is null then
    if p_channel<>'storefront' or not exists(select 1 from public.storefronts s join public.vendors v on v.id=s.vendor_id where s.vendor_id=p_vendor_id and s.status='published' and v.status='active') then
      raise exception 'Published storefront unavailable' using errcode='42501';
    end if;
  elsif not app_private.has_vendor_permission(p_vendor_id, 'orders:manage') then
    raise exception 'Order permission required' using errcode = '42501';
  end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 50 then
    raise exception 'Invalid order request' using errcode = '22023';
  end if;
  v_name := nullif(btrim(p_customer->>'name'), '');
  v_phone := nullif(btrim(p_customer->>'phone'), '');
  v_email := nullif(lower(btrim(p_customer->>'email')), '');
  if v_name is null or (v_phone is null and v_email is null) then
    raise exception 'Customer name and phone or email are required' using errcode = '22023';
  end if;
  select * into v_method from public.vendor_payment_methods
    where id = p_payment_method_id and vendor_id = p_vendor_id and is_active for share;
  if not found then raise exception 'Payment method unavailable' using errcode = 'P0002'; end if;
  v_delivery := coalesce(p_delivery->>'method', 'pickup');
  if v_delivery not in ('delivery','pickup','digital') then raise exception 'Invalid delivery method' using errcode = '22023'; end if;
  if v_delivery = 'delivery' and (nullif(btrim(p_delivery->>'address_line1'),'') is null or nullif(btrim(p_delivery->>'city'),'') is null or nullif(btrim(p_delivery->>'state'),'') is null) then
    raise exception 'Delivery address is incomplete' using errcode = '22023';
  end if;
  if p_idempotency_key is not null and (char_length(p_idempotency_key) < 16 or char_length(p_idempotency_key) > 128) then
    raise exception 'Invalid idempotency key' using errcode = '22023';
  end if;
  if p_idempotency_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_vendor_id::text||':'||p_idempotency_key,0));
    if exists(select 1 from public.orders where vendor_id=p_vendor_id and idempotency_key=p_idempotency_key) then
      return (select jsonb_build_object('order_id',o.id,'order_number',o.order_number,'total_kobo',o.total_kobo,'already_created',true)
        from public.orders o where o.vendor_id=p_vendor_id and o.idempotency_key=p_idempotency_key);
    end if;
  end if;

  insert into public.customers(vendor_id, full_name, phone, phone_normalized, email)
  values (p_vendor_id, v_name, v_phone, nullif(regexp_replace(coalesce(v_phone,''), '[^0-9+]', '', 'g'), ''), v_email)
  on conflict (vendor_id, phone_normalized) where phone_normalized is not null and deleted_at is null
  do update set full_name = excluded.full_name, phone = excluded.phone, email = coalesce(excluded.email, public.customers.email), updated_at = now()
  returning id into v_customer_id;

  for v_line in select value from jsonb_array_elements(p_lines) loop
    v_qty := (v_line->>'quantity')::integer;
    if v_qty is null or v_qty < 1 or v_qty > 1000 then raise exception 'Invalid item quantity' using errcode = '22023'; end if;
    select p.* into v_product from public.products p where p.id = (v_line->>'product_id')::uuid and p.vendor_id = p_vendor_id
      and p.status = 'published' for share;
    if not found then raise exception 'Product unavailable' using errcode = 'P0002'; end if;
    select pv.* into v_variant from public.product_variants pv where pv.id = (v_line->>'variant_id')::uuid and pv.product_id = v_product.id
      and pv.vendor_id = p_vendor_id and pv.is_active and pv.deleted_at is null for share;
    if not found then raise exception 'Variation unavailable' using errcode = 'P0002'; end if;
    if v_product.product_type = 'variable' and v_variant.is_default then raise exception 'Choose a product variation' using errcode = '22023'; end if;
    if v_product.product_type <> 'variable' and not v_variant.is_default then raise exception 'Invalid default variation' using errcode = '22023'; end if;
    v_unit := coalesce(v_variant.sale_price_kobo, v_variant.price_kobo);
    v_subtotal := v_subtotal + v_unit::bigint * v_qty::bigint;
    if v_subtotal > 9000000000000000 then raise exception 'Order total is too large' using errcode = '22003'; end if;
  end loop;
  select vs.flat_delivery_fee_kobo, vs.reservation_expiry_minutes, vs.free_delivery_threshold_kobo into v_ship, v_expiry_minutes, v_free_threshold
    from public.vendor_settings vs where vs.vendor_id = p_vendor_id;
  if v_delivery <> 'delivery' then v_ship := 0;
  elsif v_ship is null then v_ship := 0;
  end if;
  if v_delivery='delivery' and v_free_threshold is not null and v_subtotal>=v_free_threshold then v_ship:=0; end if;
  v_total := v_subtotal + v_ship;
  insert into public.order_number_counters(vendor_id) values (p_vendor_id) on conflict do nothing;
  update public.order_number_counters set next_order_number = next_order_number + 1 where vendor_id = p_vendor_id returning * into v_counter;
  select coalesce(order_number_prefix,'ZN') into v_order_no from public.vendor_settings where vendor_id = p_vendor_id;
  v_order_no := coalesce(v_order_no,'ZN') || '-' || lpad((v_counter.next_order_number - 1)::text, 6, '0');
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_invoice_token := encode(extensions.gen_random_bytes(32), 'hex');
  if v_delivery = 'delivery' and not coalesce((select delivery_enabled from public.vendor_settings where vendor_id=p_vendor_id), false) then
    raise exception 'Delivery is not enabled for this vendor' using errcode='22023';
  end if;
  if v_delivery = 'pickup' and not coalesce((select pickup_enabled from public.vendor_settings where vendor_id=p_vendor_id), false) then
    raise exception 'Pickup is not enabled for this vendor' using errcode='22023';
  end if;
  v_expiry_minutes := greatest(coalesce(v_expiry_minutes,60),1);

  insert into public.orders(id,vendor_id,customer_id,order_number,channel,subtotal_kobo,shipping_fee_kobo,total_kobo,
    customer_name_snapshot,customer_phone_snapshot,customer_email_snapshot,delivery_method,recipient_name,recipient_phone,
    delivery_address_line1,delivery_address_line2,delivery_city,delivery_state,delivery_landmark,delivery_notes,customer_note,
    selected_payment_method_id,payment_method_type_snapshot,payment_method_label_snapshot,payment_instructions_snapshot,
    allow_unpaid_fulfillment,reservation_expires_at,created_by_user_id,idempotency_key,order_access_token_hash,order_access_token_expires_at)
  values(v_order_id,p_vendor_id,v_customer_id,v_order_no,p_channel,v_subtotal,v_ship,v_total,v_name,v_phone,v_email,v_delivery,
    coalesce(p_delivery->>'recipient_name',v_name),coalesce(p_delivery->>'recipient_phone',v_phone),p_delivery->>'address_line1',
    p_delivery->>'address_line2',p_delivery->>'city',p_delivery->>'state',p_delivery->>'landmark',p_delivery->>'notes',
    p_customer->>'note',v_method.id,v_method.method_type,v_method.label,v_method.instructions,v_method.allow_unpaid_fulfillment,
    now() + make_interval(mins => v_expiry_minutes),v_actor,p_idempotency_key,encode(extensions.digest(v_token,'sha256'),'hex'),now()+interval '7 days');
  insert into public.order_payments(vendor_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo)
    values(p_vendor_id,v_order_id,v_method.method_type,v_method.label,v_method.instructions,v_total);
  insert into public.order_status_history(vendor_id,order_id,status_kind,new_status,actor_type,actor_user_id)
    values(p_vendor_id,v_order_id,'fulfillment','pending','vendor',v_actor),(p_vendor_id,v_order_id,'payment','unpaid','vendor',v_actor);

  for v_line in select value from jsonb_array_elements(p_lines) loop
    select p.* into v_product from public.products p where p.id=(v_line->>'product_id')::uuid and p.vendor_id=p_vendor_id;
    select pv.* into v_variant from public.product_variants pv where pv.id=(v_line->>'variant_id')::uuid and pv.vendor_id=p_vendor_id;
    v_qty := (v_line->>'quantity')::integer; v_unit := coalesce(v_variant.sale_price_kobo,v_variant.price_kobo);
    select coalesce(jsonb_agg(jsonb_build_object('option',pa.name,'value',pav.value,'color_hex',pav.color_hex) order by po.position,pov.position),'[]'::jsonb)
      into v_options from public.product_variant_option_values pvov
      join public.product_options po on po.id=pvov.product_option_id and po.vendor_id=p_vendor_id
      join public.product_attributes pa on pa.id=po.attribute_id and pa.vendor_id=p_vendor_id
      join public.product_attribute_values pav on pav.id=pvov.attribute_value_id and pav.vendor_id=p_vendor_id
      join public.product_option_values pov on pov.product_option_id=po.id and pov.attribute_value_id=pav.id
      where pvov.variant_id=v_variant.id;
    select coalesce((select pi.r2_key from public.product_images pi where pi.vendor_id=p_vendor_id and pi.product_id=v_product.id and pi.variant_id=v_variant.id and pi.deleted_at is null order by pi.is_primary desc,pi.position limit 1),
      (select pi.r2_key from public.product_images pi where pi.vendor_id=p_vendor_id and pi.product_id=v_product.id and pi.variant_id is null and pi.deleted_at is null order by pi.is_primary desc,pi.position limit 1)) into v_image_key;
    select ii.* into v_inv from public.inventory_items ii where ii.vendor_id=p_vendor_id and ii.variant_id=v_variant.id for update;
    v_state := 'none';
    if found and v_inv.track_inventory then
      if v_inv.quantity_on_hand-v_inv.quantity_reserved < v_qty then raise exception 'Insufficient stock for %',v_product.name using errcode='23514'; end if;
      update public.inventory_items set quantity_reserved=quantity_reserved+v_qty where id=v_inv.id returning * into v_inv;
      v_state := 'reserved';
    end if;
    v_item_id := gen_random_uuid();
    insert into public.order_items(id,vendor_id,order_id,product_id,variant_id,product_type_snapshot,product_name_snapshot,
      product_slug_snapshot,variant_name_snapshot,sku_snapshot,option_values_snapshot,image_object_key_snapshot,regular_price_kobo,sale_price_kobo,unit_price_kobo,quantity,
      weight_grams_snapshot,length_cm_snapshot,width_cm_snapshot,height_cm_snapshot,track_inventory_snapshot,inventory_state)
    values(v_item_id,p_vendor_id,v_order_id,v_product.id,v_variant.id,v_product.product_type,v_product.name,v_product.slug,
      v_variant.name,v_variant.sku,v_options,v_image_key,v_variant.price_kobo,v_variant.sale_price_kobo,v_unit,v_qty,v_variant.weight_grams,
      v_variant.length_cm,v_variant.width_cm,v_variant.height_cm,coalesce(v_inv.track_inventory,false),v_state);
    if v_state='reserved' then
      insert into public.inventory_movements(vendor_id,variant_id,order_id,order_item_id,movement_type,reserved_delta,on_hand_after,reserved_after,idempotency_key,actor_type,actor_user_id)
      values(p_vendor_id,v_variant.id,v_order_id,v_item_id,'reservation',v_qty,v_inv.quantity_on_hand,v_inv.quantity_reserved,'reserve:'||v_item_id,'vendor',v_actor);
    end if;
  end loop;

  insert into public.order_number_counters(vendor_id) values (p_vendor_id) on conflict do nothing;
  update public.order_number_counters set next_invoice_number=next_invoice_number+1 where vendor_id=p_vendor_id returning * into v_counter;
  select coalesce(invoice_number_prefix,'INV') into v_invoice_no from public.vendor_settings where vendor_id=p_vendor_id;
  v_invoice_no := coalesce(v_invoice_no,'INV')||'-'||lpad((v_counter.next_invoice_number-1)::text,6,'0');
  insert into public.invoices(vendor_id,order_id,invoice_number,access_token_hash)
    values(p_vendor_id,v_order_id,v_invoice_no,encode(extensions.digest(v_invoice_token,'sha256'),'hex'));
  return jsonb_build_object('order_id',v_order_id,'order_number',v_order_no,'total_kobo',v_total,
    'order_access_token',v_token,'invoice_access_token',v_invoice_token);
end $$;

create or replace function app_private.apply_order_stock(p_order_id uuid, p_action text, p_actor_id uuid, p_reason text default null, p_only_item uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_line public.order_items%rowtype; v_inv public.inventory_items%rowtype;
  v_move text; v_on_delta integer; v_reserved_delta integer; v_key text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found then raise exception 'Order not found' using errcode='P0002'; end if;
  for v_line in select * from public.order_items where order_id=p_order_id and track_inventory_snapshot and (p_only_item is null or id=p_only_item) order by variant_id for update loop
    select * into v_inv from public.inventory_items where vendor_id=v_order.vendor_id and variant_id=v_line.variant_id for update;
    if not found then raise exception 'Order inventory record is missing' using errcode='23503'; end if;
    v_move := null; v_on_delta := 0; v_reserved_delta := 0;
    if p_action='deduct' and v_line.inventory_state='reserved' then
      v_move:='sale_deduction'; v_on_delta:=-v_line.quantity; v_reserved_delta:=-v_line.quantity;
      update public.inventory_items set quantity_on_hand=quantity_on_hand-v_line.quantity, quantity_reserved=quantity_reserved-v_line.quantity where id=v_inv.id returning * into v_inv;
      update public.order_items set inventory_state='deducted' where id=v_line.id;
    elsif p_action='release' and v_line.inventory_state='reserved' then
      v_move:='reservation_release'; v_reserved_delta:=-v_line.quantity;
      update public.inventory_items set quantity_reserved=quantity_reserved-v_line.quantity where id=v_inv.id returning * into v_inv;
      update public.order_items set inventory_state='released' where id=v_line.id;
    elsif p_action in ('cancel_restore','return_restore') and v_line.inventory_state='deducted' then
      v_move:=case when p_action='return_restore' then 'return_restore' else 'cancellation_restore' end;
      v_on_delta:=v_line.quantity;
      update public.inventory_items set quantity_on_hand=quantity_on_hand+v_line.quantity where id=v_inv.id returning * into v_inv;
      update public.order_items set inventory_state='restored' where id=v_line.id;
    end if;
    if v_move is not null then
      v_key:=p_action||':'||v_line.id;
      insert into public.inventory_movements(vendor_id,variant_id,order_id,order_item_id,movement_type,on_hand_delta,reserved_delta,on_hand_after,reserved_after,idempotency_key,reason,actor_type,actor_user_id)
      values(v_order.vendor_id,v_line.variant_id,p_order_id,v_line.id,v_move,v_on_delta,v_reserved_delta,v_inv.quantity_on_hand,v_inv.quantity_reserved,v_key,p_reason,case when p_actor_id is null then 'system' else 'vendor' end,p_actor_id)
      on conflict (idempotency_key) where idempotency_key is not null do nothing;
    end if;
  end loop;
end $$;

alter table public.inventory_movements
  add constraint inventory_movements_order_fk foreign key(vendor_id,order_id) references public.orders(vendor_id,id),
  add constraint inventory_movements_order_item_fk foreign key(vendor_id,order_id,order_item_id) references public.order_items(vendor_id,order_id,id),
  add constraint inventory_movements_item_variant_fk foreign key(vendor_id,order_item_id,variant_id) references public.order_items(vendor_id,id,variant_id);

create or replace function public.transition_order_fulfillment(p_order_id uuid,p_new_status text,p_reason text default null,p_unpaid_override boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid(); v_allowed boolean:=false; v_previous text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if p_new_status='confirmed' and v_order.fulfillment_status='pending' then
    if v_order.payment_status='paid' or v_order.allow_unpaid_fulfillment then v_allowed:=true;
    elsif p_unpaid_override and app_private.has_vendor_permission(v_order.vendor_id,'orders:fulfill_unpaid') and nullif(btrim(p_reason),'') is not null then v_allowed:=true;
    else raise exception 'Confirm payment before accepting this order' using errcode='42501'; end if;
  elsif (v_order.fulfillment_status,p_new_status) in (('confirmed','processing'),('processing','shipped'),('shipped','delivered'),('delivered','completed')) then v_allowed:=true;
  end if;
  if not v_allowed then raise exception 'Invalid fulfillment transition' using errcode='22023'; end if;
  v_previous:=v_order.fulfillment_status;
  update public.orders set fulfillment_status=p_new_status,
    confirmed_at=case when p_new_status='confirmed' then now() else confirmed_at end,
    shipped_at=case when p_new_status='shipped' then now() else shipped_at end,
    delivered_at=case when p_new_status='delivered' then now() else delivered_at end,
    completed_at=case when p_new_status='completed' then now() else completed_at end,
    reservation_expires_at=case when p_new_status='confirmed' then null else reservation_expires_at end
    where id=p_order_id returning * into v_order;
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'fulfillment',v_previous,p_new_status,'vendor',v_actor,nullif(btrim(p_reason),''));
  return jsonb_build_object('order_id',v_order.id,'fulfillment_status',v_order.fulfillment_status,'payment_status',v_order.payment_status);
end $$;

create or replace function public.cancel_order(p_order_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid();
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status not in ('pending','confirmed','processing') then raise exception 'Orders cannot be cancelled after dispatch' using errcode='55000'; end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason)>500 then raise exception 'A cancellation reason is required' using errcode='22023'; end if;
  if v_order.payment_status='paid' then perform app_private.apply_order_stock(v_order.id,'cancel_restore',v_actor,p_reason);
  else perform app_private.apply_order_stock(v_order.id,'release',v_actor,p_reason); end if;
  update public.order_payments set status='cancelled',is_current=false where order_id=v_order.id and is_current and status in ('pending','awaiting_confirmation');
  if v_order.payment_status='pending_confirmation' then
    insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
      values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid','vendor',v_actor,btrim(p_reason));
  end if;
  update public.orders set fulfillment_status='cancelled',payment_status=case when payment_status='pending_confirmation' then 'unpaid' else payment_status end,cancelled_at=now(),cancelled_reason=btrim(p_reason),reservation_expires_at=null where id=v_order.id returning * into v_order;
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'fulfillment',null,'cancelled','vendor',v_actor,btrim(p_reason));
  return jsonb_build_object('order_id',v_order.id,'fulfillment_status','cancelled','payment_status',v_order.payment_status);
end $$;

create or replace function public.restore_returned_order_stock(p_order_id uuid,p_order_item_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_item public.order_items%rowtype; v_actor uuid:=auth.uid();
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status not in ('delivered','completed') or v_order.payment_status<>'paid' then raise exception 'Only paid, delivered orders can have returned stock restored' using errcode='55000'; end if;
  if nullif(btrim(p_reason),'') is null or char_length(p_reason)>500 then raise exception 'A return confirmation reason is required' using errcode='22023'; end if;
  select * into v_item from public.order_items where id=p_order_item_id and order_id=p_order_id and vendor_id=v_order.vendor_id for update;
  if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
  if v_item.inventory_state='restored' then return jsonb_build_object('order_id',p_order_id,'order_item_id',p_order_item_id,'restored',true,'idempotent',true); end if;
  if v_item.inventory_state<>'deducted' then raise exception 'This item has no deducted stock to restore' using errcode='55000'; end if;
  perform app_private.apply_order_stock(v_order.id,'return_restore',v_actor,btrim(p_reason),v_item.id);
  return jsonb_build_object('order_id',p_order_id,'order_item_id',p_order_item_id,'restored',true,'idempotent',false);
end $$;

create or replace function public.confirm_order_payment(p_order_id uuid,p_reference text default null,p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_payment public.order_payments%rowtype; v_actor uuid:=auth.uid(); v_receipt_token text; v_receipt_no text; v_counter public.order_number_counters%rowtype;
  v_previous_payment_status text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'payments:confirm') then raise exception 'Order not found or payment permission denied' using errcode='P0002'; end if;
  select * into v_payment from public.order_payments where order_id=p_order_id and is_current for update;
  if not found then raise exception 'Current payment attempt not found' using errcode='P0002'; end if;
  if v_payment.status='confirmed' then return jsonb_build_object('order_id',v_order.id,'payment_status','paid','idempotent',true); end if;
  if v_payment.status not in ('pending','awaiting_confirmation') or v_order.payment_status='paid' then raise exception 'Payment attempt cannot be confirmed' using errcode='55000'; end if;
  v_previous_payment_status:=v_order.payment_status;
  perform app_private.apply_order_stock(v_order.id,'deduct',v_actor,p_note);
  update public.order_payments set status='confirmed',is_current=true,reference=nullif(btrim(p_reference),''),confirmed_by_user_id=v_actor,confirmed_at=now() where id=v_payment.id;
  update public.orders set payment_status='paid',amount_paid_kobo=total_kobo,paid_at=now() where id=v_order.id returning * into v_order;
  update public.invoices set status='paid' where order_id=v_order.id;
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
    values(v_order.vendor_id,v_order.id,'payment',v_previous_payment_status,'paid','vendor',v_actor,nullif(btrim(p_note),''));
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id,reference,note)
    values(v_order.vendor_id,v_order.id,v_payment.id,v_payment.status,'confirmed','vendor',v_actor,nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  v_receipt_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into public.order_number_counters(vendor_id) values(v_order.vendor_id) on conflict do nothing;
  update public.order_number_counters set next_receipt_number=next_receipt_number+1 where vendor_id=v_order.vendor_id returning * into v_counter;
  select coalesce(receipt_number_prefix,'RCP') into v_receipt_no from public.vendor_settings where vendor_id=v_order.vendor_id;
  v_receipt_no:=coalesce(v_receipt_no,'RCP')||'-'||lpad((v_counter.next_receipt_number-1)::text,6,'0');
  insert into public.receipts(vendor_id,order_id,receipt_number,amount_paid_kobo,access_token_hash)
    values(v_order.vendor_id,v_order.id,v_receipt_no,v_order.total_kobo,encode(extensions.digest(v_receipt_token,'sha256'),'hex'));
  return jsonb_build_object('order_id',v_order.id,'payment_status','paid','receipt_access_token',v_receipt_token,'idempotent',false);
end $$;

create or replace function public.submit_order_payment_details(p_access_token text,p_reference text,p_note text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_payment public.order_payments%rowtype;
begin
  if p_access_token is null or p_access_token !~ '^[0-9a-f]{64}$' or char_length(coalesce(p_reference,''))>120 or char_length(coalesce(p_note,''))>500 then raise exception 'Invalid payment submission' using errcode='22023'; end if;
  select * into v_order from public.orders where order_access_token_hash=encode(extensions.digest(p_access_token,'sha256'),'hex')
    and order_access_token_revoked_at is null and order_access_token_expires_at>now() for update;
  if not found or v_order.fulfillment_status='cancelled' then raise exception 'Order access expired or invalid' using errcode='P0002'; end if;
  select * into v_payment from public.order_payments where order_id=v_order.id and is_current for update;
  if not found or v_payment.status not in ('pending','awaiting_confirmation') then raise exception 'Payment submission is unavailable' using errcode='55000'; end if;
  update public.order_payments set status='awaiting_confirmation',reference=nullif(btrim(p_reference),''),updated_at=now() where id=v_payment.id;
  update public.orders set payment_status='pending_confirmation' where id=v_order.id and payment_status='unpaid';
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,reference,note)
    values(v_order.vendor_id,v_order.id,v_payment.id,v_payment.status,'awaiting_confirmation','customer',nullif(btrim(p_reference),''),nullif(btrim(p_note),''));
  insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type)
    values(v_order.vendor_id,v_order.id,'payment',v_order.payment_status,'pending_confirmation','customer');
  return jsonb_build_object('submitted',true);
end $$;

create or replace function public.get_public_invoice(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('invoice_number',i.invoice_number,'status',i.status,'order_number',o.order_number,'currency',o.currency,
    'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'discount_kobo',o.discount_kobo,'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,'created_at',i.created_at,'items',coalesce((select jsonb_agg(jsonb_build_object('name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo) order by oi.id) from public.order_items oi where oi.order_id=o.id),'[]'::jsonb))
  from public.invoices i join public.orders o on o.id=i.order_id and o.vendor_id=i.vendor_id
  where i.access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') and i.token_revoked_at is null and (i.token_expires_at is null or i.token_expires_at>now())
$$;
create or replace function public.get_public_receipt(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('receipt_number',r.receipt_number,'amount_paid_kobo',r.amount_paid_kobo,'order_number',o.order_number,'currency',o.currency,'customer_name',o.customer_name_snapshot,'created_at',r.created_at)
  from public.receipts r join public.orders o on o.id=r.order_id and o.vendor_id=r.vendor_id
  where r.access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex') and r.token_revoked_at is null and (r.token_expires_at is null or r.token_expires_at>now())
$$;
create or replace function public.get_public_order(p_token text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('order_number',o.order_number,'fulfillment_status',o.fulfillment_status,'payment_status',o.payment_status,
    'currency',o.currency,'subtotal_kobo',o.subtotal_kobo,'shipping_fee_kobo',o.shipping_fee_kobo,'total_kobo',o.total_kobo,
    'customer_name',o.customer_name_snapshot,'delivery_method',o.delivery_method,'delivery_address_line1',o.delivery_address_line1,
    'delivery_city',o.delivery_city,'delivery_state',o.delivery_state,'payment_method_label',o.payment_method_label_snapshot,
    'payment_instructions',o.payment_instructions_snapshot,'placed_at',o.placed_at,
    'items',coalesce((select jsonb_agg(jsonb_build_object('name',oi.product_name_snapshot,'variant',oi.variant_name_snapshot,'sku',oi.sku_snapshot,'options',oi.option_values_snapshot,'quantity',oi.quantity,'unit_price_kobo',oi.unit_price_kobo,'line_total_kobo',oi.line_total_kobo) order by oi.id) from public.order_items oi where oi.order_id=o.id),'[]'::jsonb))
  from public.orders o
  where o.order_access_token_hash=encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex')
    and o.order_access_token_revoked_at is null and o.order_access_token_expires_at>now()
$$;

create or replace function public.manage_document_token(p_kind text,p_document_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid:=auth.uid(); v_vendor uuid; v_token text;
begin
  if p_kind not in ('invoice','receipt') or p_action not in ('rotate','revoke') then raise exception 'Invalid document token action' using errcode='22023'; end if;
  if p_kind='invoice' then select vendor_id into v_vendor from public.invoices where id=p_document_id for update;
  else select vendor_id into v_vendor from public.receipts where id=p_document_id for update; end if;
  if v_vendor is null or not app_private.has_vendor_permission(v_vendor,'documents:manage') then raise exception 'Document not found or permission denied' using errcode='P0002'; end if;
  if p_action='rotate' then v_token:=encode(extensions.gen_random_bytes(32),'hex'); end if;
  if p_kind='invoice' then
    update public.invoices set access_token_hash=case when p_action='rotate' then encode(extensions.digest(v_token,'sha256'),'hex') else access_token_hash end,
      token_revoked_at=case when p_action='revoke' then now() else null end,token_rotated_at=case when p_action='rotate' then now() else token_rotated_at end where id=p_document_id;
  else
    update public.receipts set access_token_hash=case when p_action='rotate' then encode(extensions.digest(v_token,'sha256'),'hex') else access_token_hash end,
      token_revoked_at=case when p_action='revoke' then now() else null end,token_rotated_at=case when p_action='rotate' then now() else token_rotated_at end where id=p_document_id;
  end if;
  return jsonb_build_object('action',p_action,'access_token',v_token);
end $$;

create or replace function public.save_vendor_payment_method(p_method_id uuid,p_method_type text,p_label text,p_instructions text,p_public_config jsonb,p_is_active boolean,p_allow_unpaid boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid:=auth.uid(); v_vendor uuid; v_row public.vendor_payment_methods%rowtype;
begin
  if v_actor is null or p_method_type not in ('bank_transfer','cash_on_delivery','custom_instructions') or char_length(btrim(coalesce(p_label,''))) not between 1 and 80 or char_length(coalesce(p_instructions,''))>2000 or jsonb_typeof(coalesce(p_public_config,'{}'::jsonb))<>'object' then
    raise exception 'Invalid payment method' using errcode='22023';
  end if;
  if p_allow_unpaid and p_method_type<>'cash_on_delivery' then raise exception 'Only cash on delivery can allow unpaid fulfillment' using errcode='22023'; end if;
  if p_method_id is not null then select vendor_id into v_vendor from public.vendor_payment_methods where id=p_method_id for update;
  else select id into v_vendor from public.vendors where owner_user_id=v_actor; end if;
  if v_vendor is null or not app_private.has_vendor_permission(v_vendor,'payment_methods:manage') then raise exception 'Payment method permission denied' using errcode='42501'; end if;
  if p_method_id is null then
    insert into public.vendor_payment_methods(vendor_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment)
      values(v_vendor,p_method_type,btrim(p_label),nullif(btrim(p_instructions),''),coalesce(p_public_config,'{}'::jsonb),p_is_active,p_allow_unpaid) returning * into v_row;
  else
    update public.vendor_payment_methods set method_type=p_method_type,label=btrim(p_label),instructions=nullif(btrim(p_instructions),''),public_config=coalesce(p_public_config,'{}'::jsonb),is_active=p_is_active,allow_unpaid_fulfillment=p_allow_unpaid,updated_at=now()
      where id=p_method_id and vendor_id=v_vendor returning * into v_row;
  end if;
  return jsonb_build_object('id',v_row.id,'vendor_id',v_row.vendor_id,'method_type',v_row.method_type,'label',v_row.label,'instructions',v_row.instructions,'public_config',v_row.public_config,'is_active',v_row.is_active,'allow_unpaid_fulfillment',v_row.allow_unpaid_fulfillment);
end $$;

create or replace function public.create_manual_order_with_payment(p_vendor_id uuid,p_customer jsonb,p_delivery jsonb,p_payment_method_id uuid,p_lines jsonb,p_reference text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_result jsonb; v_order_id uuid; v_payment jsonb;
begin
  if not app_private.has_vendor_permission(p_vendor_id,'payments:confirm') then raise exception 'Payment permission required' using errcode='42501'; end if;
  v_result:=public.create_vendor_order(p_vendor_id,'manual',p_customer,p_delivery,p_payment_method_id,p_lines,p_idempotency_key);
  v_order_id:=(v_result->>'order_id')::uuid;
  v_payment:=public.confirm_order_payment(v_order_id,p_reference,'Immediate vendor-recorded payment');
  return v_result||v_payment;
end $$;

create or replace function public.replace_order_payment_attempt(p_order_id uuid,p_payment_method_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_old public.order_payments%rowtype; v_method public.vendor_payment_methods%rowtype; v_actor uuid:=auth.uid(); v_new uuid;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'orders:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if v_order.fulfillment_status<>'pending' or v_order.payment_status not in ('unpaid','pending_confirmation') then raise exception 'Payment method is frozen for this order' using errcode='55000'; end if;
  select * into v_old from public.order_payments where order_id=p_order_id and is_current for update;
  if not found or v_old.status='confirmed' then raise exception 'Current payment attempt cannot be replaced' using errcode='55000'; end if;
  select * into v_method from public.vendor_payment_methods where id=p_payment_method_id and vendor_id=v_order.vendor_id and is_active for share;
  if not found then raise exception 'Payment method unavailable' using errcode='P0002'; end if;
  update public.order_payments set is_current=false,status='cancelled' where id=v_old.id;
  insert into public.order_payments(vendor_id,order_id,method_type,method_label_snapshot,instructions_snapshot,amount_kobo)
    values(v_order.vendor_id,v_order.id,v_method.method_type,v_method.label,v_method.instructions,v_order.total_kobo) returning id into v_new;
  update public.orders set selected_payment_method_id=v_method.id,payment_method_type_snapshot=v_method.method_type,payment_method_label_snapshot=v_method.label,payment_instructions_snapshot=v_method.instructions,allow_unpaid_fulfillment=v_method.allow_unpaid_fulfillment,payment_status='unpaid' where id=v_order.id;
  insert into public.order_payment_events(vendor_id,order_id,order_payment_id,previous_status,new_status,actor_type,actor_user_id)
    values(v_order.vendor_id,v_order.id,v_old.id,v_old.status,'cancelled','vendor',v_actor),(v_order.vendor_id,v_order.id,v_new,null,'pending','vendor',v_actor);
  if v_order.payment_status='pending_confirmation' then
    insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
      values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid','vendor',v_actor,'Payment method replaced');
  end if;
  return jsonb_build_object('order_id',v_order.id,'payment_status','unpaid','order_payment_id',v_new);
end $$;

create or replace function public.expire_vendor_order_reservations(p_vendor_id uuid,p_limit integer default 100)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid(); v_count integer:=0;
begin
  if v_actor is not null and not app_private.has_vendor_permission(p_vendor_id,'orders:manage') then raise exception 'Order permission denied' using errcode='42501'; end if;
  if p_limit not between 1 and 500 then raise exception 'Invalid expiry batch size' using errcode='22023'; end if;
  for v_order in select * from public.orders where vendor_id=p_vendor_id and fulfillment_status='pending' and payment_status<>'paid' and reservation_expires_at<=now() order by reservation_expires_at for update skip locked limit p_limit loop
    perform app_private.apply_order_stock(v_order.id,'release',v_actor,'Reservation expired');
    update public.order_payments set status='cancelled',is_current=false where order_id=v_order.id and is_current and status in ('pending','awaiting_confirmation');
    update public.orders set fulfillment_status='cancelled',payment_status='unpaid',cancelled_at=now(),cancelled_reason='reservation_expired',reservation_expires_at=null where id=v_order.id;
    insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
      values(v_order.vendor_id,v_order.id,'fulfillment','pending','cancelled',case when v_actor is null then 'system' else 'vendor' end,v_actor,'reservation_expired');
    if v_order.payment_status='pending_confirmation' then
      insert into public.order_status_history(vendor_id,order_id,status_kind,previous_status,new_status,actor_type,actor_user_id,reason)
        values(v_order.vendor_id,v_order.id,'payment','pending_confirmation','unpaid',case when v_actor is null then 'system' else 'vendor' end,v_actor,'reservation_expired');
    end if;
    v_count:=v_count+1;
  end loop;
  return v_count;
end $$;

create or replace function public.manage_order_access_token(p_order_id uuid,p_action text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_actor uuid:=auth.uid(); v_token text;
begin
  if p_action not in ('rotate','revoke') then raise exception 'Invalid token action' using errcode='22023'; end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or not app_private.has_vendor_permission(v_order.vendor_id,'documents:manage') then raise exception 'Order not found or permission denied' using errcode='P0002'; end if;
  if p_action='rotate' then v_token:=encode(extensions.gen_random_bytes(32),'hex'); end if;
  update public.orders set order_access_token_hash=case when p_action='rotate' then encode(extensions.digest(v_token,'sha256'),'hex') else order_access_token_hash end,
    order_access_token_expires_at=case when p_action='rotate' then now()+interval '7 days' else order_access_token_expires_at end,
    order_access_token_revoked_at=case when p_action='revoke' then now() else null end,
    order_access_token_rotated_at=case when p_action='rotate' then now() else order_access_token_rotated_at end where id=p_order_id;
  return jsonb_build_object('action',p_action,'access_token',v_token);
end $$;

create or replace view public.storefront_payment_methods_public as
  select pm.id,pm.vendor_id,pm.method_type,pm.label,pm.instructions,pm.public_config
  from public.vendor_payment_methods pm
  join public.storefronts s on s.vendor_id=pm.vendor_id and s.status='published'
  join public.vendors v on v.id=pm.vendor_id and v.status='active'
  where pm.is_active;
grant select on public.storefront_payment_methods_public to anon,authenticated;

revoke all on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text) from public,anon;
revoke all on function public.transition_order_fulfillment(uuid,text,text,boolean) from public,anon;
revoke all on function public.cancel_order(uuid,text) from public,anon;
revoke all on function public.restore_returned_order_stock(uuid,uuid,text) from public,anon;
revoke all on function public.confirm_order_payment(uuid,text,text) from public,anon;
revoke all on function public.manage_document_token(text,uuid,text) from public,anon;
revoke all on function public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean) from public,anon;
revoke all on function public.create_manual_order_with_payment(uuid,jsonb,jsonb,uuid,jsonb,text,text) from public,anon;
revoke all on function public.replace_order_payment_attempt(uuid,uuid) from public,anon;
revoke all on function public.expire_vendor_order_reservations(uuid,integer) from public,anon;
revoke all on function public.manage_order_access_token(uuid,text) from public,anon;
revoke all on function public.get_public_invoice(text),public.get_public_receipt(text),public.get_public_order(text),public.submit_order_payment_details(text,text,text) from public;
grant execute on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text) to authenticated;
grant execute on function public.transition_order_fulfillment(uuid,text,text,boolean) to authenticated;
grant execute on function public.cancel_order(uuid,text) to authenticated;
grant execute on function public.restore_returned_order_stock(uuid,uuid,text) to authenticated;
grant execute on function public.confirm_order_payment(uuid,text,text) to authenticated;
grant execute on function public.manage_document_token(text,uuid,text) to authenticated;
grant execute on function public.save_vendor_payment_method(uuid,text,text,text,jsonb,boolean,boolean) to authenticated;
grant execute on function public.create_manual_order_with_payment(uuid,jsonb,jsonb,uuid,jsonb,text,text) to authenticated;
grant execute on function public.replace_order_payment_attempt(uuid,uuid) to authenticated;
grant execute on function public.expire_vendor_order_reservations(uuid,integer) to authenticated,service_role;
grant execute on function public.manage_order_access_token(uuid,text) to authenticated;
grant execute on function public.create_vendor_order(uuid,text,jsonb,jsonb,uuid,jsonb,text) to anon;
grant execute on function public.submit_order_payment_details(text,text,text) to anon,authenticated;
grant execute on function public.get_public_invoice(text),public.get_public_receipt(text),public.get_public_order(text),public.submit_order_payment_details(text,text,text) to anon,authenticated;

revoke all on function app_private.apply_order_stock(uuid,text,uuid,text,uuid) from public,anon,authenticated;
grant execute on function app_private.apply_order_stock(uuid,text,uuid,text,uuid) to service_role;
