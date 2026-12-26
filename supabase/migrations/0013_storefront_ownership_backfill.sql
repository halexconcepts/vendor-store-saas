-- Add Storefront ownership to existing Vendor-scoped records without enabling
-- multiple Storefronts per Vendor or changing existing application flows.
-- Migrations 0001-0012 are immutable. New columns remain nullable until the
-- corresponding application writes are Storefront-aware in later milestones.

do $$
begin
  if exists (
    select 1
    from public.vendors v
    left join public.storefronts s on s.vendor_id = v.id
    group by v.id
    having count(s.id) <> 1
  ) then
    raise exception '0013 preflight failed: each Vendor must have exactly one existing Storefront';
  end if;

  if exists (
    select 1 from public.product_variants pv
    left join public.products p on p.id = pv.product_id and p.vendor_id = pv.vendor_id
    where p.id is null
  ) then raise exception '0013 preflight failed: product variant parent mismatch'; end if;

  if exists (
    select 1 from public.inventory_items ii
    left join public.product_variants pv on pv.id = ii.variant_id and pv.vendor_id = ii.vendor_id
    left join public.products p on p.id = pv.product_id and p.vendor_id = pv.vendor_id
    where pv.id is null or p.id is null
  ) then raise exception '0013 preflight failed: inventory item variant/product mismatch'; end if;

  if exists (
    select 1 from public.order_items oi
    left join public.orders o on o.id = oi.order_id and o.vendor_id = oi.vendor_id
    left join public.product_variants pv on pv.id = oi.variant_id and pv.product_id = oi.product_id and pv.vendor_id = oi.vendor_id
    where o.id is null or pv.id is null
  ) then raise exception '0013 preflight failed: order item Order or variant mismatch'; end if;

  if exists (
    select 1 from public.order_payment_events e
    join public.order_payments p on p.id = e.order_payment_id and p.vendor_id = e.vendor_id
    where p.order_id is distinct from e.order_id
  ) then raise exception '0013 preflight failed: payment event references a payment from another Order'; end if;

  if exists (
    select 1 from public.inventory_movements m
    left join public.orders o on o.id = m.order_id
    where m.order_id is not null and (o.id is null or o.vendor_id <> m.vendor_id)
  ) then raise exception '0013 preflight failed: inventory movement Order is missing or belongs to another Vendor'; end if;

  if exists (
    select 1 from public.inventory_movements m
    left join public.order_items oi on oi.id = m.order_item_id
    where m.order_item_id is not null
      and (oi.id is null or oi.vendor_id <> m.vendor_id or oi.order_id is distinct from m.order_id)
  ) then raise exception '0013 preflight failed: inventory movement Order item is missing or has a different Order/Vendor'; end if;

  if exists (
    select 1 from public.inventory_movements m
    join public.order_items oi on oi.id = m.order_item_id
    where m.order_item_id is not null and oi.variant_id is distinct from m.variant_id
  ) then raise exception '0013 preflight failed: inventory movement variant differs from its Order item'; end if;

  if exists (
    select 1 from public.inventory_movements m
    left join public.inventory_items ii on ii.vendor_id = m.vendor_id and ii.variant_id = m.variant_id
    left join public.product_variants pv on pv.vendor_id = ii.vendor_id and pv.id = ii.variant_id
    left join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
    where ii.id is null or pv.id is null or p.id is null
  ) then raise exception '0013 preflight failed: inventory movement inventory/variant/product mismatch'; end if;

  if exists (
    select 1 from public.invoices i
    left join public.orders o on o.id = i.order_id and o.vendor_id = i.vendor_id
    where o.id is null
  ) then raise exception '0013 preflight failed: invoice Order is missing or belongs to another Vendor'; end if;

  if exists (
    select 1 from public.receipts r
    left join public.orders o on o.id = r.order_id and o.vendor_id = r.vendor_id
    where o.id is null
  ) then raise exception '0013 preflight failed: receipt Order is missing or belongs to another Vendor'; end if;

  if exists (
    select 1 from public.orders o
    left join public.vendor_payment_methods pm on pm.id = o.selected_payment_method_id and pm.vendor_id = o.vendor_id
    where pm.id is null
  ) then raise exception '0013 preflight failed: Order payment method is missing or belongs to another Vendor'; end if;
end $$;

alter table public.storefronts
  add constraint storefronts_vendor_id_id_key unique (vendor_id, id);

