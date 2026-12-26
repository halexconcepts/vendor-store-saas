import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";

export const prerender = false;

const headers = { "Cache-Control": "no-store", "Content-Type": "application/json", "Referrer-Policy": "no-referrer" };
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers });
}

export const POST: APIRoute = async ({ request }) => {
  const bearer = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer || bearer.length > 4096) return json({ error: "Sign in to continue." }, 401);
  let payload: Record<string, unknown>;
  try {
    const text = await request.text();
    if (text.length > 4096) return json({ error: "Request too large." }, 413);
    const parsed: unknown = JSON.parse(text);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return json({ error: "Invalid request." }, 400);
    payload = parsed as Record<string, unknown>;
  } catch {
    return json({ error: "Invalid request." }, 400);
  }
  const vendorId = typeof payload.vendorId === "string" ? payload.vendorId : "";
  const planPriceId = typeof payload.planPriceId === "string" ? payload.planPriceId : "";
  const idempotencyKey = typeof payload.idempotencyKey === "string" ? payload.idempotencyKey : "";
  if (![vendorId, planPriceId, idempotencyKey].every((value) => UUID_RE.test(value))) return json({ error: "Subscription selection is invalid." }, 400);

  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string; PAYSTACK_SECRET_KEY?: string };
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const anonKey = import.meta.env.PUBLIC_SUPABASE_ANON_KEY;
  if (!url || !anonKey || !hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY) || !workerEnv.PAYSTACK_SECRET_KEY) {
    return json({ error: "Subscription payments are not configured." }, 503);
  }

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${bearer}` } },
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser(bearer);
  if (authError || !authData.user?.email) return json({ error: "Sign in with an email address to continue." }, 401);

  const reference = `zuta_${crypto.randomUUID().replaceAll("-", "")}`;
  const { data: attempt, error: attemptError } = await userClient.rpc("create_subscription_payment_attempt", {
    p_vendor_id: vendorId,
    p_plan_price_id: planPriceId,
    p_idempotency_key: idempotencyKey,
    p_paystack_reference: reference,
  });
  if (attemptError || !attempt || typeof attempt !== "object") return json({ error: "Could not prepare this subscription payment." }, 400);
  const payment = attempt as { created?: boolean; reference?: string; amount_kobo?: number; currency?: string; authorization_url?: string | null };
  if (payment.authorization_url) return json({ authorizationUrl: payment.authorization_url, reference: payment.reference });
  if (!payment.created) return json({ error: "This payment attempt is still being prepared. Retry shortly with the same request key." }, 409);
  if (!payment.reference || !Number.isSafeInteger(payment.amount_kobo) || (payment.amount_kobo ?? 0) < 0 || payment.currency !== "NGN") {
    return json({ error: "The configured subscription price is invalid." }, 503);
  }

  const service = createClient(url, workerEnv.SUPABASE_SERVICE_ROLE_KEY, { auth: { autoRefreshToken: false, persistSession: false } });
  try {
    const paystackResponse = await fetch("https://api.paystack.co/transaction/initialize", {
      method: "POST",
      headers: { Authorization: `Bearer ${workerEnv.PAYSTACK_SECRET_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ email: authData.user.email, amount: payment.amount_kobo, currency: payment.currency, reference: payment.reference }),
      signal: AbortSignal.timeout(12_000),
    });
    const result: unknown = await paystackResponse.json();
    const data = result && typeof result === "object" ? (result as { data?: { authorization_url?: unknown } }).data : undefined;
    const authorizationUrl = typeof data?.authorization_url === "string" ? data.authorization_url : "";
    if (!paystackResponse.ok || !authorizationUrl || !authorizationUrl.startsWith("https://checkout.paystack.com/")) {
      await service.rpc("update_subscription_payment_initialization", {
        p_reference: payment.reference, p_failure_code: "paystack_initialization_failed", p_failure_message: "Paystack did not return a valid checkout URL.",
      });
      return json({ error: "Paystack could not start this payment. Try again." }, 502);
    }
    await service.rpc("update_subscription_payment_initialization", { p_reference: payment.reference, p_authorization_url: authorizationUrl });
    return json({ authorizationUrl, reference: payment.reference });
  } catch {
    await service.rpc("update_subscription_payment_initialization", {
      p_reference: payment.reference, p_failure_code: "paystack_unavailable", p_failure_message: "Paystack was unavailable during initialization.",
    });
    return json({ error: "Paystack is temporarily unavailable. Try again." }, 502);
  }
};
