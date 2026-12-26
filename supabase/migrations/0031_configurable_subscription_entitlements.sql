begin;

-- Super Admin status comes only from trusted Auth app_metadata, never
-- user_metadata or a browser-writable Vendor role.
create or replace function app_private.is_platform_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null
    and coalesce(auth.jwt() -> 'app_metadata' ->> 'platform_role', '') = 'super_admin';
$$;

alter table public.subscription_plans
  add column trial_days integer not null default 0 check (trial_days >= 0),
  add column archived_at timestamptz;
alter table public.vendor_subscriptions add column trial_ends_at timestamptz;
alter table public.vendor_subscriptions drop constraint vendor_subscriptions_status_check;
alter table public.vendor_subscriptions add constraint vendor_subscriptions_status_check
  check (status in ('legacy','pending','trialing','active','past_due','cancelled','expired','suspended','complimentary'));
alter table public.vendor_subscriptions add constraint vendor_subscriptions_trial_end_check
  check (status <> 'trialing' or trial_ends_at is not null);

create table public.subscription_admin_audit (
  id uuid primary key default gen_random_uuid(),
  actor_user_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (btrim(action) <> ''),
  subject_type text not null check (subject_type in ('plan','vendor_subscription','vendor_override','global_entitlement')),
  subject_id uuid,
  vendor_id uuid,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
create index subscription_admin_audit_created_idx on public.subscription_admin_audit(created_at desc, id desc);
create index subscription_admin_audit_vendor_idx on public.subscription_admin_audit(vendor_id, created_at desc) where vendor_id is not null;
alter table public.subscription_admin_audit enable row level security;
create policy subscription_admin_audit_select_super_admin on public.subscription_admin_audit
  for select to authenticated using (app_private.is_platform_super_admin());
revoke all on public.subscription_admin_audit from public, anon, authenticated, service_role;
grant select on public.subscription_admin_audit to authenticated;
grant all on public.subscription_admin_audit to service_role;

-- R2 uploaders reserve quota before writing bytes and finalize after upload.
-- This records storage metadata only and never deletes an R2 object.
create table public.vendor_storage_upload_reservations (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete restrict,
  idempotency_key uuid not null,
  object_key text not null check (btrim(object_key) <> '' and char_length(object_key) <= 512),
  requested_bytes bigint not null check (requested_bytes > 0),
  status text not null default 'reserved' check (status in ('reserved','completed','cancelled')),
  expires_at timestamptz not null default (now() + interval '1 hour'),
  created_at timestamptz not null default now(),
  unique (vendor_id, idempotency_key), unique (object_key)
);
create index vendor_storage_reservations_active_idx
  on public.vendor_storage_upload_reservations(vendor_id, expires_at) where status = 'reserved';
create table public.vendor_storage_objects (
  vendor_id uuid not null references public.vendors(id) on delete restrict,
  object_key text primary key check (btrim(object_key) <> '' and char_length(object_key) <= 512),
  size_bytes bigint not null check (size_bytes >= 0),
  created_at timestamptz not null default now()
);
create index vendor_storage_objects_vendor_idx on public.vendor_storage_objects(vendor_id);
alter table public.vendor_storage_upload_reservations enable row level security;
alter table public.vendor_storage_objects enable row level security;
revoke all on public.vendor_storage_upload_reservations, public.vendor_storage_objects
  from public, anon, authenticated, service_role;
grant all on public.vendor_storage_upload_reservations, public.vendor_storage_objects to service_role;

create or replace function app_private.resolve_vendor_entitlements(p_vendor_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_sub public.vendor_subscriptions%rowtype;
  v_features jsonb := '{}'::jsonb;
  v_limits jsonb := '{}'::jsonb;
  v_effective_status text;
  r record;
begin
  select * into v_sub from public.vendor_subscriptions where vendor_id = p_vendor_id;
  v_effective_status := coalesce(v_sub.status, 'legacy');
  if v_sub.status = 'trialing' and v_sub.trial_ends_at <= now() then
    v_effective_status := 'expired';
  elsif v_sub.status = 'complimentary' and v_sub.expires_at is not null and v_sub.expires_at <= now() then
    v_effective_status := 'expired';
  end if;
  if v_sub.plan_id is not null and (
    v_sub.status = 'active'
    or (v_sub.status = 'trialing' and v_sub.trial_ends_at > now())
    or (v_sub.status = 'complimentary' and (v_sub.expires_at is null or v_sub.expires_at > now()))
  ) then
    for r in select feature_key, is_enabled, limits from public.subscription_plan_entitlements
      where plan_id = v_sub.plan_id order by feature_key loop
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
      v_limits := v_limits || r.limits;
    end loop;
  end if;
  for r in select feature_key, is_enabled, limits from public.subscription_global_entitlement_controls
    where starts_at <= now() and (ends_at is null or ends_at > now()) order by feature_key loop
    if r.is_enabled is not null then
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
    end if;
    v_limits := v_limits || r.limits;
  end loop;
  for r in select feature_key, is_enabled, limits from public.vendor_entitlement_overrides
    where vendor_id = p_vendor_id and revoked_at is null and starts_at <= now()
      and (ends_at is null or ends_at > now()) order by starts_at, created_at, id loop
    if r.is_enabled is not null then
      v_features := pg_catalog.jsonb_set(v_features, array[r.feature_key], pg_catalog.to_jsonb(r.is_enabled), true);
    end if;
    v_limits := v_limits || r.limits;
  end loop;
  if not (v_limits ? 'storefronts') then
    v_limits := pg_catalog.jsonb_set(v_limits, '{storefronts}', '1'::jsonb, true);
  end if;
  return pg_catalog.jsonb_build_object('subscription_status', v_effective_status,
    'policy_pending', v_effective_status = 'legacy', 'features', v_features, 'limits', v_limits);
end;
$$;

create or replace function public.get_effective_vendor_entitlements(p_vendor_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not app_private.has_vendor_access(p_vendor_id) then
    raise exception 'Vendor access required' using errcode = '42501';
  end if;
  return app_private.resolve_vendor_entitlements(p_vendor_id);
end;
$$;

create or replace function app_private.assert_vendor_entitlement_capacity(p_vendor_id uuid,p_limit_key text,p_existing_usage bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare v_text text; v_limit numeric;
begin
  v_text := app_private.resolve_vendor_entitlements(p_vendor_id) #>> array['limits',p_limit_key];
  if v_text is null then return; end if;
  if v_text !~ '^(0|[1-9][0-9]*)$' then
    raise exception 'Configured % entitlement must be a non-negative integer',p_limit_key using errcode='23514';
  end if;
  v_limit := v_text::numeric;
  if p_existing_usage::numeric >= v_limit then
    raise exception '% subscription limit reached',p_limit_key using errcode='23514';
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
  select count(*) into v_used from public.products where vendor_id = new.vendor_id and status <> 'archived'
    and (tg_op <> 'UPDATE' or id <> old.id);
  perform app_private.assert_vendor_entitlement_capacity(new.vendor_id,'products',v_used);
  return new;
end;
$$;
create trigger products_enforce_vendor_product_limit before insert or update of status on public.products
  for each row execute function app_private.enforce_vendor_product_limit();

create or replace function app_private.enforce_vendor_team_member_limit()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_used bigint;
begin
  if new.status not in ('invited','active') then return new; end if;
  if tg_op = 'UPDATE' and old.status in ('invited','active') then return new; end if;
  perform 1 from public.vendors where id = new.vendor_id for update;
  select count(*) into v_used from public.vendor_members where vendor_id = new.vendor_id
    and status in ('invited','active') and (tg_op <> 'UPDATE' or id <> old.id);
  perform app_private.assert_vendor_entitlement_capacity(new.vendor_id,'team_members',v_used);
  return new;
end;
$$;
create trigger vendor_members_enforce_team_member_limit before insert or update of status on public.vendor_members
  for each row execute function app_private.enforce_vendor_team_member_limit();

create or replace function public.admin_save_subscription_plan(
  p_action text, p_plan_id uuid default null, p_plan_key text default null, p_name text default null,
  p_description text default null, p_is_active boolean default null,
  p_monthly_amount_kobo bigint default null, p_annual_amount_kobo bigint default null,
  p_trial_days integer default null, p_entitlements jsonb default '{}'::jsonb
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_plan public.subscription_plans%rowtype;
  v_id uuid;
  v_before jsonb;
  v_after jsonb;
  v_ent record;
  v_limit record;
  v_seen_limits text[] := array[]::text[];
  v_limits jsonb;
begin
  if auth.uid() is null or not app_private.is_platform_super_admin() then
    raise exception 'Super Admin access required' using errcode = '42501';
  end if;
  if p_action is null or p_action not in ('create','update','activate','deactivate','archive') then
    raise exception 'Unsupported subscription plan action' using errcode = '22023';
  end if;
  if p_action in ('create','update') then
    if p_plan_key is null or p_plan_key !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'
      or p_name is null or char_length(btrim(p_name)) not between 1 and 120
      or (p_description is not null and char_length(p_description) > 4000)
      or p_is_active is null or p_trial_days is null or p_trial_days < 0
      or p_entitlements is null or jsonb_typeof(p_entitlements) <> 'object' then
      raise exception 'Plan configuration is invalid' using errcode = '22023';
    end if;
    if p_action='create' and p_plan_id is not null or p_action='update' and p_plan_id is null then
      raise exception 'Plan ID does not match action' using errcode = '22023';
    end if;
  elsif p_plan_id is null then
    raise exception 'Plan ID is required' using errcode = '22023';
  end if;

  if p_plan_id is not null then
    select * into v_plan from public.subscription_plans where id=p_plan_id for update;
    if not found then raise exception 'Subscription plan not found' using errcode = '23503'; end if;
    v_before := pg_catalog.to_jsonb(v_plan) || jsonb_build_object(
      'prices',coalesce((select jsonb_agg(pg_catalog.to_jsonb(pr) order by pr.billing_interval)
        from public.subscription_plan_prices pr where pr.plan_id=v_plan.id),'[]'::jsonb),
      'entitlements',coalesce((select jsonb_object_agg(e.feature_key,
        jsonb_build_object('enabled',e.is_enabled,'limits',e.limits))
        from public.subscription_plan_entitlements e where e.plan_id=v_plan.id),'{}'::jsonb));
  end if;

  if p_action='create' then
    insert into public.subscription_plans(plan_key,name,description,is_active,trial_days)
      values(p_plan_key,btrim(p_name),p_description,p_is_active,p_trial_days) returning id into v_id;
  elsif p_action='update' then
    if v_plan.archived_at is not null then raise exception 'Archived plans cannot be edited' using errcode='23514'; end if;
    update public.subscription_plans set plan_key=p_plan_key,name=btrim(p_name),description=p_description,
      is_active=p_is_active,trial_days=p_trial_days where id=v_plan.id;
    v_id := v_plan.id;
  else
    v_id := v_plan.id;
    if p_action='archive' then
      if v_plan.archived_at is null then
        update public.subscription_plans set is_active=false,archived_at=now() where id=v_id;
      end if;
    elsif p_action='deactivate' then
      if v_plan.archived_at is not null then raise exception 'Archived plans cannot be changed' using errcode='23514'; end if;
      update public.subscription_plans set is_active=false where id=v_id;
    elsif p_action='activate' then
      if v_plan.archived_at is not null then raise exception 'Archived plans cannot be activated' using errcode='23514'; end if;
      update public.subscription_plans set is_active=true where id=v_id;
    end if;
  end if;

  if p_action in ('create','update') then
    if (p_monthly_amount_kobo is not null and p_monthly_amount_kobo<0)
      or (p_annual_amount_kobo is not null and p_annual_amount_kobo<0) then
      raise exception 'Plan price cannot be negative' using errcode='22023';
    end if;
    if p_monthly_amount_kobo is not null then
      insert into public.subscription_plan_prices(plan_id,billing_interval,amount_kobo,is_active)
        values(v_id,'monthly',p_monthly_amount_kobo,true)
        on conflict(plan_id,billing_interval) do update set amount_kobo=excluded.amount_kobo,is_active=true;
    else
      update public.subscription_plan_prices set is_active=false where plan_id=v_id and billing_interval='monthly';
    end if;
    if p_annual_amount_kobo is not null then
      insert into public.subscription_plan_prices(plan_id,billing_interval,amount_kobo,is_active)
        values(v_id,'annual',p_annual_amount_kobo,true)
        on conflict(plan_id,billing_interval) do update set amount_kobo=excluded.amount_kobo,is_active=true;
    else
      update public.subscription_plan_prices set is_active=false where plan_id=v_id and billing_interval='annual';
    end if;

    if p_action='update' then delete from public.subscription_plan_entitlements where plan_id=v_id; end if;
    for v_ent in select key,value from jsonb_each(p_entitlements) loop
      if v_ent.key !~ '^[a-z][a-z0-9_.:-]{0,99}$' or jsonb_typeof(v_ent.value)<>'object'
        or jsonb_typeof(v_ent.value->'enabled') is distinct from 'boolean'
        or (v_ent.value ? 'limits' and jsonb_typeof(v_ent.value->'limits')<>'object') then
        raise exception 'Plan entitlement configuration is invalid' using errcode='22023';
      end if;
      v_limits := coalesce(v_ent.value->'limits','{}'::jsonb);
      for v_limit in select key,value from jsonb_each(v_limits) loop
        if v_limit.key !~ '^[a-z][a-z0-9_.:-]{0,99}$'
          or jsonb_typeof(v_limit.value)<>'number' or v_limit.value::text !~ '^(0|[1-9][0-9]*)$'
          or v_limit.key=any(v_seen_limits) then
          raise exception 'Plan limit configuration is invalid or duplicated' using errcode='22023';
        end if;
        v_seen_limits := array_append(v_seen_limits,v_limit.key);
      end loop;
      insert into public.subscription_plan_entitlements(plan_id,feature_key,is_enabled,limits)
        values(v_id,v_ent.key,(v_ent.value->>'enabled')::boolean,v_limits);
    end loop;
  end if;

  select pg_catalog.to_jsonb(p) || jsonb_build_object(
    'prices',coalesce((select jsonb_agg(pg_catalog.to_jsonb(pr) order by pr.billing_interval)
      from public.subscription_plan_prices pr where pr.plan_id=p.id),'[]'::jsonb),
    'entitlements',coalesce((select jsonb_object_agg(e.feature_key,
      jsonb_build_object('enabled',e.is_enabled,'limits',e.limits))
      from public.subscription_plan_entitlements e where e.plan_id=p.id),'{}'::jsonb))
    into v_after from public.subscription_plans p where p.id=v_id;
  insert into public.subscription_admin_audit(actor_user_id,action,subject_type,subject_id,details)
    values(auth.uid(),'plan_'||p_action,'plan',v_id,jsonb_build_object('before',v_before,'after',v_after));
  return v_id;
end;
$$;

create or replace function public.admin_grant_vendor_subscription(
  p_vendor_id uuid,p_plan_id uuid,p_access_type text,p_reason text,p_complimentary_expires_at timestamptz default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_plan public.subscription_plans%rowtype;
  v_sub public.vendor_subscriptions%rowtype;
  v_interval text;
  v_status text;
  v_end timestamptz;
  v_before jsonb;
  v_after jsonb;
begin
  if auth.uid() is null or not app_private.is_platform_super_admin() then
    raise exception 'Super Admin access required' using errcode='42501';
  end if;
  if p_access_type is null or p_access_type not in ('trialing','complimentary') or p_reason is null
    or char_length(btrim(p_reason)) not between 1 and 1000 then
    raise exception 'Subscription access grant is invalid' using errcode='22023';
  end if;
  perform 1 from public.vendors where id=p_vendor_id for update;
  if not found then raise exception 'Vendor not found' using errcode='23503'; end if;
  select * into v_plan from public.subscription_plans where id=p_plan_id and archived_at is null;
  if not found then raise exception 'Subscription plan not found or archived' using errcode='23503'; end if;
  select billing_interval into v_interval from public.subscription_plan_prices where plan_id=p_plan_id
    order by case billing_interval when 'monthly' then 0 when 'annual' then 1 else 2 end limit 1;
  if v_interval is null then raise exception 'A plan price is required for subscription linkage' using errcode='23514'; end if;
  if p_access_type='trialing' then
    if v_plan.trial_days<=0 then raise exception 'Plan trial duration is not configured' using errcode='23514'; end if;
    v_status := 'trialing'; v_end := now()+make_interval(days=>v_plan.trial_days);
  else
    if p_complimentary_expires_at is not null and p_complimentary_expires_at<=now() then
      raise exception 'Complimentary expiry must be in the future' using errcode='22023';
    end if;
    v_status := 'complimentary'; v_end := p_complimentary_expires_at;
  end if;
  select * into v_sub from public.vendor_subscriptions where vendor_id=p_vendor_id for update;
  if not found then raise exception 'Vendor subscription record not found' using errcode='23503'; end if;
  v_before := pg_catalog.to_jsonb(v_sub);
  update public.subscription_payments set status='abandoned',failed_at=now(),
    failure_code='subscription_access_granted_by_admin',failure_message=left(btrim(p_reason),500)
    where vendor_id=p_vendor_id and status='pending';
  update public.vendor_subscriptions set status=v_status,plan_id=p_plan_id,billing_interval=v_interval,
    started_at=now(),current_period_started_at=now(),next_renewal_at=null,
    expires_at=case when v_status='complimentary' then v_end else null end,
    trial_ends_at=case when v_status='trialing' then v_end else null end,
    cancelled_at=null,ended_at=null where vendor_id=p_vendor_id returning * into v_sub;
  v_after := pg_catalog.to_jsonb(v_sub);
  insert into public.subscription_history(vendor_id,event_type,from_status,to_status,plan_id,plan_key_snapshot,
    billing_interval,actor_type,actor_user_id,details)
    values(p_vendor_id,case when v_status='trialing' then 'trial_granted' else 'complimentary_access_granted' end,
      v_before->>'status',v_status,p_plan_id,v_plan.plan_key,v_interval,'super_admin',auth.uid(),
      jsonb_build_object('reason',btrim(p_reason),'expires_at',v_end));
  insert into public.subscription_admin_audit(actor_user_id,action,subject_type,subject_id,vendor_id,details)
    values(auth.uid(),'subscription_'||v_status,'vendor_subscription',p_vendor_id,p_vendor_id,
      jsonb_build_object('reason',btrim(p_reason),'before',v_before,'after',v_after));
  return jsonb_build_object('vendor_id',p_vendor_id,'status',v_status,'plan_id',p_plan_id,'expires_at',v_end);
end;
$$;

create or replace function public.admin_set_vendor_entitlement_override(
  p_action text,p_vendor_id uuid default null,p_override_id uuid default null,
  p_feature_key text default null,p_is_enabled boolean default null,p_limits jsonb default '{}'::jsonb,
  p_grant_type text default 'custom',p_reason text default null,
  p_starts_at timestamptz default now(),p_ends_at timestamptz default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_before jsonb; v_after jsonb;
begin
  if auth.uid() is null or not app_private.is_platform_super_admin() then
    raise exception 'Super Admin access required' using errcode='42501';
  end if;
  if p_action='grant' then
    if p_vendor_id is null or p_feature_key is null or p_feature_key !~ '^[a-z][a-z0-9_.:-]{0,99}$'
      or p_grant_type is null or p_grant_type not in ('custom','temporary','complimentary')
      or p_reason is null or char_length(btrim(p_reason)) not between 1 and 1000
      or p_limits is null or jsonb_typeof(p_limits)<>'object' or p_starts_at is null
      or (p_ends_at is not null and p_ends_at<=p_starts_at)
      or exists(select 1 from jsonb_each(p_limits) l where l.key !~ '^[a-z][a-z0-9_.:-]{0,99}$'
        or jsonb_typeof(l.value)<>'number' or l.value::text !~ '^(0|[1-9][0-9]*)$') then
      raise exception 'Vendor entitlement override is invalid' using errcode='22023';
    end if;
    if not exists(select 1 from public.vendors where id=p_vendor_id) then
      raise exception 'Vendor not found' using errcode='23503';
    end if;
    insert into public.vendor_entitlement_overrides(vendor_id,feature_key,is_enabled,limits,grant_type,reason,
      starts_at,ends_at,created_by_user_id)
      values(p_vendor_id,p_feature_key,p_is_enabled,p_limits,p_grant_type,btrim(p_reason),p_starts_at,p_ends_at,auth.uid())
      returning id into v_id;
    select to_jsonb(o) into v_after from public.vendor_entitlement_overrides o where id=v_id;
    insert into public.subscription_admin_audit(actor_user_id,action,subject_type,subject_id,vendor_id,details)
      values(auth.uid(),'vendor_override_grant','vendor_override',v_id,p_vendor_id,
        jsonb_build_object('after',v_after,'reason',btrim(p_reason)));
    return v_id;
  elsif p_action='revoke' then
    if p_override_id is null then raise exception 'Override ID is required' using errcode='22023'; end if;
    select to_jsonb(o) into v_before from public.vendor_entitlement_overrides o where id=p_override_id for update;
    if v_before is null then raise exception 'Vendor entitlement override not found' using errcode='23503'; end if;
    update public.vendor_entitlement_overrides set revoked_at=coalesce(revoked_at,now())
      where id=p_override_id;
    select to_jsonb(o) into v_after from public.vendor_entitlement_overrides o where id=p_override_id;
    insert into public.subscription_admin_audit(actor_user_id,action,subject_type,subject_id,vendor_id,details)
      values(auth.uid(),'vendor_override_revoke','vendor_override',p_override_id,(v_before->>'vendor_id')::uuid,
        jsonb_build_object('before',v_before,'after',v_after));
    return p_override_id;
  else
    raise exception 'Unsupported Vendor override action' using errcode='22023';
  end if;
end;
$$;

create or replace function public.admin_set_global_entitlement(
  p_feature_key text,p_is_enabled boolean default null,p_limits jsonb default '{}'::jsonb,
  p_starts_at timestamptz default now(),p_ends_at timestamptz default null
)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_before jsonb; v_after jsonb;
begin
  if auth.uid() is null or not app_private.is_platform_super_admin() then
    raise exception 'Super Admin access required' using errcode='42501';
  end if;
  if p_feature_key is null or p_feature_key !~ '^[a-z][a-z0-9_.:-]{0,99}$'
    or p_limits is null or jsonb_typeof(p_limits)<>'object' or p_starts_at is null
    or (p_ends_at is not null and p_ends_at<=p_starts_at)
    or exists(select 1 from jsonb_each(p_limits) l where l.key !~ '^[a-z][a-z0-9_.:-]{0,99}$'
      or jsonb_typeof(l.value)<>'number' or l.value::text !~ '^(0|[1-9][0-9]*)$') then
    raise exception 'Global entitlement configuration is invalid' using errcode='22023';
  end if;
  select to_jsonb(c) into v_before from public.subscription_global_entitlement_controls c
    where feature_key=p_feature_key for update;
  insert into public.subscription_global_entitlement_controls(feature_key,is_enabled,limits,starts_at,ends_at)
    values(p_feature_key,p_is_enabled,p_limits,p_starts_at,p_ends_at)
    on conflict(feature_key) do update set is_enabled=excluded.is_enabled,limits=excluded.limits,
      starts_at=excluded.starts_at,ends_at=excluded.ends_at;
  select to_jsonb(c) into v_after from public.subscription_global_entitlement_controls c where feature_key=p_feature_key;
  insert into public.subscription_admin_audit(actor_user_id,action,subject_type,details)
    values(auth.uid(),'global_entitlement_set','global_entitlement',jsonb_build_object('before',v_before,'after',v_after));
  return true;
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

create or replace function public.complete_vendor_storage_upload(p_reservation_id uuid,p_actual_bytes bigint)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_reservation public.vendor_storage_upload_reservations%rowtype;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_reservation_id is null or p_actual_bytes is null or p_actual_bytes<0 then
    raise exception 'Storage completion is invalid' using errcode='22023';
  end if;
  select * into v_reservation from public.vendor_storage_upload_reservations where id=p_reservation_id;
  if not found then raise exception 'Storage reservation not found' using errcode='23503'; end if;
  perform 1 from public.vendors where id=v_reservation.vendor_id for update;
  select * into v_reservation from public.vendor_storage_upload_reservations where id=p_reservation_id for update;
  if v_reservation.status='completed' then
    return exists(select 1 from public.vendor_storage_objects where object_key=v_reservation.object_key
      and vendor_id=v_reservation.vendor_id and size_bytes=p_actual_bytes);
  end if;
  if v_reservation.status<>'reserved' or v_reservation.expires_at<=now() or p_actual_bytes>v_reservation.requested_bytes then
    raise exception 'Storage reservation cannot be completed' using errcode='23514';
  end if;
  insert into public.vendor_storage_objects(vendor_id,object_key,size_bytes)
    values(v_reservation.vendor_id,v_reservation.object_key,p_actual_bytes);
  update public.vendor_storage_upload_reservations set status='completed' where id=p_reservation_id;
  return true;
end;
$$;

create or replace function public.cancel_vendor_storage_upload(p_reservation_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_vendor_id uuid;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  select vendor_id into v_vendor_id from public.vendor_storage_upload_reservations where id=p_reservation_id;
  if v_vendor_id is null then return false; end if;
  perform 1 from public.vendors where id=v_vendor_id for update;
  update public.vendor_storage_upload_reservations set status='cancelled'
    where id=p_reservation_id and vendor_id=v_vendor_id and status='reserved';
  return found;
end;
$$;

drop policy subscription_plans_select_available on public.subscription_plans;
create policy subscription_plans_select_available on public.subscription_plans
  for select to anon,authenticated
  using ((is_active and archived_at is null) or app_private.is_platform_super_admin());
drop policy subscription_plan_prices_select_available on public.subscription_plan_prices;
create policy subscription_plan_prices_select_available on public.subscription_plan_prices
  for select to anon,authenticated using (
    (is_active and exists(select 1 from public.subscription_plans p
      where p.id=plan_id and p.is_active and p.archived_at is null))
    or app_private.is_platform_super_admin());
drop policy subscription_plan_entitlements_select_available on public.subscription_plan_entitlements;
create policy subscription_plan_entitlements_select_available on public.subscription_plan_entitlements
  for select to authenticated using (
    exists(select 1 from public.subscription_plans p where p.id=plan_id and p.is_active and p.archived_at is null)
    or app_private.is_platform_super_admin());
create policy vendor_subscriptions_select_super_admin on public.vendor_subscriptions
  for select to authenticated using (app_private.is_platform_super_admin());
create policy subscription_history_select_super_admin on public.subscription_history
  for select to authenticated using (app_private.is_platform_super_admin());
create policy subscription_payments_select_super_admin on public.subscription_payments
  for select to authenticated using (app_private.is_platform_super_admin());
create policy subscription_global_controls_select_super_admin on public.subscription_global_entitlement_controls
  for select to authenticated using (app_private.is_platform_super_admin());
create policy vendor_entitlement_overrides_select_super_admin on public.vendor_entitlement_overrides
  for select to authenticated using (app_private.is_platform_super_admin());
grant select on public.subscription_global_entitlement_controls,public.vendor_entitlement_overrides to authenticated;

revoke all on function app_private.is_platform_super_admin() from public,anon,authenticated,service_role;
grant execute on function app_private.is_platform_super_admin() to anon,authenticated;
revoke all on function app_private.resolve_vendor_entitlements(uuid) from public,anon,authenticated,service_role;
revoke all on function app_private.assert_vendor_entitlement_capacity(uuid,text,bigint) from public,anon,authenticated,service_role;
revoke all on function app_private.enforce_vendor_product_limit() from public,anon,authenticated,service_role;
revoke all on function app_private.enforce_vendor_team_member_limit() from public,anon,authenticated,service_role;
revoke all on function public.admin_save_subscription_plan(text,uuid,text,text,text,boolean,bigint,bigint,integer,jsonb)
  from public,anon,authenticated,service_role;
revoke all on function public.admin_grant_vendor_subscription(uuid,uuid,text,text,timestamptz)
  from public,anon,authenticated,service_role;
revoke all on function public.admin_set_vendor_entitlement_override(text,uuid,uuid,text,boolean,jsonb,text,text,timestamptz,timestamptz)
  from public,anon,authenticated,service_role;
revoke all on function public.admin_set_global_entitlement(text,boolean,jsonb,timestamptz,timestamptz)
  from public,anon,authenticated,service_role;
revoke all on function public.reserve_vendor_storage_upload(uuid,uuid,text,bigint) from public,anon,authenticated,service_role;
revoke all on function public.complete_vendor_storage_upload(uuid,bigint) from public,anon,authenticated,service_role;
revoke all on function public.cancel_vendor_storage_upload(uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_save_subscription_plan(text,uuid,text,text,text,boolean,bigint,bigint,integer,jsonb)
  to authenticated;
grant execute on function public.admin_grant_vendor_subscription(uuid,uuid,text,text,timestamptz) to authenticated;
grant execute on function public.admin_set_vendor_entitlement_override(text,uuid,uuid,text,boolean,jsonb,text,text,timestamptz,timestamptz)
  to authenticated;
grant execute on function public.admin_set_global_entitlement(text,boolean,jsonb,timestamptz,timestamptz)
  to authenticated;
grant execute on function public.reserve_vendor_storage_upload(uuid,uuid,text,bigint) to service_role;
grant execute on function public.complete_vendor_storage_upload(uuid,bigint) to service_role;
grant execute on function public.cancel_vendor_storage_upload(uuid) to service_role;

comment on function app_private.is_platform_super_admin() is
  'Authorizes platform administration only from trusted Auth app_metadata.platform_role=super_admin; user_metadata is never consulted.';
comment on function app_private.assert_vendor_entitlement_capacity(uuid,text,bigint) is
  'Checks configured Vendor product/team capacity; missing optional limits are not inferred or seeded.';
comment on function public.reserve_vendor_storage_upload(uuid,uuid,text,bigint) is
  'Service-role-only pre-upload quota reservation. Records metadata only and never deletes an R2 object.';

commit;
