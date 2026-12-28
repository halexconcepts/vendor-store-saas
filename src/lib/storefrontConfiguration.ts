export const STOREFRONT_THEME_OPTIONS = [
  { value: "", label: "Zụta default", description: "Standard Zụta storefront styling." },
  { value: "classic", label: "Classic brand header", description: "Brand colour header with accented buttons." },
  { value: "minimal", label: "Minimal light header", description: "Light header with a brand-colour accent line." },
] as const;

export const SOCIAL_LINK_FIELDS = [
  { key: "instagram", label: "Instagram URL", placeholder: "https://instagram.com/your-store" },
  { key: "facebook", label: "Facebook URL", placeholder: "https://facebook.com/your-store" },
  { key: "x", label: "X (Twitter) URL", placeholder: "https://x.com/your-store" },
  { key: "tiktok", label: "TikTok URL", placeholder: "https://tiktok.com/@your-store" },
  { key: "youtube", label: "YouTube URL", placeholder: "https://youtube.com/@your-store" },
  { key: "website", label: "Website URL", placeholder: "https://your-store.example" },
] as const;

const SOCIAL_LABELS: Record<string, string> = {
  instagram: "Instagram",
  facebook: "Facebook",
  x: "X (Twitter)",
  twitter: "X (Twitter)",
  tiktok: "TikTok",
  youtube: "YouTube",
  linkedin: "LinkedIn",
  whatsapp: "WhatsApp",
  website: "Website",
};
const MAX_KOBO = 2147483647;
const HEX_COLOR = /^#[0-9a-fA-F]{6}$/;

export type StorefrontFulfillmentSettings = {
  deliveryEnabled: boolean;
  pickupEnabled: boolean;
  flatDeliveryFeeKobo: number;
  freeDeliveryThresholdKobo: number | null;
};

export type StorefrontSettingsPatch = {
  delivery_enabled: boolean;
  pickup_enabled: boolean;
  flat_delivery_fee_kobo: number;
  free_delivery_threshold_kobo: number | null;
};

export type StorefrontSettingsForm = {
  deliveryEnabled: boolean;
  pickupEnabled: boolean;
  flatDeliveryFeeInput: string;
  freeDeliveryThresholdInput: string;
};

export type ParseResult<T> = { ok: true; value: T } | { ok: false; error: string };

export type StorefrontSocialLink = {
  key: string;
  label: string;
  url: string;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isKobo(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value >= 0 && value <= MAX_KOBO;
}

export function parseOptionalHexColor(value: string | null | undefined): ParseResult<string | null> {
  const trimmed = (value ?? "").trim();
  if (!trimmed) return { ok: true, value: null };
  if (!HEX_COLOR.test(trimmed)) {
    return { ok: false, error: "Enter a colour as a six-digit hex value such as #112233." };
  }
  return { ok: true, value: trimmed.toUpperCase() };
}

export function normalizeHexColor(value: string | null | undefined): string | null {
  const parsed = parseOptionalHexColor(value);
  return parsed.ok ? parsed.value : null;
}

export function contrastTextColor(hexValue: string | null | undefined): "#111827" | "#FFFFFF" {
  const hex = normalizeHexColor(hexValue);
  if (!hex) return "#111827";
  const channels = [1, 3, 5].map((offset) => Number.parseInt(hex.slice(offset, offset + 2), 16) / 255);
  const linear = channels.map((channel) =>
    channel <= 0.03928 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4,
  );
  const luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2];
  const contrastWithWhite = 1.05 / (luminance + 0.05);
  const contrastWithDark = (luminance + 0.05) / 0.05;
  return contrastWithWhite >= contrastWithDark ? "#FFFFFF" : "#111827";
}

export function formatNairaInputFromKobo(value: number | null | undefined): string {
  if (value === null || value === undefined || !Number.isSafeInteger(value) || value < 0) return "";
  const naira = Math.trunc(value / 100);
  const kobo = value % 100;
  return kobo === 0 ? String(naira) : `${naira}.${String(kobo).padStart(2, "0")}`;
}

