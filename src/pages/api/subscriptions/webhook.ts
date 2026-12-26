import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";

export const prerender = false;

const headers = { "Cache-Control": "no-store", "Content-Type": "application/json" };
const encoder = new TextEncoder();

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers });
}

function decodeHex(value: string): Uint8Array | null {
  if (!/^[0-9a-f]{128}$/i.test(value)) return null;
  const bytes = new Uint8Array(64);
  for (let index = 0; index < bytes.length; index += 1) bytes[index] = Number.parseInt(value.slice(index * 2, index * 2 + 2), 16);
  return bytes;
}

async function verifyHmac(secret: string, message: Uint8Array, signature: string): Promise<boolean> {
  const bytes = decodeHex(signature);
  if (!bytes) return false;
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-512" }, false, ["verify"]);
  return crypto.subtle.verify("HMAC", key, bytes, message);
}

async function isAuthentic(request: Request, body: Uint8Array, secretKey: string, webhookSecret?: string): Promise<boolean> {
  const modern = request.headers.get("paystack-signature");
  if (modern && webhookSecret) {
    const parts = modern.split(",").map((item) => item.trim());
    const timestamp = parts.find((item) => item.startsWith("t="))?.slice(2);
    const current = Math.floor(Date.now() / 1000);
    if (!timestamp || !/^\d+$/.test(timestamp) || Math.abs(current - Number(timestamp)) > 300) return false;
    const message = new Uint8Array(encoder.encode(`${timestamp}.`).length + body.length);
    message.set(encoder.encode(`${timestamp}.`));
    message.set(body, encoder.encode(`${timestamp}.`).length);
    const signatures = parts.filter((item) => item.startsWith("v1=")).map((item) => item.slice(3).split(":").at(-1) ?? "");
    for (const signature of signatures) if (await verifyHmac(webhookSecret, message, signature)) return true;
  }
  const legacySignature = request.headers.get("x-paystack-signature");
  return Boolean(legacySignature && await verifyHmac(secretKey, body, legacySignature));
}

async function sha256Hex(body: Uint8Array): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", body));
  return [...digest].map((value) => value.toString(16).padStart(2, "0")).join("");
}

export const POST: APIRoute = async ({ request }) => {
  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string; PAYSTACK_SECRET_KEY?: string; PAYSTACK_WEBHOOK_SECRET?: string };
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const serviceKey = workerEnv.SUPABASE_SERVICE_ROLE_KEY;
  const paystackSecret = workerEnv.PAYSTACK_SECRET_KEY;
  if (!url || !hasServiceRoleConfiguration(serviceKey) || !paystackSecret) return json({ error: "Webhook processing is not configured." }, 503);

  const length = Number(request.headers.get("content-length") ?? 0);
  if (length > 131_072) return json({ error: "Request too large." }, 413);
  const body = new Uint8Array(await request.arrayBuffer());
  if (body.length > 131_072) return json({ error: "Request too large." }, 413);
  if (!await isAuthentic(request, body, paystackSecret, workerEnv.PAYSTACK_WEBHOOK_SECRET)) return json({ error: "Invalid Paystack signature." }, 401);

  let payload: Record<string, unknown>;
  try {
    const parsed: unknown = JSON.parse(new TextDecoder().decode(body));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return json({ error: "Invalid event." }, 400);
    payload = parsed as Record<string, unknown>;
  } catch {
    return json({ error: "Invalid event." }, 400);
  }
  const eventType = typeof payload.event === "string" ? payload.event : "unknown";
  const transaction = payload.data && typeof payload.data === "object" ? payload.data as Record<string, unknown> : {};
  const reference = typeof transaction.reference === "string" && transaction.reference.length <= 120 ? transaction.reference : null;
  let verified: { status: string; reference: string; amount: number; currency: string; id: string } | null = null;
  let processingError: string | null = null;

  if (eventType === "charge.success") {
    if (!reference) {
      processingError = "missing_payment_reference";
    } else {
      try {
        const response = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, {
          headers: { Authorization: `Bearer ${paystackSecret}` },
          signal: AbortSignal.timeout(12_000),
        });
        const result: unknown = await response.json();
        const data = result && typeof result === "object" ? (result as { data?: Record<string, unknown> }).data : undefined;
        if (response.ok && data && typeof data.status === "string" && typeof data.reference === "string"
          && Number.isSafeInteger(data.amount) && typeof data.currency === "string"
          && (typeof data.id === "string" || typeof data.id === "number")) {
          verified = { status: data.status, reference: data.reference, amount: data.amount as number, currency: data.currency, id: String(data.id) };
        } else {
          processingError = "paystack_verification_unavailable";
        }
      } catch {
        processingError = "paystack_verification_unavailable";
      }
    }
  }

  const supabase = createClient(url, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
  const { data, error } = await supabase.rpc("process_subscription_paystack_webhook", {
    p_event_key: await sha256Hex(body),
    p_event_type: eventType,
    p_reference: reference,
    p_payload: payload,
    p_signature_verified: true,
    p_verified_status: verified?.status ?? null,
    p_verified_reference: verified?.reference ?? null,
    p_verified_amount_kobo: verified?.amount ?? null,
    p_verified_currency: verified?.currency ?? null,
    p_verified_transaction_id: verified?.id ?? null,
    p_processing_error: processingError,
  });
  if (error) return json({ error: "Webhook processing failed." }, 500);
  if (processingError === "paystack_verification_unavailable") return json({ received: true, retry: true }, 503);
  return json({ received: true, result: data });
};
