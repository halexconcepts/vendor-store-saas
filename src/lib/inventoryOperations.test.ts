import assert from "node:assert/strict";
import test from "node:test";
import type { SupabaseClient } from "@supabase/supabase-js";
import {
  adjustInventory,
  bulkAdjustInventory,
  fetchInventoryMovements,
  fetchInventoryOverview,
  updateInventorySettings,
} from "./inventoryOperations.ts";

type QueryCall = {
  table: string;
  filters: unknown[][];
};

type StubOptions = {
  maybeSingle?: (table: string) => { data: unknown; error: unknown };
  range?: (table: string) => {
    data: unknown;
    count?: number | null;
    error: unknown;
  };
  rpc?: (name: string, args: unknown) => { data: unknown; error: unknown };
};

function createSupabaseStub(options: StubOptions = {}) {
  const fromCalls: QueryCall[] = [];
  const rpcCalls: Array<{ name: string; args: unknown }> = [];

  function makeQuery(table: string) {
    const call: QueryCall = { table, filters: [] };
    fromCalls.push(call);
    const query: Record<string, unknown> = {};
    for (const method of ["select", "eq", "order"]) {
      query[method] = (...args: unknown[]) => {
        call.filters.push([method, ...args]);
        return query;
      };
    }
    query.maybeSingle = async () => {
      call.filters.push(["maybeSingle"]);
      return options.maybeSingle?.(table) ?? { data: null, error: null };
    };
    query.range = async (...args: unknown[]) => {
      call.filters.push(["range", ...args]);
      return (
        options.range?.(table) ?? { data: [], count: 0, error: null }
      );
    };
    return query;
  }

  const client = {
    from(table: string) {
      return makeQuery(table);
    },
    async rpc(name: string, args: unknown) {
      rpcCalls.push({ name, args });
      return options.rpc?.(name, args) ?? { data: null, error: null };
    },
  } as unknown as SupabaseClient;

  return { client, fromCalls, rpcCalls };
}

function hasEq(
  call: QueryCall | undefined,
  field: string,
  value: unknown,
): boolean {
  return Boolean(
    call?.filters.some(
      ([method, filterField, filterValue]) =>
        method === "eq" &&
        filterField === field &&
        filterValue === value,
    ),
  );
}

function makeInventoryItemRow(storefrontId = "storefront-a") {
  return {
    id: "item-a",
    vendor_id: "vendor-a",
    storefront_id: storefrontId,
    variant_id: "variant-a",
    track_inventory: true,
    quantity_on_hand: 10,
    quantity_reserved: 2,
    low_stock_threshold: null,
    created_at: "2026-01-01T00:00:00.000Z",
    updated_at: "2026-01-02T00:00:00.000Z",
    product_variants: {
      id: "variant-a",
      storefront_id: storefrontId,
      product_id: "product-a",
      name: null,
      sku: "SKU-A",
      variant_key: "__default__",
      is_default: true,
      is_active: true,
      deleted_at: null,
      products: {
        id: "product-a",
        storefront_id: storefrontId,
        name: "Product A",
        slug: "product-a",
        product_type: "simple",
        status: "published",
      },
    },
  };
}

function makeMovementRow(storefrontId = "storefront-a") {
  return {
    id: "movement-a",
    vendor_id: "vendor-a",
    storefront_id: storefrontId,
    variant_id: "variant-a",
    order_id: null,
    order_item_id: null,
    movement_type: "restock",
    on_hand_delta: 2,
    reserved_delta: 0,
    on_hand_after: 12,
    reserved_after: 2,
    idempotency_key: null,
    reason: "supplier_restock",
    note: null,
    actor_type: "vendor",
    actor_user_id: "user-a",
    created_at: "2026-01-02T00:00:00.000Z",
  };
}

function makeAdjustmentRow(
  variantId: string,
  storefrontId = "storefront-a",
) {
  return {
    movement_id: `movement-${variantId}`,
    vendor_id: "vendor-a",
    storefront_id: storefrontId,
    variant_id: variantId,
    quantity_on_hand: 12,
    quantity_reserved: 2,
    on_hand_delta: 2,
    movement_type: "restock",
    reason: "supplier_restock",
    note: null,
    created_at: "2026-01-02T00:00:00.000Z",
  };
}

