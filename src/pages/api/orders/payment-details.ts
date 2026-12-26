import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const headers = { "Cache-Control": "no-store", "Content-Type": "application/json", "Referrer-Policy": "no-referrer" };
  const length = Number(request.headers.get("content-length") ?? 0);
  if (length > 4096) return new Response(JSON.stringify({ error: "Request too large." }), { status: 413, headers });
  let body: unknown;
  try {
    const raw = await request.text();
    if (raw.length > 4096) return new Response(JSON.stringify({ error: "Request too large." }), { status: 413, headers });
    body = JSON.parse(raw);
  } catch { return new Response(JSON.stringify({ error: "Invalid request." }), { status: 400, headers }); }
  if (!body || typeof body !== "object" || Array.isArray(body)) return new Response(JSON.stringify({ error: "Invalid request." }), { status: 400, headers });
  const payload = body as Record<string, unknown>;
  const token = typeof payload.token === "string" ? payload.token : "";
  const reference = typeof payload.reference === "string" ? payload.reference.trim() : "";
  const note = typeof payload.note === "string" ? payload.note.trim() : "";
  const clientIp = request.headers.get("cf-connecting-ip") ?? "";
  if (!/^[0-9a-f]{64}$/.test(token) || reference.length < 1 || reference.length > 120 || note.length > 500 || clientIp.length > 64) {
    return new Response(JSON.stringify({ error: "Payment details are invalid." }), { status: 400, headers });
  }
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const serviceKey = (env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string }).SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !hasServiceRoleConfiguration(serviceKey)) return new Response(JSON.stringify({ error: "Payment submission is temporarily unavailable." }), { status: 503, headers });

  const supabase = createClient(url, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
  const { data, error } = await supabase.rpc("submit_order_payment_details", {
    p_access_token: token, p_reference: reference, p_note: note || null, p_client_ip: clientIp,
  });
  if (error) return new Response(JSON.stringify({ error: "This order link is invalid or payment submission is unavailable." }), { status: 400, headers });
  const result = (data ?? {}) as { rate_limited?: boolean; submitted?: boolean };
  if (result.rate_limited) return new Response(JSON.stringify({ error: "Too many payment submissions. Please wait and try again." }), { status: 429, headers });
  return new Response(JSON.stringify({ submitted: result.submitted === true }), { status: 200, headers });
};
