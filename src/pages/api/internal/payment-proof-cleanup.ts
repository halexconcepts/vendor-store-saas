import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";
import {
  PAYMENT_PROOF_CLEANUP_PREFIX,
  cleanupSecretIsConfigured,
  isPaymentProofCleanupAuthorized,
  parsePaymentProofCleanupRequest,
  paymentProofCleanupCutoff,
  selectAgedPaymentProofObjects,
  type ListedPaymentProofObject,
} from "../../../lib/paymentProofCleanup";

export const prerender = false;

const HEADERS = {
  "Cache-Control": "no-store",
  "Content-Type": "application/json; charset=utf-8",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: HEADERS });

type CleanupJob = {
  outbox_id: string;
  claim_token: string;
  object_key: string;
  proof_id: string | null;
  reason: string;
  attempt_count: number;
};

async function listAgedObjects(
  bucket: R2Bucket,
  cutoff: Date,
  limit: number,
): Promise<{ scanned: number; aged: ListedPaymentProofObject[] }> {
  const maxScanned = 5000;
  const pageSize = 500;
  const collected: ListedPaymentProofObject[] = [];
  let scanned = 0;
  let cursor: string | undefined;

  while (scanned < maxScanned) {
    const page = await bucket.list({
      prefix: PAYMENT_PROOF_CLEANUP_PREFIX,
      limit: Math.min(pageSize, maxScanned - scanned),
      ...(cursor ? { cursor } : {}),
    });
    for (const object of page.objects) {
      scanned += 1;
      collected.push({ key: object.key, uploaded: object.uploaded });
    }
    if (!page.truncated || !page.cursor) break;
    cursor = page.cursor;
  }

  return { scanned, aged: selectAgedPaymentProofObjects(collected, cutoff, limit) };
}