test("inventory overview requires Vendor and Storefront before querying", async () => {
  const stub = createSupabaseStub();
  await assert.rejects(
    fetchInventoryOverview(stub.client, "vendor-a", ""),
    /Select a Storefront to load inventory/,
  );
  assert.equal(stub.fromCalls.length, 0);
});

test("inventory overview scopes settings and items to the selected Storefront", async () => {
  const stub = createSupabaseStub({
    maybeSingle(table) {
      if (table === "storefront_settings") {
        return {
          data: { default_low_stock_threshold: 7 },
          error: null,
        };
      }
      if (table === "vendor_settings") {
        return {
          data: { default_low_stock_threshold: 3 },
          error: null,
        };
      }
      return { data: null, error: null };
    },
    range(table) {
      if (table === "inventory_items") {
        return { data: [makeInventoryItemRow()], count: 1, error: null };
      }
      return { data: [], count: 0, error: null };
    },
  });

  const overview = await fetchInventoryOverview(
    stub.client,
    "vendor-a",
    "storefront-a",
  );

  assert.equal(overview.defaultLowStockThreshold, 7);
  assert.equal(overview.items.length, 1);
  assert.equal(overview.items[0].storefrontId, "storefront-a");
  assert.equal(overview.items[0].quantityAvailable, 8);

  const itemsCall = stub.fromCalls.find(
    (call) => call.table === "inventory_items",
  );
  assert.ok(hasEq(itemsCall, "vendor_id", "vendor-a"));
  assert.ok(hasEq(itemsCall, "storefront_id", "storefront-a"));

  const storefrontSettingsCall = stub.fromCalls.find(
    (call) => call.table === "storefront_settings",
  );
  assert.ok(hasEq(storefrontSettingsCall, "vendor_id", "vendor-a"));
  assert.ok(hasEq(storefrontSettingsCall, "storefront_id", "storefront-a"));
});

test("inventory overview falls back to Vendor settings and then the default threshold", async () => {
  const vendorFallback = createSupabaseStub({
    maybeSingle(table) {
      if (table === "vendor_settings") {
        return {
          data: { default_low_stock_threshold: 4 },
          error: null,
        };
      }
      return { data: null, error: null };
    },
  });
  const fallbackOverview = await fetchInventoryOverview(
    vendorFallback.client,
    "vendor-a",
    "storefront-a",
  );
  assert.equal(fallbackOverview.defaultLowStockThreshold, 4);

  const defaultFallback = createSupabaseStub();
  const defaultOverview = await fetchInventoryOverview(
    defaultFallback.client,
    "vendor-a",
    "storefront-a",
  );
  assert.equal(defaultOverview.defaultLowStockThreshold, 5);
});

test("inventory overview rejects items returned for another Storefront", async () => {
  const stub = createSupabaseStub({
    range(table) {
      if (table === "inventory_items") {
        return {
          data: [makeInventoryItemRow("storefront-b")],
          count: 1,
          error: null,
        };
      }
      return { data: [], count: 0, error: null };
    },
  });

  await assert.rejects(
    fetchInventoryOverview(stub.client, "vendor-a", "storefront-a"),
    /did not match the selected Storefront/,
  );
});

test("inventory movements require a Storefront and scope the query", async () => {
  const missingScope = createSupabaseStub();
  await assert.rejects(
    fetchInventoryMovements(missingScope.client, {
      vendorId: "vendor-a",
      storefrontId: "",
    }),
    /Select a Storefront to load inventory history/,
  );
  assert.equal(missingScope.fromCalls.length, 0);

  const stub = createSupabaseStub({
    range(table) {
      if (table === "inventory_movements") {
        return { data: [makeMovementRow()], count: 1, error: null };
      }
      return { data: [], count: 0, error: null };
    },
  });
  const result = await fetchInventoryMovements(stub.client, {
    vendorId: "vendor-a",
    storefrontId: "storefront-a",
    variantId: "variant-a",
  });

  assert.equal(result.count, 1);
  assert.equal(result.movements.length, 1);
  assert.equal(result.movements[0].storefrontId, "storefront-a");
  const movementsCall = stub.fromCalls.find(
    (call) => call.table === "inventory_movements",
  );
  assert.ok(hasEq(movementsCall, "vendor_id", "vendor-a"));
  assert.ok(hasEq(movementsCall, "storefront_id", "storefront-a"));
  assert.ok(hasEq(movementsCall, "variant_id", "variant-a"));
});

