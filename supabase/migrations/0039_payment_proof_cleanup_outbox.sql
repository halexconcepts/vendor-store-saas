begin;

create table public.payment_proof_cleanup_outbox (
  id uuid primary key default gen_random_uuid(),
  object_key text not null unique,
  proof_id uuid references public.order_payment_proofs(id) on delete restrict,
  reason text not null,
  status text not null default 'queued',
  attempt_count integer not null default 0,
  eligible_after timestamptz not null default now(),
  available_at timestamptz not null default now(),
  claimed_at timestamptz,
  claim_expires_at timestamptz,
  claim_token uuid,
  completed_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint payment_proof_cleanup_outbox_object_key_check check (
    char_length(object_key) between 1 and 512
    and object_key ~ '^payment-proofs/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  ),
  constraint payment_proof_cleanup_outbox_reason_check
    check (reason in ('failed_upload', 'expired_pending_upload', 'unreferenced_object')),
  constraint payment_proof_cleanup_outbox_proof_reason_check check (
    (reason = 'unreferenced_object' and proof_id is null)
    or (reason in ('failed_upload', 'expired_pending_upload') and proof_id is not null)
  ),
  constraint payment_proof_cleanup_outbox_status_check
    check (status in ('queued', 'claimed', 'deleted', 'failed', 'skipped')),
  constraint payment_proof_cleanup_outbox_attempt_check
    check (attempt_count between 0 and 20),
  constraint payment_proof_cleanup_outbox_error_check
    check (last_error is null or char_length(last_error) between 1 and 500),
  constraint payment_proof_cleanup_outbox_claim_check check (
    (status in ('queued', 'failed') and claim_token is null and claimed_at is null
      and claim_expires_at is null and completed_at is null)
    or (status = 'claimed' and claim_token is not null and claimed_at is not null
      and claim_expires_at is not null and completed_at is null)
    or (status in ('deleted', 'skipped') and claim_token is null and completed_at is not null)
  )
);

create index payment_proof_cleanup_outbox_ready_idx
  on public.payment_proof_cleanup_outbox(status, available_at, created_at)
  where status in ('queued', 'failed') or status = 'claimed';

alter table public.payment_proof_cleanup_outbox enable row level security;

revoke all on public.payment_proof_cleanup_outbox from public, anon, authenticated, service_role;
grant select on public.payment_proof_cleanup_outbox to service_role;

create or replace function app_private.payment_proof_object_is_referenced(p_object_key text)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_object_key is not null and (
    exists (select 1 from public.order_payment_proofs where object_key = p_object_key)
    or exists (select 1 from public.vendor_storage_objects where object_key = p_object_key)
    or exists (select 1 from public.vendor_storage_upload_reservations where object_key = p_object_key)
  )
$$;

create or replace function public.process_stale_payment_proof_cleanup(
  p_retention_hours integer default 168,
  p_limit integer default 100,
  p_dry_run boolean default true
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_count integer := 0;
  v_candidates jsonb := '[]'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_retention_hours is null or p_retention_hours < 24 or p_retention_hours > 2160
     or p_limit is null or p_limit < 1 or p_limit > 200 or p_dry_run is null then
    raise exception 'Invalid payment proof cleanup request' using errcode = '22023';
  end if;

  if p_dry_run then
    select coalesce(jsonb_agg(jsonb_build_object(
      'object_key', c.object_key,
      'proof_id', c.proof_id,
      'reason', c.reason,
      'proof_status', c.proof_status,
      'created_at', c.created_at,
      'outbox_status', c.outbox_status
    ) order by c.created_at, c.object_key), '[]'::jsonb)
    into v_candidates
    from (
      select pp.object_key, pp.id as proof_id,
        case when pp.status = 'failed' then 'failed_upload' else 'expired_pending_upload' end as reason,
        pp.status as proof_status,
        pp.created_at,
        (select o.status from public.payment_proof_cleanup_outbox o
          where o.object_key = pp.object_key) as outbox_status
      from public.order_payment_proofs pp
      join public.vendor_storage_upload_reservations r on r.id = pp.storage_reservation_id
      left join public.vendor_storage_objects so on so.object_key = pp.object_key
      where pp.status in ('pending', 'failed')
        and pp.created_at <= now() - make_interval(hours => p_retention_hours)
        and r.status <> 'completed'
        and (r.status = 'cancelled' or (r.status = 'reserved' and r.expires_at <= now()))
        and so.object_key is null
        and not exists (
          select 1 from public.payment_proof_cleanup_outbox o
          where o.object_key = pp.object_key and o.status in ('deleted', 'skipped')
        )
      order by pp.created_at asc, pp.id asc
      limit p_limit
    ) c;
    return jsonb_build_object(
      'dry_run', true,
      'candidates', v_candidates,
      'count', jsonb_array_length(v_candidates)
    );
  end if;

  insert into public.payment_proof_cleanup_outbox(object_key, proof_id, reason, eligible_after)
  select pp.object_key, pp.id,
    case when pp.status = 'failed' then 'failed_upload' else 'expired_pending_upload' end,
    pp.created_at + make_interval(hours => p_retention_hours)
  from public.order_payment_proofs pp
  join public.vendor_storage_upload_reservations r on r.id = pp.storage_reservation_id
  left join public.vendor_storage_objects so on so.object_key = pp.object_key
  where pp.status in ('pending', 'failed')
    and pp.created_at <= now() - make_interval(hours => p_retention_hours)
    and r.status <> 'completed'
    and (r.status = 'cancelled' or (r.status = 'reserved' and r.expires_at <= now()))
    and so.object_key is null
    and not exists (
      select 1 from public.payment_proof_cleanup_outbox o where o.object_key = pp.object_key
    )
  order by pp.created_at asc, pp.id asc
  limit p_limit;
  get diagnostics v_count = row_count;
  return jsonb_build_object('dry_run', false, 'enqueued', v_count);
end;
$$;

create or replace function public.process_unreferenced_payment_proof_cleanup(
  p_object_keys text[],
  p_object_uploaded_at timestamptz[],
  p_retention_hours integer default 168,
  p_dry_run boolean default true
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_length integer;
  v_count integer := 0;
  v_candidates jsonb := '[]'::jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_retention_hours is null or p_retention_hours < 24 or p_retention_hours > 2160
     or p_dry_run is null or p_object_keys is null or p_object_uploaded_at is null then
    raise exception 'Invalid unreferenced payment proof cleanup request' using errcode = '22023';
  end if;
  v_length := cardinality(p_object_keys);
  if v_length <> cardinality(p_object_uploaded_at) or v_length > 200 then
    raise exception 'Invalid unreferenced payment proof cleanup request' using errcode = '22023';
  end if;
  if v_length > 0 and exists (
    select 1
    from unnest(p_object_keys, p_object_uploaded_at) as candidate(object_key, uploaded_at)
    where candidate.object_key is null
       or candidate.object_key !~ '^payment-proofs/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       or candidate.uploaded_at is null
       or candidate.uploaded_at > now() - make_interval(hours => p_retention_hours)
  ) then
    raise exception 'Invalid unreferenced payment proof cleanup request' using errcode = '22023';
  end if;

  if p_dry_run then
    select coalesce(jsonb_agg(c.object_key order by c.uploaded_at, c.object_key), '[]'::jsonb)
    into v_candidates
    from unnest(p_object_keys, p_object_uploaded_at) as c(object_key, uploaded_at)
    where not app_private.payment_proof_object_is_referenced(c.object_key)
      and not exists (
        select 1 from public.payment_proof_cleanup_outbox o
        where o.object_key = c.object_key and o.status in ('deleted', 'skipped')
      );
    return jsonb_build_object(
      'dry_run', true,
      'candidates', v_candidates,
      'count', jsonb_array_length(v_candidates)
    );
  end if;

  insert into public.payment_proof_cleanup_outbox(object_key, proof_id, reason, eligible_after)
  select c.object_key, null, 'unreferenced_object',
    c.uploaded_at + make_interval(hours => p_retention_hours)
  from unnest(p_object_keys, p_object_uploaded_at) as c(object_key, uploaded_at)
  where not app_private.payment_proof_object_is_referenced(c.object_key)
    and not exists (
      select 1 from public.payment_proof_cleanup_outbox o
      where o.object_key = c.object_key and o.status in ('deleted', 'skipped')
    )
  on conflict (object_key) do nothing;
  get diagnostics v_count = row_count;
  return jsonb_build_object('dry_run', false, 'enqueued', v_count);
end;
$$;

create or replace function public.claim_payment_proof_cleanup(
  p_limit integer default 10,
  p_lease_seconds integer default 300
) returns table(
  outbox_id uuid,
  claim_token uuid,
  object_key text,
  proof_id uuid,
  reason text,
  attempt_count integer
) language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 100
     or p_lease_seconds is null or p_lease_seconds < 30 or p_lease_seconds > 3600 then
    raise exception 'Invalid payment proof cleanup claim request' using errcode = '22023';
  end if;

  return query
  with candidates as (
    select o.id
    from public.payment_proof_cleanup_outbox o
    where o.attempt_count < 20
      and o.eligible_after <= now()
      and (
        (o.status in ('queued', 'failed') and o.available_at <= now())
        or (o.status = 'claimed' and o.claim_expires_at <= now())
      )
    order by o.available_at asc, o.created_at asc, o.id asc
    for update skip locked
    limit p_limit
  ), updated as (
    update public.payment_proof_cleanup_outbox o
    set status = 'claimed',
        attempt_count = o.attempt_count + 1,
        claim_token = gen_random_uuid(),
        claimed_at = now(),
        claim_expires_at = now() + make_interval(secs => p_lease_seconds),
        last_error = null,
        updated_at = now()
    from candidates c
    where o.id = c.id
    returning o.id, o.claim_token, o.object_key, o.proof_id, o.reason, o.attempt_count
  )
  select u.id, u.claim_token, u.object_key, u.proof_id, u.reason, u.attempt_count
  from updated u;
end;
$$;

create or replace function public.recheck_payment_proof_cleanup(
  p_outbox_id uuid,
  p_claim_token uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_job public.payment_proof_cleanup_outbox%rowtype;
  v_proof public.order_payment_proofs%rowtype;
  v_reservation public.vendor_storage_upload_reservations%rowtype;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_outbox_id is null or p_claim_token is null then
    raise exception 'Payment proof cleanup claim is invalid or expired' using errcode = '22023';
  end if;

  select * into v_job from public.payment_proof_cleanup_outbox
  where id = p_outbox_id
  for update;
  if not found or v_job.status <> 'claimed' or v_job.claim_token <> p_claim_token
     or v_job.claim_expires_at <= now() then
    raise exception 'Payment proof cleanup claim is invalid or expired' using errcode = 'P0002';
  end if;
  if v_job.eligible_after > now() then
    return jsonb_build_object('eligible', false, 'retained', true, 'object_key', v_job.object_key);
  end if;

  if v_job.reason = 'unreferenced_object' then
    if app_private.payment_proof_object_is_referenced(v_job.object_key) then
      update public.payment_proof_cleanup_outbox
      set status = 'skipped', claim_token = null, completed_at = now(), updated_at = now()
      where id = v_job.id;
      return jsonb_build_object('eligible', false, 'skipped', true, 'object_key', v_job.object_key);
    end if;
    return jsonb_build_object(
      'eligible', true,
      'object_key', v_job.object_key,
      'reason', v_job.reason
    );
  end if;

  select * into v_proof from public.order_payment_proofs
  where id = v_job.proof_id and object_key = v_job.object_key
  for update;
  if not found then
    update public.payment_proof_cleanup_outbox
    set status = 'skipped', claim_token = null, completed_at = now(), updated_at = now()
    where id = v_job.id;
    return jsonb_build_object('eligible', false, 'skipped', true, 'object_key', v_job.object_key);
  end if;

  select * into v_reservation from public.vendor_storage_upload_reservations
  where id = v_proof.storage_reservation_id;

  if v_proof.status not in ('pending', 'failed')
     or v_reservation.status = 'completed'
     or not (v_reservation.status = 'cancelled'
       or (v_reservation.status = 'reserved' and v_reservation.expires_at <= now()))
     or exists (
       select 1 from public.vendor_storage_objects so where so.object_key = v_proof.object_key
     ) then
    update public.payment_proof_cleanup_outbox
    set status = 'skipped', claim_token = null, completed_at = now(), updated_at = now()
    where id = v_job.id;
    return jsonb_build_object('eligible', false, 'skipped', true, 'object_key', v_job.object_key);
  end if;

  if v_proof.status = 'pending' then
    update public.order_payment_proofs
    set status = 'failed', updated_at = now()
    where id = v_proof.id;
  end if;
  if v_reservation.status = 'reserved' then
    perform public.cancel_vendor_storage_upload(v_proof.storage_reservation_id);
  end if;

  return jsonb_build_object(
    'eligible', true,
    'object_key', v_job.object_key,
    'reason', v_job.reason
  );
end;
$$;

create or replace function public.complete_payment_proof_cleanup(
  p_outbox_id uuid,
  p_claim_token uuid
) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_outbox_id is null or p_claim_token is null then
    raise exception 'Payment proof cleanup claim is invalid' using errcode = '22023';
  end if;

  update public.payment_proof_cleanup_outbox
  set status = 'deleted',
      claim_token = null,
      completed_at = now(),
      last_error = null,
      updated_at = now()
  where id = p_outbox_id and status = 'claimed' and claim_token = p_claim_token;
  return found;
end;
$$;

create or replace function public.fail_payment_proof_cleanup(
  p_outbox_id uuid,
  p_claim_token uuid,
  p_error text
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_error text := left(btrim(coalesce(p_error, '')), 500);
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_outbox_id is null or p_claim_token is null then
    raise exception 'Payment proof cleanup claim is invalid' using errcode = '22023';
  end if;
  if v_error = '' then
    v_error := 'Payment proof cleanup failed';
  end if;

  update public.payment_proof_cleanup_outbox
  set status = 'failed',
      claim_token = null,
      claimed_at = null,
      claim_expires_at = null,
      available_at = now() + make_interval(secs =>
        (least(60 * (2 ^ least(greatest(attempt_count - 1, 0), 6)), 3600))::integer),
      last_error = v_error,
      updated_at = now()
  where id = p_outbox_id and status = 'claimed' and claim_token = p_claim_token;
  return found;
end;
$$;

revoke all on function app_private.payment_proof_object_is_referenced(text)
  from public, anon, authenticated, service_role;
revoke all on function public.process_stale_payment_proof_cleanup(integer, integer, boolean)
  from public, anon, authenticated, service_role;
revoke all on function public.process_unreferenced_payment_proof_cleanup(text[], timestamptz[], integer, boolean)
  from public, anon, authenticated, service_role;
revoke all on function public.claim_payment_proof_cleanup(integer, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.recheck_payment_proof_cleanup(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.complete_payment_proof_cleanup(uuid, uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.fail_payment_proof_cleanup(uuid, uuid, text)
  from public, anon, authenticated, service_role;

grant execute on function public.process_stale_payment_proof_cleanup(integer, integer, boolean) to service_role;
grant execute on function public.process_unreferenced_payment_proof_cleanup(text[], timestamptz[], integer, boolean) to service_role;
grant execute on function public.claim_payment_proof_cleanup(integer, integer) to service_role;
grant execute on function public.recheck_payment_proof_cleanup(uuid, uuid) to service_role;
grant execute on function public.complete_payment_proof_cleanup(uuid, uuid) to service_role;
grant execute on function public.fail_payment_proof_cleanup(uuid, uuid, text) to service_role;

commit;
