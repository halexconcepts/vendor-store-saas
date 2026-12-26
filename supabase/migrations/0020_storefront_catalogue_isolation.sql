-- Storefront-level catalogue ownership and safe public catalogue projection.
-- Existing 0013 Storefront IDs are authoritative: roots came from the Vendor's
-- then-unique Storefront, and children inherited the ID from their parent.
begin;

do $$
begin
  if exists (
    select 1 from public.categories c
    left join public.storefronts s on s.vendor_id=c.vendor_id and s.id=c.storefront_id
    where c.storefront_id is null or s.id is null
  ) then
    raise exception '0020 preflight: category Storefront ownership is missing or invalid';
  end if;
  if exists (
    select 1 from public.tags t left join public.storefronts s on s.vendor_id=t.vendor_id and s.id=t.storefront_id
    where t.storefront_id is null or s.id is null
    union all
    select 1 from public.product_attributes a left join public.storefronts s on s.vendor_id=a.vendor_id and s.id=a.storefront_id
    where a.storefront_id is null or s.id is null
    union all
    select 1 from public.product_attribute_values av left join public.storefronts s on s.vendor_id=av.vendor_id and s.id=av.storefront_id
    where av.storefront_id is null or s.id is null
    union all
    select 1 from public.products p left join public.storefronts s on s.vendor_id=p.vendor_id and s.id=p.storefront_id
    where p.storefront_id is null or s.id is null
    union all
    select 1 from public.product_tags pt left join public.storefronts s on s.vendor_id=pt.vendor_id and s.id=pt.storefront_id
    where pt.storefront_id is null or s.id is null
    union all
    select 1 from public.product_options po left join public.storefronts s on s.vendor_id=po.vendor_id and s.id=po.storefront_id
    where po.storefront_id is null or s.id is null
    union all
    select 1 from public.product_option_values pov left join public.storefronts s on s.vendor_id=pov.vendor_id and s.id=pov.storefront_id
    where pov.storefront_id is null or s.id is null
    union all
    select 1 from public.product_variants pv left join public.storefronts s on s.vendor_id=pv.vendor_id and s.id=pv.storefront_id
    where pv.storefront_id is null or s.id is null
    union all
    select 1 from public.product_variant_option_values pvov left join public.storefronts s on s.vendor_id=pvov.vendor_id and s.id=pvov.storefront_id
    where pvov.storefront_id is null or s.id is null
    union all
    select 1 from public.product_images pi left join public.storefronts s on s.vendor_id=pi.vendor_id and s.id=pi.storefront_id
    where pi.storefront_id is null or s.id is null
  ) then
    raise exception '0020 preflight: catalogue row has missing or invalid Storefront ownership';
  end if;

  if exists (
    select 1 from public.products p join public.categories c on c.vendor_id=p.vendor_id and c.id=p.category_id
    where p.storefront_id is distinct from c.storefront_id
    union all
    select 1 from public.product_tags pt
      left join public.products p on p.vendor_id=pt.vendor_id and p.storefront_id=pt.storefront_id and p.id=pt.product_id
      left join public.tags t on t.vendor_id=pt.vendor_id and t.storefront_id=pt.storefront_id and t.id=pt.tag_id
    where p.id is null or t.id is null
    union all
    select 1 from public.product_attribute_values av
      left join public.product_attributes a on a.vendor_id=av.vendor_id and a.storefront_id=av.storefront_id and a.id=av.attribute_id
    where a.id is null
    union all
    select 1 from public.product_options po
      left join public.products p on p.vendor_id=po.vendor_id and p.storefront_id=po.storefront_id and p.id=po.product_id
      left join public.product_attributes a on a.vendor_id=po.vendor_id and a.storefront_id=po.storefront_id and a.id=po.attribute_id
    where p.id is null or a.id is null
    union all
    select 1 from public.product_option_values pov
      left join public.product_options po on po.vendor_id=pov.vendor_id and po.storefront_id=pov.storefront_id and po.id=pov.product_option_id
      left join public.product_attribute_values av on av.vendor_id=pov.vendor_id and av.storefront_id=pov.storefront_id and av.id=pov.attribute_value_id
    where po.id is null or av.id is null
    union all
    select 1 from public.product_variants pv
      left join public.products p on p.vendor_id=pv.vendor_id and p.storefront_id=pv.storefront_id and p.id=pv.product_id
    where p.id is null
    union all
    select 1 from public.product_variant_option_values pvov
      left join public.product_variants pv on pv.vendor_id=pvov.vendor_id and pv.storefront_id=pvov.storefront_id and pv.id=pvov.variant_id
      left join public.product_options po on po.vendor_id=pvov.vendor_id and po.storefront_id=pvov.storefront_id and po.id=pvov.product_option_id
      left join public.product_option_values pov on pov.vendor_id=pvov.vendor_id and pov.storefront_id=pvov.storefront_id
        and pov.product_option_id=pvov.product_option_id and pov.attribute_value_id=pvov.attribute_value_id
    where pv.id is null or po.id is null or pov.id is null or po.product_id is distinct from pv.product_id
    union all
    select 1 from public.product_images pi
      left join public.products p on p.vendor_id=pi.vendor_id and p.storefront_id=pi.storefront_id and p.id=pi.product_id
      left join public.product_variants pv on pv.vendor_id=pi.vendor_id and pv.storefront_id=pi.storefront_id
        and pv.product_id=pi.product_id and pv.id=pi.variant_id
    where p.id is null or (pi.variant_id is not null and pv.id is null)
  ) then
    raise exception '0020 preflight: catalogue parent/child Storefront ownership conflicts; no data was changed';
  end if;
