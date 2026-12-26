import type { SupabaseClient } from "@supabase/supabase-js";
import {
  createLocalKey,
  describeCatalogError,
  isValidSlug,
  slugifyCatalogName,
  type CatalogAttribute,
  type CatalogAttributeValue,
  type CatalogCategory,
  type CatalogLookups,
  type CatalogTag,
  type ProductDetail,
  type ProductOption,
  type ProductOptionInput,
  type ProductOptionValue,
  type ProductsPageParams,
  type ProductsPageResult,
  type ProductSaveInput,
  type ProductStatus,
  type ProductStatusFilter,
  type ProductSummary,
  type ProductType,
  type ProductVariant,
  type ProductVariantSummary,
  type SaveProductResult,
  type VariantFieldsInput,
} from "./catalog.ts";

type UnknownRecord = Record<string, unknown>;

type RawProductVariantRow = {
  id?: unknown;
  name?: unknown;
  sku?: unknown;
  price_kobo?: unknown;
  sale_price_kobo?: unknown;
  weight_grams?: unknown;
  length_cm?: unknown;
  width_cm?: unknown;
  height_cm?: unknown;
  is_default?: unknown;
  is_active?: unknown;
  position?: unknown;
  variant_key?: unknown;
  deleted_at?: unknown;
  product_variant_option_values?: unknown;
};

type ResolvedOptionValue = {
  key: string;
  id: string;
  value: string;
  slug: string;
};

type ResolvedOption = {
  key: string;
  attributeId: string;
  attributeName: string;
  attributeSlug: string;
  values: ResolvedOptionValue[];
};

type DesiredVariant = {
  signature: string;
  pairs: Array<{
    option: ResolvedOption;
    value: ResolvedOptionValue;
  }>;
  fields: VariantFieldsInput;
  name: string;
};

const PRODUCT_SUMMARY_SELECT = `
  id,
  name,
  slug,
  product_type,
  status,
  visibility,
  is_featured,
  short_description,
  description,
  category_id,
  min_price_kobo,
  max_price_kobo,
  created_at,
  updated_at,
  categories!products_vendor_id_category_id_fkey ( id, name ),
  product_tags!product_tags_vendor_id_product_id_fkey (
    tags!product_tags_vendor_id_tag_id_fkey ( id, name, slug )
  ),
  product_variants!product_variants_vendor_id_product_id_fkey (
    id,
    name,
    sku,
    price_kobo,
    sale_price_kobo,
    weight_grams,
    length_cm,
    width_cm,
    height_cm,
    is_default,
    is_active,
    position,
    variant_key,
    deleted_at
  )
`;

const PRODUCT_DETAIL_SELECT = `
  id,
  vendor_id,
  category_id,
  name,
  slug,
  product_type,
  status,
  visibility,
  is_featured,
  short_description,
  description,
  min_price_kobo,
  max_price_kobo,
  currency,
  published_at,
  archived_at,
  created_at,
  updated_at,
  categories!products_vendor_id_category_id_fkey ( id, name, slug ),
  product_tags!product_tags_vendor_id_product_id_fkey (
    tags!product_tags_vendor_id_tag_id_fkey ( id, name, slug )
  ),
  product_options!product_options_vendor_id_product_id_fkey (
    id,
    attribute_id,
    position,
    product_attributes!product_options_vendor_id_attribute_id_fkey ( id, name, slug, input_type, unit, position ),
    product_option_values!product_option_values_vendor_id_product_option_id_fkey (
      id,
      attribute_value_id,
      position,
      product_attribute_values!product_option_values_vendor_id_attribute_value_id_fkey ( id, value, slug, color_hex, position )
    )
  ),
  product_variants!product_variants_vendor_id_product_id_fkey (
    id,
    name,
    sku,
    price_kobo,
    sale_price_kobo,
    weight_grams,
    length_cm,
    width_cm,
    height_cm,
    is_default,
    is_active,
    position,
    variant_key,
    deleted_at,
    product_variant_option_values!product_variant_option_values_vendor_id_variant_id_fkey (
      variant_id,
      product_option_id,
      attribute_value_id
    )
  )
`;

function asRecord(value: unknown): UnknownRecord | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  return value as UnknownRecord;
}

function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function firstRecord(value: unknown): UnknownRecord | null {
  if (Array.isArray(value)) return asRecord(value[0] ?? null);
  return asRecord(value);
}

function stringOrNull(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function stringValue(value: unknown, fallback = ""): string {
  return typeof value === "string" ? value : fallback;
}

function numberOrNull(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value)) return value;
  if (typeof value === "string" && value.trim() !== "") {
    const parsed = Number(value);
    if (Number.isFinite(parsed)) return parsed;
  }
  return null;
}

function numberValue(value: unknown, fallback = 0): number {
  return numberOrNull(value) ?? fallback;
}

function booleanValue(value: unknown, fallback = false): boolean {
  return typeof value === "boolean" ? value : fallback;
}

function isUniqueViolation(error: unknown): boolean {
  return Boolean(
    error &&
      typeof error === "object" &&
      (error as { code?: unknown }).code === "23505",
  );
}

function normalizeCategory(row: UnknownRecord): CatalogCategory | null {
  const id = stringOrNull(row.id);
  const name = stringOrNull(row.name);
  if (!id || !name) return null;

  return {
    id,
    name,
    slug: stringValue(row.slug),
    isActive: booleanValue(row.is_active, true),
    position: numberValue(row.position),
  };
}

function normalizeTag(row: UnknownRecord): CatalogTag | null {
  const id = stringOrNull(row.id);
  const name = stringOrNull(row.name);
  if (!id || !name) return null;

  return {
    id,
    name,
    slug: stringValue(row.slug),
  };
}

function normalizeAttributeValue(
  row: UnknownRecord,
): CatalogAttributeValue | null {
  const id = stringOrNull(row.id);
  const value = stringOrNull(row.value);
  if (!id || !value) return null;

  return {
    id,
    value,
    slug: stringValue(row.slug),
    colorHex: stringOrNull(row.color_hex),
    position: numberValue(row.position),
  };
}

function normalizeAttribute(row: UnknownRecord): CatalogAttribute | null {
  const id = stringOrNull(row.id);
  const name = stringOrNull(row.name);
  if (!id || !name) return null;

  const values = asArray(row.product_attribute_values)
    .map((entry) => normalizeAttributeValue(asRecord(entry) ?? {}))
    .filter((entry): entry is CatalogAttributeValue => Boolean(entry))
    .sort((a, b) => a.position - b.position || a.value.localeCompare(b.value));

  return {
    id,
    name,
    slug: stringValue(row.slug),
    inputType: stringValue(row.input_type, "select"),
    unit: stringOrNull(row.unit),
    position: numberValue(row.position),
    values,
  };
}

