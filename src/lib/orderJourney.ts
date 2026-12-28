export const ORDER_ACCESS_TOKEN_PATTERN = "^[0-9a-f]{64}$";
export const ORDER_ACCESS_TOKEN_RE = new RegExp(ORDER_ACCESS_TOKEN_PATTERN);
export const PENDING_CHECKOUT_TTL_MS = 24 * 60 * 60 * 1000;
export const PENDING_CHECKOUT_VERSION = 1;
export const PENDING_CHECKOUT_STORAGE_PREFIX = "zuta:pending-checkout:";

export type CheckoutFulfillment = "pickup" | "delivery";
export type CheckoutLineInput = { product_id: string; variant_id: string; quantity: number };
export type CheckoutCustomerInput = {
  name: string;
  phone: string | null;
  email: string | null;
  note: string | null;
};
export type CheckoutDeliveryInput = {
  method: CheckoutFulfillment;
  recipient_name: string | null;
  recipient_phone: string | null;
  address_line1: string | null;
  address_line2: string | null;
  city: string | null;
  state: string | null;
  landmark: string | null;
  notes: string | null;
};
export type CheckoutDraft = {
  storefrontId: string;
  paymentMethodId: string;
  customer: CheckoutCustomerInput;
  delivery: CheckoutDeliveryInput;
  lines: CheckoutLineInput[];
};
export type CheckoutRequestPayload = CheckoutDraft & { idempotencyKey: string };
export type CheckoutAccessTokens = { orderAccessToken: string; invoiceAccessToken: string };
export type PendingCheckout = {
  version: typeof PENDING_CHECKOUT_VERSION;
  createdAt: number;
  access: CheckoutAccessTokens;
  payload: CheckoutRequestPayload;
};

export type PublicDocumentKind = "order" | "thank-you" | "invoice" | "receipt";
export type PublicDocumentAccess = "order-token" | "document-token";

export type KeyValueStorage = Pick<Storage, "getItem" | "setItem" | "removeItem">;

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const OPTIONAL_NULLABLE_STRINGS = [
  "phone", "email", "note",
] as const;
const DELIVERY_OPTIONAL_STRINGS = [
  "recipient_name", "recipient_phone", "address_line1", "address_line2", "city", "state", "landmark", "notes",
] as const;

export const ORDER_STATUS_LABELS: Record<string, string> = {
  pending: "Order received",
  processing: "Processing",
  on_hold: "On hold",
  completed: "Completed",
  cancelled: "Cancelled",
};

export const PAYMENT_STATUS_LABELS: Record<string, string> = {
  unpaid: "Payment pending",
  pending_confirmation: "Awaiting confirmation",
  paid: "Paid",
};

export function orderStatusLabel(value: unknown): string {
  return typeof value === "string" && value in ORDER_STATUS_LABELS ? ORDER_STATUS_LABELS[value] : "Status unavailable";
}

export function paymentStatusLabel(value: unknown): string {
  return typeof value === "string" && value in PAYMENT_STATUS_LABELS ? PAYMENT_STATUS_LABELS[value] : "Status unavailable";
}

function randomBytes(length: number): Uint8Array {
  const source = globalThis.crypto;
  if (!source || typeof source.getRandomValues !== "function") {
    throw new Error("Secure random generation is unavailable in this browser.");
  }
  const bytes = new Uint8Array(length);
  source.getRandomValues(bytes);
  return bytes;
}

function toHex(bytes: Uint8Array): string {
  let output = "";
  for (const byte of bytes) output += byte.toString(16).padStart(2, "0");
  return output;
}

export function isCheckoutAccessToken(value: unknown): value is string {
  return typeof value === "string" && ORDER_ACCESS_TOKEN_RE.test(value);
}