end;
$$;

-- Migration 0013 mapped each catalogue root from its Vendor's then-unique
-- Storefront and each child from its parent. Require the verified mapping.
alter table public.categories alter column storefront_id set not null;
alter table public.tags alter column storefront_id set not null;
alter table public.product_attributes alter column storefront_id set not null;
alter table public.product_attribute_values alter column storefront_id set not null;
alter table public.products alter column storefront_id set not null;
alter table public.product_tags alter column storefront_id set not null;
alter table public.product_options alter column storefront_id set not null;
alter table public.product_option_values alter column storefront_id set not null;
alter table public.product_variants alter column storefront_id set not null;
alter table public.product_variant_option_values alter column storefront_id set not null;
alter table public.product_images alter column storefront_id set not null;

-- Uniqueness follows the independent Storefront catalogue boundary.
drop index public.categories_vendor_slug_key;
create unique index categories_vendor_slug_key on public.categories(vendor_id,storefront_id,slug)
  where deleted_at is null and is_active;
drop index public.tags_vendor_slug_key;
create unique index tags_vendor_slug_key on public.tags(vendor_id,storefront_id,slug) where deleted_at is null;
drop index public.products_vendor_slug_key;
create unique index products_vendor_slug_key on public.products(vendor_id,storefront_id,slug);
drop index public.product_attributes_vendor_slug_key;
create unique index product_attributes_vendor_slug_key on public.product_attributes(vendor_id,storefront_id,slug);
drop index public.product_variants_vendor_sku_key;
create unique index product_variants_vendor_sku_key on public.product_variants(vendor_id,storefront_id,lower(sku))
  where sku is not null and deleted_at is null;

create or replace function app_private.is_storefront_public(p_vendor_id uuid,p_storefront_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.storefronts s join public.vendors v on v.id=s.vendor_id
    where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null
      and s.status='published' and v.status='active'
  );
$$;
revoke all on function app_private.is_storefront_public(uuid,uuid) from public,authenticated,anon,service_role;
grant execute on function app_private.is_storefront_public(uuid,uuid) to anon,authenticated;

