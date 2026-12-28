import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";
import { isCheckoutAccessToken } from "../../../lib/orderJourney";

export const prerender = false;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const headers = { "Cache-Control": "no-store", "Content-Type": "application/json", "Referrer-Policy": "no-referrer" };
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });

type CheckoutLine = { product_id: string; variant_id: string; quantity: number };

function optionalString(value: unknown, maxLength: number): string | null {
  return typeof value === "string" && value.length <= maxLength ? value : null;
}

function isValidOptional(value: unknown, maxLength: number): boolean {
  return value === null || value === undefined || (typeof value === "string" && value.length <= maxLength);
}

export const POST: APIRoute = async ({ request }) => {
  const length = Number(request.headers.get("content-length") ?? 0);
  if (length > 32768) return json({ error: "Request too large." }, 413);
  let body: unknown;
  try {
    const raw = await request.text();
    if (raw.length > 32768) return json({ error: "Request too large." }, 413);
    body = JSON.parse(raw);
  } catch {
    return json({ error: "Invalid request." }, 400);
  }
  if (!body || typeof body !== "object" || Array.isArray(body)) return json({ error: "Invalid request." }, 400);
  const payload = body as Record<string, unknown>;
  const storefrontId = typeof payload.storefrontId === "string" ? payload.storefrontId : "";
  const paymentMethodId = typeof payload.paymentMethodId === "string" ? payload.paymentMethodId : "";
  const idempotencyKey = payload.idempotencyKey == null ? null : typeof payload.idempotencyKey === "string" ? payload.idempotencyKey : "";
  const orderAccessToken = payload.orderAccessToken ?? null;
  const invoiceAccessToken = payload.invoiceAccessToken ?? null;
  const hasAccessTokens = orderAccessToken !== null || invoiceAccessToken !== null;
  const customer = payload.customer && typeof payload.customer === "object" && !Array.isArray(payload.customer)
    ? payload.customer as Record<string, unknown>
    : null;
  const delivery = payload.delivery && typeof payload.delivery === "object" && !Array.isArray(payload.delivery)
    ? payload.delivery as Record<string, unknown>
    : null;
  const lines = Array.isArray(payload.lines) ? payload.lines as unknown[] : [];
  if (!UUID.test(storefrontId) || !UUID.test(paymentMethodId) || !customer || !delivery
    || lines.length < 1 || lines.length > 50
    || (idempotencyKey !== null && (idempotencyKey.length < 16 || idempotencyKey.length > 128))
    || (hasAccessTokens && (!isCheckoutAccessToken(orderAccessToken) || !isCheckoutAccessToken(invoiceAccessToken)))) {
    return json({ error: "Checkout details are invalid." }, 400);
  }
  const name = typeof customer.name === "string" ? customer.name.trim() : "";
  if (!name || (typeof customer.name === "string" && customer.name.length > 160)
    || !isValidOptional(customer.phone, 80) || !isValidOptional(customer.email, 320)
    || !isValidOptional(customer.note, 1000)) {
    return json({ error: "Checkout details are invalid." }, 400);
  }
  const customerInput = {
    name,
    phone: optionalString(customer.phone, 80),
    email: optionalString(customer.email, 320),
    note: optionalString(customer.note, 1000),
  };
  if (!customerInput.phone?.trim() && !customerInput.email?.trim()) {
    return json({ error: "Checkout details are invalid." }, 400);
  }
  const deliveryFields = ["recipient_name", "recipient_phone", "address_line1", "address_line2", "city", "state", "landmark", "notes"] as const;
  const deliveryMethod = delivery.method === null || delivery.method === undefined ? "pickup" : delivery.method;
  if ((deliveryMethod !== "pickup" && deliveryMethod !== "delivery")
    || !deliveryFields.every((field) => isValidOptional(delivery[field], field === "address_line1" || field === "address_line2" || field === "landmark" || field === "recipient_name" || field === "recipient_phone" ? 240 : field === "city" || field === "state" ? 120 : 1000))) {
    return json({ error: "Checkout details are invalid." }, 400);
  }
  const deliveryInput = {
    method: deliveryMethod,
    recipient_name: optionalString(delivery.recipient_name, 240),
    recipient_phone: optionalString(delivery.recipient_phone, 240),
    address_line1: optionalString(delivery.address_line1, 240),
    address_line2: optionalString(delivery.address_line2, 240),
    city: optionalString(delivery.city, 120),
    state: optionalString(delivery.state, 120),
    landmark: optionalString(delivery.landmark, 240),
    notes: optionalString(delivery.notes, 1000),
  };
  const lineInputs: CheckoutLine[] = [];
  for (const line of lines) {
    if (!line || typeof line !== "object" || Array.isArray(line)) return json({ error: "Checkout details are invalid." }, 400);
    const row = line as Record<string, unknown>;
    if (typeof row.product_id !== "string" || !UUID.test(row.product_id)
      || typeof row.variant_id !== "string" || !UUID.test(row.variant_id)
      || !Number.isInteger(row.quantity) || (row.quantity as number) < 1 || (row.quantity as number) > 1000) {
      return json({ error: "Checkout details are invalid." }, 400);
    }
    lineInputs.push({ product_id: row.product_id, variant_id: row.variant_id, quantity: row.quantity as number });
  }

  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const serviceKey = (env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string }).SUPABASE_SERVICE_ROLE_KEY;
  if (!url || !hasServiceRoleConfiguration(serviceKey)) return json({ error: "Checkout is temporarily unavailable." }, 503);

  const supabase = createClient(url, serviceKey, { auth: { autoRefreshToken: false, persistSession: false } });
  const { data, error } = await supabase.rpc("create_public_storefront_order", {
    p_storefront_id: storefrontId,
    p_customer: customerInput,
    p_delivery: deliveryInput,
    p_payment_method_id: paymentMethodId,
    p_lines: lineInputs,
    p_idempotency_key: idempotencyKey,
    p_order_access_token: orderAccessToken,
    p_invoice_access_token: invoiceAccessToken,
  });
  if (error || !data) {
    return json({ error: "We couldn't place this order. Check the items, payment method, and delivery details." }, 400);
  }
  const result = data as Record<string, unknown>;
  return json({
    order_id: result.order_id,
    order_number: result.order_number,
    order_status: result.order_status,
    payment_status: result.payment_status,
    total_kobo: result.total_kobo,
    order_access_token: result.order_access_token,
    invoice_access_token: result.invoice_access_token,
    already_created: result.already_created === true,
  });
};
