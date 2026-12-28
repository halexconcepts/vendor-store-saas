export const PAYMENT_PROOF_CLEANUP_PREFIX = "payment-proofs/";
export const PAYMENT_PROOF_CLEANUP_DEFAULT_RETENTION_HOURS = 168;
export const PAYMENT_PROOF_CLEANUP_MIN_RETENTION_HOURS = 24;
export const PAYMENT_PROOF_CLEANUP_MAX_RETENTION_HOURS = 2160;
export const PAYMENT_PROOF_CLEANUP_DEFAULT_LIMIT = 50;
export const PAYMENT_PROOF_CLEANUP_MAX_LIMIT = 200;
export const PAYMENT_PROOF_CLEANUP_CONFIRMATION = "DELETE_ORPHANED_PAYMENT_PROOFS";

const PAYMENT_PROOF_OBJECT_KEY_RE =
  /^payment-proofs\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const ALLOWED_REQUEST_KEYS = new Set(["dryRun", "retentionHours", "limit", "confirm"]);

export type PaymentProofCleanupOptions = {
  dryRun: boolean;
  retentionHours: number;
  limit: number;
};

export type PaymentProofCleanupParseResult =
  | { ok: true; options: PaymentProofCleanupOptions }
  | { ok: false; error: string };

export type ListedPaymentProofObject = {
  key: string;
  uploaded: Date;
};

export function isPaymentProofObjectKey(value: unknown): value is string {
  return typeof value === "string"
    && value.length <= 512
    && value.startsWith(PAYMENT_PROOF_CLEANUP_PREFIX)
    && PAYMENT_PROOF_OBJECT_KEY_RE.test(value);
}

function integerInRange(value: unknown, min: number, max: number): value is number {
  return typeof value === "number" && Number.isInteger(value) && value >= min && value <= max;
}

export function parsePaymentProofCleanupRequest(input: unknown): PaymentProofCleanupParseResult {
  if (input === undefined || input === null) {
    return {
      ok: true,
      options: {
        dryRun: true,
        retentionHours: PAYMENT_PROOF_CLEANUP_DEFAULT_RETENTION_HOURS,
        limit: PAYMENT_PROOF_CLEANUP_DEFAULT_LIMIT,
      },
    };
  }
  if (typeof input !== "object" || Array.isArray(input)) {
    return { ok: false, error: "Invalid cleanup request." };
  }
  const raw = input as Record<string, unknown>;
  if (Object.keys(raw).some((key) => !ALLOWED_REQUEST_KEYS.has(key))) {
    return { ok: false, error: "Invalid cleanup request." };
  }

  const dryRun = raw.dryRun === undefined ? true : raw.dryRun;
  if (typeof dryRun !== "boolean") {
    return { ok: false, error: "dryRun must be true or false." };
  }
  const retentionHours = raw.retentionHours === undefined
    ? PAYMENT_PROOF_CLEANUP_DEFAULT_RETENTION_HOURS
    : raw.retentionHours;
  if (!integerInRange(
    retentionHours,
    PAYMENT_PROOF_CLEANUP_MIN_RETENTION_HOURS,
    PAYMENT_PROOF_CLEANUP_MAX_RETENTION_HOURS,
  )) {
    return {
      ok: false,
      error: `retentionHours must be an integer from ${PAYMENT_PROOF_CLEANUP_MIN_RETENTION_HOURS} to ${PAYMENT_PROOF_CLEANUP_MAX_RETENTION_HOURS}.`,
    };
  }
  const limit = raw.limit === undefined ? PAYMENT_PROOF_CLEANUP_DEFAULT_LIMIT : raw.limit;
  if (!integerInRange(limit, 1, PAYMENT_PROOF_CLEANUP_MAX_LIMIT)) {
    return { ok: false, error: `limit must be an integer from 1 to ${PAYMENT_PROOF_CLEANUP_MAX_LIMIT}.` };
  }
  if (raw.confirm !== undefined && raw.confirm !== PAYMENT_PROOF_CLEANUP_CONFIRMATION) {
    return { ok: false, error: "Cleanup confirmation is invalid." };
  }
  if (!dryRun && raw.confirm !== PAYMENT_PROOF_CLEANUP_CONFIRMATION) {
    return { ok: false, error: "Apply mode requires explicit cleanup confirmation." };
  }

  return {
    ok: true,
    options: { dryRun, retentionHours, limit },
  };
}

export function cleanupSecretIsConfigured(value: unknown): value is string {
  return typeof value === "string"
    && value.length >= 32
    && value === value.trim()
    && !/\s/.test(value);
}

export function constantTimeSecretEqual(provided: string, expected: string): boolean {
  let mismatch = provided.length === expected.length ? 0 : 1;
  const length = Math.max(provided.length, expected.length);
  for (let index = 0; index < length; index += 1) {
    const left = index < provided.length ? provided.charCodeAt(index) : 0;
    const right = index < expected.length ? expected.charCodeAt(index) : 0;
    mismatch |= left ^ right;
  }
  return mismatch === 0;
}

export function isPaymentProofCleanupAuthorized(
  authorizationHeader: string | null | undefined,
  secret: unknown,
): boolean {
  if (!cleanupSecretIsConfigured(secret)) return false;
  if (typeof authorizationHeader !== "string" || authorizationHeader.length > 4096) return false;
  const match = authorizationHeader.match(/^Bearer\s+([^\s]+)$/i);
  if (!match) return false;
  return constantTimeSecretEqual(match[1], secret);
}

export function paymentProofCleanupCutoff(now: Date, retentionHours: number): Date {
  return new Date(now.getTime() - retentionHours * 60 * 60 * 1000);
}

export function selectAgedPaymentProofObjects(
  objects: readonly ListedPaymentProofObject[],
  cutoff: Date,
  limit: number,
): ListedPaymentProofObject[] {
  if (!Number.isFinite(cutoff.getTime()) || !Number.isInteger(limit) || limit < 1) return [];
  const cutoffMs = cutoff.getTime();
  return objects
    .filter((object) => (
      isPaymentProofObjectKey(object.key)
      && object.uploaded instanceof Date
      && Number.isFinite(object.uploaded.getTime())
      && object.uploaded.getTime() <= cutoffMs
    ))
    .sort((left, right) => (
      left.uploaded.getTime() - right.uploaded.getTime() || left.key.localeCompare(right.key)
    ))
    .slice(0, limit);
}