create or replace function app_private.has_catalog_storefront_access(p_vendor_id uuid,p_storefront_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_storefront_id is not null
    and exists(select 1 from public.storefronts s where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null)
    and app_private.has_storefront_access(p_vendor_id,p_storefront_id);
$$;
create or replace function app_private.can_manage_storefront_catalog(p_vendor_id uuid,p_storefront_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_storefront_id is not null
    and exists(select 1 from public.storefronts s where s.vendor_id=p_vendor_id and s.id=p_storefront_id and s.deleted_at is null)
    and app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'catalog:manage');
$$;
revoke all on function app_private.has_catalog_storefront_access(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function app_private.can_manage_storefront_catalog(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function app_private.has_catalog_storefront_access(uuid,uuid) to authenticated;
grant execute on function app_private.can_manage_storefront_catalog(uuid,uuid) to authenticated;

create or replace function app_private.guard_storefront_catalog_write()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_vendor_id uuid; v_storefront_id uuid;
begin
  if auth.uid() is null then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if tg_op='DELETE' then
    v_vendor_id:=old.vendor_id; v_storefront_id:=old.storefront_id;
  else
    if tg_op='UPDATE' and (new.vendor_id is distinct from old.vendor_id or new.storefront_id is distinct from old.storefront_id) then
      raise exception 'Catalogue ownership cannot be reassigned' using errcode='42501';
    end if;
    v_vendor_id:=new.vendor_id; v_storefront_id:=new.storefront_id;
  end if;
  if not app_private.can_manage_storefront_catalog(v_vendor_id,v_storefront_id) then
    raise exception 'Active Storefront catalogue management permission required' using errcode='42501';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function app_private.guard_storefront_catalog_write() from public,anon,authenticated,service_role;

do $$
declare v_table text; v_policy text;
begin
  foreach v_table in array array[
    'categories','tags','product_attributes','product_attribute_values','products','product_tags',
    'product_options','product_option_values','product_variants','product_variant_option_values','product_images'
  ] loop
    execute pg_catalog.format('create trigger %I before insert or update or delete on public.%I for each row execute function app_private.guard_storefront_catalog_write()',
      v_table||'_storefront_catalog_write_guard',v_table);
  end loop;
end;
$$;

-- Keep authenticated policies Storefront-scoped, permission checked, and
-- unavailable for archived Storefronts. Historical Order product policies
-- remain unchanged so existing Orders can still resolve their catalogue refs.
do $$
declare v_table text; v_policy text;
begin
  foreach v_table in array array[
    'categories','tags','product_tags','products','product_attributes','product_attribute_values',
    'product_options','product_option_values','product_variants','product_variant_option_values','product_images'
  ] loop
    for v_policy in select policyname from pg_catalog.pg_policies
      where schemaname='public' and tablename=v_table and policyname like '%_select_accessible'
    loop
      execute pg_catalog.format('drop policy %I on public.%I',v_policy,v_table);
    end loop;
  end loop;
end;
$$;

-- Explicit policy definitions keep policy names stable for existing tooling.
create policy categories_select_accessible on public.categories for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy tags_select_accessible on public.tags for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_tags_select_accessible on public.product_tags for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy products_select_accessible on public.products for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_attributes_select_accessible on public.product_attributes for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_attribute_values_select_accessible on public.product_attribute_values for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_options_select_accessible on public.product_options for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_option_values_select_accessible on public.product_option_values for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_variants_select_accessible on public.product_variants for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_variant_option_values_select_accessible on public.product_variant_option_values for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));
create policy product_images_select_accessible on public.product_images for select to authenticated
  using (app_private.has_catalog_storefront_access(vendor_id,storefront_id));

do $$
declare v_table text; v_policy text;
begin
  foreach v_table in array array[
    'categories','tags','product_tags','products','product_attributes','product_attribute_values',
    'product_options','product_option_values','product_variants','product_variant_option_values','product_images'
  ] loop
    for v_policy in select policyname from pg_catalog.pg_policies
      where schemaname='public' and tablename=v_table and policyname like '%_catalog'
    loop
      execute pg_catalog.format('drop policy %I on public.%I',v_policy,v_table);
    end loop;
  end loop;
end;
$$;

create policy categories_insert_catalog on public.categories for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy categories_update_catalog on public.categories for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy tags_insert_catalog on public.tags for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy tags_update_catalog on public.tags for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_tags_insert_catalog on public.product_tags for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_tags_update_catalog on public.product_tags for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_tags_delete_catalog on public.product_tags for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy products_insert_catalog on public.products for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy products_update_catalog on public.products for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attributes_insert_catalog on public.product_attributes for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attributes_update_catalog on public.product_attributes for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attributes_delete_catalog on public.product_attributes for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attribute_values_insert_catalog on public.product_attribute_values for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attribute_values_update_catalog on public.product_attribute_values for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_attribute_values_delete_catalog on public.product_attribute_values for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_options_insert_catalog on public.product_options for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_options_update_catalog on public.product_options for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_options_delete_catalog on public.product_options for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_option_values_insert_catalog on public.product_option_values for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_option_values_update_catalog on public.product_option_values for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_option_values_delete_catalog on public.product_option_values for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_variants_insert_catalog on public.product_variants for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_variants_update_catalog on public.product_variants for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_variant_option_values_insert_catalog on public.product_variant_option_values for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_variant_option_values_update_catalog on public.product_variant_option_values for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_variant_option_values_delete_catalog on public.product_variant_option_values for delete to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_images_insert_catalog on public.product_images for insert to authenticated with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));
create policy product_images_update_catalog on public.product_images for update to authenticated using (app_private.can_manage_storefront_catalog(vendor_id,storefront_id)) with check (app_private.can_manage_storefront_catalog(vendor_id,storefront_id));