function normalizeVariantSummary(
  row: UnknownRecord,
): ProductVariantSummary | null {
  const id = stringOrNull(row.id);
  if (!id) return null;

  return {
    id,
    name: stringOrNull(row.name),
    sku: stringOrNull(row.sku),
    priceKobo: numberValue(row.price_kobo),
    salePriceKobo: numberOrNull(row.sale_price_kobo),
    weightGrams: numberOrNull(row.weight_grams),
    lengthCm: numberOrNull(row.length_cm),
    widthCm: numberOrNull(row.width_cm),
    heightCm: numberOrNull(row.height_cm),
    isDefault: booleanValue(row.is_default),
    isActive: booleanValue(row.is_active, true),
    position: numberValue(row.position),
    variantKey: stringValue(row.variant_key),
    deletedAt: stringOrNull(row.deleted_at),
  };
}

function normalizeTags(value: unknown): CatalogTag[] {
  return asArray(value)
    .map((entry) => {
      const joinRow = asRecord(entry);
      return normalizeTag(asRecord(joinRow?.tags) ?? {});
    })
    .filter((entry): entry is CatalogTag => Boolean(entry));
}

function normalizeProductSummary(row: UnknownRecord): ProductSummary | null {
  const id = stringOrNull(row.id);
  const name = stringOrNull(row.name);
  if (!id || !name) return null;

  const category = firstRecord(row.categories);
  const variants = asArray(row.product_variants)
    .map((entry) => normalizeVariantSummary(asRecord(entry) ?? {}))
    .filter((entry): entry is ProductVariantSummary => Boolean(entry))
    .filter((entry) => entry.deletedAt === null)
    .sort((a, b) => a.position - b.position);

  return {
    id,
    name,
    slug: stringValue(row.slug),
    productType: stringValue(row.product_type, "simple") as ProductType,
    status: stringValue(row.status, "draft") as ProductStatus,
    visibility: stringValue(row.visibility, "public") as ProductSummary["visibility"],
    isFeatured: booleanValue(row.is_featured),
    shortDescription: stringOrNull(row.short_description),
    description: stringOrNull(row.description),
    categoryId: stringOrNull(row.category_id),
    categoryName: stringOrNull(category?.name),
    minPriceKobo: numberOrNull(row.min_price_kobo),
    maxPriceKobo: numberOrNull(row.max_price_kobo),
    createdAt: stringValue(row.created_at),
    updatedAt: stringValue(row.updated_at),
    tags: normalizeTags(row.product_tags),
    variants,
  };
}

function normalizeProductOption(row: UnknownRecord): ProductOption | null {
  const id = stringOrNull(row.id);
  const attributeId = stringOrNull(row.attribute_id);
  if (!id || !attributeId) return null;

  const attribute = firstRecord(row.product_attributes);
  const values = asArray(row.product_option_values)
    .map((entry): ProductOptionValue | null => {
      const optionValue = asRecord(entry);
      const attributeValue = firstRecord(optionValue?.product_attribute_values);
      const valueId = stringOrNull(optionValue?.id);
      const attributeValueId = stringOrNull(optionValue?.attribute_value_id);
      const value = stringOrNull(attributeValue?.value);
      if (!valueId || !attributeValueId || !value) return null;

      return {
        id: valueId,
        attributeValueId,
        value,
        slug: stringValue(attributeValue?.slug),
        colorHex: stringOrNull(attributeValue?.color_hex),
        position: numberValue(optionValue?.position),
      };
    })
    .filter((entry): entry is ProductOptionValue => Boolean(entry))
    .sort((a, b) => a.position - b.position || a.value.localeCompare(b.value));

  return {
    id,
    attributeId,
    attributeName: stringValue(attribute?.name, "Option"),
    attributeSlug: stringValue(attribute?.slug),
    inputType: stringValue(attribute?.input_type, "select"),
    unit: stringOrNull(attribute?.unit),
    position: numberValue(row.position),
    values,
  };
}

function normalizeProductDetail(row: UnknownRecord): ProductDetail | null {
  const id = stringOrNull(row.id);
  const vendorId = stringOrNull(row.vendor_id);
  const name = stringOrNull(row.name);
  if (!id || !vendorId || !name) return null;

  const category = firstRecord(row.categories);
  const options = asArray(row.product_options)
    .map((entry) => normalizeProductOption(asRecord(entry) ?? {}))
    .filter((entry): entry is ProductOption => Boolean(entry))
    .sort((a, b) => a.position - b.position);

  const variants = asArray(row.product_variants)
    .map((entry): ProductVariant | null => {
      const raw = asRecord(entry) ?? {};
      const summary = normalizeVariantSummary(raw);
      if (!summary || summary.deletedAt !== null) return null;

      const optionValueIds = asArray(raw.product_variant_option_values)
        .map((optionEntry) => {
          const rawOption = asRecord(optionEntry);
          const productOptionId = stringOrNull(rawOption?.product_option_id);
          const attributeValueId = stringOrNull(
            rawOption?.attribute_value_id,
          );
          if (!productOptionId || !attributeValueId) return null;
          return { productOptionId, attributeValueId };
        })
        .filter(
          (
            entry,
          ): entry is {
            productOptionId: string;
            attributeValueId: string;
          } => Boolean(entry),
        );

      return {
        ...summary,
        optionValueIds,
      };
    })
    .filter((entry): entry is ProductVariant => Boolean(entry))
    .sort((a, b) => a.position - b.position);

  return {
    id,
    vendorId,
    categoryId: stringOrNull(row.category_id),
    categoryName: stringOrNull(category?.name),
    name,
    slug: stringValue(row.slug),
    productType: stringValue(row.product_type, "simple") as ProductType,
    status: stringValue(row.status, "draft") as ProductStatus,
    visibility: stringValue(row.visibility, "public") as ProductDetail["visibility"],
    isFeatured: booleanValue(row.is_featured),
    shortDescription: stringOrNull(row.short_description),
    description: stringOrNull(row.description),
    minPriceKobo: numberOrNull(row.min_price_kobo),
    maxPriceKobo: numberOrNull(row.max_price_kobo),
    currency: stringValue(row.currency, "NGN"),
    publishedAt: stringOrNull(row.published_at),
    archivedAt: stringOrNull(row.archived_at),
    createdAt: stringValue(row.created_at),
    updatedAt: stringValue(row.updated_at),
    tags: normalizeTags(row.product_tags),
    options,
    variants,
  };
}

export async function fetchCatalogLookups(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
): Promise<CatalogLookups> {
  if (!vendorId || !storefrontId) throw new Error("Select an accessible Storefront.");
  const [categoriesResult, tagsResult, attributesResult] = await Promise.all([
    supabase
      .from("categories")
      .select("id, name, slug, is_active, position")
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .is("deleted_at", null)
      .order("position", { ascending: true })
      .order("name", { ascending: true }),
    supabase
      .from("tags")
      .select("id, name, slug")
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .is("deleted_at", null)
      .order("name", { ascending: true }),
    supabase
      .from("product_attributes")
      .select(
        `
          id,
          name,
          slug,
          input_type,
          unit,
          position,
          product_attribute_values!product_attribute_values_vendor_id_attribute_id_fkey ( id, value, slug, color_hex, position )
        `,
      )
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .order("position", { ascending: true })
      .order("name", { ascending: true }),
  ]);

  if (categoriesResult.error) {
    throw new Error(
      describeCatalogError(
        categoriesResult.error,
        "We couldn't load your categories.",
      ),
    );
  }
  if (tagsResult.error) {
    throw new Error(
      describeCatalogError(tagsResult.error, "We couldn't load your tags."),
    );
  }
  if (attributesResult.error) {
    throw new Error(
      describeCatalogError(
        attributesResult.error,
        "We couldn't load your product options.",
      ),
    );
  }

  const categories = asArray(categoriesResult.data)
    .map((entry) => normalizeCategory(asRecord(entry) ?? {}))
    .filter((entry): entry is CatalogCategory => Boolean(entry));
  const tags = asArray(tagsResult.data)
    .map((entry) => normalizeTag(asRecord(entry) ?? {}))
    .filter((entry): entry is CatalogTag => Boolean(entry));
  const attributes = asArray(attributesResult.data)
    .map((entry) => normalizeAttribute(asRecord(entry) ?? {}))
    .filter((entry): entry is CatalogAttribute => Boolean(entry));

  return { categories, tags, attributes };
}

