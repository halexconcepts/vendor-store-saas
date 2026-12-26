begin;

create or replace function app_private.is_platform_super_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and exists(
    select 1 from auth.users u
    where u.id=auth.uid() and u.raw_app_meta_data->>'platform_role'='super_admin'
  );
$$;

comment on function app_private.is_platform_super_admin() is
  'Authorizes platform access only from the current trusted Auth users.raw_app_meta_data claim, so role revocation takes effect for existing JWTs immediately.';

commit;
