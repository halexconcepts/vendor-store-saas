import type { APIRoute } from "astro";
import { createClient } from "@supabase/supabase-js";
import { env } from "cloudflare:workers";
import { hasServiceRoleConfiguration } from "../../../../lib/platformAdmin";
import { paymentProofContentDisposition } from "../../../../lib/orderPaymentProofs";

export const prerender = false;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const jsonHeaders = {
  "Cache-Control": "private, no-store, max-age=0",
  "Content-Type": "application/json",
  "Referrer-Policy": "no-referrer",
  "X-Content-Type-Options": "nosniff",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: jsonHeaders });

export const GET: APIRoute = async ({ request, params }) => {
  const proofId = params.id ?? "";
  if (!UUID.test(proofId)) return json({ error: "Payment proof not found." }, 404);
  const bearer = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!bearer || bearer.length > 4096) return json({ error: "Sign in to view payment proofs." }, 401);

  const url = import.meta.env.PUBLIC_SUPABASE_URL;
  const anonKey = import.meta.env.PUBLIC_SUPABASE_ANON_KEY;
  const workerEnv = env as unknown as { SUPABASE_SERVICE_ROLE_KEY?: string; PAYMENT_PROOFS?: R2Bucket };
  if (!url || !anonKey || !hasServiceRoleConfiguration(workerEnv.SUPABASE_SERVICE_ROLE_KEY) || !workerEnv.PAYMENT_PROOFS) {
    return json({ error: "Payment proof storage is temporarily unavailable." }, 503);
  }

  const userClient = createClient(url, anonKey, {
    global: { headers: { Authorization: `Bearer ${bearer}` } },
    auth: { autoRefreshToken: false, persistSession: false },
  });
  const { data: authData, error: authError } = await userClient.auth.getUser(bearer);
  if (authError || !authData.user) return json({ error: "Sign in to view payment proofs." }, 401);

  const { data: proof, error: proofError } = await userClient
    .from("order_payment_proofs")
    .select("object_key,original_filename,content_type,size_bytes,status")
    .eq("id", proofId)
    .maybeSingle();
  if (proofError || !proof) return json({ error: "Payment proof not found." }, 404);
  if (!["uploaded", "rejected", "superseded"].includes(String(proof.status))) {
    return json({ error: "This payment proof file is not available." }, 404);
  }

  let object: R2ObjectBody | null;
  try {
    object = await workerEnv.PAYMENT_PROOFS.get(String(proof.object_key));
  } catch {
    return json({ error: "Payment proof storage is temporarily unavailable." }, 503);
  }
  if (!object) return json({ error: "This payment proof file is unavailable." }, 404);

  return new Response(object.body, {
    status: 200,
    headers: {
      "Content-Type": String(proof.content_type),
      "Content-Length": String(object.size),
      "Content-Disposition": paymentProofContentDisposition(String(proof.original_filename)),
      "Cache-Control": "private, no-store, max-age=0",
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "Content-Security-Policy": "sandbox; default-src 'none'",
      "Cross-Origin-Resource-Policy": "same-origin",
    },
  });
};
