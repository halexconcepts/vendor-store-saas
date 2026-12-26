import type { ProductStatus, ProductType } from "./catalog";

export type InventoryStatus =
  | "in_stock"
  | "low_stock"
  | "out_of_stock"
  | "not_tracked";

export type InventoryStatusFilter = "all" | InventoryStatus;

export type InventoryMovementType =
  | "opening_stock"
  | "restock"
  | "manual_adjustment"
  | "reservation"
  | "reservation_release"
  | "sale_deduction"
  | "cancellation_restore"
  | "return_restore";

export type InventoryAdjustmentType = "restock" | "manual_adjustment";

export type InventoryItem = {
  id: string;
  vendorId: string;
  storefrontId: string;
  variantId: string;
  productId: string;
  productName: string;
  productSlug: string;
  productType: ProductType;
  productStatus: ProductStatus;
  variantName: string | null;
  variantKey: string;
  sku: string | null;
  isDefault: boolean;
  isVariantActive: boolean;
  variantDeletedAt: string | null;
  trackInventory: boolean;
  quantityOnHand: number;
  quantityReserved: number;
  quantityAvailable: number;
  lowStockThreshold: number | null;
  effectiveLowStockThreshold: number;
  status: InventoryStatus;
  updatedAt: string;
};

export type InventoryMovement = {
  id: string;
  vendorId: string;
  storefrontId: string;
  variantId: string;
  orderId: string | null;
  orderItemId: string | null;
  movementType: InventoryMovementType;
  onHandDelta: number;
  reservedDelta: number;
  onHandAfter: number;
  reservedAfter: number;
  idempotencyKey: string | null;
  reason: string | null;
  note: string | null;
  actorType: "vendor" | "system" | "gateway";
  actorUserId: string | null;
  createdAt: string;
};

export type InventorySummary = {
  totalItems: number;
  trackedItems: number;
  notTrackedItems: number;
  totalOnHand: number;
  totalReserved: number;
  totalAvailable: number;
  inStockCount: number;
  lowStockCount: number;
  outOfStockCount: number;
};

export type InventoryOverview = {
  items: InventoryItem[];
  summary: InventorySummary;
  defaultLowStockThreshold: number;
};

export type InventoryAdjustmentResult = {
  movementId: string;
  vendorId: string;
  storefrontId: string;
  variantId: string;
  quantityOnHand: number;
  quantityReserved: number;
  quantityAvailable: number;
  movementType: InventoryAdjustmentType;
  onHandDelta: number;
  reason: string | null;
  note: string | null;
  createdAt: string;
};

export type InventorySettingsResult = {
  vendorId: string;
  storefrontId: string;
  variantId: string;
  trackInventory: boolean;
  quantityOnHand: number;
  quantityReserved: number;
  quantityAvailable: number;
  lowStockThreshold: number | null;
};

export const INVENTORY_STATUS_LABELS: Record<InventoryStatus, string> = {
  in_stock: "In stock",
  low_stock: "Low stock",
  out_of_stock: "Out of stock",
  not_tracked: "Not tracked",
};

export const INVENTORY_MOVEMENT_TYPE_LABELS: Record<
  InventoryMovementType,
  string
> = {
  opening_stock: "Opening stock",
  restock: "Restock",
  manual_adjustment: "Manual adjustment",
  reservation: "Order reservation",
  reservation_release: "Reservation released",
  sale_deduction: "Sale deduction",
  cancellation_restore: "Cancellation restore",
  return_restore: "Return restore",
};

export const STOCK_REASON_OPTIONS = [
  { value: "supplier_restock", label: "Supplier restock" },
  { value: "stock_count", label: "Stock count correction" },
  { value: "damaged_or_lost", label: "Damaged or lost" },
  { value: "customer_return", label: "Customer return" },
  { value: "other", label: "Other" },
] as const;

export const DEFAULT_LOW_STOCK_THRESHOLD = 5;
export const MAX_STOCK_QUANTITY = 1_000_000_000;
export const MAX_LOW_STOCK_THRESHOLD = 1_000_000;

export const EMPTY_INVENTORY_SUMMARY: InventorySummary = {
  totalItems: 0,
  trackedItems: 0,
  notTrackedItems: 0,
  totalOnHand: 0,
  totalReserved: 0,
  totalAvailable: 0,
  inStockCount: 0,
  lowStockCount: 0,
  outOfStockCount: 0,
};

export function getInventoryStatus(
  trackInventory: boolean,
  quantityOnHand: number,
  quantityReserved: number,
  lowStockThreshold: number | null,
  defaultLowStockThreshold: number,
): InventoryStatus {
  if (!trackInventory) return "not_tracked";

  const available = quantityOnHand - quantityReserved;
  if (available <= 0) return "out_of_stock";

  const threshold = lowStockThreshold ?? defaultLowStockThreshold;
  if (available <= threshold) return "low_stock";

  return "in_stock";
}

export function summarizeInventory(
  items: InventoryItem[],
): InventorySummary {
  const summary: InventorySummary = { ...EMPTY_INVENTORY_SUMMARY };

  for (const item of items) {
    if (item.variantDeletedAt) continue;

    summary.totalItems += 1;

    if (!item.trackInventory) {
      summary.notTrackedItems += 1;
      continue;
    }

    summary.trackedItems += 1;
    summary.totalOnHand += item.quantityOnHand;
    summary.totalReserved += item.quantityReserved;
    summary.totalAvailable += item.quantityAvailable;

    if (item.status === "in_stock") summary.inStockCount += 1;
    if (item.status === "low_stock") summary.lowStockCount += 1;
    if (item.status === "out_of_stock") summary.outOfStockCount += 1;
  }

  return summary;
}

