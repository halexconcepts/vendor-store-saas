-- Assign Vendor members before creating settings so the existing Storefront
-- access trigger can authorize delegated managers without weakening its checks.
begin;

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

  -- Keep the same active Vendor-member assignment logic from Migration 0018.
  -- Existing rows are retained by ON CONFLICT; no historic Storefront rows
  -- or assignments are changed.
  insert into public.storefront_members(vendor_id,storefront_id,user_id,status,created_by_user_id,updated_by_user_id)
  select vm.vendor_id,v_id,vm.user_id,'active',v_actor,v_actor
  from public.vendor_members vm where vm.vendor_id=p_vendor_id and vm.status='active'
  on conflict(vendor_id,storefront_id,user_id) do nothing;

  -- The existing trigger requires the creator to have an assignment first.
  insert into public.storefront_settings(vendor_id,storefront_id) values(p_vendor_id,v_id);
  return pg_catalog.jsonb_build_object('vendor_id',p_vendor_id,'storefront_id',v_id,'slug',v_slug,'status','draft');
exception when unique_violation then
  raise exception 'This address is already taken' using errcode='23505';
end;
$$;
revoke all on function public.create_storefront(uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.create_storefront(uuid,text,text) to authenticated;

commit;
