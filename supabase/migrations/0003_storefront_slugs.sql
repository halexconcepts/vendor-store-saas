create table public.storefronts (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null unique references public.vendors(id) on delete cascade,
  slug text not null unique check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  status text not null default 'draft' check (status in ('draft', 'published', 'suspended', 'disabled')),
  display_name text,
  tagline text,
  about text,
  logo_storage_key text,
  banner_storage_key text,
  brand_primary_color text check (brand_primary_color is null or brand_primary_color ~ '^#[0-9A-Fa-f]{6}$'),
  brand_accent_color text check (brand_accent_color is null or brand_accent_color ~ '^#[0-9A-Fa-f]{6}$'),
  theme_key text,
  whatsapp_number text,
  contact_email text,
  contact_phone text,
  social_links jsonb not null default '{}'::jsonb check (jsonb_typeof(social_links) = 'object'),
  announcement text,
  shipping_policy text,
  return_policy text,
  seo_title text,
  seo_description text,
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.reserved_slugs (
  slug text primary key check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  reason text not null check (reason in ('system', 'previous_storefront', 'manual')),
  previous_vendor_id uuid references public.vendors(id) on delete set null,
  note text,
  created_at timestamptz not null default now()
);

create index reserved_slugs_previous_vendor_id_idx on public.reserved_slugs (previous_vendor_id);

create or replace function app_private.normalize_storefront_slug()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.slug := pg_catalog.lower(pg_catalog.btrim(new.slug));

  if exists (
    select 1
    from public.reserved_slugs rs
    where rs.slug = new.slug
  ) then
    raise exception 'storefront slug is reserved'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create or replace function app_private.normalize_reserved_slug()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  new.slug := pg_catalog.lower(pg_catalog.btrim(new.slug));
  return new;
end;
$$;

create or replace function app_private.is_storefront_public(p_vendor_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.vendors v
    join public.storefronts s on s.vendor_id = v.id
    where v.id = p_vendor_id
      and v.status = 'active'
      and s.status = 'published'
  );
$$;

create trigger storefronts_normalize_slug
before insert or update on public.storefronts
for each row execute function app_private.normalize_storefront_slug();

create trigger storefronts_set_updated_at
before update on public.storefronts
for each row execute function app_private.set_updated_at();

create trigger storefronts_prevent_vendor_id_change
before update on public.storefronts
for each row execute function app_private.prevent_vendor_id_change();

create trigger reserved_slugs_normalize_slug
before insert or update on public.reserved_slugs
for each row execute function app_private.normalize_reserved_slug();

insert into public.reserved_slugs (slug, reason)
values
  ('admin', 'system'),
  ('api', 'system'),
  ('app', 'system'),
  ('dashboard', 'system'),
  ('login', 'system'),
  ('signup', 'system'),
  ('store', 'system'),
  ('products', 'system'),
  ('orders', 'system'),
  ('checkout', 'system'),
  ('support', 'system'),
  ('docs', 'system'),
  ('terms', 'system'),
  ('privacy', 'system'),
  ('www', 'system'),
  ('assets', 'system');

alter table public.storefronts enable row level security;
alter table public.reserved_slugs enable row level security;

create policy storefronts_select_public
on public.storefronts
for select
to anon
using (app_private.is_storefront_public(vendor_id));

create policy storefronts_select_accessible
on public.storefronts
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

revoke all on table public.storefronts from public, anon, authenticated, service_role;
revoke all on table public.reserved_slugs from public, anon, authenticated, service_role;

grant select on table public.storefronts to anon, authenticated, service_role;
grant select on table public.reserved_slugs to service_role;

revoke all on function app_private.is_storefront_public(uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.normalize_storefront_slug() from public, anon, authenticated, service_role;
revoke all on function app_private.normalize_reserved_slug() from public, anon, authenticated, service_role;

grant execute on function app_private.is_storefront_public(uuid) to anon, authenticated;
