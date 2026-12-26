create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  avatar_storage_key text,
  phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.vendors (
  id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references auth.users(id) on delete restrict,
  business_name text not null check (btrim(business_name) <> ''),
  status text not null default 'pending' check (status in ('pending', 'active', 'suspended', 'closed')),
  country_code text not null default 'NG',
  default_currency text not null default 'NGN' check (default_currency = 'NGN'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  closed_at timestamptz
);

create table public.vendor_profiles (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  description text,
  contact_email text,
  contact_phone text,
  whatsapp_number text,
  address_line1 text,
  address_line2 text,
  city text,
  state text,
  country_code text not null default 'NG',
  logo_storage_key text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.vendor_settings (
  vendor_id uuid primary key references public.vendors(id) on delete cascade,
  timezone text not null default 'Africa/Lagos' check (btrim(timezone) <> ''),
  order_number_prefix text not null default 'ZN' check (btrim(order_number_prefix) <> ''),
  invoice_number_prefix text not null default 'INV' check (btrim(invoice_number_prefix) <> ''),
  receipt_number_prefix text not null default 'RCP' check (btrim(receipt_number_prefix) <> ''),
  reservation_expiry_minutes integer not null default 60 check (reservation_expiry_minutes > 0),
  default_low_stock_threshold integer not null default 5 check (default_low_stock_threshold >= 0),
  flat_delivery_fee_kobo bigint not null default 0 check (flat_delivery_fee_kobo >= 0),
  free_delivery_threshold_kobo bigint check (free_delivery_threshold_kobo is null or free_delivery_threshold_kobo >= 0),
  delivery_enabled boolean not null default false,
  pickup_enabled boolean not null default true,
  invoice_due_days integer not null default 7 check (invoice_due_days >= 0),
  invoice_terms text,
  notification_preferences jsonb not null default '{}'::jsonb check (jsonb_typeof(notification_preferences) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.vendor_members (
  id uuid primary key default gen_random_uuid(),
  vendor_id uuid not null references public.vendors(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('admin', 'manager', 'staff')),
  status text not null default 'invited' check (status in ('invited', 'active', 'suspended', 'removed')),
  permissions jsonb not null default '{}'::jsonb check (
    jsonb_typeof(permissions) = 'object'
    and (permissions - array[
      'catalog:manage',
      'inventory:manage',
      'orders:manage',
      'orders:fulfill_unpaid',
      'payments:confirm',
      'payment_methods:manage',
      'storefront:manage',
      'settings:manage',
      'members:manage',
      'documents:manage'
    ]) = '{}'::jsonb
    and not jsonb_path_exists(permissions, '$.* ? (@.type() != "boolean")')
  ),
  invited_by_user_id uuid references auth.users(id) on delete set null,
  invited_at timestamptz,
  joined_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (vendor_id, user_id)
);

create index vendors_owner_user_id_idx on public.vendors (owner_user_id);
create index vendors_status_idx on public.vendors (status);

create index vendor_members_user_id_idx on public.vendor_members (user_id);
create index vendor_members_invited_by_user_id_idx on public.vendor_members (invited_by_user_id);
create index vendor_members_active_user_idx on public.vendor_members (user_id, vendor_id) where status = 'active';

create or replace function app_private.is_vendor_owner(p_vendor_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.vendors v
    where v.id = p_vendor_id
      and v.owner_user_id = auth.uid()
  );
$$;

create or replace function app_private.has_vendor_access(p_vendor_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select app_private.is_vendor_owner(p_vendor_id)
    or exists (
      select 1
      from public.vendor_members m
      where m.vendor_id = p_vendor_id
        and m.user_id = auth.uid()
        and m.status = 'active'
    );
$$;

create or replace function app_private.has_vendor_permission(p_vendor_id uuid, p_permission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_permission is null
      or p_permission not in (
        'catalog:manage',
        'inventory:manage',
        'orders:manage',
        'orders:fulfill_unpaid',
        'payments:confirm',
        'payment_methods:manage',
        'storefront:manage',
        'settings:manage',
        'members:manage',
        'documents:manage'
      )
    then false
    else app_private.is_vendor_owner(p_vendor_id)
      or exists (
        select 1
        from public.vendor_members m
        where m.vendor_id = p_vendor_id
          and m.user_id = auth.uid()
          and m.status = 'active'
          and (
            m.role = 'admin'
            or m.permissions @> pg_catalog.jsonb_build_object(p_permission, true)
          )
      )
  end;
$$;

create or replace function app_private.is_vendor_admin(p_vendor_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.vendor_members m
    where m.vendor_id = p_vendor_id
      and m.user_id = auth.uid()
      and m.status = 'active'
      and m.role = 'admin'
  );
$$;

create or replace function app_private.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, phone)
  values (
    new.id,
    nullif(pg_catalog.btrim(new.raw_user_meta_data ->> 'full_name'), ''),
    nullif(pg_catalog.btrim(new.phone::text), '')
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

create or replace function app_private.prevent_owner_membership()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1
    from public.vendors v
    where v.id = new.vendor_id
      and v.owner_user_id = new.user_id
  ) then
    raise exception 'vendor owner cannot be added as a member'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create trigger profiles_set_updated_at
before update on public.profiles
for each row execute function app_private.set_updated_at();

create trigger vendors_set_updated_at
before update on public.vendors
for each row execute function app_private.set_updated_at();

create trigger vendor_profiles_set_updated_at
before update on public.vendor_profiles
for each row execute function app_private.set_updated_at();

create trigger vendor_profiles_prevent_vendor_id_change
before update on public.vendor_profiles
for each row execute function app_private.prevent_vendor_id_change();

create trigger vendor_settings_set_updated_at
before update on public.vendor_settings
for each row execute function app_private.set_updated_at();

create trigger vendor_settings_prevent_vendor_id_change
before update on public.vendor_settings
for each row execute function app_private.prevent_vendor_id_change();

create trigger vendor_members_set_updated_at
before update on public.vendor_members
for each row execute function app_private.set_updated_at();

create trigger vendor_members_prevent_vendor_id_change
before update on public.vendor_members
for each row execute function app_private.prevent_vendor_id_change();

create trigger vendor_members_prevent_owner_membership
before insert or update on public.vendor_members
for each row execute function app_private.prevent_owner_membership();

create trigger on_auth_user_created
after insert on auth.users
for each row execute function app_private.handle_new_user();

alter table public.profiles enable row level security;
alter table public.vendors enable row level security;
alter table public.vendor_profiles enable row level security;
alter table public.vendor_settings enable row level security;
alter table public.vendor_members enable row level security;

create policy profiles_select_own
on public.profiles
for select
to authenticated
using (id = auth.uid());

create policy profiles_update_own
on public.profiles
for update
to authenticated
using (id = auth.uid())
with check (id = auth.uid());

create policy vendors_select_accessible
on public.vendors
for select
to authenticated
using (app_private.has_vendor_access(id));

create policy vendor_profiles_select_accessible
on public.vendor_profiles
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy vendor_settings_select_accessible
on public.vendor_settings
for select
to authenticated
using (app_private.has_vendor_access(vendor_id));

create policy vendor_members_select_own
on public.vendor_members
for select
to authenticated
using (user_id = auth.uid());

create policy vendor_members_select_tenant
on public.vendor_members
for select
to authenticated
using (
  app_private.is_vendor_owner(vendor_id)
  or app_private.is_vendor_admin(vendor_id)
);

revoke all on table public.profiles from public, anon, authenticated;
revoke all on table public.vendors from public, anon, authenticated;
revoke all on table public.vendor_profiles from public, anon, authenticated;
revoke all on table public.vendor_settings from public, anon, authenticated;
revoke all on table public.vendor_members from public, anon, authenticated;

grant select on table public.profiles to authenticated;
grant update (full_name, avatar_storage_key, phone) on table public.profiles to authenticated;

grant select on table public.vendors to authenticated;
grant select on table public.vendor_profiles to authenticated;
grant select on table public.vendor_settings to authenticated;
grant select on table public.vendor_members to authenticated;

grant all on table public.profiles to service_role;
grant all on table public.vendors to service_role;
grant all on table public.vendor_profiles to service_role;
grant all on table public.vendor_settings to service_role;
grant all on table public.vendor_members to service_role;

revoke all on function app_private.is_vendor_owner(uuid) from public, anon, authenticated;
revoke all on function app_private.has_vendor_access(uuid) from public, anon, authenticated;
revoke all on function app_private.has_vendor_permission(uuid, text) from public, anon, authenticated;
revoke all on function app_private.is_vendor_admin(uuid) from public, anon, authenticated;
revoke all on function app_private.handle_new_user() from public, anon, authenticated;
revoke all on function app_private.prevent_owner_membership() from public, anon, authenticated;

grant execute on function app_private.is_vendor_owner(uuid) to authenticated;
grant execute on function app_private.has_vendor_access(uuid) to authenticated;
grant execute on function app_private.has_vendor_permission(uuid, text) to authenticated;
grant execute on function app_private.is_vendor_admin(uuid) to authenticated;
