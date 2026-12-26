-- Enforce a single owned Vendor per Auth user. Cleanup of existing test
-- duplicates is performed only after explicit approval and before this file.
do $$
begin
  if exists(select 1 from public.vendors group by owner_user_id having count(*)>1) then
    raise exception '0016 preflight failed: duplicate Vendor owners must be resolved before applying this migration';
  end if;
end;
$$;

create unique index vendors_one_owned_vendor_per_user_idx on public.vendors(owner_user_id);

create or replace function app_private.enforce_single_vendor_owner()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op='UPDATE' and old.owner_user_id is not distinct from new.owner_user_id then return new; end if;
  -- The row lock serializes ownership creation; the unique index is the final
  -- invariant for every concurrent or direct insert path.
  perform 1 from auth.users where id=new.owner_user_id for update;
  if not found then raise exception 'Vendor owner account not found' using errcode='23503'; end if;
  if exists(select 1 from public.vendors v where v.owner_user_id=new.owner_user_id and v.id is distinct from new.id) then
    raise exception 'This account already owns a Vendor' using errcode='23505', constraint='vendors_one_owned_vendor_per_user_idx';
  end if;
  return new;
end;
$$;
create trigger vendors_enforce_single_owner before insert or update of owner_user_id on public.vendors
for each row execute function app_private.enforce_single_vendor_owner();

create or replace function public.create_vendor_account(
  p_business_name text,p_category text,p_phone text,p_display_name text,p_slug text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user_id uuid:=auth.uid(); v_business_name text; v_phone text; v_display_name text;
  v_slug text; v_vendor_id uuid; v_storefront_id uuid; v_constraint text;
begin
  if v_user_id is null then raise exception 'Authentication required' using errcode='42501'; end if;
  perform 1 from auth.users where id=v_user_id for update;
  if not found then raise exception 'Authenticated account not found' using errcode='42501'; end if;
  if exists(select 1 from public.vendors where owner_user_id=v_user_id) then
    raise exception 'This account already owns a Vendor. Open your existing dashboard.' using errcode='23505';
  end if;
  v_business_name:=pg_catalog.btrim(coalesce(p_business_name,''));
  if pg_catalog.char_length(v_business_name) not between 2 and 100 then raise exception 'Business name must be 2 to 100 characters' using errcode='22023'; end if;
  if p_category is null or p_category not in ('Fashion & Clothing','Food & Groceries','Beauty & Personal Care','Electronics & Accessories','Home & Living','Health & Pharmacy','Arts & Handmade','Services','Other') then
    raise exception 'Choose a valid business category' using errcode='22023';
  end if;
  v_phone:=app_private.normalize_nigerian_phone(p_phone);
  if v_phone is null then raise exception 'Enter a valid Nigerian phone number' using errcode='22023'; end if;
  v_display_name:=pg_catalog.btrim(coalesce(p_display_name,''));
  if pg_catalog.char_length(v_display_name) not between 2 and 80 then raise exception 'Storefront name must be 2 to 80 characters' using errcode='22023'; end if;
  v_slug:=pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug,'')));
  if pg_catalog.char_length(v_slug) not between 3 and 48 then raise exception 'Storefront address must be 3 to 48 characters' using errcode='22023'; end if;
  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then raise exception 'Use lowercase letters, numbers, and hyphens only' using errcode='22023'; end if;
  if exists(select 1 from public.reserved_slugs where slug=v_slug) then raise exception 'This address is reserved' using errcode='23514'; end if;
  if exists(select 1 from public.storefronts where slug=v_slug) then raise exception 'This address is already taken' using errcode='23505'; end if;
  insert into public.vendors(owner_user_id,business_name,status) values(v_user_id,v_business_name,'active') returning id into v_vendor_id;
  insert into public.vendor_profiles(vendor_id,business_category,contact_phone) values(v_vendor_id,p_category,v_phone);
  insert into public.vendor_settings(vendor_id) values(v_vendor_id);
  begin
    insert into public.storefronts(vendor_id,slug,display_name,status,published_at) values(v_vendor_id,v_slug,v_display_name,'draft',null) returning id into v_storefront_id;
  exception when unique_violation then
    get stacked diagnostics v_constraint=constraint_name;
    if v_constraint='storefronts_slug_key' then raise exception 'This address is already taken' using errcode='23505'; end if;
    raise;
  end;
  return pg_catalog.jsonb_build_object('vendor_id',v_vendor_id,'storefront_id',v_storefront_id,'slug',v_slug,'status','active');
