begin;

create table public.platform_admin_bootstrap (
  singleton boolean primary key default true check (singleton),
  target_user_id uuid not null references auth.users(id) on delete restrict,
  status text not null check (status in ('pending','completed')),
  started_at timestamptz not null default now(),
  completed_at timestamptz,
  check ((status='completed') = (completed_at is not null))
);
alter table public.platform_admin_bootstrap enable row level security;
revoke all on public.platform_admin_bootstrap from public,anon,authenticated,service_role;
grant all on public.platform_admin_bootstrap to service_role;

create or replace function public.reserve_platform_admin_bootstrap(p_target_user_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_bootstrap public.platform_admin_bootstrap%rowtype;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Trusted service role required for first-admin bootstrap' using errcode='42501';
  end if;
  if p_target_user_id is null or not exists(select 1 from auth.users where id=p_target_user_id) then
    raise exception 'Bootstrap target Auth user was not found' using errcode='23503';
  end if;

  select * into v_bootstrap from public.platform_admin_bootstrap where singleton for update;
  if found then
    if v_bootstrap.status='pending' and v_bootstrap.target_user_id=p_target_user_id then return true; end if;
    raise exception 'First-admin bootstrap is already reserved or completed' using errcode='23514';
  end if;

  if exists(select 1 from auth.users where raw_app_meta_data->>'platform_role'='super_admin') then
    raise exception 'A trusted Super Admin already exists; bootstrap is one-time only' using errcode='23514';
  end if;

  insert into public.platform_admin_bootstrap(singleton,target_user_id,status)
    values(true,p_target_user_id,'pending') on conflict(singleton) do nothing;
  select * into v_bootstrap from public.platform_admin_bootstrap where singleton for update;
  if not found or v_bootstrap.status<>'pending' or v_bootstrap.target_user_id<>p_target_user_id then
    raise exception 'Another first-admin bootstrap target is already reserved' using errcode='23514';
  end if;
  return true;
end;
$$;

create or replace function public.complete_platform_admin_bootstrap(p_target_user_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_bootstrap public.platform_admin_bootstrap%rowtype;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Trusted service role required for first-admin bootstrap' using errcode='42501';
  end if;
  select * into v_bootstrap from public.platform_admin_bootstrap where singleton for update;
  if not found or v_bootstrap.target_user_id<>p_target_user_id then
    raise exception 'Bootstrap reservation does not match the target Auth user' using errcode='42501';
  end if;
  if v_bootstrap.status='completed' then return true; end if;
  if not exists(select 1 from auth.users where id=p_target_user_id
    and raw_app_meta_data->>'platform_role'='super_admin') then
    raise exception 'Supabase Auth has not confirmed the trusted Super Admin role' using errcode='23514';
  end if;
  update public.platform_admin_bootstrap set status='completed',completed_at=now() where singleton;
  return true;
end;
$$;

revoke all on function public.reserve_platform_admin_bootstrap(uuid) from public,anon,authenticated,service_role;
revoke all on function public.complete_platform_admin_bootstrap(uuid) from public,anon,authenticated,service_role;
grant execute on function public.reserve_platform_admin_bootstrap(uuid) to service_role;
grant execute on function public.complete_platform_admin_bootstrap(uuid) to service_role;

comment on table public.platform_admin_bootstrap is
  'One-time first Super Admin bootstrap reservation. No browser role can read or modify it; a pending reservation is resumable only for the same Auth user.';
comment on function public.reserve_platform_admin_bootstrap(uuid) is
  'Service-role-only, concurrency-safe one-time first-admin reservation; refuses when a trusted app_metadata Super Admin already exists.';
comment on function public.complete_platform_admin_bootstrap(uuid) is
  'Service-role-only finalization after Auth confirms app_metadata.platform_role=super_admin for the reserved first user.';
commit;
