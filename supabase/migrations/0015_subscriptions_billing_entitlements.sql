-- Configuration-driven subscriptions. No plans, prices, trials, grace periods,
-- or paid restrictions are seeded by this migration.

alter table public.storefronts add column deleted_at timestamptz;
create index storefronts_active_vendor_idx on public.storefronts(vendor_id,id) where deleted_at is null;

create or replace function app_private.is_storefront_public(p_vendor_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.vendors v join public.storefronts s on s.vendor_id=v.id
    where v.id=p_vendor_id and v.status='active' and s.status='published' and s.deleted_at is null);
$$;

create table public.subscription_plans (
  id uuid primary key default gen_random_uuid(),
  plan_key text not null unique check (plan_key ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),
  name text not null check (btrim(name)<>''), description text,
  is_active boolean not null default false,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.subscription_plan_prices (
  id uuid primary key default gen_random_uuid(),
  plan_id uuid not null references public.subscription_plans(id) on delete restrict,
  billing_interval text not null check (billing_interval in ('monthly','quarterly','annual')),
  amount_kobo bigint not null check (amount_kobo>=0),
  currency text not null default 'NGN' check (currency='NGN'),
  is_active boolean not null default false,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique(plan_id,billing_interval), unique(id,plan_id,billing_interval)
);
create table public.subscription_plan_entitlements (
  plan_id uuid not null references public.subscription_plans(id) on delete cascade,
  feature_key text not null check (feature_key ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  is_enabled boolean not null default true,
  limits jsonb not null default '{}'::jsonb check (jsonb_typeof(limits)='object'),
  updated_at timestamptz not null default now(), primary key(plan_id,feature_key)
);

create table public.vendor_subscriptions (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  status text not null default 'legacy' check (status in ('legacy','pending','active','past_due','cancelled','expired','suspended')),
  plan_id uuid,
  billing_interval text check (billing_interval is null or billing_interval in ('monthly','quarterly','annual')),
  started_at timestamptz, current_period_started_at timestamptz, next_renewal_at timestamptz,
  expires_at timestamptz, cancelled_at timestamptz, ended_at timestamptz,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check ((plan_id is null)=(billing_interval is null)),
  check (status<>'active' or (plan_id is not null and current_period_started_at is not null and next_renewal_at is not null)),
  foreign key(plan_id,billing_interval) references public.subscription_plan_prices(plan_id,billing_interval) on delete restrict
);
create index vendor_subscriptions_status_renewal_idx on public.vendor_subscriptions(status,next_renewal_at) where status='active';

create table public.subscription_history (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  event_type text not null check (btrim(event_type)<>''), from_status text, to_status text,
  plan_id uuid references public.subscription_plans(id) on delete set null,
  plan_key_snapshot text,
  billing_interval text check (billing_interval is null or billing_interval in ('monthly','quarterly','annual')),
  amount_kobo bigint check (amount_kobo is null or amount_kobo>=0),
  actor_type text not null check (actor_type in ('system','vendor','paystack','super_admin')),
  actor_user_id uuid references auth.users(id) on delete set null,
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  created_at timestamptz not null default now()
);
create index subscription_history_vendor_created_idx on public.subscription_history(vendor_id,created_at desc,id desc);

create table public.subscription_payments (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendor_subscriptions(vendor_id) on delete cascade,
  plan_id uuid not null,
  billing_interval text not null check (billing_interval in ('monthly','quarterly','annual')),
  amount_kobo bigint not null check (amount_kobo>=0), currency text not null default 'NGN' check(currency='NGN'),
  status text not null default 'pending' check(status in ('pending','success','failed','abandoned','refunded')),
  paystack_reference text not null unique check(btrim(paystack_reference)<>''),
  paystack_transaction_id numeric(20,0) unique check(paystack_transaction_id is null or paystack_transaction_id>=0),
  idempotency_key uuid not null, authorization_url text,
  failure_code text, failure_message text,
  initiated_at timestamptz not null default now(), verified_at timestamptz, paid_at timestamptz, failed_at timestamptz,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  foreign key(plan_id,billing_interval) references public.subscription_plan_prices(plan_id,billing_interval) on delete restrict,
  unique(vendor_id,idempotency_key)
);
create unique index subscription_payments_one_open_vendor_idx on public.subscription_payments(vendor_id) where status='pending';
create index subscription_payments_vendor_created_idx on public.subscription_payments(vendor_id,created_at desc);

create table public.paystack_webhook_events (
  id uuid primary key default gen_random_uuid(), event_key text not null unique check(event_key ~ '^[0-9a-f]{64}$'),
  event_type text not null, paystack_reference text,
  payload jsonb not null check(jsonb_typeof(payload)='object'), signature_verified boolean not null default false,
  status text not null default 'received' check(status in ('received','processing','processed','ignored','failed')),
  attempt_count integer not null default 0 check(attempt_count>=0), processing_error text,
  received_at timestamptz not null default now(), processed_at timestamptz, updated_at timestamptz not null default now()
);
create index paystack_webhook_events_status_received_idx on public.paystack_webhook_events(status,received_at) where status in ('received','failed');

create table public.subscription_global_entitlement_controls (
  feature_key text primary key check(feature_key ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  is_enabled boolean, limits jsonb not null default '{}'::jsonb check(jsonb_typeof(limits)='object'),
  starts_at timestamptz not null default now(), ends_at timestamptz, updated_at timestamptz not null default now(),
  check(ends_at is null or ends_at>starts_at)
);
create table public.vendor_entitlement_overrides (
  id uuid primary key default gen_random_uuid(), vendor_id uuid not null references public.vendors(id) on delete cascade,
  feature_key text not null check(feature_key ~ '^[a-z][a-z0-9_.:-]{0,99}$'), is_enabled boolean,
  limits jsonb not null default '{}'::jsonb check(jsonb_typeof(limits)='object'),
  grant_type text not null default 'custom' check(grant_type in ('custom','temporary','complimentary')),
  reason text not null check(btrim(reason)<>''), starts_at timestamptz not null default now(), ends_at timestamptz,
  revoked_at timestamptz, created_by_user_id uuid references auth.users(id) on delete set null, created_at timestamptz not null default now(),
  check(ends_at is null or ends_at>starts_at)
);
create index vendor_entitlement_overrides_effective_idx on public.vendor_entitlement_overrides(vendor_id,feature_key,starts_at desc,created_at desc) where revoked_at is null;

create or replace function app_private.set_subscription_updated_at()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin new.updated_at:=now(); return new; end;
$$;
do $$ declare v_table text; begin
  foreach v_table in array array['subscription_plans','subscription_plan_prices','vendor_subscriptions','subscription_payments','paystack_webhook_events','subscription_global_entitlement_controls'] loop
    execute format('create trigger %I before update on public.%I for each row execute function app_private.set_subscription_updated_at()',v_table||'_set_updated_at',v_table);
  end loop;
end; $$;

create or replace function app_private.create_legacy_vendor_subscription()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.vendor_subscriptions(vendor_id,status) values(new.id,'legacy') on conflict(vendor_id) do nothing;
  insert into public.subscription_history(vendor_id,event_type,to_status,actor_type,details)
    values(new.id,'legacy_access_preserved','legacy','system','{"policy":"pending"}'::jsonb);
  return new;
end;
$$;
insert into public.vendor_subscriptions(vendor_id,status) select id,'legacy' from public.vendors on conflict(vendor_id) do nothing;
insert into public.subscription_history(vendor_id,event_type,to_status,actor_type,details)
select s.vendor_id,'legacy_access_preserved','legacy','system','{"policy":"pending","backfilled":true}'::jsonb
from public.vendor_subscriptions s where s.status='legacy' and not exists(
  select 1 from public.subscription_history h where h.vendor_id=s.vendor_id and h.event_type='legacy_access_preserved');
create trigger vendors_create_legacy_subscription after insert on public.vendors for each row execute function app_private.create_legacy_vendor_subscription();

create or replace function public.get_effective_vendor_entitlements(p_vendor_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_sub public.vendor_subscriptions%rowtype; v_features jsonb:='{}'::jsonb; v_limits jsonb:='{}'::jsonb; r record;
begin
  if auth.uid() is null or not app_private.has_vendor_access(p_vendor_id) then raise exception 'Vendor access required' using errcode='42501'; end if;
  select * into v_sub from public.vendor_subscriptions where vendor_id=p_vendor_id;
  if found and v_sub.status='active' and v_sub.plan_id is not null then
    for r in select feature_key,is_enabled,limits from public.subscription_plan_entitlements where plan_id=v_sub.plan_id order by feature_key loop
      v_features:=pg_catalog.jsonb_set(v_features,array[r.feature_key],pg_catalog.to_jsonb(r.is_enabled),true); v_limits:=v_limits||r.limits;
    end loop;
  end if;
  for r in select feature_key,is_enabled,limits from public.subscription_global_entitlement_controls where starts_at<=now() and (ends_at is null or ends_at>now()) order by feature_key loop
    if r.is_enabled is not null then v_features:=pg_catalog.jsonb_set(v_features,array[r.feature_key],pg_catalog.to_jsonb(r.is_enabled),true); end if;
    v_limits:=v_limits||r.limits;
  end loop;
  for r in select feature_key,is_enabled,limits from public.vendor_entitlement_overrides where vendor_id=p_vendor_id and revoked_at is null and starts_at<=now() and (ends_at is null or ends_at>now()) order by starts_at,created_at,id loop
    if r.is_enabled is not null then v_features:=pg_catalog.jsonb_set(v_features,array[r.feature_key],pg_catalog.to_jsonb(r.is_enabled),true); end if;
    v_limits:=v_limits||r.limits;
  end loop;
  return pg_catalog.jsonb_build_object('subscription_status',coalesce(v_sub.status,'legacy'),'policy_pending',coalesce(v_sub.status,'legacy')='legacy','features',v_features,'limits',v_limits);
end;
$$;

create or replace function app_private.assert_vendor_storefront_capacity(p_vendor_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare v_ent jsonb; v_text text; v_limit integer; v_used bigint;
begin
  if auth.uid() is null or not app_private.has_vendor_permission(p_vendor_id,'storefront:manage') then raise exception 'Storefront management permission required' using errcode='42501'; end if;
  perform 1 from public.vendors where id=p_vendor_id for update;
  if not found then raise exception 'Vendor not found' using errcode='23503'; end if;
  v_ent:=public.get_effective_vendor_entitlements(p_vendor_id); v_text:=v_ent#>>'{limits,storefronts}';
  if v_text is null or v_text !~ '^[0-9]+$' then raise exception 'Storefront entitlement policy is not configured' using errcode='55000'; end if;
  v_limit:=v_text::integer;
  if v_limit<1 then raise exception 'Storefront entitlement limit is invalid' using errcode='23514'; end if;
  select count(*) into v_used from public.storefronts where vendor_id=p_vendor_id and deleted_at is null;
  if v_used>=v_limit then raise exception 'Storefront subscription limit reached' using errcode='23514'; end if;
end;
$$;

create or replace function public.create_subscription_payment_attempt(
  p_vendor_id uuid,p_plan_price_id uuid,p_idempotency_key uuid,p_paystack_reference text
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_price public.subscription_plan_prices%rowtype; v_payment public.subscription_payments%rowtype;
begin
  if auth.uid() is null or not app_private.is_vendor_owner(p_vendor_id) then raise exception 'Vendor owner access required' using errcode='42501'; end if;
  if p_idempotency_key is null or p_paystack_reference is null or p_paystack_reference !~ '^[A-Za-z0-9_-]{8,120}$' then raise exception 'Invalid subscription payment reference' using errcode='22023'; end if;
  perform 1 from public.vendors where id=p_vendor_id for update;
  if not found then raise exception 'Vendor not found' using errcode='23503'; end if;
  select * into v_payment from public.subscription_payments where vendor_id=p_vendor_id and idempotency_key=p_idempotency_key;
  if found then return pg_catalog.jsonb_build_object('created',false,'payment_id',v_payment.id,'reference',v_payment.paystack_reference,'amount_kobo',v_payment.amount_kobo,'currency',v_payment.currency,'status',v_payment.status,'authorization_url',v_payment.authorization_url); end if;
  select pr.* into v_price from public.subscription_plan_prices pr join public.subscription_plans p on p.id=pr.plan_id
  where pr.id=p_plan_price_id and pr.is_active and p.is_active for share of pr,p;
  if not found then raise exception 'Selected subscription plan is unavailable' using errcode='23514'; end if;
  insert into public.subscription_payments(vendor_id,plan_id,billing_interval,amount_kobo,currency,status,paystack_reference,idempotency_key)
  values(p_vendor_id,v_price.plan_id,v_price.billing_interval,v_price.amount_kobo,v_price.currency,'pending',p_paystack_reference,p_idempotency_key)
  returning * into v_payment;
  return pg_catalog.jsonb_build_object('created',true,'payment_id',v_payment.id,'reference',v_payment.paystack_reference,'amount_kobo',v_payment.amount_kobo,'currency',v_payment.currency,'status',v_payment.status,'authorization_url',null);
end;
$$;

create or replace function public.update_subscription_payment_initialization(
  p_reference text,p_authorization_url text default null,p_failure_code text default null,p_failure_message text default null
)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  update public.subscription_payments
  set authorization_url=case when p_failure_code is null then p_authorization_url else null end,
      status=case when p_failure_code is null then status else 'failed' end,
      failed_at=case when p_failure_code is null then null else now() end,
      failure_code=p_failure_code,failure_message=left(p_failure_message,500)
  where paystack_reference=p_reference and status='pending';
  return found;
end;
$$;

create or replace function public.process_subscription_paystack_webhook(
  p_event_key text,p_event_type text,p_reference text,p_payload jsonb,p_signature_verified boolean,
  p_verified_status text,p_verified_reference text,p_verified_amount_kobo bigint,
  p_verified_currency text,p_verified_transaction_id numeric,p_processing_error text default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_event public.paystack_webhook_events%rowtype; v_payment public.subscription_payments%rowtype;
  v_sub public.vendor_subscriptions%rowtype; v_plan_key text; v_period_end timestamptz;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_event_key !~ '^[0-9a-f]{64}$' or p_event_type is null or jsonb_typeof(p_payload)<>'object' then raise exception 'Invalid Paystack event' using errcode='22023'; end if;
  insert into public.paystack_webhook_events(event_key,event_type,paystack_reference,payload,signature_verified)
  values(p_event_key,p_event_type,p_reference,p_payload,p_signature_verified) on conflict(event_key) do nothing;
  select * into v_event from public.paystack_webhook_events where event_key=p_event_key for update;
  if v_event.status in ('processed','ignored') then return pg_catalog.jsonb_build_object('duplicate',true,'status',v_event.status); end if;
  update public.paystack_webhook_events set status='processing',attempt_count=attempt_count+1,processing_error=null,signature_verified=p_signature_verified where id=v_event.id;
  if not p_signature_verified then
    update public.paystack_webhook_events set status='failed',processing_error='signature_not_verified',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',false,'status','failed');
  end if;
  if p_processing_error is not null then
    update public.paystack_webhook_events set status='failed',processing_error=left(p_processing_error,500),processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',false,'status','failed');
  end if;
  if p_event_type<>'charge.success' then
    update public.paystack_webhook_events set status='ignored',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',true,'status','ignored');
  end if;
  select * into v_payment from public.subscription_payments where paystack_reference=p_reference for update;
  if not found then
    update public.paystack_webhook_events set status='failed',processing_error='payment_reference_not_found',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',false,'status','failed');
  end if;
  if p_verified_status is distinct from 'success' or p_verified_reference is distinct from v_payment.paystack_reference
    or p_verified_amount_kobo is distinct from v_payment.amount_kobo or p_verified_currency is distinct from v_payment.currency
    or p_verified_transaction_id is null then
    update public.subscription_payments set status='failed',failed_at=coalesce(failed_at,now()),failure_code='paystack_verification_mismatch',failure_message='Paystack transaction verification did not match.' where id=v_payment.id and status='pending';
    update public.paystack_webhook_events set status='failed',processing_error='verified_transaction_mismatch',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',false,'status','failed');
  end if;
  if v_payment.status='success' then
    update public.paystack_webhook_events set status='processed',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('duplicate',true,'status','processed');
  end if;
  if v_payment.status<>'pending' then
    update public.paystack_webhook_events set status='failed',processing_error='payment_not_pending',processed_at=now() where id=v_event.id;
    return pg_catalog.jsonb_build_object('processed',false,'status','failed');
  end if;
  select plan_key into v_plan_key from public.subscription_plans where id=v_payment.plan_id;
  v_period_end:=case v_payment.billing_interval when 'monthly' then now()+interval '1 month' when 'quarterly' then now()+interval '3 months' when 'annual' then now()+interval '1 year' end;
  update public.subscription_payments set status='success',paystack_transaction_id=p_verified_transaction_id,verified_at=now(),paid_at=now(),failed_at=null,failure_code=null,failure_message=null where id=v_payment.id;
  select * into v_sub from public.vendor_subscriptions where vendor_id=v_payment.vendor_id for update;
  update public.vendor_subscriptions set status='active',plan_id=v_payment.plan_id,billing_interval=v_payment.billing_interval,
    started_at=coalesce(started_at,now()),current_period_started_at=now(),next_renewal_at=v_period_end,expires_at=v_period_end,cancelled_at=null,ended_at=null
  where vendor_id=v_payment.vendor_id;
  insert into public.subscription_history(vendor_id,event_type,from_status,to_status,plan_id,plan_key_snapshot,billing_interval,amount_kobo,actor_type,details)
  values(v_payment.vendor_id,'payment_verified',v_sub.status,'active',v_payment.plan_id,v_plan_key,v_payment.billing_interval,v_payment.amount_kobo,'paystack',
    pg_catalog.jsonb_build_object('payment_id',v_payment.id,'reference',v_payment.paystack_reference));
  update public.paystack_webhook_events set status='processed',processed_at=now() where id=v_event.id;
  return pg_catalog.jsonb_build_object('processed',true,'status','processed');
end;
$$;

alter table public.subscription_plans enable row level security;
alter table public.subscription_plan_prices enable row level security;
alter table public.subscription_plan_entitlements enable row level security;
alter table public.vendor_subscriptions enable row level security;
alter table public.subscription_history enable row level security;
alter table public.subscription_payments enable row level security;
alter table public.paystack_webhook_events enable row level security;
alter table public.subscription_global_entitlement_controls enable row level security;
alter table public.vendor_entitlement_overrides enable row level security;

create policy subscription_plans_select_available on public.subscription_plans
for select to anon,authenticated using(is_active);
create policy subscription_plan_prices_select_available on public.subscription_plan_prices
for select to anon,authenticated using(is_active and exists(select 1 from public.subscription_plans p where p.id=plan_id and p.is_active));
create policy subscription_plan_entitlements_select_available on public.subscription_plan_entitlements
for select to authenticated using(exists(select 1 from public.subscription_plans p where p.id=plan_id and p.is_active));
create policy vendor_subscriptions_select_vendor on public.vendor_subscriptions
for select to authenticated using(app_private.has_vendor_access(vendor_id));
create policy subscription_history_select_billing_admin on public.subscription_history
for select to authenticated using(app_private.is_vendor_owner(vendor_id) or app_private.is_vendor_admin(vendor_id));
create policy subscription_payments_select_billing_admin on public.subscription_payments
for select to authenticated using(app_private.is_vendor_owner(vendor_id) or app_private.is_vendor_admin(vendor_id));

revoke all on public.subscription_plans,public.subscription_plan_prices,public.subscription_plan_entitlements,
  public.vendor_subscriptions,public.subscription_history,public.subscription_payments,
  public.paystack_webhook_events,public.subscription_global_entitlement_controls,public.vendor_entitlement_overrides
from public,anon,authenticated,service_role;
grant select on public.subscription_plans,public.subscription_plan_prices to anon,authenticated;
grant select on public.subscription_plan_entitlements,public.vendor_subscriptions,public.subscription_history,public.subscription_payments to authenticated;
grant all on public.subscription_plans,public.subscription_plan_prices,public.subscription_plan_entitlements,
  public.vendor_subscriptions,public.subscription_history,public.subscription_payments,
  public.paystack_webhook_events,public.subscription_global_entitlement_controls,public.vendor_entitlement_overrides to service_role;

revoke all on function app_private.set_subscription_updated_at() from public,anon,authenticated,service_role;
revoke all on function app_private.create_legacy_vendor_subscription() from public,anon,authenticated,service_role;
revoke all on function app_private.assert_vendor_storefront_capacity(uuid) from public,anon,authenticated,service_role;
revoke all on function public.get_effective_vendor_entitlements(uuid) from public,anon,authenticated,service_role;
revoke all on function public.create_subscription_payment_attempt(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
revoke all on function public.update_subscription_payment_initialization(text,text,text,text) from public,anon,authenticated,service_role;
revoke all on function public.process_subscription_paystack_webhook(text,text,text,jsonb,boolean,text,text,bigint,text,numeric,text) from public,anon,authenticated,service_role;
grant execute on function public.get_effective_vendor_entitlements(uuid) to authenticated;
grant execute on function public.create_subscription_payment_attempt(uuid,uuid,uuid,text) to authenticated;
grant execute on function public.update_subscription_payment_initialization(text,text,text,text) to service_role;
grant execute on function public.process_subscription_paystack_webhook(text,text,text,jsonb,boolean,text,text,bigint,text,numeric,text) to service_role;

do $$
begin
  if exists(select 1 from public.vendors v left join public.vendor_subscriptions s on s.vendor_id=v.id where s.vendor_id is null) then
    raise exception '0015 validation failed: existing Vendor lacks a legacy subscription row';
  end if;
  if exists(select 1 from public.vendor_subscriptions where status='legacy' and (plan_id is not null or billing_interval is not null)) then
    raise exception '0015 validation failed: legacy subscription has paid plan data';
  end if;
  if exists(select 1 from public.subscription_plans) or exists(select 1 from public.subscription_plan_prices)
     or exists(select 1 from public.subscription_plan_entitlements) then
    raise exception '0015 validation failed: commercial configuration was unexpectedly seeded';
  end if;
  if not exists(select 1 from pg_constraint where conrelid='public.storefronts'::regclass and conname='storefronts_vendor_id_key' and contype='u') then
    raise exception '0015 validation failed: one-Storefront-per-Vendor constraint changed';
  end if;
end;
$$;
