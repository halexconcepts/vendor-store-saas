import assert from "node:assert/strict";
import test from "node:test";
import {
  PENDING_CHECKOUT_TTL_MS,
  buildOrderWhatsAppUrl,
  checkoutDraftMatches,
  clearPendingCheckout,
  createPendingCheckout,
  generateCheckoutAccessTokens,
  isCheckoutAccessToken,
  loadPendingCheckout,
  normalizeCheckoutDraft,
  orderJourneyPaths,
  orderStatusLabel,
  parsePendingCheckout,
  paymentStatusLabel,
  publicDocumentRpc,
  savePendingCheckout,
  type CheckoutDraft,
  type KeyValueStorage,
} from "./orderJourney.ts";

const IDS = {
  storefrontId: "11111111-1111-4111-8111-111111111111",
  paymentMethodId: "22222222-2222-4222-8222-222222222222",
  productId: "33333333-3333-4333-8333-333333333333",
  variantId: "44444444-4444-4444-8444-444444444444",
};
const ORDER_TOKEN = "a".repeat(64);
const INVOICE_TOKEN = "b".repeat(64);

function draft(overrides: Partial<CheckoutDraft> = {}): CheckoutDraft {
  return {
    storefrontId: IDS.storefrontId,
    paymentMethodId: IDS.paymentMethodId,
    customer: { name: "Ada Customer", phone: "08030000000", email: null, note: null },
    delivery: {
      method: "pickup",
      recipient_name: null,
      recipient_phone: null,
      address_line1: null,
      address_line2: null,
      city: null,
      state: null,
      landmark: null,
      notes: null,
    },
    lines: [{ product_id: IDS.productId, variant_id: IDS.variantId, quantity: 2 }],
    ...overrides,
  };
}

function memoryStorage(): KeyValueStorage & { values: Map<string, string> } {
  const values = new Map<string, string>();
  return {
    values,
    getItem: (key) => values.get(key) ?? null,
    setItem: (key, value) => { values.set(key, value); },
    removeItem: (key) => { values.delete(key); },
  };
}

test("generates two independent 64-character lowercase hex checkout tokens", () => {
  let calls = 0;
  const tokens = generateCheckoutAccessTokens((length) => {
    assert.equal(length, 32);
    calls += 1;
    return new Uint8Array(length).fill(calls === 1 ? 0xab : 0xcd);
  });
  assert.equal(calls, 2);
  assert.equal(tokens.orderAccessToken, "ab".repeat(32));
  assert.equal(tokens.invoiceAccessToken, "cd".repeat(32));
  assert.ok(isCheckoutAccessToken(tokens.orderAccessToken));
  assert.ok(isCheckoutAccessToken(tokens.invoiceAccessToken));
});

test("accepts only the exact lowercase hex token format", () => {
  assert.ok(isCheckoutAccessToken(ORDER_TOKEN));
  assert.equal(isCheckoutAccessToken("A".repeat(64)), false);
  assert.equal(isCheckoutAccessToken("a".repeat(63)), false);
  assert.equal(isCheckoutAccessToken("a".repeat(65)), false);
  assert.equal(isCheckoutAccessToken("g".repeat(64)), false);
  assert.equal(isCheckoutAccessToken(null), false);
});

test("normalizes checkout drafts and rejects incomplete delivery details", () => {
  const normalized = normalizeCheckoutDraft({
    ...draft(),
    customer: { name: "  Ada Customer  ", phone: "08030000000" },
    delivery: { method: "pickup" },
    lines: [{ product_id: IDS.productId, variant_id: IDS.variantId, quantity: 3, ignored: true }],
  });
  assert.deepEqual(normalized?.customer, { name: "Ada Customer", phone: "08030000000", email: null, note: null });
  assert.deepEqual(normalized?.lines, [{ product_id: IDS.productId, variant_id: IDS.variantId, quantity: 3 }]);
  assert.equal(normalized?.delivery.city, null);

  const missingAddress = normalizeCheckoutDraft({
    ...draft(),
    delivery: { ...draft().delivery, method: "delivery", address_line1: "12 Market Road" },
  });
  assert.equal(missingAddress, null);
  assert.equal(normalizeCheckoutDraft({ ...draft(), lines: [] }), null);
  assert.equal(normalizeCheckoutDraft({ ...draft(), lines: [{ ...draft().lines[0], quantity: 0 }] }), null);
  assert.equal(normalizeCheckoutDraft({ ...draft(), customer: { name: "Ada", phone: null, email: null, note: null } }), null);
});