test("inventory movements reject history returned for another Storefront", async () => {
  const stub = createSupabaseStub({
    range(table) {
      if (table === "inventory_movements") {
        return {
          data: [makeMovementRow("storefront-b")],
          count: 1,
          error: null,
        };
      }
      return { data: [], count: 0, error: null };
    },
  });

  await assert.rejects(
    fetchInventoryMovements(stub.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
    }),
    /did not match the selected Storefront/,
  );
});

test("stock adjustment sends explicit Storefront scope to the RPC", async () => {
  const stub = createSupabaseStub({
    rpc(name) {
      assert.equal(name, "adjust_inventory");
      return { data: makeAdjustmentRow("variant-a"), error: null };
    },
  });

  const result = await adjustInventory(stub.client, {
    vendorId: "vendor-a",
    storefrontId: "storefront-a",
    variantId: "variant-a",
    onHandDelta: 2,
    movementType: "restock",
    reason: " supplier_restock ",
    note: "   ",
  });

  assert.equal(stub.rpcCalls.length, 1);
  assert.deepEqual(stub.rpcCalls[0].args, {
    p_storefront_id: "storefront-a",
    p_variant_id: "variant-a",
    p_on_hand_delta: 2,
    p_movement_type: "restock",
    p_reason: "supplier_restock",
    p_note: null,
  });
  assert.equal(result.storefrontId, "storefront-a");
  assert.equal(result.quantityAvailable, 10);
});

test("stock adjustment rejects missing scope and mismatched RPC results", async () => {
  const missingScope = createSupabaseStub();
  await assert.rejects(
    adjustInventory(missingScope.client, {
      vendorId: "vendor-a",
      storefrontId: "",
      variantId: "variant-a",
      onHandDelta: 2,
      movementType: "restock",
    }),
    /Select a Storefront to adjust stock/,
  );
  assert.equal(missingScope.rpcCalls.length, 0);

  const mismatched = createSupabaseStub({
    rpc() {
      return {
        data: makeAdjustmentRow("variant-a", "storefront-b"),
        error: null,
      };
    },
  });
  await assert.rejects(
    adjustInventory(mismatched.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
      variantId: "variant-a",
      onHandDelta: 2,
      movementType: "restock",
    }),
    /couldn't confirm the stock adjustment for the selected Storefront/,
  );
});

test("inventory settings send explicit Storefront scope and validate the response", async () => {
  const stub = createSupabaseStub({
    rpc(name) {
      assert.equal(name, "update_inventory_settings");
      return {
        data: {
          vendor_id: "vendor-a",
          storefront_id: "storefront-a",
          variant_id: "variant-a",
          track_inventory: true,
          quantity_on_hand: 10,
          quantity_reserved: 2,
          low_stock_threshold: 3,
        },
        error: null,
      };
    },
  });

  const result = await updateInventorySettings(stub.client, {
    vendorId: "vendor-a",
    storefrontId: "storefront-a",
    variantId: "variant-a",
    trackInventory: true,
    lowStockThreshold: 3,
  });

  assert.equal(stub.rpcCalls.length, 1);
  assert.deepEqual(stub.rpcCalls[0].args, {
    p_storefront_id: "storefront-a",
    p_variant_id: "variant-a",
    p_track_inventory: true,
    p_low_stock_threshold: 3,
  });
  assert.equal(result.storefrontId, "storefront-a");
  assert.equal(result.lowStockThreshold, 3);
});