export async function ensureCategory(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  rawName: string,
): Promise<CatalogCategory> {
  if (!vendorId || !storefrontId) throw new Error("Select an accessible Storefront.");
  const name = rawName.trim();
  if (!name) throw new Error("Enter a category name.");

  const slug = slugifyCatalogName(name, "category");
  const existingResult = await supabase
    .from("categories")
    .select("id, name, slug, is_active, position")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .eq("slug", slug)
    .is("deleted_at", null)
    .order("is_active", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (existingResult.error) {
    throw new Error(
      describeCatalogError(existingResult.error, "We couldn't check categories."),
    );
  }

  const existing = asRecord(existingResult.data);
  if (existing) {
    const normalized = normalizeCategory(existing);
    if (normalized) {
      if (normalized.isActive) return normalized;

      const updateResult = await supabase
        .from("categories")
        .update({ is_active: true, name })
        .eq("id", normalized.id)
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .select("id, name, slug, is_active, position")
        .single();

      if (updateResult.error) {
        throw new Error(
          describeCatalogError(
            updateResult.error,
            "We couldn't restore this category.",
          ),
        );
      }

      const restored = normalizeCategory(asRecord(updateResult.data) ?? {});
      if (restored) return restored;
    }
  }

  const insertResult = await supabase
    .from("categories")
    .insert({
      vendor_id: vendorId,
      storefront_id: storefrontId,
      name,
      slug,
      is_active: true,
    })
    .select("id, name, slug, is_active, position")
    .single();

  if (insertResult.error) {
    if (isUniqueViolation(insertResult.error)) {
      const retry = await supabase
        .from("categories")
        .select("id, name, slug, is_active, position")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("slug", slug)
        .is("deleted_at", null)
        .order("is_active", { ascending: false })
        .limit(1)
        .maybeSingle();

      const retryCategory = normalizeCategory(asRecord(retry.data) ?? {});
      if (retryCategory) return retryCategory;
    }

    throw new Error(
      describeCatalogError(
        insertResult.error,
        "We couldn't create that category.",
      ),
    );
  }

  const created = normalizeCategory(asRecord(insertResult.data) ?? {});
  if (!created) throw new Error("We couldn't load the new category.");

  return created;
}

export async function ensureTag(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  rawName: string,
): Promise<CatalogTag> {
  if (!vendorId || !storefrontId) throw new Error("Select an accessible Storefront.");
  const name = rawName.trim().replace(/^#+/, "").trim();
  if (!name) throw new Error("Enter a tag name.");

  const slug = slugifyCatalogName(name, "tag");
  const existingResult = await supabase
    .from("tags")
    .select("id, name, slug")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .eq("slug", slug)
    .is("deleted_at", null)
    .limit(1)
    .maybeSingle();

  if (existingResult.error) {
    throw new Error(
      describeCatalogError(existingResult.error, "We couldn't check your tags."),
    );
  }

  const existing = normalizeTag(asRecord(existingResult.data) ?? {});
  if (existing) return existing;

  const insertResult = await supabase
    .from("tags")
    .insert({ vendor_id: vendorId, storefront_id: storefrontId, name, slug })
    .select("id, name, slug")
    .single();

  if (insertResult.error) {
    if (isUniqueViolation(insertResult.error)) {
      const retry = await supabase
        .from("tags")
        .select("id, name, slug")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("slug", slug)
        .is("deleted_at", null)
        .limit(1)
        .maybeSingle();
      const retryTag = normalizeTag(asRecord(retry.data) ?? {});
      if (retryTag) return retryTag;
    }

    throw new Error(
      describeCatalogError(insertResult.error, "We couldn't create that tag."),
    );
  }

  const created = normalizeTag(asRecord(insertResult.data) ?? {});
  if (!created) throw new Error("We couldn't load the new tag.");

  return created;
}

function sanitizeSearchTerms(value: string): string[] {
  return value
    .normalize("NFKD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[^\p{L}\p{N}\s-]/gu, " ")
    .split(/\s+/)
    .map((term) => term.trim().slice(0, 40))
    .filter(Boolean)
    .slice(0, 6);
}

async function fetchSkuMatchedProductIds(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  pattern: string,
): Promise<string[]> {
  const result = await supabase
    .from("product_variants")
    .select("product_id")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .ilike("sku", pattern)
    .is("deleted_at", null)
    .limit(100);

  if (result.error) {
    throw new Error(
      describeCatalogError(
        result.error,
        "We couldn't search product variations.",
      ),
    );
  }

  return Array.from(
    new Set(
      asArray(result.data)
        .map((entry) => stringOrNull(asRecord(entry)?.product_id))
        .filter((entry): entry is string => Boolean(entry)),
    ),
  );
}

export async function fetchProductsPage(
  supabase: SupabaseClient,
  params: ProductsPageParams,
): Promise<ProductsPageResult> {
  const { vendorId, storefrontId, status, productType, categoryId, page, pageSize } = params;
  const searchTerms = sanitizeSearchTerms(params.search);
  const start = page * pageSize;
  const end = start + pageSize - 1;

  let query = supabase
    .from("products")
    .select(PRODUCT_SUMMARY_SELECT, { count: "exact" })
    .eq("vendor_id", vendorId);
  query = query.eq("storefront_id", storefrontId);

  if (status === "active") {
    query = query.neq("status", "archived");
  } else if (status !== "all") {
    query = query.eq("status", status);
  }

  if (productType !== "all") {
    query = query.eq("product_type", productType);
  }

  if (categoryId) {
    query = query.eq("category_id", categoryId);
  }

  if (searchTerms.length > 0) {
    const patterns = searchTerms.map((term) => `%${term}%`);
    const skuMatchesByTerm = await Promise.all(
      patterns.map((pattern) =>
        fetchSkuMatchedProductIds(supabase, vendorId, storefrontId, pattern),
      ),
    );

    const termGroups = patterns.map((pattern, index) => {
      const filters = [
        `name.ilike.${pattern}`,
        `slug.ilike.${pattern}`,
        `short_description.ilike.${pattern}`,
        `description.ilike.${pattern}`,
      ];
      const skuProductIds = skuMatchesByTerm[index] ?? [];
      if (skuProductIds.length > 0) {
        filters.push(`id.in.(${skuProductIds.join(",")})`);
      }
      return filters.join(",");
    });

    if (termGroups.length === 1) {
      query = query.or(termGroups[0]);
    } else {
      const nested = termGroups.map((group) => `or(${group})`).join(",");
      query = query.or(`and(${nested})`);
    }
  }

  const result = await query
    .order("updated_at", { ascending: false })
    .order("created_at", { ascending: false })
    .range(start, end);

  if (result.error) {
    throw new Error(
      describeCatalogError(result.error, "We couldn't load your products."),
    );
  }

  const products = asArray(result.data)
    .map((entry) => normalizeProductSummary(asRecord(entry) ?? {}))
    .filter((entry): entry is ProductSummary => Boolean(entry));

  return {
    products,
    count: typeof result.count === "number" ? result.count : products.length,
  };
}

export async function fetchProductDetail(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
): Promise<ProductDetail | null> {
  const result = await supabase
    .from("products")
    .select(PRODUCT_DETAIL_SELECT)
    .eq("id", productId)
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .maybeSingle();

  if (result.error) {
    throw new Error(
      describeCatalogError(result.error, "We couldn't load this product."),
    );
  }

  return normalizeProductDetail(asRecord(result.data) ?? {});
}

async function resolveOptions(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  inputs: ProductOptionInput[],
): Promise<ResolvedOption[]> {
  const resolved: ResolvedOption[] = [];
  const seenAttributeIds = new Set<string>();

  for (const [optionIndex, optionInput] of inputs.entries()) {
    if (optionInput.values.length === 0) {
      throw new Error(
        `Add at least one value for option ${optionIndex + 1}.`,
      );
    }

    let attribute: { id: string; name: string; slug: string };

    if (optionInput.attributeId) {
      const attributeResult = await supabase
        .from("product_attributes")
        .select("id, name, slug")
        .eq("id", optionInput.attributeId)
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .maybeSingle();

      if (attributeResult.error) {
        throw attributeResult.error;
      }

      const rawAttribute = asRecord(attributeResult.data);
      const attributeId = stringOrNull(rawAttribute?.id);
      const attributeName = stringOrNull(rawAttribute?.name);
      if (!rawAttribute || !attributeId || !attributeName) {
        throw new Error(
          "A selected product option is no longer available for this vendor.",
        );
      }

      attribute = {
        id: attributeId,
        name: attributeName,
        slug: stringValue(rawAttribute.slug),
      };
    } else {
      const name = optionInput.name.trim();
      if (!name) {
        throw new Error(`Enter a name for option ${optionIndex + 1}.`);
      }

      const slug = slugifyCatalogName(name, "option");
      const existingResult = await supabase
        .from("product_attributes")
        .select("id, name, slug")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("slug", slug)
        .limit(1)
        .maybeSingle();

      if (existingResult.error) throw existingResult.error;

      const existingRaw = asRecord(existingResult.data);
      if (existingRaw) {
        attribute = {
          id: stringValue(existingRaw.id),
          name: stringValue(existingRaw.name, name),
          slug: stringValue(existingRaw.slug, slug),
        };
      } else {
        const insertResult = await supabase
          .from("product_attributes")
          .insert({
            vendor_id: vendorId,
            storefront_id: storefrontId,
            name,
            slug,
            input_type: "select",
          })
          .select("id, name, slug")
          .single();

        if (insertResult.error) {
          if (isUniqueViolation(insertResult.error)) {
            const retry = await supabase
              .from("product_attributes")
              .select("id, name, slug")
              .eq("vendor_id", vendorId)
              .eq("storefront_id", storefrontId)
              .eq("slug", slug)
              .limit(1)
              .maybeSingle();
            if (retry.error) throw retry.error;
            const retryRaw = asRecord(retry.data);
            if (retryRaw) {
              attribute = {
                id: stringValue(retryRaw.id),
                name: stringValue(retryRaw.name, name),
                slug: stringValue(retryRaw.slug, slug),
              };
            } else {
              throw insertResult.error;
            }
          } else {
            throw insertResult.error;
          }
        } else {
          const insertedRaw = asRecord(insertResult.data);
          if (!insertedRaw) throw new Error("We couldn't create the option.");
          attribute = {
            id: stringValue(insertedRaw.id),
            name: stringValue(insertedRaw.name, name),
            slug: stringValue(insertedRaw.slug, slug),
          };
        }
      }
    }

    if (seenAttributeIds.has(attribute.id)) {
      throw new Error("Each product option must use a different attribute.");
    }
    seenAttributeIds.add(attribute.id);

    const valuesResult = await supabase
      .from("product_attribute_values")
      .select("id, value, slug")
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .eq("attribute_id", attribute.id);

    if (valuesResult.error) throw valuesResult.error;

    const existingById = new Map<string, { id: string; value: string; slug: string }>();
    const existingBySlug = new Map<string, { id: string; value: string; slug: string }>();

    for (const row of asArray(valuesResult.data)) {
      const rawValue = asRecord(row);
      const valueId = stringOrNull(rawValue?.id);
      const valueText = stringOrNull(rawValue?.value);
      if (!rawValue || !valueId || !valueText) continue;
      const entry = {
        id: valueId,
        value: valueText,
        slug: stringValue(rawValue.slug),
      };
      existingById.set(entry.id, entry);
      if (entry.slug) existingBySlug.set(entry.slug, entry);
    }

    const resolvedValues: ResolvedOptionValue[] = [];
    const seenValueIds = new Set<string>();

    for (const [valueIndex, valueInput] of optionInput.values.entries()) {
      let existingValue: { id: string; value: string; slug: string } | undefined;

      if (valueInput.id) {
        existingValue = existingById.get(valueInput.id);
        if (!existingValue) {
          throw new Error(
            "A selected option value is no longer available for this option.",
          );
        }
      } else {
        const value = valueInput.value.trim();
        if (!value) {
          throw new Error(
            `Enter a value for option ${optionIndex + 1}, item ${valueIndex + 1}.`,
          );
        }

        const slug = slugifyCatalogName(value, "value");
        existingValue = existingBySlug.get(slug);

        if (!existingValue) {
          const insertResult = await supabase
            .from("product_attribute_values")
            .insert({
              vendor_id: vendorId,
              storefront_id: storefrontId,
              attribute_id: attribute.id,
              value,
              slug,
              position: valueIndex,
            })
            .select("id, value, slug")
            .single();

          if (insertResult.error) {
            if (isUniqueViolation(insertResult.error)) {
              const retry = await supabase
                .from("product_attribute_values")
                .select("id, value, slug")
                .eq("vendor_id", vendorId)
                .eq("storefront_id", storefrontId)
                .eq("attribute_id", attribute.id)
                .eq("slug", slug)
                .limit(1)
                .maybeSingle();
              if (retry.error) throw retry.error;
              const retryRaw = asRecord(retry.data);
              if (!retryRaw) throw insertResult.error;
              existingValue = {
                id: stringValue(retryRaw.id),
                value: stringValue(retryRaw.value, value),
                slug: stringValue(retryRaw.slug, slug),
              };
            } else {
              throw insertResult.error;
            }
          } else {
            const insertedRaw = asRecord(insertResult.data);
            if (!insertedRaw) throw new Error("We couldn't create the option value.");
            existingValue = {
              id: stringValue(insertedRaw.id),
              value: stringValue(insertedRaw.value, value),
              slug: stringValue(insertedRaw.slug, slug),
            };
          }

          existingById.set(existingValue.id, existingValue);
          if (existingValue.slug) {
            existingBySlug.set(existingValue.slug, existingValue);
          }
        }
      }

      if (seenValueIds.has(existingValue.id)) {
        throw new Error(
          `Option ${attribute.name} contains a duplicate value.`,
        );
      }
      seenValueIds.add(existingValue.id);

      resolvedValues.push({
        key: valueInput.key,
        id: existingValue.id,
        value: existingValue.value,
        slug: existingValue.slug,
      });
    }

    resolved.push({
      key: optionInput.key,
      attributeId: attribute.id,
      attributeName: attribute.name,
      attributeSlug: attribute.slug,
      values: resolvedValues,
    });
  }

  if (resolved.length === 0) {
    throw new Error("Add at least one option for a variable product.");
  }

  return resolved;
}

function signatureFromPairs(
  pairs: Array<{ attributeId: string; attributeValueId: string }>,
): string {
  return [...pairs]
    .sort((a, b) => a.attributeId.localeCompare(b.attributeId))
    .map((pair) => `${pair.attributeId}:${pair.attributeValueId}`)
    .join("|");
}

function buildDesiredVariants(
  options: ResolvedOption[],
  inputs: ProductSaveInput["variants"],
  isPublished: boolean,
): DesiredVariant[] {
  const variantInputs = inputs ?? [];

  const variantBySignature = new Map<
    string,
    {
      optionValues: Array<{ optionKey: string; valueKey: string }>;
      fields: VariantFieldsInput;
    }
  >();

  for (const variantInput of variantInputs) {
    if (variantInput.optionValues.length !== options.length) {
      throw new Error(
        "Every variation must include one value for each product option.",
      );
    }

    const seenOptionKeys = new Set<string>();
    const pairs: Array<{ attributeId: string; attributeValueId: string }> = [];

    for (const selection of variantInput.optionValues) {
      const option = options.find((entry) => entry.key === selection.optionKey);
      if (!option) {
        throw new Error(
          "Variation options are out of date. Reopen the product form and try again.",
        );
      }
      if (seenOptionKeys.has(option.key)) {
        throw new Error(
          "Every variation must include one value for each product option.",
        );
      }
      seenOptionKeys.add(option.key);

      const value = option.values.find(
        (entry) => entry.key === selection.valueKey,
      );
      if (!value) {
        throw new Error(
          "Variation values are out of date. Reopen the product form and try again.",
        );
      }

      pairs.push({
        attributeId: option.attributeId,
        attributeValueId: value.id,
      });
    }

    if (seenOptionKeys.size !== options.length) {
      throw new Error(
        "Every variation must include one value for each product option.",
      );
    }

    const signature = signatureFromPairs(pairs);
    if (variantBySignature.has(signature)) {
      throw new Error("Variations cannot contain duplicate option combinations.");
    }

    variantBySignature.set(signature, {
      optionValues: variantInput.optionValues,
      fields: variantInput.fields,
    });
  }

  let combinations: Array<Array<{ option: ResolvedOption; value: ResolvedOptionValue }>> = [
    [],
  ];

  for (const option of options) {
    const next: Array<
      Array<{ option: ResolvedOption; value: ResolvedOptionValue }>
    > = [];
    for (const combination of combinations) {
      for (const value of option.values) {
        next.push([...combination, { option, value }]);
      }
    }
    combinations = next;
  }

  const desired: DesiredVariant[] = combinations.map((combination, index) => {
    const signature = signatureFromPairs(
      combination.map((entry) => ({
        attributeId: entry.option.attributeId,
        attributeValueId: entry.value.id,
      })),
    );
    const input = variantBySignature.get(signature);
    if (!input) {
      throw new Error(
        "Variations are out of date with the selected options. Reopen the product form and try again.",
      );
    }

    const name = combination.map((entry) => entry.value.value).join(" / ");
    validateVariantFields(input.fields, isPublished, name || `Variation ${index + 1}`);

    return {
      signature,
      pairs: combination,
      fields: input.fields,
      name,
    };
  });

  if (desired.length !== variantBySignature.size) {
    throw new Error(
      "Variations do not match the selected options. Reopen the product form and try again.",
    );
  }

  if (isPublished && !desired.some((entry) => entry.fields.isActive)) {
    throw new Error("At least one variation must be active before publishing.");
  }

  return desired;
}

function normalizeSku(value: string): string | null {
  const trimmed = value.trim();
  return trimmed || null;
}

function validateVariantFields(
  fields: VariantFieldsInput,
  isPublished: boolean,
  label: string,
): void {
  if (!Number.isFinite(fields.priceKobo) || fields.priceKobo < 0) {
    throw new Error(`${label}: enter a valid regular price.`);
  }
  if (
    fields.salePriceKobo !== null &&
    (!Number.isFinite(fields.salePriceKobo) ||
      fields.salePriceKobo < 0 ||
      fields.salePriceKobo >= fields.priceKobo)
  ) {
    throw new Error(
      `${label}: sale price must be lower than the regular price.`,
    );
  }
  if (
    fields.weightGrams !== null &&
    (!Number.isSafeInteger(fields.weightGrams) || fields.weightGrams <= 0)
  ) {
    throw new Error(`${label}: weight must be a positive whole number.`);
  }
  for (const dimension of [fields.lengthCm, fields.widthCm, fields.heightCm]) {
    if (dimension !== null && (!Number.isFinite(dimension) || dimension <= 0)) {
      throw new Error(`${label}: dimensions must be positive numbers.`);
    }
  }
  if (isPublished && !normalizeSku(fields.sku)) {
    throw new Error(`${label}: SKU is required before publishing.`);
  }
}

function buildVariantPatch(
  fields: VariantFieldsInput,
  name: string | null,
  position: number,
  isActive?: boolean,
) {
  return {
    name,
    sku: normalizeSku(fields.sku),
    price_kobo: fields.priceKobo,
    sale_price_kobo: fields.salePriceKobo,
    weight_grams: fields.weightGrams,
    length_cm: fields.lengthCm,
    width_cm: fields.widthCm,
    height_cm: fields.heightCm,
    is_active: isActive ?? fields.isActive,
    position,
  };
}

function optionsChanged(
  existingOptions: ProductOption[],
  resolvedOptions: ResolvedOption[],
): boolean {
  if (existingOptions.length !== resolvedOptions.length) return true;

  for (const resolved of resolvedOptions) {
    const existing = existingOptions.find(
      (entry) => entry.attributeId === resolved.attributeId,
    );
    if (!existing) return true;

    const existingValueIds = new Set(
      existing.values.map((entry) => entry.attributeValueId),
    );
    const desiredValueIds = new Set(
      resolved.values.map((entry) => entry.id),
    );

    if (existingValueIds.size !== desiredValueIds.size) return true;
    for (const valueId of desiredValueIds) {
      if (!existingValueIds.has(valueId)) return true;
    }
  }

  return false;
}

async function insertProductRow(
  supabase: SupabaseClient,
  input: ProductSaveInput,
): Promise<string> {
  const result = await supabase
    .from("products")
    .insert({
      vendor_id: input.vendorId,
      storefront_id: input.storefrontId,
      category_id: input.categoryId,
      name: input.name.trim(),
      slug: input.slug.trim().toLowerCase(),
      product_type: input.productType,
      status: "draft",
      visibility: input.visibility,
      is_featured: input.isFeatured,
      short_description: input.shortDescription.trim() || null,
      description: input.description.trim() || null,
      currency: "NGN",
    })
    .select("id")
    .single();

  if (result.error) throw result.error;

  const id = stringOrNull(asRecord(result.data)?.id);
  if (!id) throw new Error("We couldn't create the product.");
  return id;
}

async function updateProductCore(
  supabase: SupabaseClient,
  input: ProductSaveInput,
  productId: string,
  status: ProductStatus,
): Promise<void> {
  const result = await supabase
    .from("products")
    .update({
      category_id: input.categoryId,
      name: input.name.trim(),
      slug: input.slug.trim().toLowerCase(),
      status,
      visibility: input.visibility,
      is_featured: input.isFeatured,
      short_description: input.shortDescription.trim() || null,
      description: input.description.trim() || null,
    })
    .eq("id", productId)
    .eq("vendor_id", input.vendorId)
    .eq("storefront_id", input.storefrontId)
    .select("id");

  if (result.error) throw result.error;
  if (!Array.isArray(result.data) || result.data.length === 0) {
    throw new Error(
      "The product was not found or you do not have permission to edit it.",
    );
  }
}

async function setProductStatusRow(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
  status: ProductStatus,
): Promise<void> {
  const result = await supabase
    .from("products")
    .update({ status })
    .eq("id", productId)
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .select("id");

  if (result.error) throw result.error;
  if (!Array.isArray(result.data) || result.data.length === 0) {
    throw new Error(
      "The product was not found or you do not have permission to update it.",
    );
  }
}

async function syncProductTags(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
  tagIds: string[],
): Promise<void> {
  const desiredTagIds = Array.from(new Set(tagIds.filter(Boolean)));
  const existingResult = await supabase
    .from("product_tags")
    .select("tag_id")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .eq("product_id", productId);

  if (existingResult.error) throw existingResult.error;

  const existingTagIds = new Set(
    asArray(existingResult.data)
      .map((entry) => stringOrNull(asRecord(entry)?.tag_id))
      .filter((entry): entry is string => Boolean(entry)),
  );
  const desiredSet = new Set(desiredTagIds);

  const removed = Array.from(existingTagIds).filter((id) => !desiredSet.has(id));
  const added = desiredTagIds.filter((id) => !existingTagIds.has(id));

  if (removed.length > 0) {
    const deleteResult = await supabase
      .from("product_tags")
      .delete()
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .eq("product_id", productId)
      .in("tag_id", removed);
    if (deleteResult.error) throw deleteResult.error;
  }

  if (added.length > 0) {
    const insertResult = await supabase.from("product_tags").insert(
      added.map((tagId) => ({
        vendor_id: vendorId,
        storefront_id: storefrontId,
        product_id: productId,
        tag_id: tagId,
      })),
    );
    if (insertResult.error) throw insertResult.error;
  }
}

async function syncDefaultVariant(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
  fields: VariantFieldsInput,
): Promise<void> {
  const existingResult = await supabase
    .from("product_variants")
    .select("id, deleted_at")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .eq("product_id", productId)
    .eq("variant_key", "__default__")
    .limit(1)
    .maybeSingle();

  if (existingResult.error) throw existingResult.error;

  const existing = asRecord(existingResult.data);
  const patch = buildVariantPatch(fields, null, 0, true);

  if (existing && stringOrNull(existing.id)) {
    const updateResult = await supabase
      .from("product_variants")
      .update({
        ...patch,
        is_default: true,
        deleted_at: null,
      })
      .eq("id", stringValue(existing.id))
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .eq("product_id", productId)
      .select("id");

    if (updateResult.error) throw updateResult.error;
    if (!Array.isArray(updateResult.data) || updateResult.data.length === 0) {
      throw new Error("We couldn't update the default variation.");
    }
    return;
  }

  const insertResult = await supabase.from("product_variants").insert({
    vendor_id: vendorId,
    storefront_id: storefrontId,
    product_id: productId,
    ...patch,
    is_default: true,
    variant_key: "__default__",
  });

  if (insertResult.error) throw insertResult.error;
}

async function fetchAllVariantIds(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
): Promise<string[]> {
  const result = await supabase
    .from("product_variants")
    .select("id")
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId)
    .eq("product_id", productId);

  if (result.error) throw result.error;

  return asArray(result.data)
    .map((entry) => stringOrNull(asRecord(entry)?.id))
    .filter((entry): entry is string => Boolean(entry));
}

type VariableSyncArgs = {
  supabase: SupabaseClient;
  vendorId: string;
  storefrontId: string;
  productId: string;
  resolvedOptions: ResolvedOption[];
  desiredVariants: DesiredVariant[];
  existingDetail: ProductDetail | null;
  structural: boolean;
};

async function syncVariableProduct({
  supabase,
  vendorId,
  storefrontId,
  productId,
  resolvedOptions,
  desiredVariants,
  existingDetail,
  structural,
}: VariableSyncArgs): Promise<void> {
  const existingOptions = existingDetail?.options ?? [];
  const existingVariants = existingDetail?.variants ?? [];
  const existingOptionByAttrId = new Map(
    existingOptions.map((option) => [option.attributeId, option]),
  );
  const existingAttrIdByOptionId = new Map(
    existingOptions.map((option) => [option.id, option.attributeId]),
  );
  const existingVariantBySignature = new Map<string, ProductVariant>();

  for (const variant of existingVariants) {
    const signature = signatureFromPairs(
      variant.optionValueIds.map((entry) => ({
        attributeId: existingAttrIdByOptionId.get(entry.productOptionId) ?? "",
        attributeValueId: entry.attributeValueId,
      })),
    );
    existingVariantBySignature.set(signature, variant);
  }

  const desiredSignatureSet = new Set(
    desiredVariants.map((entry) => entry.signature),
  );

  if (structural) {
    const allVariantIds = await fetchAllVariantIds(
      supabase,
      vendorId,
      storefrontId,
      productId,
    );
    const idsToSoftDelete = existingVariants
      .filter(
        (variant) =>
          !desiredSignatureSet.has(
            signatureFromPairs(
              variant.optionValueIds.map((entry) => ({
                attributeId:
                  existingAttrIdByOptionId.get(entry.productOptionId) ?? "",
                attributeValueId: entry.attributeValueId,
              })),
            ),
          ),
      )
      .map((variant) => variant.id);

    if (idsToSoftDelete.length > 0) {
      const softDeleteResult = await supabase
        .from("product_variants")
        .update({
          deleted_at: new Date().toISOString(),
          is_active: false,
        })
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("product_id", productId)
        .in("id", idsToSoftDelete);
      if (softDeleteResult.error) throw softDeleteResult.error;
    }

    if (allVariantIds.length > 0) {
      const deleteLinks = await supabase
        .from("product_variant_option_values")
        .delete()
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .in("variant_id", allVariantIds);
      if (deleteLinks.error) throw deleteLinks.error;
    }

    const existingOptionIdByAttrId = new Map<string, string>();
    for (const option of existingOptions) {
      existingOptionIdByAttrId.set(option.attributeId, option.id);
    }

    const desiredAttrIds = new Set(
      resolvedOptions.map((option) => option.attributeId),
    );
    const removedOptionIds = existingOptions
      .filter((option) => !desiredAttrIds.has(option.attributeId))
      .map((option) => option.id);

    if (removedOptionIds.length > 0) {
      const deleteOptions = await supabase
        .from("product_options")
        .delete()
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("product_id", productId)
        .in("id", removedOptionIds);
      if (deleteOptions.error) throw deleteOptions.error;
    }

    for (const [optionIndex, option] of resolvedOptions.entries()) {
      let optionId = existingOptionIdByAttrId.get(option.attributeId);
      const existingOption = existingOptionByAttrId.get(option.attributeId);

      if (optionId) {
        const positionResult = await supabase
          .from("product_options")
          .update({ position: optionIndex })
          .eq("id", optionId)
          .eq("vendor_id", vendorId)
          .eq("storefront_id", storefrontId)
          .eq("product_id", productId);
        if (positionResult.error) throw positionResult.error;
      } else {
        const insertOption = await supabase
          .from("product_options")
          .insert({
            vendor_id: vendorId,
            storefront_id: storefrontId,
            product_id: productId,
            attribute_id: option.attributeId,
            position: optionIndex,
          })
          .select("id")
          .single();
        if (insertOption.error) throw insertOption.error;
        optionId = stringValue(asRecord(insertOption.data)?.id);
        if (!optionId) throw new Error("We couldn't save a product option.");
        existingOptionIdByAttrId.set(option.attributeId, optionId);
      }

      const existingValuesByAttrValueId = new Map(
        (existingOption?.values ?? []).map((value) => [
          value.attributeValueId,
          value.id,
        ]),
      );
      const desiredValueIds = new Set(option.values.map((value) => value.id));
      const removedValueIds = Array.from(existingValuesByAttrValueId.entries())
        .filter(([attributeValueId]) => !desiredValueIds.has(attributeValueId))
        .map(([, optionValueId]) => optionValueId);

      if (removedValueIds.length > 0) {
        const deleteValues = await supabase
          .from("product_option_values")
          .delete()
          .eq("vendor_id", vendorId)
          .eq("storefront_id", storefrontId)
          .in("id", removedValueIds);
        if (deleteValues.error) throw deleteValues.error;
      }

      const newValueRows = option.values
        .map((value, valueIndex) => ({
          vendor_id: vendorId,
          storefront_id: storefrontId,
          product_option_id: optionId,
          attribute_value_id: value.id,
          position: valueIndex,
          exists: existingValuesByAttrValueId.has(value.id),
        }))
        .filter((row) => !row.exists)
        .map(({ exists: _exists, ...row }) => row);

      if (newValueRows.length > 0) {
        const insertValues = await supabase
          .from("product_option_values")
          .insert(newValueRows);
        if (insertValues.error) throw insertValues.error;
      }
    }
  }

  const optionIdByAttrId = new Map<string, string>();
  for (const option of existingOptions) {
    optionIdByAttrId.set(option.attributeId, option.id);
  }

  if (structural) {
    for (const option of resolvedOptions) {
      if (optionIdByAttrId.has(option.attributeId)) continue;
      const lookup = await supabase
        .from("product_options")
        .select("id")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("product_id", productId)
        .eq("attribute_id", option.attributeId)
        .maybeSingle();
      if (lookup.error) throw lookup.error;
      const id = stringOrNull(asRecord(lookup.data)?.id);
      if (!id) throw new Error("We couldn't load a saved product option.");
      optionIdByAttrId.set(option.attributeId, id);
    }
  }

  const variantIdsBySignature = new Map<string, string>();
  const newPvolRows: Array<{
    vendor_id: string;
    storefront_id: string;
    variant_id: string;
    product_option_id: string;
    attribute_value_id: string;
  }> = [];

  for (const [variantIndex, desired] of desiredVariants.entries()) {
    const existing = existingVariantBySignature.get(desired.signature);
    const patch = buildVariantPatch(
      desired.fields,
      desired.name || null,
      variantIndex,
      desired.fields.isActive,
    );

    if (existing) {
      const updateResult = await supabase
        .from("product_variants")
        .update(patch)
        .eq("id", existing.id)
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("product_id", productId)
        .select("id");
      if (updateResult.error) throw updateResult.error;
      if (!Array.isArray(updateResult.data) || updateResult.data.length === 0) {
        throw new Error("We couldn't update a product variation.");
      }
      variantIdsBySignature.set(desired.signature, existing.id);

      if (structural) {
        for (const pair of desired.pairs) {
          const productOptionId = optionIdByAttrId.get(pair.option.attributeId);
          if (!productOptionId) {
            throw new Error("We couldn't match a variation to its option.");
          }
          newPvolRows.push({
            vendor_id: vendorId,
            storefront_id: storefrontId,
            variant_id: existing.id,
            product_option_id: productOptionId,
            attribute_value_id: pair.value.id,
          });
        }
      }
    } else {
      const insertResult = await supabase
        .from("product_variants")
        .insert({
          vendor_id: vendorId,
          storefront_id: storefrontId,
          product_id: productId,
          ...patch,
          is_default: false,
          variant_key: `pending:${createLocalKey("variant")}`,
        })
        .select("id")
        .single();
      if (insertResult.error) throw insertResult.error;
      const newVariantId = stringOrNull(asRecord(insertResult.data)?.id);
      if (!newVariantId) throw new Error("We couldn't create a variation.");
      variantIdsBySignature.set(desired.signature, newVariantId);

      for (const pair of desired.pairs) {
        const productOptionId = optionIdByAttrId.get(pair.option.attributeId);
        if (!productOptionId) {
          throw new Error("We couldn't match a variation to its option.");
        }
        newPvolRows.push({
          vendor_id: vendorId,
          storefront_id: storefrontId,
          variant_id: newVariantId,
          product_option_id: productOptionId,
          attribute_value_id: pair.value.id,
        });
      }
    }
  }

  if (!structural) {
    const idsToSoftDelete = existingVariants
      .filter((variant) => !desiredSignatureSet.has(
        signatureFromPairs(
          variant.optionValueIds.map((entry) => ({
            attributeId:
              existingAttrIdByOptionId.get(entry.productOptionId) ?? "",
            attributeValueId: entry.attributeValueId,
          })),
        ),
      ))
      .map((variant) => variant.id);

    if (idsToSoftDelete.length > 0) {
      const softDeleteResult = await supabase
        .from("product_variants")
        .update({
          deleted_at: new Date().toISOString(),
          is_active: false,
        })
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("product_id", productId)
        .in("id", idsToSoftDelete);
      if (softDeleteResult.error) throw softDeleteResult.error;
    }
  }

  if (newPvolRows.length > 0) {
    const insertLinks = await supabase
      .from("product_variant_option_values")
      .insert(newPvolRows);
    if (insertLinks.error) throw insertLinks.error;
  }

  if (variantIdsBySignature.size !== desiredVariants.length) {
    throw new Error("We couldn't save all product variations.");
  }
}

export async function saveProduct(
  supabase: SupabaseClient,
  input: ProductSaveInput,
): Promise<SaveProductResult> {
  const vendorId = input.vendorId;
  const name = input.name.trim();
  const slug = input.slug.trim().toLowerCase();

  if (!vendorId) throw new Error("Select a vendor before saving a product.");
  if (!input.storefrontId) throw new Error("Select an accessible Storefront before saving a product.");
  if (!name) throw new Error("Enter a product name.");
  if (!isValidSlug(slug)) {
    throw new Error(
      "Product slug must use lowercase letters, numbers, and hyphens only.",
    );
  }

  const isEdit = Boolean(input.productId);
  const productId = input.productId ?? null;
  const isPublished = input.status === "published";
  const description = input.description.trim();
  const shortDescription = input.shortDescription.trim();

  if (shortDescription.length > 300) {
    throw new Error("Short description must be 300 characters or fewer.");
  }
  if (name.length > 180) {
    throw new Error("Product name must be 180 characters or fewer.");
  }
  if (description.length > 10000) {
    throw new Error("Description must be 10,000 characters or fewer.");
  }

  if (!isEdit) {
    let createdId: string | null = null;

    try {
      let resolvedOptions: ResolvedOption[] = [];
      let desiredVariants: DesiredVariant[] = [];

      if (input.productType === "simple" || input.productType === "digital") {
        if (!input.defaultVariant) {
          throw new Error("Enter a price for this product.");
        }
        validateVariantFields(input.defaultVariant, isPublished, "Product");
      } else {
        if (!input.options || input.options.length === 0) {
          throw new Error("Add at least one option for a variable product.");
        }
        resolvedOptions = await resolveOptions(
          supabase,
          vendorId,
          input.storefrontId,
          input.options,
        );
        desiredVariants = buildDesiredVariants(
          resolvedOptions,
          input.variants,
          isPublished,
        );
      }

      createdId = await insertProductRow(supabase, input);

      if (input.productType === "variable") {
        await syncVariableProduct({
          supabase,
          vendorId,
          storefrontId: input.storefrontId,
          productId: createdId,
          resolvedOptions,
          desiredVariants,
          existingDetail: null,
          structural: true,
        });
      } else if (input.defaultVariant) {
        await syncDefaultVariant(
          supabase,
          vendorId,
          input.storefrontId,
          createdId,
          input.defaultVariant,
        );
      }

      await syncProductTags(supabase, vendorId, input.storefrontId, createdId, input.tagIds);

      if (input.status !== "draft") {
        await setProductStatusRow(supabase, vendorId, input.storefrontId, createdId, input.status);
      }

      return { productId: createdId, status: input.status };
    } catch (error) {
      const message = describeCatalogError(
        error,
        "We couldn't save this product. Please try again.",
      );
      if (createdId) {
        throw new Error(
          `The product was saved as a draft, but it could not be completed: ${message} Check the Draft filter to finish editing it.`,
        );
      }
      throw new Error(message);
    }
  }

  if (!productId) throw new Error("Select a product to edit.");

  let leftAsDraft = false;

  try {
    const existing = await fetchProductDetail(supabase, vendorId, input.storefrontId, productId);
    if (!existing) {
      throw new Error(
        "The product was not found or you do not have permission to edit it.",
      );
    }
    if (existing.productType !== input.productType) {
      throw new Error(
        "Product type can't be changed after a product is created.",
      );
    }

    let resolvedOptions: ResolvedOption[] = [];
    let desiredVariants: DesiredVariant[] = [];
    let optionsDiffer = false;

    if (input.productType === "simple" || input.productType === "digital") {
      if (!input.defaultVariant) {
        throw new Error("Enter a price for this product.");
      }
      validateVariantFields(input.defaultVariant, isPublished, "Product");
    } else {
      if (!input.options || input.options.length === 0) {
        throw new Error("Add at least one option for a variable product.");
      }
      resolvedOptions = await resolveOptions(
        supabase,
        vendorId,
        input.storefrontId,
        input.options,
      );
      desiredVariants = buildDesiredVariants(
        resolvedOptions,
        input.variants,
        isPublished,
      );
      optionsDiffer = optionsChanged(existing.options, resolvedOptions);
    }

    if (input.productType === "variable" && optionsDiffer) {
      if (existing.status === "published" && isPublished) {
        throw new Error(
          "This product is published. Set its status to Draft before changing options or variation combinations.",
        );
      }

      const stagingStatus: ProductStatus = isPublished ? "draft" : input.status;
      if (isPublished) leftAsDraft = true;

      await updateProductCore(supabase, input, productId, stagingStatus);
      await syncVariableProduct({
        supabase,
        vendorId,
        storefrontId: input.storefrontId,
        productId,
        resolvedOptions,
        desiredVariants,
        existingDetail: existing,
        structural: true,
      });
      await syncProductTags(supabase, vendorId, input.storefrontId, productId, input.tagIds);

      if (isPublished) {
        await setProductStatusRow(supabase, vendorId, input.storefrontId, productId, "published");
        leftAsDraft = false;
      }
    } else if (isPublished) {
      if (input.productType === "variable") {
        await syncVariableProduct({
          supabase,
          vendorId,
          storefrontId: input.storefrontId,
          productId,
          resolvedOptions,
          desiredVariants,
          existingDetail: existing,
          structural: false,
        });
      } else if (input.defaultVariant) {
        await syncDefaultVariant(
          supabase,
          vendorId,
          input.storefrontId,
          productId,
          input.defaultVariant,
        );
      }

      await syncProductTags(supabase, vendorId, input.storefrontId, productId, input.tagIds);
      await updateProductCore(supabase, input, productId, "published");
    } else {
      await updateProductCore(supabase, input, productId, input.status);

      if (input.productType === "variable") {
        await syncVariableProduct({
          supabase,
          vendorId,
        storefrontId: input.storefrontId,
          productId,
          resolvedOptions,
          desiredVariants,
          existingDetail: existing,
          structural: false,
        });
      } else if (input.defaultVariant) {
        await syncDefaultVariant(
          supabase,
          vendorId,
          input.storefrontId,
          productId,
          input.defaultVariant,
        );
      }

      await syncProductTags(supabase, vendorId, input.storefrontId, productId, input.tagIds);
    }

    return { productId, status: input.status };
  } catch (error) {
    const message = describeCatalogError(
      error,
      "We couldn't update this product. Please try again.",
    );
    if (leftAsDraft) {
      throw new Error(
        `${message} The product was left as a draft; review its options and save again.`,
      );
    }
    throw new Error(message);
  }
}

export async function setProductArchived(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  productId: string,
  archived: boolean,
): Promise<void> {
  const status: ProductStatus = archived ? "archived" : "draft";
  await setProductStatusRow(supabase, vendorId, storefrontId, productId, status);
}
