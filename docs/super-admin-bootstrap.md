# Trusted Super Admin bootstrap and Worker configuration

This procedure creates the first platform administrator without adding a public signup path. Ordinary Vendor accounts cannot call the bootstrap RPCs or the role provisioning endpoint.

## First trusted administrator

1. Confirm the target Supabase project and that Migrations 0033–0034 are applied to that project. The bootstrap RPCs fail closed when they are absent.
2. Have the intended administrator create and verify a normal Zá»¥ta Auth account. Obtain that account’s Auth user ID from trusted Supabase Auth administration. Do not accept an ID or role claim from a browser request as proof of operator identity.
3. In a trusted operator environment, provide `SUPABASE_URL` (or `PUBLIC_SUPABASE_URL`), `SUPABASE_SERVICE_ROLE_KEY`, and `ZUTA_FIRST_SUPER_ADMIN_USER_ID` as environment variables using the organization’s secret manager. Do not pass the service-role key as a command argument, put it in a committed file, or print it.
4. Run `npm run bootstrap:first-super-admin` from the checked-out application. The script uses the service key only for Supabase Auth Admin and the service-role-only bootstrap RPCs. The database refuses to reserve if a trusted Super Admin already exists, serializes competing targets in a singleton row, and permits an interrupted pending operation to retry only for the same Auth user. Auth metadata is updated while preserving the user’s other `app_metadata`; no Auth or business user is created or deleted.
5. Confirm the command reports completion, then have the target user sign in again. The control centre is at `/admin/subscriptions`.

If Auth metadata was updated but the command stopped before finalization, rerun it for the same target. A different target remains blocked by the reservation. If all current Super Admins are unavailable after bootstrap, project owners must use trusted Supabase Auth administration to restore `app_metadata.platform_role=super_admin` to an approved existing user. There is no browser recovery or self-grant route.

## Cloudflare Worker secret

On the exact Worker serving the Astro application, open Cloudflare Dashboard → Workers & Pages → the application Worker → Settings → Variables and Secrets. Add `SUPABASE_SERVICE_ROLE_KEY` as a **Secret** for each environment that needs server-side Supabase Admin operations. Use the project’s service-role key in that secret manager flow; do not place it in a `PUBLIC_` variable, client bundle, repository, or support message. Existing Order checkout, payment submission, and subscription endpoints also use this binding.

After deployment, sign in as a Super Admin and open the Admin access tab. Its authenticated readiness check reports only configured or missing status. It never returns the secret. Missing or whitespace-only values cause server endpoints to return an unavailable response; no privileged request proceeds.

## Authorization and revocation

- `/admin/subscriptions` checks the current Auth user on the server. Ordinary Vendors receive a not-found response, and the admin navigation is hidden from them.
- The Worker role endpoint verifies the acting user with Supabase Auth and requires the current trusted Super Admin claim before using the server-only service key. A Super Admin cannot revoke their own role in that endpoint.
- The database authorization helper reads current `auth.users.raw_app_meta_data`, not a stale JWT role claim. Removing the trusted role closes database RPC/RLS authorization immediately. `user_metadata` and Vendor roles never confer platform access.
- Plan, subscription, entitlement, role, and Auth actions remain subject to their server-side authorization boundaries even if a browser changes its UI state.

The application code and local regression tests cannot confirm whether a deployed Cloudflare environment has the secret configured. Do not treat the readiness check as passed until it has been checked in each intended environment.
