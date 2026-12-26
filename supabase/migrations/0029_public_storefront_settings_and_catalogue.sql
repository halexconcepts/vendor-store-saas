create or replace function public.get_public_storefront_settings(p_slug text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select pg_catalog.jsonb_build_object(
    'storefront_id', s.id,
    'vendor_id', s.vendor_id,
    'whatsapp_number', coalesce(
      nullif(pg_catalog.btrim(s.whatsapp_number), ''),
      nullif(pg_catalog.btrim(vp.whatsapp_number), '')
    ),
    'contact_email', s.contact_email,
    'contact_phone', s.contact_phone,
    'social_links', s.social_links,
    'brand_primary_color', s.brand_primary_color,
    'brand_accent_color', s.brand_accent_color,
    'theme_key', s.theme_key,
    'announcement', s.announcement,
    'shipping_policy', s.shipping_policy,
    'return_policy', s.return_policy,
    'seo_title', s.seo_title,
    'seo_description', s.seo_description,
    'delivery_enabled', coalesce(ss.delivery_enabled, false),
    'pickup_enabled', coalesce(ss.pickup_enabled, true),
    'flat_delivery_fee_kobo', coalesce(ss.flat_delivery_fee_kobo, 0),
    'free_delivery_threshold_kobo', ss.free_delivery_threshold_kobo
  )
  from public.storefronts s
  join public.vendors v on v.id = s.vendor_id
  left join public.vendor_profiles vp on vp.vendor_id = s.vendor_id
  left join public.storefront_settings ss
    on ss.vendor_id = s.vendor_id and ss.storefront_id = s.id
  where s.slug = pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, '')))
    and s.status = 'published'
    and s.deleted_at is null
    and v.status = 'active'
  limit 1;
$$;

revoke all on function public.get_public_storefront_settings(text) from public, anon, authenticated, service_role;
grant execute on function public.get_public_storefront_settings(text) to anon, authenticated;

create or replace function app_private.is_public_product(p_product_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.products p
    join public.vendors v on v.id = p.vendor_id
    join public.storefronts s on s.vendor_id = p.vendor_id and s.id = p.storefront_id
    where p.id = p_product_id
      and p.storefront_id is not null
      and s.deleted_at is null
      and v.status = 'active'
      and s.status = 'published'
      and p.status = 'published'
      and p.visibility = 'public'
      and p.product_type in ('simple', 'variable')
  );
$$;

create or replace function app_private.is_public_variant(p_variant_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.product_variants pv
    join public.products p
      on p.vendor_id = pv.vendor_id
     and p.storefront_id = pv.storefront_id
     and p.id = pv.product_id
    join public.vendors v on v.id = p.vendor_id
    join public.storefronts s on s.vendor_id = p.vendor_id and s.id = p.storefront_id
    where pv.id = p_variant_id
      and pv.storefront_id is not null
      and s.deleted_at is null
      and v.status = 'active'
      and s.status = 'published'
      and p.status = 'published'
      and p.visibility = 'public'
      and p.product_type in ('simple', 'variable')
      and pv.is_active
      and pv.deleted_at is null
  );
$$;

revoke all on function app_private.is_public_product(uuid), app_private.is_public_variant(uuid) from public, anon, authenticated, service_role;
grant execute on function app_private.is_public_product(uuid), app_private.is_public_variant(uuid) to anon, authenticated;

create or replace function public.get_public_storefront_catalog(p_slug text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_vendor_id uuid;
  v_storefront_id uuid;
  v_products jsonb;
begin
  select s.vendor_id, s.id
  into v_vendor_id, v_storefront_id
  from public.storefronts s
  join public.vendors v on v.id = s.vendor_id
  where s.slug = pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, '')))
    and s.status = 'published'
    and s.deleted_at is null
    and v.status = 'active'
  limit 1;

  if v_storefront_id is null then
    return pg_catalog.jsonb_build_object('storefront_id', null, 'products', '[]'::jsonb);
  end if;

  select coalesce(pg_catalog.jsonb_agg(
    pg_catalog.jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'product_type', p.product_type,
      'short_description', p.short_description,
      'product_variants', coalesce((
        select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'id', pv.id,
          'name', pv.name,
          'sku', pv.sku,
          'price_kobo', pv.price_kobo,
          'sale_price_kobo', pv.sale_price_kobo,
          'is_default', pv.is_default,
          'is_active', pv.is_active,
          'deleted_at', pv.deleted_at,
          'in_stock', coalesce(av.in_stock, true),
          'purchasable', coalesce(av.purchasable, true)
        ) order by pv.position, pv.id)
        from public.product_variants pv
        left join lateral public.get_storefront_variant_availability(pv.id) av on true
        where pv.vendor_id = v_vendor_id
          and pv.storefront_id = v_storefront_id
          and pv.product_id = p.id
          and pv.is_active
          and pv.deleted_at is null
      ), '[]'::jsonb)
    ) order by p.name, p.id
  ), '[]'::jsonb)
  into v_products
  from public.products p
  where p.vendor_id = v_vendor_id
    and p.storefront_id = v_storefront_id
    and p.status = 'published'
    and p.visibility = 'public'
    and p.product_type in ('simple', 'variable');

  return pg_catalog.jsonb_build_object('storefront_id', v_storefront_id, 'products', v_products);
end;
$$;

revoke all on function public.get_public_storefront_catalog(text) from public, anon, authenticated, service_role;
grant execute on function public.get_public_storefront_catalog(text) to anon, authenticated;
