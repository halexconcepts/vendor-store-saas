export type ProductType = "simple" | "variable" | "digital";
export type ProductStatus = "draft" | "published" | "archived";
export type ProductVisibility = "public" | "hidden";
export type ProductStatusFilter = "active" | "all" | ProductStatus;
export type ProductTypeFilter = "all" | ProductType;

export type CatalogCategory = {
  id: string;
  name: string;
  slug: string;
  isActive: boolean;
  position: number;
};

export type CatalogTag = {
  id: string;
  name: string;
  slug: string;
};

export type CatalogAttributeValue = {
  id: string;
  value: string;
  slug: string;
  colorHex: string | null;
  position: number;
};

export type CatalogAttribute = {
  id: string;
  name: string;
  slug: string;
  inputType: string;
  unit: string | null;
  position: number;
  values: CatalogAttributeValue[];
};

export type CatalogLookups = {
  categories: CatalogCategory[];
  tags: CatalogTag[];
  attributes: CatalogAttribute[];
};

export type ProductVariantSummary = {
  id: string;
  name: string | null;
  sku: string | null;
  priceKobo: number;
  salePriceKobo: number | null;
  weightGrams: number | null;
  lengthCm: number | null;
  widthCm: number | null;
  heightCm: number | null;
  isDefault: boolean;
  isActive: boolean;
  position: number;
  variantKey: string;
  deletedAt: string | null;
};

export type ProductSummary = {
  id: string;
  name: string;
  slug: string;
  productType: ProductType;
  status: ProductStatus;
  visibility: ProductVisibility;
  isFeatured: boolean;
  shortDescription: string | null;
  description: string | null;
  categoryId: string | null;
  categoryName: string | null;
  minPriceKobo: number | null;
  maxPriceKobo: number | null;
  createdAt: string;
  updatedAt: string;
  tags: CatalogTag[];
  variants: ProductVariantSummary[];
};

export type ProductOptionValue = {
  id: string;
  attributeValueId: string;
  value: string;
  slug: string;
  colorHex: string | null;
  position: number;
};

export type ProductOption = {
  id: string;
  attributeId: string;
  attributeName: string;
  attributeSlug: string;
  inputType: string;
  unit: string | null;
  position: number;
  values: ProductOptionValue[];
};

export type ProductVariant = ProductVariantSummary & {
  optionValueIds: Array<{
    productOptionId: string;
    attributeValueId: string;
  }>;
};

export type ProductDetail = {
  id: string;
  vendorId: string;
  categoryId: string | null;
  categoryName: string | null;
  name: string;
  slug: string;
  productType: ProductType;
  status: ProductStatus;
  visibility: ProductVisibility;
  isFeatured: boolean;
  shortDescription: string | null;
  description: string | null;
  minPriceKobo: number | null;
  maxPriceKobo: number | null;
  currency: string;
  publishedAt: string | null;
  archivedAt: string | null;
  createdAt: string;
  updatedAt: string;
  tags: CatalogTag[];
  options: ProductOption[];
  variants: ProductVariant[];
};

export type VariantFieldsInput = {
  name?: string | null;
  sku: string;
  priceKobo: number;
  salePriceKobo: number | null;
  weightGrams: number | null;
  lengthCm: number | null;
  widthCm: number | null;
  heightCm: number | null;
  isActive: boolean;
};

export type ProductOptionInput = {
  key: string;
  attributeId: string | null;
  name: string;
  values: Array<{
    key: string;
    id: string | null;
    value: string;
  }>;
};

export type ProductVariantInput = {
  optionValues: Array<{
    optionKey: string;
    valueKey: string;
  }>;
  fields: VariantFieldsInput;
};

export type ProductSaveInput = {
  productId?: string;
  vendorId: string;
  storefrontId: string;
  name: string;
  slug: string;
  productType: ProductType;
  status: ProductStatus;
  visibility: ProductVisibility;
  isFeatured: boolean;
  categoryId: string | null;
  shortDescription: string;
  description: string;
  tagIds: string[];
  defaultVariant?: VariantFieldsInput;
  options?: ProductOptionInput[];
  variants?: ProductVariantInput[];
};

export type SaveProductResult = {
  productId: string;
  status: ProductStatus;
};

export type ProductsPageParams = {
  vendorId: string;
  storefrontId: string;
  search: string;
  status: ProductStatusFilter;
  productType: ProductTypeFilter;
  categoryId: string;
  page: number;
  pageSize: number;
};

export type ProductsPageResult = {
  products: ProductSummary[];
  count: number;
};

export const PRODUCT_STATUS_LABELS: Record<ProductStatus, string> = {
  draft: "Draft",
  published: "Published",
  archived: "Archived",
};

export const PRODUCT_TYPE_LABELS: Record<ProductType, string> = {
  simple: "Simple",
  variable: "Variable",
  digital: "Digital",
};

export const PRODUCT_VISIBILITY_LABELS: Record<ProductVisibility, string> = {
  public: "Public",
  hidden: "Hidden",
};

export const SLUG_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

export function isValidSlug(value: string): boolean {
  return SLUG_PATTERN.test(value.trim());
}