test("creates and round-trips a pending checkout scoped to its Storefront", () => {
  const pending = createPendingCheckout(draft(), {
    now: 1_800_000_000_000,
    idempotencyKey: "checkout-key-1234567890",
    access: { orderAccessToken: ORDER_TOKEN, invoiceAccessToken: INVOICE_TOKEN },
  });
  assert.equal(pending.version, 1);
  assert.equal(pending.payload.idempotencyKey, "checkout-key-1234567890");
  assert.equal(pending.access.orderAccessToken, ORDER_TOKEN);

  const storage = memoryStorage();
  assert.equal(savePendingCheckout(storage, pending), true);
  assert.deepEqual(loadPendingCheckout(storage, IDS.storefrontId, 1_800_000_000_000 + 1000), pending);
  assert.equal(loadPendingCheckout(storage, "55555555-5555-4555-8555-555555555555", 1_800_000_000_000 + 1000), null);
  assert.equal(storage.values.size, 1);
  clearPendingCheckout(storage, IDS.storefrontId);
  assert.equal(storage.values.size, 0);
});

test("pending checkouts expire, are removed when malformed, and never recover altered tokens", () => {
  const now = 1_800_000_000_000;
  const pending = createPendingCheckout(draft(), {
    now,
    idempotencyKey: "checkout-key-1234567890",
    access: { orderAccessToken: ORDER_TOKEN, invoiceAccessToken: INVOICE_TOKEN },
  });
  assert.ok(parsePendingCheckout(pending, now + PENDING_CHECKOUT_TTL_MS - 1, IDS.storefrontId));
  assert.equal(parsePendingCheckout(pending, now + PENDING_CHECKOUT_TTL_MS + 1, IDS.storefrontId), null);
  assert.equal(parsePendingCheckout({ ...pending, version: 2 }, now, IDS.storefrontId), null);
  assert.equal(parsePendingCheckout({
    ...pending,
    access: { ...pending.access, invoiceAccessToken: "c".repeat(64) + "x" },
  }, now, IDS.storefrontId), null);
  assert.equal(parsePendingCheckout({
    ...pending,
    payload: { ...pending.payload, idempotencyKey: "short" },
  }, now, IDS.storefrontId), null);

  const storage = memoryStorage();
  storage.setItem(`zuta:pending-checkout:${IDS.storefrontId}`, "{not-json");
  assert.equal(loadPendingCheckout(storage, IDS.storefrontId, now), null);
  assert.equal(storage.values.size, 0);
});

test("storage failures and unavailable storage fail safely", () => {
  const pending = createPendingCheckout(draft(), {
    now: 1_800_000_000_000,
    idempotencyKey: "checkout-key-1234567890",
    access: { orderAccessToken: ORDER_TOKEN, invoiceAccessToken: INVOICE_TOKEN },
  });
  const failing: KeyValueStorage = {
    getItem: () => { throw new Error("blocked"); },
    setItem: () => { throw new Error("quota"); },
    removeItem: () => { throw new Error("blocked"); },
  };
  assert.equal(loadPendingCheckout(null, IDS.storefrontId), null);
  assert.equal(loadPendingCheckout(failing, IDS.storefrontId), null);
  assert.equal(savePendingCheckout(null, pending), false);
  assert.equal(savePendingCheckout(failing, pending), false);
  assert.doesNotThrow(() => clearPendingCheckout(failing, IDS.storefrontId));
});

