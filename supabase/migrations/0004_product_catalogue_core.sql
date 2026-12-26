create table public.categories (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  parent_id uuid,
  name text not null check (btrim(name) <> ''),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  description text,
  image_storage_key text,
  position integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (vendor_id, id)
);

alter table public.categories
  add constraint categories_vendor_parent_fkey
  foreign key (vendor_id, parent_id)
  references public.categories (vendor_id, id);

create table public.tags (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  name text not null check (btrim(name) <> ''),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  deleted_at timestamptz,
  unique (vendor_id, id)
);

create table public.product_attributes (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  name text not null check (btrim(name) <> ''),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  input_type text not null default 'select' check (input_type in ('select', 'color')),
  unit text,
  position integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id)
);

create table public.product_attribute_values (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  attribute_id uuid not null,
  value text not null check (btrim(value) <> ''),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  color_hex text check (color_hex is null or color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  position integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (attribute_id, slug),
  foreign key (vendor_id, attribute_id)
    references public.product_attributes (vendor_id, id)
);

create table public.products (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  category_id uuid,
  name text not null check (btrim(name) <> ''),
  slug text not null check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  product_type text not null default 'simple' check (product_type in ('simple', 'variable', 'digital')),
  status text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  visibility text not null default 'public' check (visibility in ('public', 'hidden')),
  is_featured boolean not null default false,
  short_description text,
  description text,
  min_price_kobo bigint,
  max_price_kobo bigint,
  currency text not null default 'NGN' check (currency = 'NGN'),
  search_vector tsvector,
  published_at timestamptz,
  archived_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  check (min_price_kobo is null or min_price_kobo >= 0),
  check (max_price_kobo is null or max_price_kobo >= 0),
  check (
    min_price_kobo is null
    or max_price_kobo is null
    or min_price_kobo <= max_price_kobo
  ),
  foreign key (vendor_id, category_id)
    references public.categories (vendor_id, id)
);

create table public.product_tags (
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  product_id uuid not null,
  tag_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (product_id, tag_id),
  foreign key (vendor_id, product_id)
    references public.products (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, tag_id)
    references public.tags (vendor_id, id)
    on delete cascade
);

create table public.product_options (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  product_id uuid not null,
  attribute_id uuid not null,
  position integer not null default 0,
  created_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (product_id, attribute_id),
  foreign key (vendor_id, product_id)
    references public.products (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, attribute_id)
    references public.product_attributes (vendor_id, id)
);

create table public.product_option_values (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  product_option_id uuid not null,
  attribute_value_id uuid not null,
  position integer not null default 0,
  created_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (product_option_id, attribute_value_id),
  unique (vendor_id, product_option_id, attribute_value_id),
  foreign key (vendor_id, product_option_id)
    references public.product_options (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, attribute_value_id)
    references public.product_attribute_values (vendor_id, id)
);

create table public.product_variants (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  product_id uuid not null,
  name text,
  sku text,
  price_kobo bigint not null check (price_kobo >= 0),
  sale_price_kobo bigint check (sale_price_kobo is null or sale_price_kobo >= 0),
  weight_grams integer check (weight_grams is null or weight_grams > 0),
  length_cm numeric(8, 2) check (length_cm is null or length_cm > 0),
  width_cm numeric(8, 2) check (width_cm is null or width_cm > 0),
  height_cm numeric(8, 2) check (height_cm is null or height_cm > 0),
  is_default boolean not null default false,
  is_active boolean not null default true,
  position integer not null default 0,
  variant_key text not null check (variant_key <> ''),
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, id),
  unique (vendor_id, product_id, id),
  unique (product_id, variant_key),
  check (sale_price_kobo is null or sale_price_kobo < price_kobo),
  foreign key (vendor_id, product_id)
    references public.products (vendor_id, id)
    on delete cascade
);

create unique index product_variants_vendor_sku_key
  on public.product_variants (vendor_id, lower(sku))
  where sku is not null and deleted_at is null;

create unique index product_variants_one_default_key
  on public.product_variants (product_id)
  where is_default and deleted_at is null;

create table public.product_variant_option_values (
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  variant_id uuid not null,
  product_option_id uuid not null,
  attribute_value_id uuid not null,
  created_at timestamptz not null default now(),
  primary key (variant_id, product_option_id),
  unique (vendor_id, variant_id, product_option_id),
  foreign key (vendor_id, variant_id)
    references public.product_variants (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, product_option_id)
    references public.product_options (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, attribute_value_id)
    references public.product_attribute_values (vendor_id, id),
  foreign key (product_option_id, attribute_value_id)
    references public.product_option_values (product_option_id, attribute_value_id)
);

