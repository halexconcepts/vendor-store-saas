export type FulfillmentMethod = "delivery" | "pickup";

export type PublicStorefrontSettings = {
  storefront_id: string;
  vendor_id: string;
  whatsapp_number: string | null;
  contact_email: string | null;
  contact_phone: string | null;
  social_links: Record<string, unknown>;
  brand_primary_color: string | null;
  brand_accent_color: string | null;
  theme_key: string | null;
  announcement: string | null;
  shipping_policy: string | null;
  return_policy: string | null;
  seo_title: string | null;
  seo_description: string | null;
  delivery_enabled: boolean;
  pickup_enabled: boolean;
  flat_delivery_fee_kobo: number;
  free_delivery_threshold_kobo: number | null;
};

type ExpectedStorefront = {
  storefrontId: string;
  vendorId: string;
};

const TEXT_KEYS = [
  "whatsapp_number",
  "contact_email",
  "contact_phone",
  "brand_primary_color",
  "brand_accent_color",
  "theme_key",
  "announcement",
  "shipping_policy",
  "return_policy",
  "seo_title",
  "seo_description",
] as const;

type TextKey = (typeof TEXT_KEYS)[number];

function asRecord(value: unknown): Record<string, unknown> | null {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : null;
}

function isKobo(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0;
}

function textFields(value: Record<string, unknown>): Record<TextKey, string | null> | null {
  const result = {} as Record<TextKey, string | null>;
  for (const key of TEXT_KEYS) {
    const entry = value[key];
    if (entry === null || typeof entry === "string") result[key] = entry;
    else return null;
  }
  return result;
}

export function parsePublicStorefrontSettings(
  value: unknown,
  expected: ExpectedStorefront,
): PublicStorefrontSettings | null {
  const record = asRecord(value);
  if (!record) return null;
  if (record.storefront_id !== expected.storefrontId || record.vendor_id !== expected.vendorId) return null;

  const text = textFields(record);
  if (!text) return null;

  const socialLinks = asRecord(record.social_links);
  if (!socialLinks) return null;
  if (typeof record.delivery_enabled !== "boolean" || typeof record.pickup_enabled !== "boolean") return null;
  if (!isKobo(record.flat_delivery_fee_kobo)) return null;

  let freeDeliveryThreshold: number | null;
  if (record.free_delivery_threshold_kobo === null) freeDeliveryThreshold = null;
  else if (isKobo(record.free_delivery_threshold_kobo)) freeDeliveryThreshold = record.free_delivery_threshold_kobo;
  else return null;

  return {
    storefront_id: record.storefront_id,
    vendor_id: record.vendor_id,
    whatsapp_number: text.whatsapp_number,
    contact_email: text.contact_email,
    contact_phone: text.contact_phone,
    social_links: { ...socialLinks },
    brand_primary_color: text.brand_primary_color,
    brand_accent_color: text.brand_accent_color,
    theme_key: text.theme_key,
    announcement: text.announcement,
    shipping_policy: text.shipping_policy,
    return_policy: text.return_policy,
    seo_title: text.seo_title,
    seo_description: text.seo_description,
    delivery_enabled: record.delivery_enabled,
    pickup_enabled: record.pickup_enabled,
    flat_delivery_fee_kobo: record.flat_delivery_fee_kobo,
    free_delivery_threshold_kobo: freeDeliveryThreshold,
  };
}

export function availableFulfillmentMethods(settings: PublicStorefrontSettings): FulfillmentMethod[] {
  const methods: FulfillmentMethod[] = [];
  if (settings.pickup_enabled) methods.push("pickup");
  if (settings.delivery_enabled) methods.push("delivery");
  return methods;
}

export function defaultFulfillmentMethod(settings: PublicStorefrontSettings): FulfillmentMethod | null {
  return availableFulfillmentMethods(settings)[0] ?? null;
}

export function deliveryFeeKobo(settings: PublicStorefrontSettings, subtotalKobo: number): number {
  if (!settings.delivery_enabled) return 0;
  const subtotal = Number.isFinite(subtotalKobo) ? Math.max(0, subtotalKobo) : 0;
  if (
    settings.free_delivery_threshold_kobo !== null
    && subtotal >= settings.free_delivery_threshold_kobo
  ) {
    return 0;
  }
  return settings.flat_delivery_fee_kobo;
}

export function whatsappUrl(value: string | null | undefined): string | null {
  if (!value) return null;
  let digits = value.replace(/\D/g, "");
  if (digits.length === 11 && digits.startsWith("0")) digits = `234${digits.slice(1)}`;
  if (digits.length < 10 || digits.length > 15) return null;
  return `https://wa.me/${digits}`;
}
