import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { resolve } from "node:path";
import {
  bootstrapFirstSuperAdmin,
  canRevokePlatformRole,
  hasServiceRoleConfiguration,
  isTrustedSuperAdmin,
} from "./platformAdmin.ts";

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

test("Worker service-role configuration fails closed when missing or blank", () => {
  assert.equal(hasServiceRoleConfiguration(undefined), false);
  assert.equal(hasServiceRoleConfiguration(""), false);
  assert.equal(hasServiceRoleConfiguration("   "), false);
  assert.equal(hasServiceRoleConfiguration("configured-secret-value"), true);
});

test("first-admin bootstrap reserves once, preserves existing app metadata, and verifies Auth role", async () => {
  const targetId = "8e44ac0a-f73d-4a38-9fe1-5f711c35b201";
  const calls: string[] = [];
  const mock = {
    async rpc(name: string) { calls.push(name); return { error: null }; },
    auth: { admin: {
      async getUserById() { return { data: { user: { id: targetId, app_metadata: { provider: "email", providers: ["email"] } } }, error: null }; },
      async updateUserById(_id: string, attributes: { app_metadata: Record<string, unknown> }) {
        assert.equal(attributes.app_metadata.provider, "email");
        assert.equal(attributes.app_metadata.platform_role, "super_admin");
        return { data: { user: { id: targetId, app_metadata: attributes.app_metadata } }, error: null };
      },
    } },
  };
  assert.equal(await bootstrapFirstSuperAdmin(mock, targetId), targetId);
  assert.deepEqual(calls, ["reserve_platform_admin_bootstrap", "complete_platform_admin_bootstrap"]);
});

test("first-admin bootstrap never writes Auth metadata when the one-time reservation is rejected", async () => {
  let authWrites = 0;
  const mock = {
    async rpc() { return { error: { message: "Bootstrap already completed." } }; },
    auth: { admin: {
      async getUserById() { throw new Error("must not read target"); },
      async updateUserById() { authWrites += 1; return { data: { user: null }, error: null }; },
    } },
  };
  await assert.rejects(
    bootstrapFirstSuperAdmin(mock, "8e44ac0a-f73d-4a38-9fe1-5f711c35b201"),
    /Bootstrap already completed/,
  );
  assert.equal(authWrites, 0);
});

test("bootstrap command fails safely when trusted operator configuration is absent", () => {
  const result = spawnSync(process.execPath, ["--experimental-strip-types", resolve("scripts/bootstrap-first-super-admin.mjs")], {
    cwd: process.cwd(),
    env: { PATH: process.env.PATH ?? "" },
    encoding: "utf8",
  });
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Bootstrap stopped: provide SUPABASE_URL/);
  assert.doesNotMatch(result.stdout + result.stderr, /configured-secret-value/);
});
