import assert from "node:assert/strict";
import test from "node:test";
import {
  availableFulfillmentMethods,
  defaultFulfillmentMethod,
  deliveryFeeKobo,
  parsePublicStorefrontSettings,
  type PublicStorefrontSettings,
  whatsappUrl,
} from "./publicStorefront.ts";

const expected = { storefrontId: "sf-1", vendorId: "vendor-1" };

function validValue(overrides: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    storefront_id: "sf-1",
    vendor_id: "vendor-1",
    whatsapp_number: "+2348000000001",
    contact_email: "shop@example.test",
    contact_phone: "+2348000000002",
    social_links: { instagram: "https://instagram.com/zuta" },
    brand_primary_color: "#112233",
    brand_accent_color: "#445566",
    theme_key: "modern",
    announcement: "Free delivery over 10,000",
    shipping_policy: "Ships within two days.",
    return_policy: "Returns within seven days.",
    seo_title: "Shop",
    seo_description: "Shop description",
    delivery_enabled: true,
    pickup_enabled: true,
    flat_delivery_fee_kobo: 1500,
    free_delivery_threshold_kobo: 10000,
    ...overrides,
  };
}

test("parses only the approved public Storefront settings fields", () => {
  const parsed = parsePublicStorefrontSettings(
    validValue({ reservation_expiry_minutes: 15, notification_preferences: { email: true } }),
    expected,
  );
  assert.deepEqual(parsed, {
    storefront_id: "sf-1",
    vendor_id: "vendor-1",
    whatsapp_number: "+2348000000001",
    contact_email: "shop@example.test",
    contact_phone: "+2348000000002",
    social_links: { instagram: "https://instagram.com/zuta" },
    brand_primary_color: "#112233",
    brand_accent_color: "#445566",
    theme_key: "modern",
    announcement: "Free delivery over 10,000",
    shipping_policy: "Ships within two days.",
    return_policy: "Returns within seven days.",
    seo_title: "Shop",
    seo_description: "Shop description",
    delivery_enabled: true,
    pickup_enabled: true,
    flat_delivery_fee_kobo: 1500,
    free_delivery_threshold_kobo: 10000,
  });
  assert.equal("reservation_expiry_minutes" in parsed!, false);
  assert.equal("notification_preferences" in parsed!, false);
});

test("rejects settings for another Storefront or malformed public values", () => {
  assert.equal(parsePublicStorefrontSettings(validValue({ storefront_id: "sf-2" }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ vendor_id: "vendor-2" }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ delivery_enabled: "true" }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ flat_delivery_fee_kobo: -1 }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ free_delivery_threshold_kobo: 10.5 }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ social_links: [] }), expected), null);
  assert.equal(parsePublicStorefrontSettings(validValue({ contact_email: 42 }), expected), null);
  assert.equal(parsePublicStorefrontSettings(null, expected), null);
});

test("derives enabled fulfillment choices and a safe default", () => {
  const both = parsePublicStorefrontSettings(validValue(), expected)!;
  assert.deepEqual(availableFulfillmentMethods(both), ["pickup", "delivery"]);
  assert.equal(defaultFulfillmentMethod(both), "pickup");

  const deliveryOnly = parsePublicStorefrontSettings(validValue({ pickup_enabled: false }), expected)!;
  assert.deepEqual(availableFulfillmentMethods(deliveryOnly), ["delivery"]);
  assert.equal(defaultFulfillmentMethod(deliveryOnly), "delivery");

  const pickupOnly = parsePublicStorefrontSettings(validValue({ delivery_enabled: false }), expected)!;
  assert.deepEqual(availableFulfillmentMethods(pickupOnly), ["pickup"]);

  const none = parsePublicStorefrontSettings(
    validValue({ delivery_enabled: false, pickup_enabled: false }),
    expected,
  )!;
  assert.deepEqual(availableFulfillmentMethods(none), []);
  assert.equal(defaultFulfillmentMethod(none), null);
});

test("calculates flat delivery fees with an optional free-delivery threshold", () => {
  const settings: PublicStorefrontSettings = parsePublicStorefrontSettings(validValue(), expected)!;
  assert.equal(deliveryFeeKobo(settings, 9999), 1500);
  assert.equal(deliveryFeeKobo(settings, 10000), 0);
  assert.equal(deliveryFeeKobo(settings, 15000), 0);

  const noThreshold = parsePublicStorefrontSettings(
    validValue({ free_delivery_threshold_kobo: null, flat_delivery_fee_kobo: 700 }),
    expected,
  )!;
  assert.equal(deliveryFeeKobo(noThreshold, 500000), 700);

  const deliveryOff = parsePublicStorefrontSettings(validValue({ delivery_enabled: false }), expected)!;
  assert.equal(deliveryFeeKobo(deliveryOff, 100), 0);
});

test("builds safe WhatsApp contact links from international or local Nigerian numbers", () => {
  assert.equal(whatsappUrl("+234 803 000 0001"), "https://wa.me/2348030000001");
  assert.equal(whatsappUrl("08030000001"), "https://wa.me/2348030000001");
  assert.equal(whatsappUrl("12345"), null);
  assert.equal(whatsappUrl("not a number"), null);
  assert.equal(whatsappUrl(null), null);
});