create table public.storefront_settings (
  vendor_id uuid not null,
  storefront_id uuid primary key,
  timezone text not null default 'Africa/Lagos' check (btrim(timezone) <> ''),
  reservation_expiry_minutes integer not null default 60 check (reservation_expiry_minutes > 0),
  default_low_stock_threshold integer not null default 5 check (default_low_stock_threshold >= 0),
  flat_delivery_fee_kobo bigint not null default 0 check (flat_delivery_fee_kobo >= 0),
  free_delivery_threshold_kobo bigint check (free_delivery_threshold_kobo is null or free_delivery_threshold_kobo >= 0),
  delivery_enabled boolean not null default false,
  pickup_enabled boolean not null default true,
  invoice_due_days integer not null default 7 check (invoice_due_days >= 0),
  invoice_terms text,
  notification_preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(notification_preferences) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, storefront_id)
);

alter table public.storefront_settings enable row level security;
create policy storefront_settings_select_accessible
  on public.storefront_settings for select to authenticated
  using (app_private.has_vendor_access(vendor_id));
revoke all on public.storefront_settings from public, anon, authenticated, service_role;
grant select on public.storefront_settings to authenticated;
grant all on public.storefront_settings to service_role;
create trigger storefront_settings_set_updated_at
  before update on public.storefront_settings
  for each row execute function app_private.set_updated_at();

alter table public.categories add column storefront_id uuid;
alter table public.tags add column storefront_id uuid;
alter table public.product_attributes add column storefront_id uuid;
alter table public.product_attribute_values add column storefront_id uuid;
alter table public.products add column storefront_id uuid;
alter table public.product_tags add column storefront_id uuid;
alter table public.product_options add column storefront_id uuid;
alter table public.product_option_values add column storefront_id uuid;
alter table public.product_variants add column storefront_id uuid;
alter table public.product_variant_option_values add column storefront_id uuid;
alter table public.product_images add column storefront_id uuid;
alter table public.inventory_items add column storefront_id uuid;
alter table public.inventory_movements add column storefront_id uuid;
alter table public.vendor_payment_methods add column storefront_id uuid;
alter table public.orders add column storefront_id uuid;
alter table public.order_items add column storefront_id uuid;
alter table public.order_status_history add column storefront_id uuid;
alter table public.order_payments add column storefront_id uuid;
alter table public.order_payment_events add column storefront_id uuid;
alter table public.invoices add column storefront_id uuid;
alter table public.receipts add column storefront_id uuid;

-- Unique targets for composite Storefront-aware foreign keys.
alter table public.categories add constraint categories_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.tags add constraint tags_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_attributes add constraint product_attributes_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_attribute_values add constraint product_attribute_values_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.products add constraint products_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_options add constraint product_options_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_option_values add constraint product_option_values_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_option_values add constraint product_option_values_storefront_option_value_key unique (vendor_id, storefront_id, product_option_id, attribute_value_id);
alter table public.product_variants add constraint product_variants_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.product_variants add constraint product_variants_vendor_storefront_product_id_key unique (vendor_id, storefront_id, product_id, id);
alter table public.vendor_payment_methods add constraint vendor_payment_methods_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.inventory_items add constraint inventory_items_vendor_storefront_variant_key unique (vendor_id, storefront_id, variant_id);
alter table public.orders add constraint orders_vendor_storefront_id_key unique (vendor_id, storefront_id, id);
alter table public.order_items add constraint order_items_vendor_storefront_order_id_key unique (vendor_id, storefront_id, order_id, id);
alter table public.order_items add constraint order_items_vendor_storefront_id_variant_key unique (vendor_id, storefront_id, id, variant_id);
alter table public.order_payments add constraint order_payments_vendor_storefront_order_id_key unique (vendor_id, storefront_id, order_id, id);

-- Every Storefront-owned row must reference a Storefront of the same Vendor.
alter table public.categories add constraint categories_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.tags add constraint tags_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_attributes add constraint product_attributes_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_attribute_values add constraint product_attribute_values_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.products add constraint products_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_tags add constraint product_tags_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_options add constraint product_options_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_option_values add constraint product_option_values_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_variants add constraint product_variants_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_variant_option_values add constraint product_variant_option_values_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.product_images add constraint product_images_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.inventory_items add constraint inventory_items_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.inventory_movements add constraint inventory_movements_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.vendor_payment_methods add constraint vendor_payment_methods_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.orders add constraint orders_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.order_items add constraint order_items_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.order_status_history add constraint order_status_history_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.order_payments add constraint order_payments_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.order_payment_events add constraint order_payment_events_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.invoices add constraint invoices_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.receipts add constraint receipts_storefront_vendor_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);
alter table public.storefront_settings add constraint storefront_settings_vendor_storefront_fk foreign key (vendor_id, storefront_id) references public.storefronts(vendor_id, id);