-- Public policies also bind rows to their own published Storefront.
drop policy categories_select_public on public.categories;
create policy categories_select_public on public.categories for select to anon
  using (is_active and deleted_at is null and app_private.is_storefront_public(vendor_id,storefront_id));
drop policy tags_select_public on public.tags;
create policy tags_select_public on public.tags for select to anon
  using (deleted_at is null and app_private.is_storefront_public(vendor_id,storefront_id));
drop policy product_attributes_select_public on public.product_attributes;
create policy product_attributes_select_public on public.product_attributes for select to anon
  using (app_private.is_storefront_public(vendor_id,storefront_id) and exists (
    select 1 from public.product_options po join public.products p
      on p.vendor_id=po.vendor_id and p.storefront_id=po.storefront_id and p.id=po.product_id
    where po.vendor_id=product_attributes.vendor_id and po.storefront_id=product_attributes.storefront_id
      and po.attribute_id=product_attributes.id and app_private.is_public_product(p.id)
  ));
drop policy product_attribute_values_select_public on public.product_attribute_values;
create policy product_attribute_values_select_public on public.product_attribute_values for select to anon
  using (app_private.is_storefront_public(vendor_id,storefront_id) and exists (
    select 1 from public.product_option_values pov join public.product_options po
      on po.vendor_id=pov.vendor_id and po.storefront_id=pov.storefront_id and po.id=pov.product_option_id
    join public.products p on p.vendor_id=po.vendor_id and p.storefront_id=po.storefront_id and p.id=po.product_id
    where pov.vendor_id=product_attribute_values.vendor_id and pov.storefront_id=product_attribute_values.storefront_id
      and pov.attribute_value_id=product_attribute_values.id and app_private.is_public_product(p.id)
  ));

create or replace function app_private.is_public_product(p_product_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.products p
    join public.vendors v on v.id=p.vendor_id
    join public.storefronts s on s.vendor_id=p.vendor_id and s.id=p.storefront_id
    where p.id=p_product_id and p.storefront_id is not null and s.deleted_at is null
      and v.status='active' and s.status='published' and p.status='published' and p.visibility='public'
  );
