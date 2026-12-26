do $$
begin
  if not exists (
    select 1
    from pg_catalog.pg_available_extensions
    where name = 'pgcrypto'
  ) then
    raise exception 'Required extension pgcrypto is not available';
  end if;
end
$$;

create schema if not exists extensions;

create extension if not exists pgcrypto with schema extensions;

create schema if not exists app_private;

revoke all on schema app_private from public;

do $$
begin
  if exists (
    select 1
    from pg_catalog.pg_roles
    where rolname = 'anon'
  ) then
    execute 'revoke all on schema app_private from anon';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_roles
    where rolname = 'authenticated'
  ) then
    execute 'revoke all on schema app_private from authenticated';
  end if;
end
$$;

create or replace function app_private.set_updated_at()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  new.updated_at := pg_catalog.now();
  return new;
end;
$$;

create or replace function app_private.prevent_vendor_id_change()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if tg_op = 'UPDATE' then
    if new.vendor_id is distinct from old.vendor_id then
      raise exception 'vendor_id is immutable'
        using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

revoke all on function app_private.set_updated_at() from public;
revoke all on function app_private.prevent_vendor_id_change() from public;

do $$
begin
  if exists (
    select 1
    from pg_catalog.pg_roles
    where rolname = 'anon'
  ) then
    execute 'revoke all on function app_private.set_updated_at() from anon';
    execute 'revoke all on function app_private.prevent_vendor_id_change() from anon';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_roles
    where rolname = 'authenticated'
  ) then
    execute 'revoke all on function app_private.set_updated_at() from authenticated';
    execute 'revoke all on function app_private.prevent_vendor_id_change() from authenticated';
  end if;
end
$$;