export function generateCheckoutAccessTokens(
  getBytes: (length: number) => Uint8Array = randomBytes,
): CheckoutAccessTokens {
  const orderAccessToken = toHex(getBytes(32));
  const invoiceAccessToken = toHex(getBytes(32));
  if (!isCheckoutAccessToken(orderAccessToken) || !isCheckoutAccessToken(invoiceAccessToken)) {
    throw new Error("Secure random generation did not produce valid checkout tokens.");
  }
  return { orderAccessToken, invoiceAccessToken };
}

export function newIdempotencyKey(): string {
  const source = globalThis.crypto;
  if (!source || typeof source.randomUUID !== "function") {
    throw new Error("Secure idempotency generation is unavailable in this browser.");
  }
  return source.randomUUID();
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

function nullableString(value: unknown, maxLength: number): string | null | undefined {
  if (value === null || value === undefined) return null;
  if (typeof value !== "string" || value.length > maxLength) return undefined;
  return value;
}

function normalizeCustomer(value: unknown): CheckoutCustomerInput | null {
  if (!isRecord(value)) return null;
  if (typeof value.name !== "string") return null;
  const name = value.name.trim();
  if (name.length < 1 || name.length > 160) return null;
  const optional: Record<string, string | null> = {};
  for (const key of OPTIONAL_NULLABLE_STRINGS) {
    const parsed = nullableString(value[key], key === "phone" ? 80 : key === "email" ? 320 : 1000);
    if (parsed === undefined) return null;
    optional[key] = parsed;
  }
  if (!optional.phone?.trim() && !optional.email?.trim()) return null;
  return {
    name,
    phone: optional.phone,
    email: optional.email,
    note: optional.note,
  };
}

function normalizeDelivery(value: unknown): CheckoutDeliveryInput | null {
  if (!isRecord(value)) return null;
  if (value.method !== "pickup" && value.method !== "delivery") return null;
  const optional: Record<string, string | null> = {};
  for (const key of DELIVERY_OPTIONAL_STRINGS) {
    const limit = ["recipient_name", "recipient_phone", "address_line1", "address_line2", "landmark"].includes(key)
      ? 240
      : ["city", "state"].includes(key)
        ? 120
        : 1000;
    const parsed = nullableString(value[key], limit);
    if (parsed === undefined) return null;
    optional[key] = parsed;
  }
  if (value.method === "delivery" && (!optional.address_line1?.trim() || !optional.city?.trim() || !optional.state?.trim())) {
    return null;
  }
  return {
    method: value.method,
    recipient_name: optional.recipient_name,
    recipient_phone: optional.recipient_phone,
    address_line1: optional.address_line1,
    address_line2: optional.address_line2,
    city: optional.city,
    state: optional.state,
    landmark: optional.landmark,
    notes: optional.notes,
  };
}

function normalizeLines(value: unknown): CheckoutLineInput[] | null {
  if (!Array.isArray(value) || value.length < 1 || value.length > 50) return null;
  const lines: CheckoutLineInput[] = [];
  for (const entry of value) {
    if (!isRecord(entry)) return null;
    if (typeof entry.product_id !== "string" || !UUID_RE.test(entry.product_id)) return null;
    if (typeof entry.variant_id !== "string" || !UUID_RE.test(entry.variant_id)) return null;
    if (typeof entry.quantity !== "number" || !Number.isInteger(entry.quantity) || entry.quantity < 1 || entry.quantity > 1000) {
      return null;
    }
    lines.push({ product_id: entry.product_id, variant_id: entry.variant_id, quantity: entry.quantity });
  }
  return lines;
}

export function normalizeCheckoutDraft(value: unknown): CheckoutDraft | null {
  if (!isRecord(value)) return null;
  if (typeof value.storefrontId !== "string" || !UUID_RE.test(value.storefrontId)) return null;
  if (typeof value.paymentMethodId !== "string" || !UUID_RE.test(value.paymentMethodId)) return null;
  const customer = normalizeCustomer(value.customer);
  const delivery = normalizeDelivery(value.delivery);
  const lines = normalizeLines(value.lines);
  if (!customer || !delivery || !lines) return null;
  return { storefrontId: value.storefrontId, paymentMethodId: value.paymentMethodId, customer, delivery, lines };
}

export function normalizeCheckoutPayload(value: unknown): CheckoutRequestPayload | null {
  const draft = normalizeCheckoutDraft(value);
  if (!draft || !isRecord(value)) return null;
  if (typeof value.idempotencyKey !== "string" || value.idempotencyKey.length < 16 || value.idempotencyKey.length > 128) {
    return null;
  }
  return { ...draft, idempotencyKey: value.idempotencyKey };
}

export function createPendingCheckout(
  draft: CheckoutDraft,
  options: {
    now?: number;
    idempotencyKey?: string;
    access?: CheckoutAccessTokens;
  } = {},
): PendingCheckout {
  const idempotencyKey = options.idempotencyKey ?? newIdempotencyKey();
  const payload = normalizeCheckoutPayload({ ...draft, idempotencyKey });
  if (!payload) throw new Error("Checkout details are incomplete.");
  const access = options.access ?? generateCheckoutAccessTokens();
  if (!isCheckoutAccessToken(access.orderAccessToken) || !isCheckoutAccessToken(access.invoiceAccessToken)) {
    throw new Error("Checkout access tokens are invalid.");
  }
  return {
    version: PENDING_CHECKOUT_VERSION,
    createdAt: options.now ?? Date.now(),
    access: { ...access },
    payload,
  };
}

function canonicalPayload(payload: CheckoutRequestPayload | CheckoutDraft): unknown[] {
  return [
    payload.storefrontId,
    payload.paymentMethodId,
    payload.customer.name.trim(),
    payload.customer.phone ?? null,
    payload.customer.email ?? null,
    payload.customer.note ?? null,
    payload.delivery.method,
    payload.delivery.recipient_name ?? null,
    payload.delivery.recipient_phone ?? null,
    payload.delivery.address_line1 ?? null,
    payload.delivery.address_line2 ?? null,
    payload.delivery.city ?? null,
    payload.delivery.state ?? null,
    payload.delivery.landmark ?? null,
    payload.delivery.notes ?? null,
    payload.lines.map((line) => [line.product_id, line.variant_id, line.quantity]),
  ];
}

export function checkoutDraftMatches(
  pending: PendingCheckout | CheckoutRequestPayload,
  draft: CheckoutDraft,
): boolean {
  const stored = "payload" in pending ? pending.payload : pending;
  return JSON.stringify(canonicalPayload(stored)) === JSON.stringify(canonicalPayload(draft));
}

export function pendingCheckoutStorageKey(storefrontId: string): string {
  return `${PENDING_CHECKOUT_STORAGE_PREFIX}${storefrontId}`;
}

function normalizeAccess(value: unknown): CheckoutAccessTokens | null {
  if (!isRecord(value)) return null;
  if (!isCheckoutAccessToken(value.orderAccessToken) || !isCheckoutAccessToken(value.invoiceAccessToken)) return null;
  return { orderAccessToken: value.orderAccessToken, invoiceAccessToken: value.invoiceAccessToken };
}

export function parsePendingCheckout(value: unknown, now = Date.now(), storefrontId?: string): PendingCheckout | null {
  if (!isRecord(value) || value.version !== PENDING_CHECKOUT_VERSION) return null;
  if (typeof value.createdAt !== "number" || !Number.isFinite(value.createdAt)) return null;
  if (value.createdAt > now + 5 * 60 * 1000 || now - value.createdAt > PENDING_CHECKOUT_TTL_MS) return null;
  const access = normalizeAccess(value.access);
  const payload = normalizeCheckoutPayload(value.payload);
  if (!access || !payload) return null;
  if (storefrontId && payload.storefrontId !== storefrontId) return null;
  return { version: PENDING_CHECKOUT_VERSION, createdAt: value.createdAt, access, payload };
}

export function loadPendingCheckout(
  storage: KeyValueStorage | null | undefined,
  storefrontId: string,
  now = Date.now(),
): PendingCheckout | null {
  if (!storage) return null;
  let raw: string | null = null;
  try {
    raw = storage.getItem(pendingCheckoutStorageKey(storefrontId));
  } catch {
    return null;
  }
  if (!raw) return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    parsed = null;
  }
  const pending = parsePendingCheckout(parsed, now, storefrontId);
  if (!pending) {
    try {
      storage.removeItem(pendingCheckoutStorageKey(storefrontId));
    } catch {
      // Storage can be unavailable in strict browser privacy modes.
    }
  }
  return pending;
}