export function parseNairaInputToKobo(
  rawValue: string,
  options: { allowEmpty?: boolean } = {},
): ParseResult<number | null> {
  const trimmed = rawValue.trim();
  if (!trimmed) {
    if (options.allowEmpty) return { ok: true, value: null };
    return { ok: false, error: "Enter a naira amount." };
  }
  if (!/^\d{1,9}(?:\.\d{1,2})?$/.test(trimmed)) {
    return { ok: false, error: "Enter a valid naira amount with up to two decimal places." };
  }
  const [nairaPart, koboPart = ""] = trimmed.split(".");
  const kobo = Number(nairaPart) * 100 + Number(koboPart.padEnd(2, "0"));
  if (!Number.isSafeInteger(kobo) || kobo > MAX_KOBO) {
    return { ok: false, error: "Enter an amount within the supported range." };
  }
  return { ok: true, value: kobo };
}

export function parseStorefrontSettingsRow(value: unknown): StorefrontFulfillmentSettings | null {
  if (!isRecord(value)) return null;
  if (typeof value.delivery_enabled !== "boolean" || typeof value.pickup_enabled !== "boolean") return null;
  if (!isKobo(value.flat_delivery_fee_kobo)) return null;
  const threshold = value.free_delivery_threshold_kobo;
  if (threshold !== null && !isKobo(threshold)) return null;
  return {
    deliveryEnabled: value.delivery_enabled,
    pickupEnabled: value.pickup_enabled,
    flatDeliveryFeeKobo: value.flat_delivery_fee_kobo,
    freeDeliveryThresholdKobo: threshold,
  };
}

export function storefrontSettingsReadError(
  error: { code?: string; message?: string } | null,
  data: unknown,
  thrown?: unknown,
): string {
  if (error) {
    const code = error.code ? ` [${error.code}]` : "";
    const message = error.message?.trim() || "The database returned no error message.";
    return `Storefront settings query failed${code}: ${message}`;
  }
  if (thrown instanceof Error) return `Storefront settings request failed: ${thrown.message}`;
  if (data === null || data === undefined) {
    return "Storefront settings query returned no row for this Storefront. Check that onboarding created the settings record and that this account has Storefront access.";
  }
  return "Storefront settings response is missing valid delivery and pickup fields.";
}

export function buildStorefrontSettingsPatch(
  form: StorefrontSettingsForm,
): ParseResult<StorefrontSettingsPatch> {
  const flatFee = parseNairaInputToKobo(form.flatDeliveryFeeInput);
  if (!flatFee.ok) return { ok: false, error: `Flat delivery fee: ${flatFee.error}` };
  const threshold = parseNairaInputToKobo(form.freeDeliveryThresholdInput, { allowEmpty: true });
  if (!threshold.ok) return { ok: false, error: `Free delivery threshold: ${threshold.error}` };
  return {
    ok: true,
    value: {
      delivery_enabled: form.deliveryEnabled,
      pickup_enabled: form.pickupEnabled,
      flat_delivery_fee_kobo: flatFee.value ?? 0,
      free_delivery_threshold_kobo: threshold.value,
    },
  };
}

export function mergeSocialLinks(
  existing: Record<string, unknown> | null | undefined,
  values: Record<string, string>,
): Record<string, unknown> {
  const merged: Record<string, unknown> = isRecord(existing) ? { ...existing } : {};
  for (const field of SOCIAL_LINK_FIELDS) {
    const next = (values[field.key] ?? "").trim();
    if (next) merged[field.key] = next;
    else delete merged[field.key];
  }
  return merged;
}

export function safeHttpUrl(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > 500 || !/^https?:\/\//i.test(trimmed)) return null;
  try {
    const parsed = new URL(trimmed);
    if ((parsed.protocol !== "http:" && parsed.protocol !== "https:") || !parsed.hostname) return null;
    if (parsed.username || parsed.password) return null;
    return trimmed;
  } catch {
    return null;
  }
}

export function publicSocialLinks(socialLinks: Record<string, unknown> | null | undefined): StorefrontSocialLink[] {
  if (!isRecord(socialLinks)) return [];
  return Object.entries(socialLinks)
    .flatMap(([key, value]) => {
      const url = safeHttpUrl(value);
      if (!url) return [];
      const label = SOCIAL_LABELS[key] ?? key.replaceAll("_", " ").replace(/\b\w/g, (letter) => letter.toUpperCase());
      return [{ key, label, url }];
    })
    .slice(0, 8);
}