-- Storefront consistency across catalogue parent relationships.
alter table public.categories add constraint categories_storefront_parent_fk foreign key (vendor_id, storefront_id, parent_id) references public.categories(vendor_id, storefront_id, id);
alter table public.product_attribute_values add constraint product_attribute_values_storefront_attribute_fk foreign key (vendor_id, storefront_id, attribute_id) references public.product_attributes(vendor_id, storefront_id, id);
alter table public.products add constraint products_storefront_category_fk foreign key (vendor_id, storefront_id, category_id) references public.categories(vendor_id, storefront_id, id);
alter table public.product_tags add constraint product_tags_storefront_product_fk foreign key (vendor_id, storefront_id, product_id) references public.products(vendor_id, storefront_id, id);
alter table public.product_tags add constraint product_tags_storefront_tag_fk foreign key (vendor_id, storefront_id, tag_id) references public.tags(vendor_id, storefront_id, id);
alter table public.product_options add constraint product_options_storefront_product_fk foreign key (vendor_id, storefront_id, product_id) references public.products(vendor_id, storefront_id, id);
alter table public.product_options add constraint product_options_storefront_attribute_fk foreign key (vendor_id, storefront_id, attribute_id) references public.product_attributes(vendor_id, storefront_id, id);
alter table public.product_option_values add constraint product_option_values_storefront_option_fk foreign key (vendor_id, storefront_id, product_option_id) references public.product_options(vendor_id, storefront_id, id);
alter table public.product_option_values add constraint product_option_values_storefront_attribute_value_fk foreign key (vendor_id, storefront_id, attribute_value_id) references public.product_attribute_values(vendor_id, storefront_id, id);
alter table public.product_variants add constraint product_variants_storefront_product_fk foreign key (vendor_id, storefront_id, product_id) references public.products(vendor_id, storefront_id, id);
alter table public.product_variant_option_values add constraint product_variant_option_values_storefront_variant_fk foreign key (vendor_id, storefront_id, variant_id) references public.product_variants(vendor_id, storefront_id, id);
alter table public.product_variant_option_values add constraint product_variant_option_values_storefront_option_fk foreign key (vendor_id, storefront_id, product_option_id) references public.product_options(vendor_id, storefront_id, id);
alter table public.product_variant_option_values add constraint product_variant_option_values_storefront_attribute_value_fk foreign key (vendor_id, storefront_id, attribute_value_id) references public.product_attribute_values(vendor_id, storefront_id, id);
alter table public.product_variant_option_values add constraint product_variant_option_values_storefront_option_value_fk foreign key (vendor_id, storefront_id, product_option_id, attribute_value_id) references public.product_option_values(vendor_id, storefront_id, product_option_id, attribute_value_id);
alter table public.product_images add constraint product_images_storefront_product_fk foreign key (vendor_id, storefront_id, product_id) references public.products(vendor_id, storefront_id, id);
alter table public.product_images add constraint product_images_storefront_variant_fk foreign key (vendor_id, storefront_id, product_id, variant_id) references public.product_variants(vendor_id, storefront_id, product_id, id);

-- Storefront consistency across inventory, Orders and financial documents.
alter table public.inventory_items add constraint inventory_items_storefront_variant_fk foreign key (vendor_id, storefront_id, variant_id) references public.product_variants(vendor_id, storefront_id, id);
alter table public.inventory_movements add constraint inventory_movements_storefront_inventory_fk foreign key (vendor_id, storefront_id, variant_id) references public.inventory_items(vendor_id, storefront_id, variant_id);
alter table public.inventory_movements add constraint inventory_movements_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.inventory_movements add constraint inventory_movements_storefront_order_item_fk foreign key (vendor_id, storefront_id, order_id, order_item_id) references public.order_items(vendor_id, storefront_id, order_id, id);
alter table public.inventory_movements add constraint inventory_movements_storefront_item_variant_fk foreign key (vendor_id, storefront_id, order_item_id, variant_id) references public.order_items(vendor_id, storefront_id, id, variant_id);
alter table public.orders add constraint orders_storefront_payment_method_fk foreign key (vendor_id, storefront_id, selected_payment_method_id) references public.vendor_payment_methods(vendor_id, storefront_id, id);
alter table public.order_items add constraint order_items_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.order_items add constraint order_items_storefront_variant_fk foreign key (vendor_id, storefront_id, product_id, variant_id) references public.product_variants(vendor_id, storefront_id, product_id, id);
alter table public.order_status_history add constraint order_status_history_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.order_payments add constraint order_payments_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.order_payment_events add constraint order_payment_events_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.order_payment_events add constraint order_payment_events_storefront_payment_fk foreign key (vendor_id, storefront_id, order_id, order_payment_id) references public.order_payments(vendor_id, storefront_id, order_id, id);
alter table public.invoices add constraint invoices_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);
alter table public.receipts add constraint receipts_storefront_order_fk foreign key (vendor_id, storefront_id, order_id) references public.orders(vendor_id, storefront_id, id);