export function savePendingCheckout(storage: KeyValueStorage | null | undefined, pending: PendingCheckout): boolean {
  if (!storage) return false;
  try {
    storage.setItem(pendingCheckoutStorageKey(pending.payload.storefrontId), JSON.stringify(pending));
    return true;
  } catch {
    return false;
  }
}

export function clearPendingCheckout(storage: KeyValueStorage | null | undefined, storefrontId: string): void {
  if (!storage) return;
  try {
    storage.removeItem(pendingCheckoutStorageKey(storefrontId));
  } catch {
    // Nothing else can be cleared when session storage is unavailable.
  }
}

export function publicDocumentRpc(kind: PublicDocumentKind, access: PublicDocumentAccess = "document-token"): string {
  if (access === "order-token") {
    if (kind === "invoice") return "get_public_order_invoice";
    if (kind === "receipt") return "get_public_order_receipt";
    return "get_public_order";
  }
  if (kind === "invoice") return "get_public_invoice";
  if (kind === "receipt") return "get_public_receipt";
  return "get_public_order";
}

export function orderJourneyPaths(token: string): {
  order: string;
  thankYou: string;
  invoice: string;
  receipt: string;
} | null {
  if (!isCheckoutAccessToken(token)) return null;
  const base = `/order/${encodeURIComponent(token)}`;
  return {
    order: base,
    thankYou: `${base}/thank-you`,
    invoice: `${base}/invoice`,
    receipt: `${base}/receipt`,
  };
}

