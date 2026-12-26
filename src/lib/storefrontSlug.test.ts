import assert from "node:assert/strict";
import test from "node:test";
import {
  initialStorefrontSlugState,
  slugifyStorefrontName,
  storefrontSlugAfterInput,
  storefrontSlugAfterNameChange,
} from "./storefrontSlug.ts";

test("generates a lowercase slug from a new Storefront name", () => {
  assert.equal(slugifyStorefrontName("My New Storefront"), "my-new-storefront");
});

test("updates an automatically generated slug as the name changes", () => {
  const initial = initialStorefrontSlugState("First Name");
  assert.deepEqual(storefrontSlugAfterNameChange(initial, "Second Name"), {
    slug: "second-name",
    manuallyEdited: false,
  });
});

test("a manually chosen slug is preserved when the name changes", () => {
  const custom = storefrontSlugAfterInput("my-custom-address", "Shop Name");
  assert.deepEqual(storefrontSlugAfterNameChange(custom, "Renamed Shop"), custom);
});

test("clearing a custom slug resumes generation from the Storefront name", () => {
  assert.deepEqual(storefrontSlugAfterInput("", "Current Shop Name"), {
    slug: "current-shop-name",
    manuallyEdited: false,
  });
});

test("an existing saved slug is preserved when editing the Storefront name", () => {
  const existing = initialStorefrontSlugState("Edited Name", "saved-public-address");
  assert.deepEqual(storefrontSlugAfterNameChange(existing, "A New Storefront Name"), {
    slug: "saved-public-address",
    manuallyEdited: true,
  });
});

test("unsupported characters are removed and separators collapse to one hyphen", () => {
  assert.equal(slugifyStorefrontName("  Café___Shop / West!!!  "), "cafe-shop-west");
});

test("leading, trailing, and repeated hyphens are removed", () => {
  assert.equal(slugifyStorefrontName("---A---B---"), "a-b");
});
