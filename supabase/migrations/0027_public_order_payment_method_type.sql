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
    'payment_method_type',o.payment_method_type_snapshot,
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