create table public.product_images (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  product_id uuid not null,
  variant_id uuid,
  r2_key text not null check (btrim(r2_key) <> ''),
  alt_text text,
  mime_type text not null check (mime_type in ('image/jpeg', 'image/png', 'image/webp', 'image/avif')),
  width_px integer check (width_px is null or width_px > 0),
  height_px integer check (height_px is null or height_px > 0),
  size_bytes integer not null check (size_bytes > 0),
  position integer not null default 0,
  is_primary boolean not null default false,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (vendor_id, product_id)
    references public.products (vendor_id, id)
    on delete cascade,
  foreign key (vendor_id, product_id, variant_id)
    references public.product_variants (vendor_id, product_id, id)
);

create unique index categories_vendor_slug_key
  on public.categories (vendor_id, slug)
  where deleted_at is null and is_active;

create index categories_vendor_parent_idx
  on public.categories (vendor_id, parent_id);

create index categories_vendor_position_idx
  on public.categories (vendor_id, position);

create unique index tags_vendor_slug_key
  on public.tags (vendor_id, slug)
  where deleted_at is null;

create index tags_vendor_idx
  on public.tags (vendor_id);

create index product_tags_vendor_product_idx
  on public.product_tags (vendor_id, product_id);

create index product_tags_vendor_tag_idx
  on public.product_tags (vendor_id, tag_id);

create unique index products_vendor_slug_key
  on public.products (vendor_id, slug);

create index products_vendor_category_idx
  on public.products (vendor_id, category_id);

create index products_public_listing_idx
  on public.products (vendor_id, status, visibility)
  where status = 'published';

create index products_featured_idx
  on public.products (vendor_id, is_featured)
  where is_featured and status = 'published' and visibility = 'public';

create index products_price_range_idx
  on public.products (vendor_id, min_price_kobo, max_price_kobo);

create index products_search_vector_idx
  on public.products using gin (search_vector);

create unique index product_attributes_vendor_slug_key
  on public.product_attributes (vendor_id, slug);

create index product_attributes_vendor_position_idx
  on public.product_attributes (vendor_id, position);

create index product_attribute_values_vendor_attribute_idx
  on public.product_attribute_values (vendor_id, attribute_id);

create index product_options_vendor_product_idx
  on public.product_options (vendor_id, product_id);

create index product_options_vendor_attribute_idx
  on public.product_options (vendor_id, attribute_id);

create index product_option_values_vendor_option_idx
  on public.product_option_values (vendor_id, product_option_id);

create index product_option_values_vendor_attribute_value_idx
  on public.product_option_values (vendor_id, attribute_value_id);

create index product_variants_product_active_idx
  on public.product_variants (product_id, is_active);

create index product_variants_vendor_price_idx
  on public.product_variants (vendor_id, price_kobo);

create index product_variant_option_values_vendor_variant_idx
  on public.product_variant_option_values (vendor_id, variant_id);

create index product_variant_option_values_vendor_option_idx
  on public.product_variant_option_values (vendor_id, product_option_id);

create index product_variant_option_values_vendor_attribute_value_idx
  on public.product_variant_option_values (vendor_id, attribute_value_id);

create index product_variant_option_values_option_value_idx
  on public.product_variant_option_values (product_option_id, attribute_value_id);

create unique index product_images_one_primary_gallery_key
  on public.product_images (product_id)
  where variant_id is null and is_primary and deleted_at is null;

create unique index product_images_one_primary_variant_key
  on public.product_images (variant_id)
  where variant_id is not null and is_primary and deleted_at is null;

create index product_images_vendor_product_position_idx
  on public.product_images (vendor_id, product_id, position);

create index product_images_product_variant_position_idx
  on public.product_images (product_id, variant_id, position);

create or replace function app_private.normalize_catalog_slug()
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

create or replace function app_private.prevent_category_cycle()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_parent uuid := new.parent_id;
  v_depth integer := 0;
begin
  if tg_op = 'UPDATE' and new.parent_id is not distinct from old.parent_id then
    return new;
  end if;

  if new.parent_id is null then
    return new;
  end if;

  loop
    exit when v_parent is null;

    if v_parent = new.id then
      raise exception 'category cannot be its own parent'
        using errcode = '23514';
    end if;

    v_depth := v_depth + 1;
    if v_depth > 100 then
      raise exception 'category parent chain exceeds 100 levels'
        using errcode = '23514';
    end if;

    select c.parent_id
    into v_parent
    from public.categories c
    where c.id = v_parent;
  end loop;

  return new;