export function buildOrderWhatsAppUrl(
  whatsappNumber: unknown,
  input: {
    storefrontName?: unknown;
    orderNumber?: unknown;
    orderUrl?: unknown;
    total?: unknown;
    paymentStatus?: unknown;
  },
): string | null {
  if (typeof whatsappNumber !== "string" || !whatsappNumber.trim()) return null;
  let digits = whatsappNumber.replace(/\D/g, "");
  if (digits.length === 11 && digits.startsWith("0")) digits = `234${digits.slice(1)}`;
  if (digits.length < 10 || digits.length > 15) return null;
  const base = `https://wa.me/${digits}`;
  const storefrontName = typeof input.storefrontName === "string" && input.storefrontName.trim()
    ? input.storefrontName.trim()
    : "the store";
  const orderNumber = typeof input.orderNumber === "string" ? input.orderNumber.trim() : "";
  if (!orderNumber) return null;
  const orderUrl = typeof input.orderUrl === "string" && input.orderUrl.startsWith("https://") ? input.orderUrl : "";
  if (!orderUrl) return null;
  const total = typeof input.total === "string" && input.total.trim() ? ` (${input.total.trim()})` : "";
  const payment = typeof input.paymentStatus === "string" && input.paymentStatus in PAYMENT_STATUS_LABELS
    ? `\nPayment: ${PAYMENT_STATUS_LABELS[input.paymentStatus]}`
    : "";
  const message = `Hello ${storefrontName}, I've just placed order ${orderNumber}${total}.${payment}\nOrder details: ${orderUrl}`;
  return `${base}?text=${encodeURIComponent(message)}`;
}