export function slugifyCatalogName(value: string, fallback = "item"): string {
  const slug = value
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .trim()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 80);

  return slug || fallback;
}

export function createLocalKey(prefix: string): string {
  if (typeof crypto !== "undefined" && "randomUUID" in crypto) {
    return `${prefix}-${crypto.randomUUID()}`;
  }

  return `${prefix}-${Date.now()}-${Math.random().toString(36).slice(2)}`;
}

export function formatNairaFromKobo(kobo: number | null | undefined): string {
  if (kobo === null || kobo === undefined) return "—";

  return new Intl.NumberFormat("en-NG", {
    style: "currency",
    currency: "NGN",
    minimumFractionDigits: 0,
    maximumFractionDigits: 2,
  }).format(kobo / 100);
}

export function formatKoboInput(kobo: number | null | undefined): string {
  if (kobo === null || kobo === undefined) return "";

  if (kobo % 100 === 0) {
    return String(kobo / 100);
  }

  return (kobo / 100).toFixed(2).replace(/0$/, "");
}

export function formatPriceRange(
  minPriceKobo: number | null,
  maxPriceKobo: number | null,
): string {
  if (minPriceKobo === null && maxPriceKobo === null) return "Price not set";

  if (
    minPriceKobo !== null &&
    maxPriceKobo !== null &&
    minPriceKobo !== maxPriceKobo
  ) {
    return `${formatNairaFromKobo(minPriceKobo)} – ${formatNairaFromKobo(maxPriceKobo)}`;
  }

  return formatNairaFromKobo(minPriceKobo ?? maxPriceKobo);
}

export function parseNairaToKobo(raw: string): number | null {
  const value = raw.trim().replace(/,/g, "");

  if (!value || !/^\d+(?:\.\d{1,2})?$/.test(value)) return null;

  const [wholePart, fractionPart = ""] = value.split(".");
  const whole = Number(wholePart);
  const fraction = Number((fractionPart + "00").slice(0, 2));
  const kobo = whole * 100 + fraction;

  if (!Number.isSafeInteger(kobo) || kobo < 0) return null;

  return kobo;
}

export type ParsedOptionalNumber<T> =
  | { ok: true; value: T | null }
  | { ok: false };

export function parseOptionalPositiveInteger(
  raw: string,
): ParsedOptionalNumber<number> {
  const value = raw.trim().replace(/,/g, "");
  if (!value) return { ok: true, value: null };
  if (!/^\d+$/.test(value)) return { ok: false };

  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed <= 0 || parsed > 2147483647) {
    return { ok: false };
  }

  return { ok: true, value: parsed };
}

export function parseOptionalPositiveDecimal(
  raw: string,
  max = 999999.99,
): ParsedOptionalNumber<number> {
  const value = raw.trim().replace(/,/g, "");
  if (!value) return { ok: true, value: null };
  if (!/^\d+(?:\.\d{1,2})?$/.test(value)) return { ok: false };

  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0 || parsed > max) {
    return { ok: false };
  }

  return { ok: true, value: parsed };
}

export function describeCatalogError(
  error: unknown,
  fallback: string,
): string {
  const source =
    error && typeof error === "object"
      ? (error as {
          code?: unknown;
          message?: unknown;
          details?: unknown;
          hint?: unknown;
        })
      : {};

  const code = typeof source.code === "string" ? source.code : "";
  const message =
    typeof source.message === "string"
      ? source.message
      : error instanceof Error
        ? error.message
        : "";
  const combined = [
    message,
    typeof source.details === "string" ? source.details : "",
    typeof source.hint === "string" ? source.hint : "",
  ].join(" ");

  if (!code) {
    return message || fallback;
  }

  if (code === "23505") {
    if (/products_vendor_slug_key/i.test(combined)) {
      return "A product with this slug already exists.";
    }
    if (/product_variants_vendor_sku_key/i.test(combined)) {
      return "That SKU is already used by another variation in your catalogue.";
    }
    if (/product_variants_product_id_variant_key_key/i.test(combined)) {
      return "A variation with those options already exists.";
    }
    if (/categories_vendor_slug_key/i.test(combined)) {
      return "A category with that name already exists.";
    }
    if (/tags_vendor_slug_key/i.test(combined)) {
      return "A tag with that name already exists.";
    }
    if (/product_attributes_vendor_slug_key/i.test(combined)) {
      return "An option with that name already exists.";
    }
    if (/product_attribute_values_attribute_id_slug_key/i.test(combined)) {
      return "That option value already exists.";
    }
    if (/unique/i.test(combined)) {
      return "A record with those details already exists.";
    }
    return "A record with those details already exists.";
  }

  if (code === "42501") {
    return "You do not have permission to manage products for this vendor.";
  }

  if (code === "23503") {
    return "A related category, tag, option, or product is invalid for this vendor.";
  }

  if (code === "23502") {
    return "A required product field is missing.";
  }

  if (code === "23514") {
    if (/violates check constraint/i.test(message)) {
      return "Some values are invalid. Check prices, sale prices, SKU, dimensions, and required fields.";
    }
    return message || fallback;
  }

  if (code === "PGRST116") {
    return "The product was not found or you do not have permission to access it.";
  }

  return message || fallback;
}
