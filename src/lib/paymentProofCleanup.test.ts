import test from "node:test";
import assert from "node:assert/strict";
import {
  PAYMENT_PROOF_CLEANUP_CONFIRMATION,
  PAYMENT_PROOF_CLEANUP_DEFAULT_LIMIT,
  PAYMENT_PROOF_CLEANUP_DEFAULT_RETENTION_HOURS,
  PAYMENT_PROOF_CLEANUP_MAX_LIMIT,
  cleanupSecretIsConfigured,
  constantTimeSecretEqual,
  isPaymentProofCleanupAuthorized,
  isPaymentProofObjectKey,
  parsePaymentProofCleanupRequest,
  paymentProofCleanupCutoff,
  selectAgedPaymentProofObjects,
} from "./paymentProofCleanup.ts";

const KEY_A = "payment-proofs/11111111-1111-1111-1111-111111111111/22222222-2222-2222-2222-222222222222/33333333-3333-3333-3333-333333333333/44444444-4444-4444-4444-444444444444/55555555-5555-5555-5555-555555555555";
const KEY_B = "payment-proofs/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb/cccccccc-cccc-cccc-cccc-cccccccccccc/dddddddd-dddd-dddd-dddd-dddddddddddd/eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee";
const SECRET = "cleanup-secret-0123456789abcdef-0123456789";

test("cleanup requests default to dry-run with conservative retention", () => {
  assert.deepEqual(parsePaymentProofCleanupRequest(undefined), {
    ok: true,
    options: {
      dryRun: true,
      retentionHours: PAYMENT_PROOF_CLEANUP_DEFAULT_RETENTION_HOURS,
      limit: PAYMENT_PROOF_CLEANUP_DEFAULT_LIMIT,
    },
  });
  assert.deepEqual(parsePaymentProofCleanupRequest({ dryRun: true, retentionHours: 24, limit: 1 }), {
    ok: true,
    options: { dryRun: true, retentionHours: 24, limit: 1 },
  });
  assert.deepEqual(parsePaymentProofCleanupRequest({
    dryRun: false,
    retentionHours: 2160,
    limit: PAYMENT_PROOF_CLEANUP_MAX_LIMIT,
    confirm: PAYMENT_PROOF_CLEANUP_CONFIRMATION,
  }), {
    ok: true,
    options: { dryRun: false, retentionHours: 2160, limit: PAYMENT_PROOF_CLEANUP_MAX_LIMIT },
  });
});

test("cleanup requests reject keys, invalid ranges, and unconfirmed apply", () => {
  assert.equal(parsePaymentProofCleanupRequest({ objectKeys: [KEY_A] }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ keys: [KEY_A], dryRun: true }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ dryRun: "false" }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ retentionHours: 23 }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ retentionHours: 2161 }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ retentionHours: 24.5 }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ limit: 0 }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ limit: 201 }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ limit: "10" }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ dryRun: false }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ dryRun: false, confirm: "yes" }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest({ dryRun: true, confirm: "yes" }).ok, false);
  assert.equal(parsePaymentProofCleanupRequest([]).ok, false);
});

test("cleanup only accepts exact tenant-scoped payment-proof keys", () => {
  assert.equal(isPaymentProofObjectKey(KEY_A), true);
  assert.equal(isPaymentProofObjectKey(KEY_B), true);
  assert.equal(isPaymentProofObjectKey(`${KEY_A}/extra`), false);
  assert.equal(isPaymentProofObjectKey(KEY_A.toUpperCase()), false);
  assert.equal(isPaymentProofObjectKey("../payment-proofs/abc"), false);
  assert.equal(isPaymentProofObjectKey("payment-proofs/not-a-key"), false);
  assert.equal(isPaymentProofObjectKey(`${KEY_A}\n`), false);
  assert.equal(isPaymentProofObjectKey(42), false);
});

test("aged object selection filters invalid, fresh, and future objects while sorting oldest first", () => {
  const now = new Date("2026-12-28T12:00:00.000Z");
  const cutoff = paymentProofCleanupCutoff(now, 24);
  assert.equal(cutoff.toISOString(), "2026-12-27T12:00:00.000Z");
  const selected = selectAgedPaymentProofObjects([
    { key: KEY_B, uploaded: new Date("2026-12-25T12:00:00.000Z") },
    { key: KEY_A, uploaded: new Date("2026-12-27T12:00:00.000Z") },
    { key: "payment-proofs/malformed", uploaded: new Date("2026-12-20T12:00:00.000Z") },
    { key: "other/prefix", uploaded: new Date("2026-12-20T12:00:00.000Z") },
    { key: KEY_A, uploaded: new Date("2026-12-28T11:59:59.000Z") },
    { key: KEY_B, uploaded: new Date("2026-12-28T13:00:00.000Z") },
    { key: `${KEY_A}-bad`, uploaded: new Date("2026-12-20T12:00:00.000Z") },
  ], cutoff, 10);
  assert.deepEqual(selected.map((object) => object.key), [KEY_B, KEY_A]);
  assert.equal(selectAgedPaymentProofObjects(selected, cutoff, 1).length, 1);
  assert.equal(selectAgedPaymentProofObjects(selected, cutoff, 0).length, 0);
});

test("cleanup token checks fail closed and compare exact bearer values", () => {
  assert.equal(cleanupSecretIsConfigured(undefined), false);
  assert.equal(cleanupSecretIsConfigured(""), false);
  assert.equal(cleanupSecretIsConfigured("short"), false);
  assert.equal(cleanupSecretIsConfigured(` ${SECRET}`), false);
  assert.equal(cleanupSecretIsConfigured(SECRET), true);
  assert.equal(constantTimeSecretEqual(SECRET, SECRET), true);
  assert.equal(constantTimeSecretEqual(`${SECRET}x`, SECRET), false);
  assert.equal(constantTimeSecretEqual(SECRET.slice(0, -1), SECRET), false);
  assert.equal(isPaymentProofCleanupAuthorized(`Bearer ${SECRET}`, SECRET), true);
  assert.equal(isPaymentProofCleanupAuthorized(`bearer ${SECRET}`, SECRET), true);
  assert.equal(isPaymentProofCleanupAuthorized(`Bearer ${SECRET}x`, SECRET), false);
  assert.equal(isPaymentProofCleanupAuthorized(`Basic ${SECRET}`, SECRET), false);
  assert.equal(isPaymentProofCleanupAuthorized(null, SECRET), false);
  assert.equal(isPaymentProofCleanupAuthorized(`Bearer ${SECRET}`, "short"), false);
  assert.equal(isPaymentProofCleanupAuthorized(`Bearer ${"x".repeat(4097)}`, SECRET), false);
});
