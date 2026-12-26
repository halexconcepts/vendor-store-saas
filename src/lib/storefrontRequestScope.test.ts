import assert from "node:assert/strict";
import test from "node:test";
import { isCurrentStorefrontRequest } from "./storefrontRequestScope.ts";

test("rejects a response after the selected Storefront changes", () => {
  assert.equal(isCurrentStorefrontRequest(
    { vendorId: "vendor-a", storefrontId: "store-a" },
    { vendorId: "vendor-a", storefrontId: "store-b" },
    1,
    1,
  ), false);
});

test("rejects an earlier overlapping reload for the same Storefront", () => {
  assert.equal(isCurrentStorefrontRequest(
    { vendorId: "vendor-a", storefrontId: "store-a" },
    { vendorId: "vendor-a", storefrontId: "store-a" },
    1,
    2,
  ), false);
});

test("accepts only the latest response for the current Vendor and Storefront", () => {
  assert.equal(isCurrentStorefrontRequest(
    { vendorId: "vendor-a", storefrontId: "store-a" },
    { vendorId: "vendor-a", storefrontId: "store-a" },
    3,
    3,
  ), true);
});
