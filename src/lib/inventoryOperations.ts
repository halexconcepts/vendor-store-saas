import type { SupabaseClient } from "@supabase/supabase-js";
import {
  DEFAULT_LOW_STOCK_THRESHOLD,
  describeInventoryError,
  getInventoryStatus,
  summarizeInventory,
  type InventoryAdjustmentResult,
  type InventoryAdjustmentType,
  type InventoryItem,
  type InventoryMovement,
  type InventoryMovementType,
  type InventoryOverview,
  type InventorySettingsResult,
} from "./inventory.ts";
import type { ProductStatus, ProductType } from "./catalog.ts";

type UnknownRecord = Record<string, unknown>;

const INVENTORY_ITEM_SELECT = `
  id,
  vendor_id,
  storefront_id,
  variant_id,
  track_inventory,
  quantity_on_hand,
  quantity_reserved,
  low_stock_threshold,
  created_at,
  updated_at,
  product_variants!inventory_items_vendor_id_variant_id_fkey (
    id,
    storefront_id,
    product_id,
    name,
    sku,
    variant_key,
    is_default,
    is_active,
    deleted_at,
    products!product_variants_vendor_id_product_id_fkey (
      id,
      storefront_id,
      name,
      slug,
      product_type,
      status
    )
  )
`;

const INVENTORY_MOVEMENT_SELECT = `
  id,
  vendor_id,
  storefront_id,
  variant_id,
  order_id,
  order_item_id,
  movement_type,
  on_hand_delta,
  reserved_delta,
  on_hand_after,
  reserved_after,
  idempotency_key,
  reason,
  note,
  actor_type,
  actor_user_id,
  created_at
`;

const MOVEMENT_TYPES: InventoryMovementType[] = [
  "opening_stock",
  "restock",
  "manual_adjustment",
  "reservation",
  "reservation_release",
  "sale_deduction",
  "cancellation_restore",
  "return_restore",
];

const PRODUCT_TYPES: ProductType[] = ["simple", "variable", "digital"];
const PRODUCT_STATUSES: ProductStatus[] = [
  "draft",
  "published",
  "archived",
];

function asRecord(value: unknown): UnknownRecord | null {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as UnknownRecord)
    : null;
}

function asArray(value: unknown): unknown[] {
  return Array.isArray(value) ? value : [];
}

function firstRecord(value: unknown): UnknownRecord | null {
  if (Array.isArray(value)) return asRecord(value[0] ?? null);
  return asRecord(value);
}