export const POST: APIRoute = async ({ request }) => {
  const workerEnv = env as unknown as {
    SUPABASE_SERVICE_ROLE_KEY?: string;
    PAYMENT_PROOFS?: R2Bucket;
    PAYMENT_PROOF_CLEANUP_TOKEN?: string;
  };
  if (!cleanupSecretIsConfigured(workerEnv.PAYMENT_PROOF_CLEANUP_TOKEN)) {
    return json({ error: "Payment proof cleanup is unavailable." }, 503);
  }
  if (!isPaymentProofCleanupAuthorized(
    request.headers.get("authorization"),
    workerEnv.PAYMENT_PROOF_CLEANUP_TOKEN,
  )) {
    return json({ error: "Unauthorized." }, 401);
  }

  let raw: string;
  try {
    raw = await request.text();
  } catch {
    return json({ error: "Invalid cleanup request." }, 400);
  }
  if (raw.length > 2048) return json({ error: "Request too large." }, 413);
  let payload: unknown;
  if (raw.trim() !== "") {
    try {
      payload = JSON.parse(raw);
    } catch {
      return json({ error: "Invalid cleanup request." }, 400);
    }
  }
  const parsed = parsePaymentProofCleanupRequest(payload);
  if (!parsed.ok) return json({ error: parsed.error }, 400);
  const options = parsed.options;

  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  if (!url || !hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY) || !workerEnv.PAYMENT_PROOFS) {
    return json({ error: "Payment proof cleanup is unavailable." }, 503);
  }
  const service = createClient(url, workerEnv.SUPABASE_SERVICE_ROLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const bucket = workerEnv.PAYMENT_PROOFS;
  const cutoff = paymentProofCleanupCutoff(new Date(), options.retentionHours);

  const stale = await service.rpc("process_stale_payment_proof_cleanup", {
    p_retention_hours: options.retentionHours,
    p_limit: options.limit,
    p_dry_run: options.dryRun,
  });
  if (stale.error) {
    return json({ error: "Payment proof cleanup could not inspect stale uploads." }, 502);
  }
  const staleResult = (stale.data ?? {}) as {
    dry_run?: boolean;
    candidates?: unknown;
    count?: number;
    enqueued?: number;
  };
  const staleCount = options.dryRun
    ? Number(staleResult.count ?? 0)
    : Number(staleResult.enqueued ?? 0);
  const remaining = Math.max(0, options.limit - staleCount);

  let scannedR2Objects = 0;
  let unreferencedResult: Record<string, unknown> = { dry_run: true, candidates: [], count: 0 };
  if (remaining > 0) {
    let listed: { scanned: number; aged: ListedPaymentProofObject[] };
    try {
      listed = await listAgedObjects(bucket, cutoff, remaining);
    } catch {
      return json({ error: "Payment proof cleanup could not inspect object storage." }, 502);
    }
    scannedR2Objects = listed.scanned;
    if (listed.aged.length > 0) {
      const unreferenced = await service.rpc("process_unreferenced_payment_proof_cleanup", {
        p_object_keys: listed.aged.map((object) => object.key),
        p_object_uploaded_at: listed.aged.map((object) => object.uploaded.toISOString()),
        p_retention_hours: options.retentionHours,
        p_dry_run: options.dryRun,
      });
      if (unreferenced.error) {
        return json({ error: "Payment proof cleanup could not inspect unreferenced objects." }, 502);
      }
      unreferencedResult = (unreferenced.data ?? {}) as Record<string, unknown>;
    } else if (!options.dryRun) {
      unreferencedResult = { dry_run: false, enqueued: 0 };
    }
  } else if (!options.dryRun) {
    unreferencedResult = { dry_run: false, enqueued: 0 };
  }

  if (options.dryRun) {
    return json({
      dryRun: true,
      retentionHours: options.retentionHours,
      limit: options.limit,
      scannedR2Objects,
      stale: staleResult,
      unreferenced: unreferencedResult,
      totalCandidates: staleCount + Number(unreferencedResult.count ?? 0),
    });
  }

  const claim = await service.rpc("claim_payment_proof_cleanup", {
    p_limit: options.limit,
    p_lease_seconds: 300,
  });
  if (claim.error) {
    return json({
      error: "Payment proof cleanup could not claim queued objects.",
      enqueued: staleCount + Number(unreferencedResult.enqueued ?? 0),
    }, 502);
  }
  const jobs = Array.isArray(claim.data) ? (claim.data as CleanupJob[]) : [];
  let deleted = 0;
  let skipped = 0;
  let retained = 0;
  let failed = 0;

  for (const job of jobs) {
    const recheck = await service.rpc("recheck_payment_proof_cleanup", {
      p_outbox_id: job.outbox_id,
      p_claim_token: job.claim_token,
    });
    if (recheck.error) {
      failed += 1;
      await service.rpc("fail_payment_proof_cleanup", {
        p_outbox_id: job.outbox_id,
        p_claim_token: job.claim_token,
        p_error: "Cleanup reference recheck failed",
      });
      continue;
    }
    const recheckResult = (recheck.data ?? {}) as {
      eligible?: boolean;
      retained?: boolean;
      skipped?: boolean;
      object_key?: unknown;
    };
    if (recheckResult.eligible !== true) {
      if (recheckResult.retained === true) retained += 1;
      else skipped += 1;
      continue;
    }
    const objectKey = typeof recheckResult.object_key === "string"
      ? recheckResult.object_key
      : job.object_key;
    try {
      await bucket.delete(objectKey);
    } catch {
      failed += 1;
      await service.rpc("fail_payment_proof_cleanup", {
        p_outbox_id: job.outbox_id,
        p_claim_token: job.claim_token,
        p_error: "R2 object deletion failed",
      });
      continue;
    }
    const complete = await service.rpc("complete_payment_proof_cleanup", {
      p_outbox_id: job.outbox_id,
      p_claim_token: job.claim_token,
    });
    if (complete.error || complete.data !== true) {
      failed += 1;
      continue;
    }
    deleted += 1;
  }

  return json({
    dryRun: false,
    retentionHours: options.retentionHours,
    limit: options.limit,
    scannedR2Objects,
    enqueuedStale: staleCount,
    enqueuedUnreferenced: Number(unreferencedResult.enqueued ?? 0),
    claimed: jobs.length,
    deleted,
    skipped,
    retained,
    failed,
  });
};