test("detects unchanged checkout drafts so a retry reuses the same key and tokens", () => {
  const pending = createPendingCheckout(draft(), {
    now: 1_800_000_000_000,
    idempotencyKey: "checkout-key-1234567890",
    access: { orderAccessToken: ORDER_TOKEN, invoiceAccessToken: INVOICE_TOKEN },
  });
  const equivalent = normalizeCheckoutDraft({ ...draft(), customer: { ...draft().customer, name: "  Ada Customer " } });
  assert.ok(equivalent);
  assert.equal(checkoutDraftMatches(pending, equivalent), true);
  assert.equal(checkoutDraftMatches(pending, draft({ lines: [{ ...draft().lines[0], quantity: 3 }] })), false);
  assert.equal(checkoutDraftMatches(pending, draft({ paymentMethodId: "66666666-6666-4666-8666-666666666666" })), false);
});

test("maps document modes and order-token routes without exposing other token shapes", () => {
  assert.equal(publicDocumentRpc("thank-you", "order-token"), "get_public_order");
  assert.equal(publicDocumentRpc("invoice", "order-token"), "get_public_order_invoice");
  assert.equal(publicDocumentRpc("receipt", "order-token"), "get_public_order_receipt");
  assert.equal(publicDocumentRpc("invoice", "document-token"), "get_public_invoice");
  assert.equal(publicDocumentRpc("receipt", "document-token"), "get_public_receipt");
  assert.equal(publicDocumentRpc("order", "document-token"), "get_public_order");
  assert.deepEqual(orderJourneyPaths(ORDER_TOKEN), {
    order: `/order/${ORDER_TOKEN}`,
    thankYou: `/order/${ORDER_TOKEN}/thank-you`,
    invoice: `/order/${ORDER_TOKEN}/invoice`,
    receipt: `/order/${ORDER_TOKEN}/receipt`,
  });
  assert.equal(orderJourneyPaths("not-a-token"), null);
});

test("builds a WhatsApp handoff with normalized number and encoded Order context", () => {
  const url = buildOrderWhatsAppUrl("0803 000 0000", {
    storefrontName: "Ada & Co",
    orderNumber: "ZN-000123",
    orderUrl: `https://zuta.example/order/${ORDER_TOKEN}`,
    total: "₦8,400",
    paymentStatus: "pending_confirmation",
  });
  assert.ok(url);
  const parsed = new URL(url);
  assert.equal(parsed.origin, "https://wa.me");
  assert.equal(parsed.pathname, "/2348030000000");
  const message = parsed.searchParams.get("text") ?? "";
  assert.match(message, /Ada & Co/);
  assert.match(message, /ZN-000123/);
  assert.match(message, /₦8,400/);
  assert.match(message, /Awaiting confirmation/);
  assert.match(message, new RegExp(`/order/${ORDER_TOKEN}`));
  assert.equal(buildOrderWhatsAppUrl("123", { orderNumber: "ZN-1", orderUrl: "https://zuta.example/order/x" }), null);
  assert.equal(buildOrderWhatsAppUrl("08030000000", { orderNumber: "", orderUrl: "https://zuta.example/order/x" }), null);
  assert.equal(buildOrderWhatsAppUrl("08030000000", { orderNumber: "ZN-1", orderUrl: "javascript:alert(1)" }), null);
});

test("formats order and payment statuses for customer-facing pages", () => {
  assert.equal(orderStatusLabel("pending"), "Order received");
  assert.equal(orderStatusLabel("on_hold"), "On hold");
  assert.equal(orderStatusLabel("unexpected"), "Status unavailable");
  assert.equal(paymentStatusLabel("pending_confirmation"), "Awaiting confirmation");
  assert.equal(paymentStatusLabel("paid"), "Paid");
  assert.equal(paymentStatusLabel(null), "Status unavailable");
});
