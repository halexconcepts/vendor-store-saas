import assert from "node:assert/strict";
import test from "node:test";
import type { SupabaseClient } from "@supabase/supabase-js";
import { fetchDashboardAnalytics } from "./dashboardAnalytics.ts";

type QueryRecord = { table: string; filters: Record<string, unknown> };

function analyticsClient(options: {
  userId: string;
  orderPermission?: boolean;
  assignedStorefrontId?: string | null;
}) {
  const queries: QueryRecord[] = [];
  const client = {
    auth: { getUser: async () => ({ data: { user: { id: options.userId } }, error: null }) },
    from(table: string) {
      const query: QueryRecord = { table, filters: {} };
      queries.push(query);
      const builder = {
        select() { return builder; },
        eq(column: string, value: unknown) { query.filters[column] = value; return builder; },
        neq(column: string, value: unknown) { query.filters[`neq:${column}`] = value; return builder; },
        gte(column: string, value: unknown) { query.filters[`gte:${column}`] = value; return builder; },
        lt(column: string, value: unknown) { query.filters[`lt:${column}`] = value; return builder; },
        order() { return builder; },
        range() { return builder; },
        maybeSingle() {
          if (table === "vendor_members") {
            return Promise.resolve({ data: options.orderPermission
              ? { role: "staff", status: "active", permissions: { "orders:manage": true } }
              : null, error: null });
          }
          return Promise.resolve({ data: options.assignedStorefrontId
            && query.filters.storefront_id === options.assignedStorefrontId
            ? { status: "active" }
            : null, error: null });
        },
        then(resolve: (value: unknown) => unknown, reject: (reason: unknown) => unknown) {
          let result: unknown = { data: [], error: null, count: 0 };
          if (table === "products") {
            const isRlsVisible = !options.assignedStorefrontId
              || query.filters.storefront_id === options.assignedStorefrontId;
            result = { data: null, error: null, count: isRlsVisible ? 2 : 0 };
          }
          if (table === "orders") {
            result = {
              data: [{
                id: `order-${String(query.filters.storefront_id)}-${String(query.filters.payment_status ?? "placed")}`,
                customer_id: null,
                order_number: "ZUTA-TEST",
                order_status: "completed",
                payment_status: String(query.filters.payment_status ?? "unpaid"),
                total_kobo: 1000,
                amount_paid_kobo: 1000,
                placed_at: "2026-12-01T00:00:00.000Z",
                paid_at: "2026-12-01T00:00:00.000Z",
                customer_name_snapshot: "Test Customer",
                order_items: [],
              }],
              error: null,
            };
          }
          if (table === "vendor_members") {
            result = {
              data: options.orderPermission ? { role: "staff", status: "active", permissions: { "orders:manage": true } } : null,
              error: null,
            };
          }
          return Promise.resolve(result).then(resolve, reject);
        },
      };
      return builder;
    },
  };
  return { client: client as unknown as SupabaseClient, queries };
}

const range = { from: "2026-12-01", to: "2026-12-31" };

test("owner analytics scope product and paid/unpaid Order queries to the selected Storefront", async () => {
  const { client, queries } = analyticsClient({ userId: "owner-a" });
  const result = await fetchDashboardAnalytics(client, {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
    ownerUserId: "owner-a",
    range,
  });

  assert.equal(result.canViewOrders, true);
  assert.equal(result.productCount, 2);
  assert.equal(result.placedOrders.length, 1);
  assert.equal(result.paidOrders.length, 1);
  assert.ok(queries.some((query) => query.table === "products"
    && query.filters.vendor_id === "vendor-a" && query.filters.storefront_id === "store-a2"));
  const orderQueries = queries.filter((query) => query.table === "orders");
  assert.equal(orderQueries.length, 2);
  assert.ok(orderQueries.every((query) =>
    query.filters.vendor_id === "vendor-a" && query.filters.storefront_id === "store-a2"));
});

test("same-Vendor staff can view analytics only for an assigned Storefront", async () => {
  const allowed = analyticsClient({
    userId: "staff-a",
    orderPermission: true,
    assignedStorefrontId: "store-a2",
  });
  const allowedResult = await fetchDashboardAnalytics(allowed.client, {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
    ownerUserId: "owner-a",
    range,
  });
  assert.equal(allowedResult.canViewOrders, true);
  assert.ok(allowed.queries.some((query) => query.table === "storefront_members"
    && query.filters.storefront_id === "store-a2"));

  const denied = analyticsClient({
    userId: "staff-a",
    orderPermission: true,
    assignedStorefrontId: "store-a1",
  });
  const deniedResult = await fetchDashboardAnalytics(denied.client, {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
    ownerUserId: "owner-a",
    range,
  });
  assert.equal(deniedResult.canViewOrders, false);
  assert.equal(deniedResult.productCount, 0);
  assert.deepEqual(deniedResult.placedOrders, []);
  assert.deepEqual(deniedResult.paidOrders, []);
  assert.equal(denied.queries.some((query) => query.table === "orders"), false);
  assert.ok(denied.queries.some((query) => query.table === "storefront_members"
    && query.filters.storefront_id === "store-a2"));
});

test("analytics reject a missing Storefront context before querying", async () => {
  const { client, queries } = analyticsClient({ userId: "owner-a" });
  await assert.rejects(
    fetchDashboardAnalytics(client, {
      vendorId: "vendor-a",
      storefrontId: "",
      ownerUserId: "owner-a",
      range,
    }),
    /Select an available Storefront/,
  );
  assert.equal(queries.length, 0);
});
