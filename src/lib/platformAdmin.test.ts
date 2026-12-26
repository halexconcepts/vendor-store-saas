import assert from "node:assert/strict";
import test from "node:test";
import { canRevokePlatformRole, isTrustedSuperAdmin } from "./platformAdmin.ts";

test("only trusted app_metadata platform role grants Super Admin access", () => {
  assert.equal(isTrustedSuperAdmin({ app_metadata: { platform_role: "super_admin" } }), true);
  assert.equal(isTrustedSuperAdmin({ user_metadata: { platform_role: "super_admin" } }), false);
  assert.equal(isTrustedSuperAdmin({ app_metadata: { role: "super_admin" } }), false);
  assert.equal(isTrustedSuperAdmin({ app_metadata: { platform_role: "vendor_admin" } }), false);
  assert.equal(isTrustedSuperAdmin(null), false);
});

test("a Super Admin cannot revoke their own trusted platform role", () => {
  assert.equal(canRevokePlatformRole("actor", "actor", false), false);
  assert.equal(canRevokePlatformRole("actor", "other", false), true);
  assert.equal(canRevokePlatformRole("actor", "actor", true), true);
});