function stringOrNull(value: unknown): string | null {
  return typeof value === "string" && value.trim() !== "" ? value : null;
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

function normalizeProductType(value: unknown): ProductType {
  return PRODUCT_TYPES.includes(value as ProductType)
    ? (value as ProductType)
    : "simple";
}

function normalizeProductStatus(value: unknown): ProductStatus {
  return PRODUCT_STATUSES.includes(value as ProductStatus)
    ? (value as ProductStatus)
    : "draft";
}

function normalizeMovementType(value: unknown): InventoryMovementType {
  return MOVEMENT_TYPES.includes(value as InventoryMovementType)
    ? (value as InventoryMovementType)
    : "manual_adjustment";
}

function normalizeInventoryItem(
  row: UnknownRecord,
  defaultLowStockThreshold: number,
): InventoryItem | null {
  const variant = firstRecord(row.product_variants);
  const product = firstRecord(variant?.products);
  const id = stringOrNull(row.id);
  const variantId = stringOrNull(row.variant_id) ?? stringOrNull(variant?.id);
  const productId = stringOrNull(product?.id) ?? stringOrNull(variant?.product_id);

  if (!id || !variantId || !productId || !product) return null;

  const vendorId = stringOrNull(row.vendor_id);
  const storefrontId = stringOrNull(row.storefront_id);
  if (!vendorId || !storefrontId) return null;
  if (
    stringOrNull(variant?.storefront_id) !== storefrontId ||
    stringOrNull(product?.storefront_id) !== storefrontId
  ) {
    return null;
  }

  const variantDeletedAt = stringOrNull(variant?.deleted_at);
  const isDefault = booleanValue(variant?.is_default);
  const variantName = stringOrNull(variant?.name);
  const trackInventory = booleanValue(row.track_inventory, true);
  const quantityOnHand = Math.max(0, Math.trunc(numberValue(row.quantity_on_hand)));
  const quantityReserved = Math.max(
    0,
    Math.min(quantityOnHand, Math.trunc(numberValue(row.quantity_reserved))),
  );
  const quantityAvailable = quantityOnHand - quantityReserved;
  const rawThreshold = numberOrNull(row.low_stock_threshold);
  const lowStockThreshold =
    rawThreshold !== null && rawThreshold >= 0
      ? Math.trunc(rawThreshold)
      : null;
  const effectiveLowStockThreshold =
    lowStockThreshold ?? defaultLowStockThreshold;
  const variantKey =
    stringValue(variant?.variant_key) ||
    (isDefault ? "__default__" : "variation");

  return {
    id,
    vendorId,
    storefrontId,
    variantId,
    productId,
    productName: stringValue(product.name, "Untitled product"),
    productSlug: stringValue(product.slug),
    productType: normalizeProductType(product.product_type),
    productStatus: normalizeProductStatus(product.status),
    variantName,
    variantKey,
    sku: stringOrNull(variant?.sku),
    isDefault,
    isVariantActive: booleanValue(variant?.is_active, true),
    variantDeletedAt,
    trackInventory,
    quantityOnHand,
    quantityReserved,
    quantityAvailable,
    lowStockThreshold,
    effectiveLowStockThreshold,
    status: getInventoryStatus(
      trackInventory,
      quantityOnHand,
      quantityReserved,
      lowStockThreshold,
      defaultLowStockThreshold,
    ),
    updatedAt: stringValue(row.updated_at),
  };
}

function normalizeMovement(row: UnknownRecord): InventoryMovement | null {
  const id = stringOrNull(row.id);
  const vendorId = stringOrNull(row.vendor_id);
  const storefrontId = stringOrNull(row.storefront_id);
  const variantId = stringOrNull(row.variant_id);
  if (!id || !vendorId || !storefrontId || !variantId) return null;

  return {
    id,
    vendorId,
    storefrontId,
    variantId,
    orderId: stringOrNull(row.order_id),
    orderItemId: stringOrNull(row.order_item_id),
    movementType: normalizeMovementType(row.movement_type),
    onHandDelta: Math.trunc(numberValue(row.on_hand_delta)),
    reservedDelta: Math.trunc(numberValue(row.reserved_delta)),
    onHandAfter: Math.max(0, Math.trunc(numberValue(row.on_hand_after))),
    reservedAfter: Math.max(0, Math.trunc(numberValue(row.reserved_after))),
    idempotencyKey: stringOrNull(row.idempotency_key),
    reason: stringOrNull(row.reason),
    note: stringOrNull(row.note),
    actorType:
      row.actor_type === "vendor" ||
      row.actor_type === "gateway" ||
      row.actor_type === "system"
        ? row.actor_type
        : "system",
    actorUserId: stringOrNull(row.actor_user_id),
    createdAt: stringValue(row.created_at),
  };
}

function requireInventoryScope(
  vendorId: string,
  storefrontId: string,
  action: string,
): { vendorId: string; storefrontId: string } {
  const vendor = stringOrNull(vendorId);
  const storefront = stringOrNull(storefrontId);
  if (!vendor || !storefront) {
    throw new Error(`Select a Storefront to ${action}.`);
  }
  return { vendorId: vendor, storefrontId: storefront };
}

async function fetchAllInventoryRows(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
): Promise<UnknownRecord[]> {
  const pageSize = 1000;
  const rows: UnknownRecord[] = [];
  let from = 0;

  while (true) {
    const result = await supabase
      .from("inventory_items")
      .select(INVENTORY_ITEM_SELECT)
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .order("variant_id", { ascending: true })
      .range(from, from + pageSize - 1);

    if (result.error) {
      throw new Error(
        describeInventoryError(
          result.error,
          "We couldn't load your inventory. Please try again.",
        ),
      );
    }

    const batch = asArray(result.data)
      .map((entry) => asRecord(entry))
      .filter((entry): entry is UnknownRecord => Boolean(entry));
    rows.push(...batch);

    if (batch.length < pageSize) break;
    from += pageSize;
  }

  return rows;
}

function readDefaultThreshold(value: UnknownRecord | null): number | null {
  const rawThreshold = numberOrNull(value?.default_low_stock_threshold);
  return rawThreshold !== null && rawThreshold >= 0
    ? Math.trunc(rawThreshold)
    : null;
}

export async function fetchInventoryOverview(
  supabase: SupabaseClient,
  vendorIdInput: string,
  storefrontIdInput: string,
): Promise<InventoryOverview> {
  const { vendorId, storefrontId } = requireInventoryScope(
    vendorIdInput,
    storefrontIdInput,
    "load inventory",
  );

  const [storefrontSettingsResult, vendorSettingsResult, rows] =
    await Promise.all([
      supabase
        .from("storefront_settings")
        .select("default_low_stock_threshold")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .maybeSingle(),
      supabase
        .from("vendor_settings")
        .select("default_low_stock_threshold")
        .eq("vendor_id", vendorId)
        .maybeSingle(),
      fetchAllInventoryRows(supabase, vendorId, storefrontId),
    ]);

  if (storefrontSettingsResult.error) {
    throw new Error(
      describeInventoryError(
        storefrontSettingsResult.error,
        "We couldn't load your inventory settings.",
      ),
    );
  }

  const storefrontThreshold = readDefaultThreshold(
    firstRecord(storefrontSettingsResult.data),
  );
  const vendorThreshold = vendorSettingsResult.error
    ? null
    : readDefaultThreshold(firstRecord(vendorSettingsResult.data));
  const defaultLowStockThreshold =
    storefrontThreshold ?? vendorThreshold ?? DEFAULT_LOW_STOCK_THRESHOLD;

  const items = rows
    .map((row) => normalizeInventoryItem(row, defaultLowStockThreshold))
    .filter((item): item is InventoryItem => Boolean(item))
    .sort((a, b) => {
      const productOrder = a.productName.localeCompare(b.productName);
      if (productOrder !== 0) return productOrder;
      const variantOrder = (a.variantName ?? a.variantKey).localeCompare(
        b.variantName ?? b.variantKey,
      );
      if (variantOrder !== 0) return variantOrder;
      return (a.sku ?? "").localeCompare(b.sku ?? "");
    });

  if (
    items.some(
      (item) =>
        item.vendorId !== vendorId || item.storefrontId !== storefrontId,
    )
  ) {
    throw new Error(
      "Inventory data did not match the selected Storefront. Refresh and try again.",
    );
  }

  return {
    items,
    summary: summarizeInventory(items),
    defaultLowStockThreshold,
  };
}

export async function fetchInventoryMovements(
  supabase: SupabaseClient,
  params: {
    vendorId: string;
    storefrontId: string;
    variantId?: string;
    page?: number;
    pageSize?: number;
  },
): Promise<{ movements: InventoryMovement[]; count: number }> {
  const { vendorId, storefrontId } = requireInventoryScope(
    params.vendorId,
    params.storefrontId,
    "load inventory history",
  );
  const page = Math.max(0, Math.trunc(params.page ?? 0));
  const pageSize = Math.min(
    100,
    Math.max(1, Math.trunc(params.pageSize ?? 10)),
  );
  const start = page * pageSize;
  const end = start + pageSize - 1;

  let query = supabase
    .from("inventory_movements")
    .select(INVENTORY_MOVEMENT_SELECT, { count: "exact" })
    .eq("vendor_id", vendorId)
    .eq("storefront_id", storefrontId);

  if (params.variantId) {
    query = query.eq("variant_id", params.variantId);
  }

  const result = await query
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .range(start, end);

  if (result.error) {
    throw new Error(
      describeInventoryError(
        result.error,
        "We couldn't load inventory history. Please try again.",
      ),
    );
  }

  const movements = asArray(result.data)
    .map((entry) => asRecord(entry))
    .filter((entry): entry is UnknownRecord => Boolean(entry))
    .map((entry) => normalizeMovement(entry))
    .filter((movement): movement is InventoryMovement => Boolean(movement));

  if (
    movements.some(
      (movement) =>
        movement.vendorId !== vendorId ||
        movement.storefrontId !== storefrontId,
    )
  ) {
    throw new Error(
      "Inventory history did not match the selected Storefront. Refresh and try again.",
    );
  }

  return {
    movements,
    count: typeof result.count === "number" ? result.count : 0,
  };
}

function normalizeAdjustmentResult(
  value: unknown,
  expected: {
    vendorId: string;
    storefrontId: string;
    variantId: string;
    onHandDelta: number;
    movementType: InventoryAdjustmentType;
  },
): InventoryAdjustmentResult {
  const row = firstRecord(value);
  const movementId = stringOrNull(row?.movement_id);
  const vendorId = stringOrNull(row?.vendor_id);
  const storefrontId = stringOrNull(row?.storefront_id);
  const variantId = stringOrNull(row?.variant_id);

  if (
    !row ||
    !movementId ||
    vendorId !== expected.vendorId ||
    storefrontId !== expected.storefrontId ||
    variantId !== expected.variantId
  ) {
    throw new Error(
      "We couldn't confirm the stock adjustment for the selected Storefront. Refresh and check the current stock.",
    );
  }

  const quantityOnHand = Math.max(
    0,
    Math.trunc(numberValue(row.quantity_on_hand)),
  );
  const quantityReserved = Math.max(
    0,
    Math.min(quantityOnHand, Math.trunc(numberValue(row.quantity_reserved))),
  );
  const movementType: InventoryAdjustmentType =
    row.movement_type === "restock" || row.movement_type === "manual_adjustment"
      ? row.movement_type
      : expected.movementType;

  return {
    movementId,
    vendorId,
    storefrontId,
    variantId,
    quantityOnHand,
    quantityReserved,
    quantityAvailable: quantityOnHand - quantityReserved,
    movementType,
    onHandDelta: Math.trunc(
      numberValue(row.on_hand_delta, expected.onHandDelta),
    ),
    reason: stringOrNull(row.reason),
    note: stringOrNull(row.note),
    createdAt: stringValue(row.created_at),
  };
}

export async function adjustInventory(
  supabase: SupabaseClient,
  input: {
    vendorId: string;
    storefrontId: string;
    variantId: string;
    onHandDelta: number;
    movementType: InventoryAdjustmentType;
    reason?: string | null;
    note?: string | null;
  },
): Promise<InventoryAdjustmentResult> {
  const { vendorId, storefrontId } = requireInventoryScope(
    input.vendorId,
    input.storefrontId,
    "adjust stock",
  );
  const variantId = stringOrNull(input.variantId);
  if (!variantId) {
    throw new Error("Choose a variation to adjust.");
  }

  const { data, error } = await supabase.rpc("adjust_inventory", {
    p_storefront_id: storefrontId,
    p_variant_id: variantId,
    p_on_hand_delta: input.onHandDelta,
    p_movement_type: input.movementType,
    p_reason: input.reason?.trim() || null,
    p_note: input.note?.trim() || null,
  });

  if (error) {
    throw new Error(
      describeInventoryError(
        error,
        "We couldn't adjust stock. Please try again.",
      ),
    );
  }

  return normalizeAdjustmentResult(data, {
    vendorId,
    storefrontId,
    variantId,
    onHandDelta: input.onHandDelta,
    movementType: input.movementType,
  });
}

export async function updateInventorySettings(
  supabase: SupabaseClient,
  input: {
    vendorId: string;
    storefrontId: string;
    variantId: string;
    trackInventory: boolean;
    lowStockThreshold: number | null;
  },
): Promise<InventorySettingsResult> {
  const { vendorId, storefrontId } = requireInventoryScope(
    input.vendorId,
    input.storefrontId,
    "update stock settings",
  );
  const variantId = stringOrNull(input.variantId);
  if (!variantId) {
    throw new Error("Choose a variation to update.");
  }

  const { data, error } = await supabase.rpc("update_inventory_settings", {
    p_storefront_id: storefrontId,
    p_variant_id: variantId,
    p_track_inventory: input.trackInventory,
    p_low_stock_threshold: input.lowStockThreshold,
  });

  if (error) {
    throw new Error(
      describeInventoryError(
        error,
        "We couldn't update inventory settings. Please try again.",
      ),
    );
  }

  const row = firstRecord(data);
  const resultVendorId = stringOrNull(row?.vendor_id);
  const resultStorefrontId = stringOrNull(row?.storefront_id);
  const resultVariantId = stringOrNull(row?.variant_id);
  if (
    !row ||
    resultVendorId !== vendorId ||
    resultStorefrontId !== storefrontId ||
    resultVariantId !== variantId
  ) {
    throw new Error(
      "We couldn't confirm the inventory settings change for the selected Storefront. Refresh and try again.",
    );
  }

  const quantityOnHand = Math.max(
    0,
    Math.trunc(numberValue(row.quantity_on_hand)),
  );
  const quantityReserved = Math.max(
    0,
    Math.min(quantityOnHand, Math.trunc(numberValue(row.quantity_reserved))),
  );
  const rawThreshold = numberOrNull(row.low_stock_threshold);

  return {
    vendorId: resultVendorId,
    storefrontId: resultStorefrontId,
    variantId: resultVariantId,
    trackInventory: booleanValue(row.track_inventory, input.trackInventory),
    quantityOnHand,
    quantityReserved,
    quantityAvailable: quantityOnHand - quantityReserved,
    lowStockThreshold:
      rawThreshold !== null && rawThreshold >= 0
        ? Math.trunc(rawThreshold)
        : null,
  };
}

export async function bulkAdjustInventory(
  supabase: SupabaseClient,
  input: {
    vendorId: string;
    storefrontId: string;
    items: Array<{
      variantId: string;
      onHandDelta: number;
      movementType: InventoryAdjustmentType;
      reason?: string | null;
      note?: string | null;
    }>;
  },
): Promise<InventoryAdjustmentResult[]> {
  const { vendorId, storefrontId } = requireInventoryScope(
    input.vendorId,
    input.storefrontId,
    "save stock adjustments",
  );
  const items = input.items ?? [];
  if (items.length === 0) {
    throw new Error("Add at least one stock adjustment.");
  }
  for (const item of items) {
    if (!stringOrNull(item.variantId)) {
      throw new Error("Each stock adjustment requires a variation.");
    }
  }

  const { data, error } = await supabase.rpc("bulk_adjust_inventory", {
    p_storefront_id: storefrontId,
    p_items: items.map((item) => ({
      variant_id: item.variantId,
      on_hand_delta: item.onHandDelta,
      movement_type: item.movementType,
      reason: item.reason?.trim() || null,
      note: item.note?.trim() || null,
    })),
  });

  if (error) {
    throw new Error(
      describeInventoryError(
        error,
        "We couldn't save the stock adjustments. Please try again.",
      ),
    );
  }

  const row = firstRecord(data);
  const entries = asArray(row?.items)
    .map((entry) => asRecord(entry))
    .filter((entry): entry is UnknownRecord => Boolean(entry));

  if (
    !row ||
    numberValue(row.count) !== items.length ||
    entries.length !== items.length
  ) {
    throw new Error(
      "We couldn't confirm all stock adjustments for the selected Storefront. Refresh and check the current stock.",
    );
  }

  return entries.map((entry, index) => {
    const item = items[index];
    return normalizeAdjustmentResult(entry, {
      vendorId,
      storefrontId,
      variantId: item.variantId,
      onHandDelta: item.onHandDelta,
      movementType: item.movementType,
    });
  });
}
