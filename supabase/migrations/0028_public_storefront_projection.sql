create or replace function public.get_public_storefront(p_slug text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select pg_catalog.jsonb_build_object(
    'id', s.id,
    'vendor_id', s.vendor_id,
    'display_name', s.display_name,
    'tagline', s.tagline,
    'about', s.about,
    'status', s.status
  )
  from public.storefronts s
  join public.vendors v on v.id = s.vendor_id
  where s.slug = pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug, '')))
    and s.status = 'published'
    and s.deleted_at is null
    and v.status = 'active'
  limit 1;
$$;

revoke all on function public.get_public_storefront(text) from public, anon, authenticated, service_role;
grant execute on function public.get_public_storefront(text) to anon, authenticated;
