import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { canRevokePlatformRole, hasServiceRoleConfiguration, isTrustedSuperAdmin } from "../../../lib/platformAdmin";

export const prerender = false;

const HEADERS = {
  "Cache-Control": "no-store",
  "Content-Type": "application/json; charset=utf-8",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: HEADERS });
}

export const POST: APIRoute = async ({ request }) => {
  const bearer = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer || bearer.length > 4096) return json({ error: "Sign in as a Super Admin to continue." }, 401);

  let payload: Record<string, unknown>;
  try {
    const raw = await request.text();
    if (raw.length > 2048) return json({ error: "Request too large." }, 413);
    const parsed: unknown = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return json({ error: "Invalid request." }, 400);
    payload = parsed as Record<string, unknown>;
  } catch {
    return json({ error: "Invalid request." }, 400);
  }

  const targetUserId = typeof payload.targetUserId === "string" ? payload.targetUserId : "";
  const enabled = payload.enabled;
  if (!UUID_RE.test(targetUserId) || typeof enabled !== "boolean") {
    return json({ error: "Enter a valid Auth user ID and role action." }, 400);
  }

  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string };
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const anonKey = import.meta.env.PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anonKey) {
    return json({ error: "Trusted role provisioning is not configured on this Worker." }, 503);
  }

  const actorClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${bearer}` } },
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: actorData, error: actorError } = await actorClient.auth.getUser(bearer);
  const actor = actorData.user;
  if (actorError || !actor) return json({ error: "Your session is not valid. Sign in again." }, 401);
  if (!isTrustedSuperAdmin(actor)) return json({ error: "Super Admin access is required." }, 403);
  if (!canRevokePlatformRole(actor.id, targetUserId, enabled)) {
    return json({ error: "Use another Super Admin to revoke your own platform role." }, 400);
  }
  if (!hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY)) {
    return json({ error: "Trusted role provisioning is not configured on this Worker." }, 503);
  }

  const service = createClient(url, workerEnv.SUPABASE_SERVICE_ROLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: targetResult, error: targetError } = await service.auth.admin.getUserById(targetUserId);
  if (targetError || !targetResult.user) return json({ error: "Auth user was not found." }, 404);

  const appMetadata = { ...(targetResult.user.app_metadata ?? {}) } as Record<string, unknown>;
  if (enabled) appMetadata.platform_role = "super_admin";
  else delete appMetadata.platform_role;

  const { error: updateError } = await service.auth.admin.updateUserById(targetUserId, {
    app_metadata: appMetadata,
  });
  if (updateError) return json({ error: "The trusted platform role could not be updated." }, 502);
  return json({ updated: true, enabled });
};

export const GET: APIRoute = async ({ request }) => {
  const bearer = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer || bearer.length > 4096) return json({ error: "Sign in as a Super Admin to continue." }, 401);
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const anonKey = import.meta.env.PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anonKey) return json({ error: "Platform role status is unavailable." }, 503);
  const actorClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${bearer}` } },
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data, error } = await actorClient.auth.getUser(bearer);
  if (error || !data.user) return json({ error: "Your session is not valid. Sign in again." }, 401);
  if (!isTrustedSuperAdmin(data.user)) return json({ error: "Super Admin access is required." }, 403);
  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string };
  return json({ configured: hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY) });
};