create index storefront_settings_vendor_idx on public.storefront_settings(vendor_id);
create index products_storefront_idx on public.products(vendor_id, storefront_id, created_at desc);
create index inventory_items_storefront_idx on public.inventory_items(vendor_id, storefront_id, variant_id);
create index orders_storefront_placed_idx on public.orders(vendor_id, storefront_id, placed_at desc, id desc);


-- Seed Storefront settings from each Vendor's current settings without changing
-- Vendor settings or the existing application behavior.
insert into public.storefront_settings (
  vendor_id, storefront_id, timezone, reservation_expiry_minutes,
  default_low_stock_threshold, flat_delivery_fee_kobo,
  free_delivery_threshold_kobo, delivery_enabled, pickup_enabled,
  invoice_due_days, invoice_terms, notification_preferences
)
select s.vendor_id, s.id, vs.timezone, vs.reservation_expiry_minutes,
       vs.default_low_stock_threshold, vs.flat_delivery_fee_kobo,
       vs.free_delivery_threshold_kobo, vs.delivery_enabled, vs.pickup_enabled,
       vs.invoice_due_days, vs.invoice_terms, vs.notification_preferences
from public.storefronts s
join public.vendor_settings vs on vs.vendor_id = s.vendor_id;

-- Root catalogue/settings rows use the existing Vendor -> Storefront mapping.
update public.categories c set storefront_id = s.id
from public.storefronts s where s.vendor_id = c.vendor_id;
update public.tags t set storefront_id = s.id
from public.storefronts s where s.vendor_id = t.vendor_id;
update public.product_attributes a set storefront_id = s.id
from public.storefronts s where s.vendor_id = a.vendor_id;
update public.vendor_payment_methods pm set storefront_id = s.id
from public.storefronts s where s.vendor_id = pm.vendor_id;
update public.orders o set storefront_id = s.id
from public.storefronts s where s.vendor_id = o.vendor_id;

-- Catalogue children inherit Storefront ownership from authoritative parents.
update public.product_attribute_values av set storefront_id = a.storefront_id
from public.product_attributes a
where a.vendor_id = av.vendor_id and a.id = av.attribute_id;
update public.products p set storefront_id = coalesce(c.storefront_id, s.id)
from public.storefronts s
left join public.categories c on c.vendor_id = s.vendor_id
where s.vendor_id = p.vendor_id
  and (p.category_id is null or c.id = p.category_id);
update public.product_tags pt set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pt.vendor_id and p.id = pt.product_id;
update public.product_options po set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = po.vendor_id and p.id = po.product_id;
update public.product_option_values pov set storefront_id = po.storefront_id
from public.product_options po
where po.vendor_id = pov.vendor_id and po.id = pov.product_option_id;
update public.product_variants pv set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pv.vendor_id and p.id = pv.product_id;
update public.product_variant_option_values pvov set storefront_id = pv.storefront_id
from public.product_variants pv
where pv.vendor_id = pvov.vendor_id and pv.id = pvov.variant_id;
update public.product_images pi set storefront_id = p.storefront_id
from public.products p
where p.vendor_id = pi.vendor_id and p.id = pi.product_id;

-- Inventory inherits through variant -> product.
update public.inventory_items ii set storefront_id = p.storefront_id
from public.product_variants pv
join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
where pv.vendor_id = ii.vendor_id and pv.id = ii.variant_id;
update public.inventory_movements im set storefront_id = p.storefront_id
from public.product_variants pv
join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
where pv.vendor_id = im.vendor_id and pv.id = im.variant_id;

-- Order children inherit Storefront ownership from their parent Order.
update public.order_items oi set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = oi.vendor_id and o.id = oi.order_id;
update public.order_status_history h set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = h.vendor_id and o.id = h.order_id;
update public.order_payments p set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = p.vendor_id and o.id = p.order_id;
update public.order_payment_events e set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = e.vendor_id and o.id = e.order_id;
update public.invoices i set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = i.vendor_id and o.id = i.order_id;
update public.receipts r set storefront_id = o.storefront_id
from public.orders o where o.vendor_id = r.vendor_id and o.id = r.order_id;

