import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../lib/platformAdmin";
import {
  PAYMENT_PROOF_MAX_BYTES,
  PAYMENT_PROOF_MAX_REQUEST_BYTES,
  validatePaymentProofFile,
} from "../../../lib/orderPaymentProofs";

export const prerender = false;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const headers = {
  "Cache-Control": "no-store",
  "Content-Type": "application/json",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers });

type ReadResult = { ok: true; bytes: Uint8Array } | { ok: false; reason: "too_large" | "invalid" };

async function readLimitedBody(request: Request, limit: number): Promise<ReadResult> {
  const lengthHeader = request.headers.get("content-length");
  if (lengthHeader !== null) {
    const length = Number(lengthHeader);
    if (!Number.isFinite(length) || length < 0) return { ok: false, reason: "invalid" };
    if (length > limit) return { ok: false, reason: "too_large" };
  }
  if (!request.body) return { ok: false, reason: "invalid" };
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      total += value.byteLength;
      if (total > limit) {
        await reader.cancel();
        return { ok: false, reason: "too_large" };
      }
      chunks.push(value);
    }
  } catch {
    return { ok: false, reason: "invalid" };
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return { ok: true, bytes };
}

function rpcErrorMessage(error: { message?: string }): string {
  return (error.message ?? "").toLowerCase();
}

export const POST: APIRoute = async ({ request }) => {
  const contentType = request.headers.get("content-type") ?? "";
  if (!/^multipart\/form-data\s*;/i.test(contentType)) {
    return json({ error: "Upload a payment proof using the proof form." }, 415);
  }
  const body = await readLimitedBody(request, PAYMENT_PROOF_MAX_REQUEST_BYTES);
  if (!body.ok) {
    return body.reason === "too_large"
      ? json({ error: "Choose a file no larger than 5 MB." }, 413)
      : json({ error: "We couldn't read that upload. Please try again." }, 400);
  }
  let form: FormData;
  try {
    form = await new Response(body.bytes, { headers: { "content-type": contentType } }).formData();
  } catch {
    return json({ error: "We couldn't read that upload. Please try again." }, 400);
  }

  const token = form.get("token");
  const referenceValue = form.get("reference");
  const noteValue = form.get("note");
  const file = form.get("file");
  if (typeof token !== "string" || !/^[0-9a-f]{64}$/.test(token)) {
    return json({ error: "This order link is invalid or expired." }, 400);
  }
  const reference = typeof referenceValue === "string" ? referenceValue.trim() : "";
  const note = typeof noteValue === "string" ? noteValue.trim() : "";
  const clientIp = request.headers.get("cf-connecting-ip") ?? "";
  if (reference.length < 1 || reference.length > 120 || note.length > 500 || clientIp.length > 64) {
    return json({ error: "Payment details are invalid." }, 400);
  }
  if (!(file instanceof File)) return json({ error: "Choose a payment proof to upload." }, 400);
  if (file.size < 1) return json({ error: "The selected file is empty." }, 400);
  if (file.size > PAYMENT_PROOF_MAX_BYTES) return json({ error: "Choose a file no larger than 5 MB." }, 413);
  const bytes = new Uint8Array(await file.arrayBuffer());
  const validation = validatePaymentProofFile({ bytes, fileName: file.name, declaredType: file.type });
  if (!validation.ok) return json({ error: validation.error }, 400);

  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string; PAYMENT_PROOFS?: R2Bucket };
  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  if (!url || !hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY) || !workerEnv.PAYMENT_PROOFS) {
    return json({ error: "Payment proof uploads are temporarily unavailable." }, 503);
  }
  const supabase = createClient(url, workerEnv.SUPABASE_SERVICE_ROLE_KEY, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: reserved, error: reserveError } = await supabase.rpc("reserve_order_payment_proof", {
    p_access_token: token,
    p_client_ip: clientIp,
    p_file_name: validation.fileName,
    p_content_type: validation.mimeType,
    p_size_bytes: validation.sizeBytes,
  });
  if (reserveError) {
    const message = rpcErrorMessage(reserveError);
    if (message.includes("order access")) return json({ error: "This order link is invalid or expired." }, 400);
    if (message.includes("storage") || message.includes("limit") || message.includes("feature")) {
      return json({ error: "Proof uploads are unavailable for this order right now." }, 409);
    }
    return json({ error: "Payment proof upload is unavailable for this order." }, 400);
  }
  const reservation = (reserved ?? {}) as { rate_limited?: boolean; proof_id?: string; object_key?: string };
  if (reservation.rate_limited) {
    return json({ error: "Too many payment submissions. Please wait and try again." }, 429);
  }
  const proofId = reservation.proof_id ?? "";
  const objectKey = reservation.object_key ?? "";
  if (!UUID.test(proofId) || !objectKey.startsWith("payment-proofs/") || objectKey.length > 512) {
    return json({ error: "Payment proof upload is temporarily unavailable." }, 503);
  }

  try {
    const uploaded = await workerEnv.PAYMENT_PROOFS.put(objectKey, bytes, {
      httpMetadata: { contentType: validation.mimeType },
    });
    if (!uploaded) throw new Error("R2 upload returned no object.");
  } catch {
    await supabase.rpc("cancel_order_payment_proof", { p_proof_id: proofId, p_access_token: token });
    return json({ error: "We couldn't upload your proof. Please try again." }, 503);
  }

  const { data: finalized, error: finalizeError } = await supabase.rpc("finalize_order_payment_proof", {
    p_proof_id: proofId,
    p_access_token: token,
    p_reference: reference,
    p_note: note || null,
  });
  const result = (finalized ?? {}) as { submitted?: boolean; already_uploaded?: boolean };
  if (finalizeError || result.submitted !== true) {
    await supabase.rpc("cancel_order_payment_proof", { p_proof_id: proofId, p_access_token: token });
    return json({ error: "We couldn't confirm this upload. Refresh the order to check its status." }, 409);
  }
  return json({
    submitted: true,
    already_uploaded: result.already_uploaded === true,
    proof_id: proofId,
  });
};
