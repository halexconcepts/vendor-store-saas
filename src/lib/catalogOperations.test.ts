import assert from "node:assert/strict";
import test from "node:test";
import type { SupabaseClient } from "@supabase/supabase-js";
import { fetchProductDetail, fetchProductsPage, saveProduct } from "./catalogOperations.ts";
import type { ProductSaveInput } from "./catalog.ts";

function createSupabaseQueryStub() {
  const filters: Array<[string, ...unknown[]]> = [];
  const query: Record<string, unknown> = {};
  for (const method of ["select", "eq", "neq", "is", "ilike", "or", "order"]) {
    query[method] = (...args: unknown[]) => {
      filters.push([method, ...args]);
      return query;
    };
  }
  query.range = async (...args: unknown[]) => {
    filters.push(["range", ...args]);
    return { data: [], count: 0, error: null };
  };
  query.maybeSingle = async () => ({ data: null, error: null });
  const client = {
    from(table: string) {
      filters.push(["from", table]);
      return query;
    },
  } as unknown as SupabaseClient;
  return { client, filters };
}

test("dashboard product listing explicitly scopes results to the selected Storefront", async () => {
  const { client, filters } = createSupabaseQueryStub();
  await fetchProductsPage(client, {
    vendorId: "vendor-a",
    storefrontId: "storefront-a",
    status: "active",
    productType: "all",
    categoryId: null,
    search: "",
    page: 0,
    pageSize: 25,
  });
  assert.ok(filters.some(([method, field, value]) => method === "eq" && field === "vendor_id" && value === "vendor-a"));
  assert.ok(filters.some(([method, field, value]) => method === "eq" && field === "storefront_id" && value === "storefront-a"));
});

test("product detail lookup requires both Vendor and Storefront ownership", async () => {
  const { client, filters } = createSupabaseQueryStub();
  await fetchProductDetail(client, "vendor-a", "storefront-a", "product-a");
  assert.ok(filters.some(([method, field, value]) => method === "eq" && field === "vendor_id" && value === "vendor-a"));
  assert.ok(filters.some(([method, field, value]) => method === "eq" && field === "storefront_id" && value === "storefront-a"));
  assert.ok(filters.some(([method, field, value]) => method === "eq" && field === "id" && value === "product-a"));
});

test("product writes reject a missing Storefront before issuing database writes", async () => {
  const { client, filters } = createSupabaseQueryStub();
  const input = {
    vendorId: "vendor-a",
    storefrontId: "",
    name: "Product",
    slug: "product",
    productType: "simple",
  } as ProductSaveInput;
  await assert.rejects(saveProduct(client, input), /Select an accessible Storefront/);
  assert.equal(filters.length, 0);
});