-- Fail atomically if any row could not be mapped or if parent-derived scope
-- disagrees. Nullable comparisons are NULL-safe throughout.
do $$
begin
  if exists (
    select 1 from (
      select storefront_id from public.categories union all select storefront_id from public.tags
      union all select storefront_id from public.product_attributes union all select storefront_id from public.product_attribute_values
      union all select storefront_id from public.products union all select storefront_id from public.product_tags
      union all select storefront_id from public.product_options union all select storefront_id from public.product_option_values
      union all select storefront_id from public.product_variants union all select storefront_id from public.product_variant_option_values
      union all select storefront_id from public.product_images union all select storefront_id from public.inventory_items
      union all select storefront_id from public.inventory_movements union all select storefront_id from public.vendor_payment_methods
      union all select storefront_id from public.orders union all select storefront_id from public.order_items
      union all select storefront_id from public.order_status_history union all select storefront_id from public.order_payments
      union all select storefront_id from public.order_payment_events union all select storefront_id from public.invoices
      union all select storefront_id from public.receipts
    ) mapped where storefront_id is null
  ) then raise exception '0013 backfill failed: one or more Storefront IDs are null'; end if;

  if exists (
    select 1 from public.products p join public.categories c on c.vendor_id = p.vendor_id and c.id = p.category_id
    where p.storefront_id is distinct from c.storefront_id
  ) then raise exception '0013 backfill failed: product/category Storefront mismatch'; end if;

  if exists (
    select 1 from public.product_variants pv join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
    where pv.storefront_id is distinct from p.storefront_id
  ) then raise exception '0013 backfill failed: variant/product Storefront mismatch'; end if;

  if exists (
    select 1 from public.inventory_items ii
    join public.product_variants pv on pv.vendor_id = ii.vendor_id and pv.id = ii.variant_id
    join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
    where ii.storefront_id is distinct from pv.storefront_id or ii.storefront_id is distinct from p.storefront_id
  ) then raise exception '0013 backfill failed: inventory item/variant/product Storefront mismatch'; end if;

  if exists (
    select 1 from public.inventory_movements m
    left join public.orders o on o.id = m.order_id
    left join public.order_items oi on oi.id = m.order_item_id
    join public.inventory_items ii on ii.vendor_id = m.vendor_id and ii.variant_id = m.variant_id
    join public.product_variants pv on pv.vendor_id = ii.vendor_id and pv.id = ii.variant_id
    join public.products p on p.vendor_id = pv.vendor_id and p.id = pv.product_id
    where (m.order_id is not null and (o.id is null or o.vendor_id <> m.vendor_id or o.storefront_id is distinct from m.storefront_id))
       or (m.order_item_id is not null and (oi.id is null or oi.vendor_id <> m.vendor_id
           or oi.order_id is distinct from m.order_id or oi.variant_id is distinct from m.variant_id
           or oi.storefront_id is distinct from m.storefront_id))
       or ii.storefront_id is distinct from m.storefront_id
       or pv.storefront_id is distinct from m.storefront_id
       or p.storefront_id is distinct from m.storefront_id
  ) then raise exception '0013 backfill failed: inventory movement parent or Storefront mismatch'; end if;

  if exists (
    select 1 from public.order_items oi join public.orders o on o.vendor_id = oi.vendor_id and o.id = oi.order_id
    where oi.storefront_id is distinct from o.storefront_id
  ) then raise exception '0013 backfill failed: Order item/Order Storefront mismatch'; end if;

  if exists (
    select 1 from public.order_payments p join public.orders o on o.vendor_id = p.vendor_id and o.id = p.order_id
    where p.storefront_id is distinct from o.storefront_id
  ) then raise exception '0013 backfill failed: payment/Order Storefront mismatch'; end if;

  if exists (
    select 1 from public.order_payment_events e
    join public.orders o on o.vendor_id = e.vendor_id and o.id = e.order_id
    join public.order_payments p on p.vendor_id = e.vendor_id and p.id = e.order_payment_id
    where e.storefront_id is distinct from o.storefront_id
       or p.storefront_id is distinct from o.storefront_id
       or p.order_id is distinct from e.order_id
  ) then raise exception '0013 backfill failed: payment event/Order/payment Storefront mismatch'; end if;

  if exists (
    select 1 from public.invoices i join public.orders o on o.vendor_id = i.vendor_id and o.id = i.order_id
    where i.storefront_id is distinct from o.storefront_id
  ) or exists (
    select 1 from public.receipts r join public.orders o on o.vendor_id = r.vendor_id and o.id = r.order_id
    where r.storefront_id is distinct from o.storefront_id
  ) then raise exception '0013 backfill failed: invoice or receipt Storefront mismatch'; end if;
end $$;

