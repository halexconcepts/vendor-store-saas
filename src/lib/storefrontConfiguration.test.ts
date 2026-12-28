import assert from "node:assert/strict";
import test from "node:test";
import {
  buildStorefrontSettingsPatch,
  contrastTextColor,
  formatNairaInputFromKobo,
  mergeSocialLinks,
  normalizeHexColor,
  parseNairaInputToKobo,
  parseOptionalHexColor,
  parseStorefrontSettingsRow,
  storefrontSettingsReadError,
  publicSocialLinks,
  safeHttpUrl,
} from "./storefrontConfiguration.ts";

test("parses and normalizes optional hex colours", () => {
  assert.deepEqual(parseOptionalHexColor(""), { ok: true, value: null });
  assert.deepEqual(parseOptionalHexColor(" #aabbcc "), { ok: true, value: "#AABBCC" });
  assert.deepEqual(parseOptionalHexColor("orange"), {
    ok: false,
    error: "Enter a colour as a six-digit hex value such as #112233.",
  });
  assert.equal(normalizeHexColor("#12abEF"), "#12ABEF");
  assert.equal(normalizeHexColor(null), null);
});

test("chooses readable text for brand colours", () => {
  assert.equal(contrastTextColor("#000000"), "#FFFFFF");
  assert.equal(contrastTextColor("#FFFFFF"), "#111827");
  assert.equal(contrastTextColor("#FACC15"), "#111827");
  assert.equal(contrastTextColor(null), "#111827");
});

test("converts kobo values to editable naira input strings", () => {
  assert.equal(formatNairaInputFromKobo(0), "0");
  assert.equal(formatNairaInputFromKobo(2500), "25");
  assert.equal(formatNairaInputFromKobo(1550), "15.50");
  assert.equal(formatNairaInputFromKobo(1555), "15.55");
  assert.equal(formatNairaInputFromKobo(null), "");
  assert.equal(formatNairaInputFromKobo(-1), "");
});

test("parses naira inputs to integer kobo without floating-point rounding", () => {
  assert.deepEqual(parseNairaInputToKobo("0"), { ok: true, value: 0 });
  assert.deepEqual(parseNairaInputToKobo("19.99"), { ok: true, value: 1999 });
  assert.deepEqual(parseNairaInputToKobo("2500.5"), { ok: true, value: 250050 });
  assert.deepEqual(parseNairaInputToKobo("", { allowEmpty: true }), { ok: true, value: null });
  assert.equal(parseNairaInputToKobo("").ok, false);
  assert.equal(parseNairaInputToKobo("-10").ok, false);
  assert.equal(parseNairaInputToKobo("10.999").ok, false);
  assert.equal(parseNairaInputToKobo("100000000").ok, false);
});

test("builds a validated Storefront fulfillment settings patch", () => {
  const built = buildStorefrontSettingsPatch({
    deliveryEnabled: true,
    pickupEnabled: false,
    flatDeliveryFeeInput: "25",
    freeDeliveryThresholdInput: "1000.5",
  });
  assert.deepEqual(built, {
    ok: true,
    value: {
      delivery_enabled: true,
      pickup_enabled: false,
      flat_delivery_fee_kobo: 2500,
      free_delivery_threshold_kobo: 100050,
    },
  });

  const blankThreshold = buildStorefrontSettingsPatch({
    deliveryEnabled: false,
    pickupEnabled: true,
    flatDeliveryFeeInput: "0",
    freeDeliveryThresholdInput: "",
  });
  assert.equal(blankThreshold.ok, true);
  if (blankThreshold.ok) assert.equal(blankThreshold.value.free_delivery_threshold_kobo, null);

  const invalidFee = buildStorefrontSettingsPatch({
    deliveryEnabled: true,
    pickupEnabled: true,
    flatDeliveryFeeInput: "",
    freeDeliveryThresholdInput: "",
  });
  assert.equal(invalidFee.ok, false);
  if (!invalidFee.ok) assert.match(invalidFee.error, /Flat delivery fee/);
});

test("parses only valid fulfillment settings rows", () => {
  const parsed = parseStorefrontSettingsRow({
    delivery_enabled: true,
    pickup_enabled: false,
    flat_delivery_fee_kobo: 2500,
    free_delivery_threshold_kobo: null,
    reservation_expiry_minutes: 60,
  });
  assert.deepEqual(parsed, {
    deliveryEnabled: true,
    pickupEnabled: false,
    flatDeliveryFeeKobo: 2500,
    freeDeliveryThresholdKobo: null,
  });
  assert.equal(parseStorefrontSettingsRow({ delivery_enabled: "true", pickup_enabled: true, flat_delivery_fee_kobo: 0 }), null);
  assert.equal(parseStorefrontSettingsRow({ delivery_enabled: true, pickup_enabled: true, flat_delivery_fee_kobo: -1 }), null);
  assert.equal(parseStorefrontSettingsRow({ delivery_enabled: true, pickup_enabled: true, flat_delivery_fee_kobo: 0, free_delivery_threshold_kobo: 10.5 }), null);
  assert.equal(parseStorefrontSettingsRow(null), null);
});

test("reports the actual settings query failure instead of masking database errors", () => {
  assert.equal(
    storefrontSettingsReadError({ code: "42501", message: "permission denied for table storefront_settings" }, null),
    "Storefront settings query failed [42501]: permission denied for table storefront_settings",
  );
});

test("distinguishes missing onboarding settings from malformed and thrown responses", () => {
  assert.match(storefrontSettingsReadError(null, null), /returned no row/);
  assert.match(storefrontSettingsReadError(null, {}), /missing valid delivery and pickup fields/);
  assert.equal(
    storefrontSettingsReadError(null, null, new Error("network unavailable")),
    "Storefront settings request failed: network unavailable",
  );
});

test("merges social links without dropping existing custom keys", () => {
  const merged = mergeSocialLinks(
    { linkedin: "https://linkedin.com/company/example", instagram: "https://instagram.com/old" },
    { instagram: " https://instagram.com/new ", facebook: "https://facebook.com/example", website: "  " },
  );
  assert.deepEqual(merged, {
    linkedin: "https://linkedin.com/company/example",
    instagram: "https://instagram.com/new",
    facebook: "https://facebook.com/example",
  });
  assert.deepEqual(mergeSocialLinks(null, { x: "" }), {});
});

test("projects only safe HTTP social links in a stable publication order", () => {
  assert.equal(safeHttpUrl("https://instagram.com/store"), "https://instagram.com/store");
  assert.equal(safeHttpUrl("javascript:alert(1)"), null);
  assert.equal(safeHttpUrl("https://user:pass@example.test"), null);
  assert.equal(safeHttpUrl("not a url"), null);

  assert.deepEqual(
    publicSocialLinks({
      website: "https://store.example.test",
      instagram: "https://instagram.com/store",
      x: "javascript:alert(1)",
      custom_channel: "http://example.test/channel",
    }),
    [
      { key: "website", label: "Website", url: "https://store.example.test" },
      { key: "instagram", label: "Instagram", url: "https://instagram.com/store" },
      { key: "custom_channel", label: "Custom Channel", url: "http://example.test/channel" },
    ],
  );
});