end;
$$;
revoke all on function public.create_vendor_account(text,text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_vendor_account(text,text,text,text,text) to authenticated,service_role;

create or replace function public.change_storefront_slug(p_vendor_id uuid,p_new_slug text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype; v_slug text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  if v_store.deleted_at is not null then raise exception 'Deleted Storefronts cannot be changed' using errcode='23514'; end if;
  v_slug:=pg_catalog.lower(pg_catalog.btrim(coalesce(p_new_slug,'')));
  if pg_catalog.char_length(v_slug) not between 3 and 48 or v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use 3 to 48 lowercase letters, numbers, and hyphens only' using errcode='22023';
  end if;
  if v_slug=v_store.slug then return v_slug; end if;
  if exists(select 1 from public.reserved_slugs where slug=v_slug) then raise exception 'This address is reserved' using errcode='23514'; end if;
  if exists(select 1 from public.storefronts where slug=v_slug and id<>v_store.id) then raise exception 'This address is already taken' using errcode='23505'; end if;
  insert into public.reserved_slugs(slug,reason,previous_vendor_id) values(v_store.slug,'previous_storefront',p_vendor_id);
  update public.storefronts set slug=v_slug where id=v_store.id;
  return v_slug;
exception when unique_violation then
  raise exception 'This address is already taken' using errcode='23505';
end;
$$;
revoke all on function public.change_storefront_slug(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.change_storefront_slug(uuid,text) to authenticated,service_role;

create or replace function public.update_storefront_details(p_vendor_id uuid,p_storefront_id uuid,p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if jsonb_typeof(p_patch) is distinct from 'object' or p_patch='{}'::jsonb then raise exception 'Storefront changes are required' using errcode='22023'; end if;
  if exists(select 1 from jsonb_object_keys(p_patch) as k(key) where k.key<>all(array[
    'display_name','tagline','about','whatsapp_number','contact_email','contact_phone','announcement',
    'shipping_policy','return_policy','seo_title','seo_description','brand_primary_color','brand_accent_color','social_links','theme_key'])) then
    raise exception 'Unsupported Storefront field' using errcode='22023';
  end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id and id=p_storefront_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,p_storefront_id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
  if v_store.deleted_at is not null then raise exception 'Deleted Storefronts cannot be changed' using errcode='23514'; end if;
  if exists (
    select 1 from jsonb_each(p_patch) as e(key,value)
    where e.key <> 'social_links'
      and jsonb_typeof(e.value) not in ('string','null')
  ) then
    raise exception 'Storefront text fields must be strings or null' using errcode='22023';
  end if;
  if p_patch ? 'display_name' and (jsonb_typeof(p_patch->'display_name') is distinct from 'string' or pg_catalog.char_length(pg_catalog.btrim(p_patch->>'display_name')) not between 2 and 80) then
    raise exception 'Storefront name must be 2 to 80 characters' using errcode='22023';
  end if;
  if (p_patch ? 'tagline' and pg_catalog.char_length(coalesce(p_patch->>'tagline',''))>160)
    or (p_patch ? 'about' and pg_catalog.char_length(coalesce(p_patch->>'about',''))>5000)
    or (p_patch ? 'announcement' and pg_catalog.char_length(coalesce(p_patch->>'announcement',''))>1000)
    or (p_patch ? 'shipping_policy' and pg_catalog.char_length(coalesce(p_patch->>'shipping_policy',''))>5000)
    or (p_patch ? 'return_policy' and pg_catalog.char_length(coalesce(p_patch->>'return_policy',''))>5000)
    or (p_patch ? 'seo_title' and pg_catalog.char_length(coalesce(p_patch->>'seo_title',''))>160)
    or (p_patch ? 'seo_description' and pg_catalog.char_length(coalesce(p_patch->>'seo_description',''))>320)
    or (p_patch ? 'contact_email' and pg_catalog.char_length(coalesce(p_patch->>'contact_email',''))>254)
    or (p_patch ? 'contact_phone' and pg_catalog.char_length(coalesce(p_patch->>'contact_phone',''))>40)
    or (p_patch ? 'whatsapp_number' and pg_catalog.char_length(coalesce(p_patch->>'whatsapp_number',''))>40)
    or (p_patch ? 'theme_key' and pg_catalog.char_length(coalesce(p_patch->>'theme_key',''))>80) then
    raise exception 'One or more Storefront fields exceed their allowed length' using errcode='22023';
  end if;
  if p_patch ? 'social_links' and jsonb_typeof(p_patch->'social_links') is distinct from 'object' then raise exception 'Social links must be an object' using errcode='22023'; end if;
  update public.storefronts set
    display_name=case when p_patch ? 'display_name' then pg_catalog.btrim(p_patch->>'display_name') else display_name end,
    tagline=case when p_patch ? 'tagline' then nullif(pg_catalog.btrim(p_patch->>'tagline'),'') else tagline end,
    about=case when p_patch ? 'about' then nullif(pg_catalog.btrim(p_patch->>'about'),'') else about end,
    whatsapp_number=case when p_patch ? 'whatsapp_number' then nullif(pg_catalog.btrim(p_patch->>'whatsapp_number'),'') else whatsapp_number end,
    contact_email=case when p_patch ? 'contact_email' then nullif(pg_catalog.btrim(p_patch->>'contact_email'),'') else contact_email end,
    contact_phone=case when p_patch ? 'contact_phone' then nullif(pg_catalog.btrim(p_patch->>'contact_phone'),'') else contact_phone end,
    announcement=case when p_patch ? 'announcement' then nullif(pg_catalog.btrim(p_patch->>'announcement'),'') else announcement end,
    shipping_policy=case when p_patch ? 'shipping_policy' then nullif(pg_catalog.btrim(p_patch->>'shipping_policy'),'') else shipping_policy end,
    return_policy=case when p_patch ? 'return_policy' then nullif(pg_catalog.btrim(p_patch->>'return_policy'),'') else return_policy end,
    seo_title=case when p_patch ? 'seo_title' then nullif(pg_catalog.btrim(p_patch->>'seo_title'),'') else seo_title end,
    seo_description=case when p_patch ? 'seo_description' then nullif(pg_catalog.btrim(p_patch->>'seo_description'),'') else seo_description end,
    brand_primary_color=case when p_patch ? 'brand_primary_color' then nullif(pg_catalog.btrim(p_patch->>'brand_primary_color'),'') else brand_primary_color end,
    brand_accent_color=case when p_patch ? 'brand_accent_color' then nullif(pg_catalog.btrim(p_patch->>'brand_accent_color'),'') else brand_accent_color end,
    social_links=case when p_patch ? 'social_links' then p_patch->'social_links' else social_links end,
    theme_key=case when p_patch ? 'theme_key' then nullif(pg_catalog.btrim(p_patch->>'theme_key'),'') else theme_key end
  where id=p_storefront_id and vendor_id=p_vendor_id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',p_storefront_id,'updated',true);
end;
$$;
revoke all on function public.update_storefront_details(uuid,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.update_storefront_details(uuid,uuid,jsonb) to authenticated;

create or replace function public.publish_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype; v_vendor_status text; v_now timestamptz:=now();
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then raise exception 'You do not have permission to manage this Storefront' using errcode='42501'; end if;
  if v_store.deleted_at is not null then raise exception 'Deleted Storefronts cannot be published' using errcode='23514'; end if;
  if v_store.status='published' then return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','published','published_at',v_store.published_at); end if;
  if v_store.status<>'draft' then raise exception 'Storefront cannot be published in its current state' using errcode='22023'; end if;
  if v_store.display_name is null or pg_catalog.btrim(v_store.display_name)='' then raise exception 'Storefront name is required before publishing' using errcode='22023'; end if;
  select status into v_vendor_status from public.vendors where id=p_vendor_id;
  if v_vendor_status is distinct from 'active' then raise exception 'Vendor is not active' using errcode='22023'; end if;
  update public.storefronts set status='published',published_at=v_now where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','published','published_at',v_now);
end;
$$;
revoke all on function public.publish_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.publish_storefront(uuid) to authenticated,service_role;

create or replace function public.unpublish_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then raise exception 'You do not have permission to manage this Storefront' using errcode='42501'; end if;
  if v_store.deleted_at is not null then raise exception 'Deleted Storefronts cannot be changed' using errcode='23514'; end if;
  if v_store.status='draft' then return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','draft'); end if;
  if v_store.status<>'published' then raise exception 'Storefront cannot be unpublished in its current state' using errcode='22023'; end if;
  update public.storefronts set status='draft',published_at=null where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status','draft');
end;
$$;
revoke all on function public.unpublish_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.unpublish_storefront(uuid) to authenticated,service_role;

create or replace function public.set_storefront_status(p_vendor_id uuid,p_status text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  if p_status not in ('draft','disabled','suspended') then raise exception 'Use publish or unpublish for this status' using errcode='22023'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then raise exception 'You do not have permission to manage this Storefront' using errcode='42501'; end if;
  if v_store.deleted_at is not null then raise exception 'Deleted Storefronts cannot be changed' using errcode='23514'; end if;
  update public.storefronts set status=p_status,published_at=case when p_status='draft' then null else published_at end where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'status',p_status);
end;
$$;
revoke all on function public.set_storefront_status(uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.set_storefront_status(uuid,text) to authenticated;

create or replace function public.soft_delete_storefront(p_vendor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then raise exception 'You do not have permission to manage this Storefront' using errcode='42501'; end if;
  if v_store.deleted_at is not null then return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'deleted',true,'already_deleted',true); end if;
  update public.storefronts set status='disabled',deleted_at=now() where id=v_store.id;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_store.id,'deleted',true);
end;
$$;
revoke all on function public.soft_delete_storefront(uuid) from public,anon,authenticated,service_role;
grant execute on function public.soft_delete_storefront(uuid) to authenticated;

comment on function public.soft_delete_storefront(uuid) is 'Soft-deletes a Storefront by disabling public access and setting deleted_at; preserves Orders and financial history.';
comment on function app_private.enforce_single_vendor_owner() is 'Serializes Vendor owner changes on the Auth user row; a unique index remains the concurrency invariant.';
comment on function app_private.assert_vendor_storefront_capacity(uuid) is 'Internal locked entitlement check reserved for the future multi-Storefront creation RPC; creation remains disabled until Migration 0021.';