export function getInventoryVariantLabel(item: InventoryItem): string {
  if (item.variantName?.trim()) return item.variantName.trim();
  if (item.isDefault) return "Default variation";
  return item.variantKey;
}

export function getStockReasonLabel(reason: string | null): string {
  if (!reason) return "No reason provided";
  const option = STOCK_REASON_OPTIONS.find((entry) => entry.value === reason);
  return option?.label ?? reason;
}

export function formatSignedQuantity(value: number): string {
  if (value > 0) return `+${value.toLocaleString("en-NG")}`;
  return value.toLocaleString("en-NG");
}

export function formatInventoryDate(value: string): string {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "Unknown date";
  return new Intl.DateTimeFormat("en-NG", {
    dateStyle: "medium",
    timeStyle: "short",
  }).format(date);
}

export type ParsedStockQuantity =
  | { ok: true; value: number }
  | { ok: false; error: string };

export function parseStockAdjustmentQuantity(
  raw: string,
  adjustmentType: InventoryAdjustmentType,
): ParsedStockQuantity {
  const value = raw.trim().replace(/,/g, "");

  if (!value) {
    return {
      ok: false,
      error:
        adjustmentType === "restock"
          ? "Enter the quantity you are adding."
          : "Enter a stock change such as -2 or +5.",
    };
  }

  if (adjustmentType === "restock") {
    if (!/^\+?\d+$/.test(value)) {
      return {
        ok: false,
        error: "Restock quantity must be a whole number greater than zero.",
      };
    }

    const parsed = Number(value);
    if (
      !Number.isSafeInteger(parsed) ||
      parsed <= 0 ||
      parsed > MAX_STOCK_QUANTITY
    ) {
      return {
        ok: false,
        error: `Restock quantity must be between 1 and ${MAX_STOCK_QUANTITY.toLocaleString("en-NG")}.`,
      };
    }

    return { ok: true, value: parsed };
  }

  if (!/^[+-]?\d+$/.test(value)) {
    return {
      ok: false,
      error: "Stock change must be a whole number such as -2 or +5.",
    };
  }

  const parsed = Number(value);
  if (
    !Number.isSafeInteger(parsed) ||
    parsed === 0 ||
    Math.abs(parsed) > MAX_STOCK_QUANTITY
  ) {
    return {
      ok: false,
      error: `Stock change must be a non-zero whole number within ${MAX_STOCK_QUANTITY.toLocaleString("en-NG")}.`,
    };
  }

  return { ok: true, value: parsed };
}

export type ParsedThreshold =
  | { ok: true; value: number | null }
  | { ok: false; error: string };

export function parseOptionalLowStockThreshold(
  raw: string,
): ParsedThreshold {
  const value = raw.trim().replace(/,/g, "");
  if (!value) return { ok: true, value: null };

  if (!/^\d+$/.test(value)) {
    return {
      ok: false,
      error: "Low-stock threshold must be a whole number or left blank.",
    };
  }

  const parsed = Number(value);
  if (
    !Number.isSafeInteger(parsed) ||
    parsed < 0 ||
    parsed > MAX_LOW_STOCK_THRESHOLD
  ) {
    return {
      ok: false,
      error: `Low-stock threshold must be between 0 and ${MAX_LOW_STOCK_THRESHOLD.toLocaleString("en-NG")}.`,
    };
  }

  return { ok: true, value: parsed };
}

export function validateStockPreview(
  item: InventoryItem,
  delta: number,
): { ok: true; newOnHand: number; newAvailable: number } | { ok: false; error: string } {
  const nextOnHand = item.quantityOnHand + delta;

  if (!Number.isSafeInteger(nextOnHand)) {
    return { ok: false, error: "Stock quantity is too large." };
  }

  if (nextOnHand < 0) {
    return {
      ok: false,
      error: `On-hand stock is ${item.quantityOnHand}. This change would make it negative.`,
    };
  }

  if (nextOnHand < item.quantityReserved) {
    return {
      ok: false,
      error: `${item.quantityReserved.toLocaleString("en-NG")} unit${item.quantityReserved === 1 ? " is" : "s are"} reserved. Stock cannot go below that amount.`,
    };
  }

  if (nextOnHand > 2147483647) {
    return { ok: false, error: "Stock quantity is too large." };
  }

  return {
    ok: true,
    newOnHand: nextOnHand,
    newAvailable: nextOnHand - item.quantityReserved,
  };
}

export function describeInventoryError(
  error: unknown,
  fallback: string,
): string {
  const source =
    error && typeof error === "object"
      ? (error as {
          code?: unknown;
          message?: unknown;
          details?: unknown;
        })
      : {};

  const code = typeof source.code === "string" ? source.code : "";
  const message =
    typeof source.message === "string"
      ? source.message
      : error instanceof Error
        ? error.message
        : "";

  if (code === "23505") {
    return "An inventory record already exists for this variation.";
  }

  if (code === "42501") {
    if (/authentication required/i.test(message)) {
      return "Sign in again to manage inventory.";
    }
    return "You do not have permission to manage inventory for this vendor.";
  }

  if (code === "PGRST116") {
    return "The inventory item was not found or you do not have permission to access it.";
  }

  if (code === "23514") {
    if (/violates check constraint/i.test(message)) {
      return "That stock quantity is invalid. Stock cannot be negative or below the reserved quantity.";
    }
    return message || fallback;
  }

  if (
    ["22023", "22003", "55000", "P0002"].includes(code) ||
    /inventory item|stock|restock|threshold|tracking|permission/i.test(message)
  ) {
    return message || fallback;
  }

  return message || fallback;
}