test("inventory settings reject missing scope and mismatched RPC results", async () => {
  const missingScope = createSupabaseStub();
  await assert.rejects(
    updateInventorySettings(missingScope.client, {
      vendorId: "vendor-a",
      storefrontId: "",
      variantId: "variant-a",
      trackInventory: true,
      lowStockThreshold: null,
    }),
    /Select a Storefront to update stock settings/,
  );
  assert.equal(missingScope.rpcCalls.length, 0);

  const mismatched = createSupabaseStub({
    rpc() {
      return {
        data: {
          vendor_id: "vendor-a",
          storefront_id: "storefront-b",
          variant_id: "variant-a",
          track_inventory: true,
          quantity_on_hand: 10,
          quantity_reserved: 2,
          low_stock_threshold: null,
        },
        error: null,
      };
    },
  });
  await assert.rejects(
    updateInventorySettings(mismatched.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
      variantId: "variant-a",
      trackInventory: true,
      lowStockThreshold: null,
    }),
    /couldn't confirm the inventory settings change for the selected Storefront/,
  );
});

test("bulk stock adjustments send explicit Storefront scope and return every result", async () => {
  const stub = createSupabaseStub({
    rpc(name) {
      assert.equal(name, "bulk_adjust_inventory");
      return {
        data: {
          count: 2,
          items: [
            makeAdjustmentRow("variant-a"),
            makeAdjustmentRow("variant-b"),
          ],
        },
        error: null,
      };
    },
  });

  const results = await bulkAdjustInventory(stub.client, {
    vendorId: "vendor-a",
    storefrontId: "storefront-a",
    items: [
      {
        variantId: "variant-a",
        onHandDelta: 2,
        movementType: "restock",
        reason: " supplier_restock ",
      },
      {
        variantId: "variant-b",
        onHandDelta: 3,
        movementType: "manual_adjustment",
        note: " stock_count ",
      },
    ],
  });

  assert.equal(stub.rpcCalls.length, 1);
  assert.deepEqual(stub.rpcCalls[0].args, {
    p_storefront_id: "storefront-a",
    p_items: [
      {
        variant_id: "variant-a",
        on_hand_delta: 2,
        movement_type: "restock",
        reason: "supplier_restock",
        note: null,
      },
      {
        variant_id: "variant-b",
        on_hand_delta: 3,
        movement_type: "manual_adjustment",
        reason: null,
        note: "stock_count",
      },
    ],
  });
  assert.equal(results.length, 2);
  assert.equal(results[0].storefrontId, "storefront-a");
  assert.equal(results[1].variantId, "variant-b");
});

test("bulk stock adjustments reject missing scope, empty input, and mismatched results", async () => {
  const missingScope = createSupabaseStub();
  await assert.rejects(
    bulkAdjustInventory(missingScope.client, {
      vendorId: "vendor-a",
      storefrontId: "",
      items: [],
    }),
    /Select a Storefront to save stock adjustments/,
  );
  await assert.rejects(
    bulkAdjustInventory(missingScope.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
      items: [],
    }),
    /Add at least one stock adjustment/,
  );
  assert.equal(missingScope.rpcCalls.length, 0);

  const mismatchedItem = createSupabaseStub({
    rpc() {
      return {
        data: {
          count: 2,
          items: [
            makeAdjustmentRow("variant-a"),
            makeAdjustmentRow("variant-b", "storefront-b"),
          ],
        },
        error: null,
      };
    },
  });
  await assert.rejects(
    bulkAdjustInventory(mismatchedItem.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
      items: [
        {
          variantId: "variant-a",
          onHandDelta: 2,
          movementType: "restock",
        },
        {
          variantId: "variant-b",
          onHandDelta: 3,
          movementType: "restock",
        },
      ],
    }),
    /couldn't confirm the stock adjustment for the selected Storefront/,
  );

  const wrongCount = createSupabaseStub({
    rpc() {
      return {
        data: {
          count: 1,
          items: [
            makeAdjustmentRow("variant-a"),
            makeAdjustmentRow("variant-b"),
          ],
        },
        error: null,
      };
    },
  });
  await assert.rejects(
    bulkAdjustInventory(wrongCount.client, {
      vendorId: "vendor-a",
      storefrontId: "storefront-a",
      items: [
        {
          variantId: "variant-a",
          onHandDelta: 2,
          movementType: "restock",
        },
        {
          variantId: "variant-b",
          onHandDelta: 3,
          movementType: "restock",
        },
      ],
    }),
    /couldn't confirm all stock adjustments for the selected Storefront/,
  );
});