end;
$$;

create or replace function app_private.rebuild_product_search_vector(p_product_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $$
  update public.products p
  set search_vector = pg_catalog.to_tsvector(
    'english',
    pg_catalog.concat_ws(
      ' ',
      p.name,
      p.short_description,
      p.description,
      (
        select pg_catalog.string_agg(t.name, ' ')
        from public.product_tags pt
        join public.tags t on t.id = pt.tag_id
        where pt.product_id = p.id
          and t.deleted_at is null
      )
    )
  )
  where p.id = p_product_id;
$$;

create or replace function app_private.products_set_search_vector()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if tg_op = 'INSERT'
    or new.name is distinct from old.name
    or new.short_description is distinct from old.short_description
    or new.description is distinct from old.description
  then
    new.search_vector := pg_catalog.to_tsvector(
      'english',
      pg_catalog.concat_ws(
        ' ',
        new.name,
        new.short_description,
        new.description,
        (
          select pg_catalog.string_agg(t.name, ' ')
          from public.product_tags pt
          join public.tags t on t.id = pt.tag_id
          where pt.product_id = new.id
            and t.deleted_at is null
        )
      )
    );
  end if;

  return new;
end;
$$;

create or replace function app_private.refresh_product_search_vector()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_product_id uuid;
begin
  if tg_op = 'DELETE' then
    v_product_id := old.product_id;
  else
    v_product_id := new.product_id;
  end if;

  perform app_private.rebuild_product_search_vector(v_product_id);

  if tg_op = 'UPDATE' and old.product_id is distinct from new.product_id then
    perform app_private.rebuild_product_search_vector(old.product_id);
  end if;

  return coalesce(new, old);
end;
$$;

create or replace function app_private.recalc_product_price_for(p_product_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $$
  update public.products p
  set min_price_kobo = s.min_price,
      max_price_kobo = s.max_price
  from (
    select
      pg_catalog.min(coalesce(v.sale_price_kobo, v.price_kobo)) as min_price,
      pg_catalog.max(coalesce(v.sale_price_kobo, v.price_kobo)) as max_price
    from public.product_variants v
    where v.product_id = p_product_id
      and v.is_active
      and v.deleted_at is null
  ) s
  where p.id = p_product_id
    and (p.min_price_kobo is distinct from s.min_price
      or p.max_price_kobo is distinct from s.max_price);
$$;

create or replace function app_private.recalc_product_price_range()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_product_id uuid;
begin
  if tg_op = 'UPDATE' and old.product_id is distinct from new.product_id then
    perform app_private.recalc_product_price_for(old.product_id);
  end if;

  if tg_op = 'DELETE' then
    v_product_id := old.product_id;
  else
    v_product_id := new.product_id;
  end if;

  perform app_private.recalc_product_price_for(v_product_id);
  return coalesce(new, old);
end;
$$;

create or replace function app_private.products_set_status_timestamps()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status = 'published' and new.published_at is null then
      new.published_at := pg_catalog.now();
    end if;

    if new.status = 'archived' and new.archived_at is null then
      new.archived_at := pg_catalog.now();
    end if;

    return new;
  end if;

  if new.status = 'published' and old.status is distinct from 'published' then
    if new.published_at is null then
      new.published_at := pg_catalog.now();
    end if;
  end if;

  if new.status = 'archived' and old.status is distinct from 'archived' then
    if new.archived_at is null then
      new.archived_at := pg_catalog.now();
    end if;
  elsif new.status is distinct from 'archived' and old.status = 'archived' then
    new.archived_at := null;
  end if;

  return new;
end;
$$;

create or replace function app_private.prevent_invalid_product_type_change()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.product_type is distinct from old.product_type then
    if old.product_type = 'variable' and new.product_type in ('simple', 'digital') then
      if exists (
        select 1
        from public.product_variants v
        where v.product_id = new.id
          and v.is_active
          and v.deleted_at is null
          and not v.is_default
      ) then
        raise exception 'cannot change product type while active variations exist'
          using errcode = '23514';
      end if;
    end if;
  end if;

  return new;
end;
$$;

create or replace function app_private.enforce_variant_product_rules()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_type text;
  v_status text;
begin
  select p.product_type, p.status
  into v_type, v_status
  from public.products p
  where p.id = new.product_id;

  if v_type is null then
    raise exception 'product not found for variation'
      using errcode = '23503';
  end if;

  if v_type in ('simple', 'digital') then
    if not new.is_default then
      raise exception 'simple and digital products require a default variation'
        using errcode = '23514';
    end if;

    if new.variant_key is distinct from '__default__' then
      raise exception 'default variation variant_key must be __default__'
        using errcode = '23514';
    end if;
  elsif v_type = 'variable' then
    if new.is_default then
      raise exception 'variable products cannot have a default variation'
        using errcode = '23514';
    end if;
  end if;

  if v_status = 'published'
    and new.deleted_at is null
    and (new.sku is null or pg_catalog.btrim(new.sku) = '')
  then
    raise exception 'sku is required for variations of published products'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create or replace function app_private.validate_option_value_link()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_option_attribute uuid;
  v_value_attribute uuid;
begin
  select o.attribute_id
  into v_option_attribute
  from public.product_options o
  where o.id = new.product_option_id;

  select av.attribute_id
  into v_value_attribute
  from public.product_attribute_values av
  where av.id = new.attribute_value_id;

  if v_option_attribute is null or v_value_attribute is null then
    raise exception 'product option or attribute value not found'
      using errcode = '23503';
  end if;

  if v_option_attribute is distinct from v_value_attribute then
    raise exception 'attribute value does not belong to the option attribute'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create or replace function app_private.validate_variant_option_link()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_variant_product uuid;
  v_option_product uuid;
  v_option_attribute uuid;
  v_value_attribute uuid;
  v_type text;
begin
  select v.product_id
  into v_variant_product
  from public.product_variants v
  where v.id = new.variant_id;

  select o.product_id, o.attribute_id
  into v_option_product, v_option_attribute
  from public.product_options o
  where o.id = new.product_option_id;

  select av.attribute_id
  into v_value_attribute
  from public.product_attribute_values av
  where av.id = new.attribute_value_id;

  if v_variant_product is null or v_option_product is null or v_value_attribute is null then
    raise exception 'variation, product option, or attribute value not found'
      using errcode = '23503';
  end if;

  if v_variant_product is distinct from v_option_product then
    raise exception 'product option does not belong to the variation product'
      using errcode = '23514';
  end if;

  if v_option_attribute is distinct from v_value_attribute then
    raise exception 'attribute value does not belong to the option attribute'
      using errcode = '23514';
  end if;

  select p.product_type
  into v_type
  from public.products p
  where p.id = v_variant_product;

  if v_type in ('simple', 'digital') then
    raise exception 'simple and digital variations cannot have option values'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create or replace function app_private.recompute_variant_key()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_product_id uuid;
  v_is_default boolean;
  v_key text;
  v_variant_id uuid;
begin
  if tg_op = 'UPDATE' and old.variant_id is distinct from new.variant_id then
    select v.product_id, v.is_default
    into v_product_id, v_is_default
    from public.product_variants v
    where v.id = old.variant_id;

    if v_product_id is not null and not v_is_default then
      select pg_catalog.string_agg(
        a.slug || ':' || av.slug,
        '|' order by o.position, o.id
      )
      into v_key
      from public.product_variant_option_values pvol
      join public.product_options o on o.id = pvol.product_option_id
      join public.product_attribute_values av on av.id = pvol.attribute_value_id
      join public.product_attributes a on a.id = o.attribute_id
      where pvol.variant_id = old.variant_id;

      if v_key is null or v_key = '' then
        v_key := '__' || old.variant_id::text;
      end if;

      update public.product_variants v
      set variant_key = v_key
      where v.id = old.variant_id
        and v.variant_key is distinct from v_key;
    end if;
  end if;

  if tg_op = 'DELETE' then
    v_variant_id := old.variant_id;
  else
    v_variant_id := new.variant_id;
  end if;

  select v.product_id, v.is_default
  into v_product_id, v_is_default
  from public.product_variants v
  where v.id = v_variant_id;

  if v_product_id is null or v_is_default then
    return coalesce(new, old);
  end if;

  select pg_catalog.string_agg(
    a.slug || ':' || av.slug,
    '|' order by o.position, o.id
  )
  into v_key
  from public.product_variant_option_values pvol
  join public.product_options o on o.id = pvol.product_option_id
  join public.product_attribute_values av on av.id = pvol.attribute_value_id
  join public.product_attributes a on a.id = o.attribute_id
  where pvol.variant_id = v_variant_id;

  if v_key is null or v_key = '' then
    v_key := '__' || v_variant_id::text;
  end if;

  update public.product_variants v
  set variant_key = v_key
  where v.id = v_variant_id
    and v.variant_key is distinct from v_key;

  return coalesce(new, old);
end;
$$;

create or replace function app_private.check_product_variant_completeness(p_product_id uuid)
returns void
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_type text;
  v_status text;
  v_default_count integer;
  v_option_count integer;
  v_incomplete_count integer;
begin
  select p.product_type, p.status
  into v_type, v_status
  from public.products p
  where p.id = p_product_id;

  if v_type is null or v_status <> 'published' then
    return;
  end if;

  if exists (
    select 1
    from public.product_variants v
    where v.product_id = p_product_id
      and v.is_active
      and v.deleted_at is null
      and (v.sku is null or pg_catalog.btrim(v.sku) = '')
  ) then
    raise exception 'published product variations require a sku'
      using errcode = '23514';
  end if;

  if v_type in ('simple', 'digital') then
    select pg_catalog.count(*)
    into v_default_count
    from public.product_variants v
    where v.product_id = p_product_id
      and v.is_default
      and v.is_active
      and v.deleted_at is null;

    if v_default_count <> 1 then
      raise exception 'published simple or digital product must have exactly one active default variation'
        using errcode = '23514';
    end if;

    if exists (
      select 1
      from public.product_variant_option_values pvol
      join public.product_variants v on v.id = pvol.variant_id
      where v.product_id = p_product_id
        and v.deleted_at is null
    ) then
      raise exception 'simple and digital variations cannot have option values'
        using errcode = '23514';
    end if;
  else
    select pg_catalog.count(*)
    into v_option_count
    from public.product_options o
    where o.product_id = p_product_id;

    if v_option_count = 0 then
      raise exception 'published variable product must have at least one product option'
        using errcode = '23514';
    end if;

    if exists (
      select 1
      from public.product_variants v
      where v.product_id = p_product_id
        and v.is_default
        and v.deleted_at is null
    ) then
      raise exception 'published variable product cannot have a default variation'
        using errcode = '23514';
    end if;

    if not exists (
      select 1
      from public.product_variants v
      where v.product_id = p_product_id
        and v.is_active
        and v.deleted_at is null
    ) then
      raise exception 'published variable product must have at least one active variation'
        using errcode = '23514';
    end if;

    select pg_catalog.count(*)
    into v_incomplete_count
    from public.product_variants v
    where v.product_id = p_product_id
      and v.is_active
      and v.deleted_at is null
      and (
        select pg_catalog.count(*)
        from public.product_variant_option_values pvol
        where pvol.variant_id = v.id
      ) <> v_option_count;

    if v_incomplete_count > 0 then
      raise exception 'every active variation must include one value for each product option'
        using errcode = '23514';
    end if;
  end if;
end;
$$;

create or replace function app_private.check_catalog_completeness_trigger()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_product_id uuid;
  v_old_product_id uuid;
  v_variant_id uuid;
begin
  if tg_table_name = 'products' then
    if tg_op = 'DELETE' then
      v_product_id := old.id;
    else
      v_product_id := new.id;
    end if;
  elsif tg_table_name = 'product_options' then
    if tg_op = 'DELETE' then
      v_product_id := old.product_id;
    else
      v_product_id := new.product_id;
    end if;
  elsif tg_table_name = 'product_variants' then
    if tg_op = 'DELETE' then
      v_product_id := old.product_id;
    else
      v_product_id := new.product_id;
    end if;
  else
    if tg_op = 'DELETE' then
      v_variant_id := old.variant_id;
    else
      v_variant_id := new.variant_id;
    end if;

    if tg_op = 'UPDATE' and old.variant_id is distinct from new.variant_id then
      select v.product_id
      into v_old_product_id
      from public.product_variants v
      where v.id = old.variant_id;

      if v_old_product_id is not null then
        perform app_private.check_product_variant_completeness(v_old_product_id);
      end if;
    end if;

    select v.product_id
    into v_product_id
    from public.product_variants v
    where v.id = v_variant_id;
  end if;

  if v_product_id is not null then
    perform app_private.check_product_variant_completeness(v_product_id);
  end if;

  return coalesce(new, old);
end;
$$;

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
    join public.storefronts s on s.vendor_id = p.vendor_id
    where p.id = p_product_id
      and v.status = 'active'
      and s.status = 'published'
      and p.status = 'published'
      and p.visibility = 'public'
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
    join public.products p on p.id = pv.product_id
    join public.vendors v on v.id = p.vendor_id
    join public.storefronts s on s.vendor_id = p.vendor_id
    where pv.id = p_variant_id
      and v.status = 'active'
      and s.status = 'published'
      and p.status = 'published'
      and p.visibility = 'public'
      and pv.is_active
      and pv.deleted_at is null
  );
$$;

create trigger categories_normalize_slug
before insert or update on public.categories
for each row execute function app_private.normalize_catalog_slug();

create trigger categories_prevent_cycle
before insert or update on public.categories
for each row execute function app_private.prevent_category_cycle();

create trigger categories_set_updated_at
before update on public.categories
for each row execute function app_private.set_updated_at();

create trigger categories_prevent_vendor_id_change
before update on public.categories
for each row execute function app_private.prevent_vendor_id_change();

create trigger tags_normalize_slug
before insert or update on public.tags
for each row execute function app_private.normalize_catalog_slug();

create trigger tags_set_updated_at
before update on public.tags
for each row execute function app_private.set_updated_at();

create trigger tags_prevent_vendor_id_change
before update on public.tags
for each row execute function app_private.prevent_vendor_id_change();

create trigger product_attributes_normalize_slug
before insert or update on public.product_attributes
for each row execute function app_private.normalize_catalog_slug();

create trigger product_attributes_set_updated_at
before update on public.product_attributes
for each row execute function app_private.set_updated_at();

create trigger product_attributes_prevent_vendor_id_change
before update on public.product_attributes
for each row execute function app_private.prevent_vendor_id_change();

create trigger product_attribute_values_normalize_slug
before insert or update on public.product_attribute_values
for each row execute function app_private.normalize_catalog_slug();

create trigger product_attribute_values_set_updated_at
before update on public.product_attribute_values
for each row execute function app_private.set_updated_at();

create trigger product_attribute_values_prevent_vendor_id_change
before update on public.product_attribute_values
for each row execute function app_private.prevent_vendor_id_change();

create trigger products_set_search_vector
before insert or update on public.products
for each row execute function app_private.products_set_search_vector();

create trigger products_set_status_timestamps
before insert or update on public.products
for each row execute function app_private.products_set_status_timestamps();

create trigger products_prevent_invalid_type_change
before update on public.products
for each row execute function app_private.prevent_invalid_product_type_change();

create trigger products_set_updated_at
before update on public.products
for each row execute function app_private.set_updated_at();

create trigger products_prevent_vendor_id_change
before update on public.products
for each row execute function app_private.prevent_vendor_id_change();

create trigger product_tags_refresh_search_vector
after insert or update or delete on public.product_tags
for each row execute function app_private.refresh_product_search_vector();

create trigger product_variants_enforce_product_rules
before insert or update on public.product_variants
for each row execute function app_private.enforce_variant_product_rules();

create trigger product_variants_recalc_price_range
after insert or update or delete on public.product_variants
for each row execute function app_private.recalc_product_price_range();

create trigger product_variants_set_updated_at
before update on public.product_variants
for each row execute function app_private.set_updated_at();

create trigger product_variants_prevent_vendor_id_change
before update on public.product_variants
for each row execute function app_private.prevent_vendor_id_change();

create trigger product_option_values_validate_link
before insert or update on public.product_option_values
for each row execute function app_private.validate_option_value_link();

create trigger product_variant_option_values_validate_link
before insert or update on public.product_variant_option_values
for each row execute function app_private.validate_variant_option_link();

create trigger product_variant_option_values_recompute_key
after insert or update or delete on public.product_variant_option_values
for each row execute function app_private.recompute_variant_key();

create trigger product_images_set_updated_at
before update on public.product_images
for each row execute function app_private.set_updated_at();

create trigger product_images_prevent_vendor_id_change
before update on public.product_images
for each row execute function app_private.prevent_vendor_id_change();

create constraint trigger products_check_completeness
after insert or update of status, product_type on public.products
deferrable initially deferred
for each row
execute function app_private.check_catalog_completeness_trigger();

create constraint trigger product_variants_check_completeness
after insert or update or delete on public.product_variants
deferrable initially deferred
for each row
execute function app_private.check_catalog_completeness_trigger();

create constraint trigger product_options_check_completeness
after insert or update or delete on public.product_options
deferrable initially deferred
for each row
execute function app_private.check_catalog_completeness_trigger();

create constraint trigger product_variant_option_values_check_completeness
after insert or update or delete on public.product_variant_option_values
deferrable initially deferred
for each row
execute function app_private.check_catalog_completeness_trigger();

alter table public.categories enable row level security;
alter table public.tags enable row level security;
alter table public.product_attributes enable row level security;
alter table public.product_attribute_values enable row level security;
alter table public.products enable row level security;
alter table public.product_tags enable row level security;
alter table public.product_options enable row level security;
alter table public.product_option_values enable row level security;
alter table public.product_variants enable row level security;
alter table public.product_variant_option_values enable row level security;
alter table public.product_images enable row level security;

create policy categories_select_public
on public.categories
for select
to anon
using (
  is_active
  and deleted_at is null
  and app_private.is_storefront_public(vendor_id)
);

create policy categories_select_accessible
on public.categories
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy categories_insert_catalog
on public.categories
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy categories_update_catalog
on public.categories
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy tags_select_public
on public.tags
for select
to anon
using (
  deleted_at is null
  and app_private.is_storefront_public(vendor_id)
);

create policy tags_select_accessible
on public.tags
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy tags_insert_catalog
on public.tags
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy tags_update_catalog
on public.tags
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attributes_select_public
on public.product_attributes
for select
to anon
using (app_private.is_storefront_public(vendor_id));

create policy product_attributes_select_accessible
on public.product_attributes
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_attributes_insert_catalog
on public.product_attributes
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attributes_update_catalog
on public.product_attributes
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attributes_delete_catalog
on public.product_attributes
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attribute_values_select_public
on public.product_attribute_values
for select
to anon
using (app_private.is_storefront_public(vendor_id));

create policy product_attribute_values_select_accessible
on public.product_attribute_values
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_attribute_values_insert_catalog
on public.product_attribute_values
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attribute_values_update_catalog
on public.product_attribute_values
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_attribute_values_delete_catalog
on public.product_attribute_values
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy products_select_public
on public.products
for select
to anon
using (app_private.is_public_product(id));

create policy products_select_accessible
on public.products
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy products_insert_catalog
on public.products
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy products_update_catalog
on public.products
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_tags_select_public
on public.product_tags
for select
to anon
using (
  app_private.is_public_product(product_id)
  and exists (
    select 1
    from public.tags t
    where t.id = tag_id
      and t.deleted_at is null
  )
);

create policy product_tags_select_accessible
on public.product_tags
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_tags_insert_catalog
on public.product_tags
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_tags_update_catalog
on public.product_tags
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_tags_delete_catalog
on public.product_tags
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_options_select_public
on public.product_options
for select
to anon
using (app_private.is_public_product(product_id));

create policy product_options_select_accessible
on public.product_options
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_options_insert_catalog
on public.product_options
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_options_update_catalog
on public.product_options
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_options_delete_catalog
on public.product_options
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_option_values_select_public
on public.product_option_values
for select
to anon
using (
  exists (
    select 1
    from public.product_options o
    where o.id = product_option_id
      and app_private.is_public_product(o.product_id)
  )
);

create policy product_option_values_select_accessible
on public.product_option_values
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_option_values_insert_catalog
on public.product_option_values
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_option_values_update_catalog
on public.product_option_values
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_option_values_delete_catalog
on public.product_option_values
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_variants_select_public
on public.product_variants
for select
to anon
using (app_private.is_public_variant(id));

create policy product_variants_select_accessible
on public.product_variants
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_variants_insert_catalog
on public.product_variants
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_variants_update_catalog
on public.product_variants
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_variant_option_values_select_public
on public.product_variant_option_values
for select
to anon
using (app_private.is_public_variant(variant_id));

create policy product_variant_option_values_select_accessible
on public.product_variant_option_values
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_variant_option_values_insert_catalog
on public.product_variant_option_values
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_variant_option_values_update_catalog
on public.product_variant_option_values
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_variant_option_values_delete_catalog
on public.product_variant_option_values
for delete
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_images_select_public
on public.product_images
for select
to anon
using (
  deleted_at is null
  and app_private.is_public_product(product_id)
);

create policy product_images_select_accessible
on public.product_images
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy product_images_insert_catalog
on public.product_images
for insert
to authenticated
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

create policy product_images_update_catalog
on public.product_images
for update
to authenticated
using (app_private.has_vendor_permission(vendor_id, 'catalog:manage'))
with check (app_private.has_vendor_permission(vendor_id, 'catalog:manage'));

revoke all on table public.categories from public, anon, authenticated, service_role;
revoke all on table public.tags from public, anon, authenticated, service_role;
revoke all on table public.product_attributes from public, anon, authenticated, service_role;
revoke all on table public.product_attribute_values from public, anon, authenticated, service_role;
revoke all on table public.products from public, anon, authenticated, service_role;
revoke all on table public.product_tags from public, anon, authenticated, service_role;
revoke all on table public.product_options from public, anon, authenticated, service_role;
revoke all on table public.product_option_values from public, anon, authenticated, service_role;
revoke all on table public.product_variants from public, anon, authenticated, service_role;
revoke all on table public.product_variant_option_values from public, anon, authenticated, service_role;
revoke all on table public.product_images from public, anon, authenticated, service_role;

grant select on table public.categories to anon, authenticated, service_role;
grant insert, update on table public.categories to authenticated;
grant select on table public.tags to anon, authenticated, service_role;
grant insert, update on table public.tags to authenticated;
grant select on table public.product_attributes to anon, authenticated, service_role;
grant insert, update, delete on table public.product_attributes to authenticated;
grant select on table public.product_attribute_values to anon, authenticated, service_role;
grant insert, update, delete on table public.product_attribute_values to authenticated;
grant select on table public.products to anon, authenticated, service_role;
grant insert, update on table public.products to authenticated;
grant select on table public.product_tags to anon, authenticated, service_role;
grant insert, update, delete on table public.product_tags to authenticated;
grant select on table public.product_options to anon, authenticated, service_role;
grant insert, update, delete on table public.product_options to authenticated;
grant select on table public.product_option_values to anon, authenticated, service_role;
grant insert, update, delete on table public.product_option_values to authenticated;
grant select on table public.product_variants to anon, authenticated, service_role;
grant insert, update on table public.product_variants to authenticated;
grant select on table public.product_variant_option_values to anon, authenticated, service_role;
grant insert, update, delete on table public.product_variant_option_values to authenticated;
grant select on table public.product_images to anon, authenticated, service_role;
grant insert, update on table public.product_images to authenticated;

grant all on table public.categories to service_role;
grant all on table public.tags to service_role;
grant all on table public.product_attributes to service_role;
grant all on table public.product_attribute_values to service_role;
grant all on table public.products to service_role;
grant all on table public.product_tags to service_role;
grant all on table public.product_options to service_role;
grant all on table public.product_option_values to service_role;
grant all on table public.product_variants to service_role;
grant all on table public.product_variant_option_values to service_role;
grant all on table public.product_images to service_role;

revoke all on function app_private.normalize_catalog_slug() from public, anon, authenticated, service_role;
revoke all on function app_private.prevent_category_cycle() from public, anon, authenticated, service_role;
revoke all on function app_private.rebuild_product_search_vector(uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.products_set_search_vector() from public, anon, authenticated, service_role;
revoke all on function app_private.refresh_product_search_vector() from public, anon, authenticated, service_role;
revoke all on function app_private.recalc_product_price_for(uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.recalc_product_price_range() from public, anon, authenticated, service_role;
revoke all on function app_private.products_set_status_timestamps() from public, anon, authenticated, service_role;
revoke all on function app_private.prevent_invalid_product_type_change() from public, anon, authenticated, service_role;
revoke all on function app_private.enforce_variant_product_rules() from public, anon, authenticated, service_role;
revoke all on function app_private.validate_option_value_link() from public, anon, authenticated, service_role;
revoke all on function app_private.validate_variant_option_link() from public, anon, authenticated, service_role;
revoke all on function app_private.recompute_variant_key() from public, anon, authenticated, service_role;
revoke all on function app_private.check_product_variant_completeness(uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.check_catalog_completeness_trigger() from public, anon, authenticated, service_role;
revoke all on function app_private.is_public_product(uuid) from public, anon, authenticated, service_role;
revoke all on function app_private.is_public_variant(uuid) from public, anon, authenticated, service_role;

grant execute on function app_private.rebuild_product_search_vector(uuid) to authenticated, service_role;
grant execute on function app_private.recalc_product_price_for(uuid) to authenticated, service_role;
grant execute on function app_private.check_product_variant_completeness(uuid) to authenticated, service_role;
grant execute on function app_private.is_public_product(uuid) to anon, authenticated;
grant execute on function app_private.is_public_variant(uuid) to anon, authenticated;
