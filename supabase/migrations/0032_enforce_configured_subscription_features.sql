begin;

create or replace function app_private.assert_vendor_feature_enabled(p_vendor_id uuid,p_feature_key text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_entitlements jsonb;
begin
  v_entitlements := app_private.resolve_vendor_entitlements(p_vendor_id);
  if (v_entitlements->'features') ? p_feature_key
    and v_entitlements #>> array['features',p_feature_key] <> 'true' then
    raise exception '% feature is not enabled for this Vendor',p_feature_key using errcode='23514';
  end if;
end;
$$;

create or replace function app_private.enforce_vendor_product_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_used bigint;
begin
  if new.status = 'archived' then return new; end if;
  if tg_op = 'UPDATE' and old.status <> 'archived' then return new; end if;
  perform 1 from public.vendors where id = new.vendor_id for update;
  perform app_private.assert_vendor_feature_enabled(new.vendor_id,'catalogue');
  select count(*) into v_used from public.products where vendor_id = new.vendor_id and status <> 'archived'
    and (tg_op <> 'UPDATE' or id <> old.id);
  perform app_private.assert_vendor_entitlement_capacity(new.vendor_id,'products',v_used);
  return new;
end;
$$;

create or replace function app_private.enforce_vendor_team_member_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_used bigint;
begin
  if new.status not in ('invited','active') then return new; end if;
  if tg_op = 'UPDATE' and old.status in ('invited','active') then return new; end if;
  perform 1 from public.vendors where id = new.vendor_id for update;
  perform app_private.assert_vendor_feature_enabled(new.vendor_id,'team');
  select count(*) into v_used from public.vendor_members where vendor_id = new.vendor_id
    and status in ('invited','active') and (tg_op <> 'UPDATE' or id <> old.id);
  perform app_private.assert_vendor_entitlement_capacity(new.vendor_id,'team_members',v_used);
  return new;
end;
$$;

create or replace function public.reserve_vendor_storage_upload(
  p_vendor_id uuid,p_idempotency_key uuid,p_object_key text,p_requested_bytes bigint
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_reservation public.vendor_storage_upload_reservations%rowtype;
  v_limit_text text;
  v_used numeric;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_vendor_id is null or p_idempotency_key is null or p_object_key is null or btrim(p_object_key)=''
    or char_length(p_object_key)>512 or p_requested_bytes is null or p_requested_bytes<=0 then
    raise exception 'Storage reservation is invalid' using errcode='22023';
  end if;
  perform 1 from public.vendors where id=p_vendor_id for update;
  if not found then raise exception 'Vendor not found' using errcode='23503'; end if;
  select * into v_reservation from public.vendor_storage_upload_reservations
    where vendor_id=p_vendor_id and idempotency_key=p_idempotency_key for update;
  if found then
    if v_reservation.object_key<>p_object_key or v_reservation.requested_bytes<>p_requested_bytes
      or v_reservation.status<>'reserved' or v_reservation.expires_at<=now() then
      raise exception 'Storage idempotency key was already used' using errcode='23505';
    end if;
    return v_reservation.id;
  end if;
  perform app_private.assert_vendor_feature_enabled(p_vendor_id,'storage');
  v_limit_text := app_private.resolve_vendor_entitlements(p_vendor_id) #>> '{limits,storage_bytes}';
  select coalesce((select sum(size_bytes) from public.vendor_storage_objects where vendor_id=p_vendor_id),0)
    + coalesce((select sum(requested_bytes) from public.vendor_storage_upload_reservations
      where vendor_id=p_vendor_id and status='reserved' and expires_at>now()),0) into v_used;
  if v_limit_text is not null then
    if v_limit_text !~ '^(0|[1-9][0-9]*)$' then
      raise exception 'Configured storage_bytes limit is invalid' using errcode='23514';
    end if;
    if v_used+p_requested_bytes>v_limit_text::numeric then
      raise exception 'storage_bytes subscription limit reached' using errcode='23514';
    end if;
  end if;
  insert into public.vendor_storage_upload_reservations(vendor_id,idempotency_key,object_key,requested_bytes)
    values(p_vendor_id,p_idempotency_key,p_object_key,p_requested_bytes) returning * into v_reservation;
  return v_reservation.id;
end;
$$;

revoke all on function app_private.assert_vendor_feature_enabled(uuid,text) from public,anon,authenticated,service_role;
revoke all on function app_private.enforce_vendor_product_limit() from public,anon,authenticated,service_role;
revoke all on function app_private.enforce_vendor_team_member_limit() from public,anon,authenticated,service_role;
revoke all on function public.reserve_vendor_storage_upload(uuid,uuid,text,bigint) from public,anon,authenticated,service_role;
grant execute on function public.reserve_vendor_storage_upload(uuid,uuid,text,bigint) to service_role;
comment on function app_private.assert_vendor_feature_enabled(uuid,text) is
  'Blocks new writes only when an explicit database-driven feature value resolves to false; missing feature keys are not invented or seeded.';

commit;