$$;
create or replace function app_private.is_public_variant(p_variant_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.product_variants pv
    join public.products p on p.vendor_id=pv.vendor_id and p.storefront_id=pv.storefront_id and p.id=pv.product_id
    join public.vendors v on v.id=p.vendor_id
    join public.storefronts s on s.vendor_id=p.vendor_id and s.id=p.storefront_id
    where pv.id=p_variant_id and pv.storefront_id is not null and s.deleted_at is null
      and v.status='active' and s.status='published' and p.status='published' and p.visibility='public'
      and pv.is_active and pv.deleted_at is null
  );
$$;
revoke all on function app_private.is_public_product(uuid),app_private.is_public_variant(uuid) from public,anon,authenticated,service_role;
grant execute on function app_private.is_public_product(uuid),app_private.is_public_variant(uuid) to anon,authenticated;

-- Public clients receive only this safe projection. Raw catalogue tables can
-- contain search vectors, storage keys and internal variation fields.
create or replace function public.get_public_storefront_catalog(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_vendor_id uuid; v_storefront_id uuid; v_products jsonb;
begin
  select s.vendor_id,s.id into v_vendor_id,v_storefront_id
  from public.storefronts s join public.vendors v on v.id=s.vendor_id
  where s.slug=pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug,'')))
    and s.status='published' and s.deleted_at is null and v.status='active'
  limit 1;
  if v_storefront_id is null then
    return pg_catalog.jsonb_build_object('storefront_id',null,'products','[]'::jsonb);
  end if;
  select coalesce(pg_catalog.jsonb_agg(
    pg_catalog.jsonb_build_object(
      'id',p.id,'name',p.name,'product_type',p.product_type,'short_description',p.short_description,
      'product_variants',coalesce((
        select pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'id',pv.id,'name',pv.name,'sku',pv.sku,'price_kobo',pv.price_kobo,
          'sale_price_kobo',pv.sale_price_kobo,'is_default',pv.is_default,'is_active',pv.is_active,'deleted_at',pv.deleted_at
        ) order by pv.position,pv.id)
        from public.product_variants pv
        where pv.vendor_id=v_vendor_id and pv.storefront_id=v_storefront_id and pv.product_id=p.id
          and pv.is_active and pv.deleted_at is null
      ),'[]'::jsonb)
    ) order by p.name,p.id
  ),'[]'::jsonb) into v_products
  from public.products p
  where p.vendor_id=v_vendor_id and p.storefront_id=v_storefront_id
    and p.status='published' and p.visibility='public';
  return pg_catalog.jsonb_build_object('storefront_id',v_storefront_id,'products',v_products);
end;
$$;
revoke all on function public.get_public_storefront_catalog(text) from public,authenticated,anon,service_role;
grant execute on function public.get_public_storefront_catalog(text) to anon,authenticated;

revoke select on public.categories,public.tags,public.product_tags,public.products,public.product_attributes,
  public.product_attribute_values,public.product_options,public.product_option_values,public.product_variants,
  public.product_variant_option_values,public.product_images from anon;
grant select on public.categories,public.tags,public.product_tags,public.products,public.product_attributes,
  public.product_attribute_values,public.product_options,public.product_option_values,public.product_variants,
  public.product_variant_option_values,public.product_images to authenticated;

-- Scope the safe payment-method view to its own currently published Storefront.
create or replace view public.storefront_payment_methods_public as
select pm.id,pm.vendor_id,pm.method_type,pm.label,pm.instructions,
  case when pm.method_type='bank_transfer' then pg_catalog.jsonb_build_object(
    'bank_name',pm.public_config->>'bank_name','account_name',pm.public_config->>'account_name',
    'account_number',pm.public_config->>'account_number') else '{}'::jsonb end as public_config,
  pm.storefront_id
from public.vendor_payment_methods pm
join public.storefronts s on s.vendor_id=pm.vendor_id and s.id=pm.storefront_id
join public.vendors v on v.id=pm.vendor_id and v.status='active'
where pm.is_active and s.status='published' and s.deleted_at is null;
grant select on public.storefront_payment_methods_public to anon,authenticated;

commit;
