-- Ensure active Vendor members retain their established access and permission
-- model on a replacement Storefront. This is intentionally separate from the
-- already-applied Migration 0017.

begin;

-- Preserve Migration 0014's Storefront-assignment boundary while excluding
-- archived Storefronts from normal reads.
drop policy storefronts_select_accessible on public.storefronts;
create policy storefronts_select_accessible on public.storefronts for select to authenticated
  using (deleted_at is null and app_private.has_storefront_access(vendor_id,id));

create or replace function public.create_storefront(p_vendor_id uuid,p_display_name text,p_slug text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_actor uuid:=auth.uid(); v_name text; v_slug text; v_id uuid;
begin
  if v_actor is null or not app_private.has_vendor_permission(p_vendor_id,'storefront:manage') then
    raise exception 'Storefront management permission required' using errcode='42501';
  end if;
  perform app_private.assert_vendor_storefront_capacity(p_vendor_id);
  v_name:=pg_catalog.btrim(coalesce(p_display_name,''));
  v_slug:=pg_catalog.lower(pg_catalog.btrim(coalesce(p_slug,'')));
  if pg_catalog.char_length(v_name) not between 2 and 80 then raise exception 'Storefront name must be 2 to 80 characters' using errcode='22023'; end if;
  if pg_catalog.char_length(v_slug) not between 3 and 48 or v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'Use 3 to 48 lowercase letters, numbers, and hyphens only' using errcode='22023';
  end if;
  if exists(select 1 from public.reserved_slugs where slug=v_slug) then raise exception 'This address is reserved' using errcode='23514'; end if;
  insert into public.storefronts(vendor_id,slug,display_name,status)
    values(p_vendor_id,v_slug,v_name,'draft') returning id into v_id;
  insert into public.storefront_settings(vendor_id,storefront_id) values(p_vendor_id,v_id);
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status,created_by_user_id,updated_by_user_id)
  select vm.vendor_id,v_id,vm.user_id,'active',v_actor,v_actor
  from public.vendor_members vm where vm.vendor_id=p_vendor_id and vm.status='active'
  on conflict(vendor_id,storefront_id,user_id) do nothing;
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_id,'slug',v_slug,'status','draft');
exception when unique_violation then
  raise exception 'This address is already taken or this Vendor already has an active Storefront' using errcode='23505';
end;
$$;
revoke all on function public.create_storefront(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_storefront(uuid,text,text) to authenticated;

create or replace function public.change_storefront_slug(p_vendor_id uuid,p_new_slug text)
returns text language plpgsql security definer set search_path = '' as $$
declare v_store public.storefronts%rowtype; v_slug text;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_store from public.storefronts where vendor_id=p_vendor_id and deleted_at is null for update;
  if not found or not app_private.has_storefront_permission(p_vendor_id,v_store.id,'storefront:manage') then
    raise exception 'You do not have permission to manage this Storefront' using errcode='42501';
  end if;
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

commit;
