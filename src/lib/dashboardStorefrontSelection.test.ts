import assert from "node:assert/strict";
import test from "node:test";
import {
  accessibleStorefrontsForVendor,
  readPreferredStorefrontSelection,
  resolveStorefrontSelection,
  storefrontSelectionOptions,
  type StorefrontSelectionVendor,
} from "./dashboardStorefrontSelection.ts";

const vendorA: StorefrontSelectionVendor = {
  id: "vendor-a",
  ownerUserId: "owner-a",
  businessName: "A Business",
  storefronts: [
    { id: "store-a1", vendorId: "vendor-a", vendorName: "A Business", displayName: "A One", slug: "a-one" },
    { id: "store-a2", vendorId: "vendor-a", vendorName: "A Business", displayName: "A Two", slug: "a-two" },
  ],
};

const vendorB: StorefrontSelectionVendor = {
  id: "vendor-b",
  ownerUserId: "owner-b",
  businessName: "B Business",
  storefronts: [
    { id: "store-b1", vendorId: "vendor-b", vendorName: "B Business", displayName: null, slug: "b-one" },
  ],
};

test("parses a persisted Vendor and Storefront pair and ignores malformed values", () => {
  assert.deepEqual(readPreferredStorefrontSelection({ vendor_id: "vendor-a", storefront_id: "store-a2" }), {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
  });
  assert.deepEqual(readPreferredStorefrontSelection({ vendor_id: 3, storefront_id: null }), {
    vendorId: null,
    storefrontId: null,
  });
  assert.deepEqual(readPreferredStorefrontSelection(null), { vendorId: null, storefrontId: null });
});

test("preserves every Storefront for the same Vendor in the switcher options", () => {
  assert.deepEqual(
    storefrontSelectionOptions([vendorA, vendorB]).map(({ id, vendorId, label }) => ({ id, vendorId, label })),
    [
      { id: "store-a1", vendorId: "vendor-a", label: "A One — A Business" },
      { id: "store-a2", vendorId: "vendor-a", label: "A Two — A Business" },
      { id: "store-b1", vendorId: "vendor-b", label: "b-one — B Business" },
    ],
  );
});

test("limits a non-admin member to active Storefront assignments", () => {
  const visible = accessibleStorefrontsForVendor(
    vendorA,
    "staff-a",
    [{ vendorId: "vendor-a", role: "staff", status: "active" }],
    [
      { vendorId: "vendor-a", storefrontId: "store-a2", status: "active" },
      { vendorId: "vendor-a", storefrontId: "store-a1", status: "suspended" },
    ],
  );
  assert.deepEqual(visible.map((storefront) => storefront.id), ["store-a2"]);
});

test("owners and active Vendor admins can select each Storefront", () => {
  assert.deepEqual(
    accessibleStorefrontsForVendor(vendorA, "owner-a", [], []).map((storefront) => storefront.id),
    ["store-a1", "store-a2"],
  );
  assert.deepEqual(
    accessibleStorefrontsForVendor(
      vendorA,
      "admin-a",
      [{ vendorId: "vendor-a", role: "admin", status: "active" }],
      [],
    ).map((storefront) => storefront.id),
    ["store-a1", "store-a2"],
  );
});

test("restores an authorized exact selection and falls back when it is stale or unauthorized", () => {
  assert.deepEqual(resolveStorefrontSelection([vendorA, vendorB], {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
  }), { vendorId: "vendor-a", storefrontId: "store-a2" });
  assert.deepEqual(resolveStorefrontSelection([vendorA, vendorB], {
    vendorId: "vendor-a",
    storefrontId: "store-no-longer-accessible",
  }), { vendorId: "vendor-a", storefrontId: "store-a1" });
  assert.deepEqual(resolveStorefrontSelection([vendorB], {
    vendorId: "vendor-a",
    storefrontId: "store-a2",
  }), { vendorId: "vendor-b", storefrontId: "store-b1" });
  assert.equal(resolveStorefrontSelection([{ ...vendorA, storefronts: [] }], {
    vendorId: "vendor-a",
    storefrontId: "store-a1",
  }), null);
});
