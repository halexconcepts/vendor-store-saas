import { useEffect, useState, type FormEvent } from "react";
import { AlertCircle, Loader2, Send } from "lucide-react";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails } from "../../lib/paymentMethods";

type Kind = "order" | "invoice" | "receipt";
type Props = { kind: Kind; token: string };
type DocumentData = Record<string, unknown>;

export default function PublicOrderDocument({ kind, token }: Props) {
  const [document, setDocument] = useState<DocumentData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [reference, setReference] = useState("");
  const [note, setNote] = useState("");
  const [submitted, setSubmitted] = useState(false);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let cancelled = false;
    void (async () => {
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc(
        kind === "invoice" ? "get_public_invoice" : kind === "receipt" ? "get_public_receipt" : "get_public_order",
        { p_token: token },
      );
      if (cancelled) return;
      if (rpcError || !data) setError("This link is invalid, expired, or has been revoked.");
      else setDocument(data as DocumentData);
      setLoading(false);
    })();
    return () => { cancelled = true; };
  }, [kind, token]);

  const submitPayment = async (event: FormEvent) => {
    event.preventDefault(); setBusy(true); setError("");
    try {
      const response = await fetch("/api/orders/payment-details", {
        method: "POST", headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ token, reference, note: note || null }),
      });
      const result = await response.json() as { error?: string; submitted?: boolean };
      if (!response.ok || result.submitted !== true) throw new Error(result.error || "We couldn't submit the payment details.");
      setSubmitted(true);
    } catch (caught) { setError(caught instanceof Error ? caught.message : "We couldn't submit the payment details."); }
    finally { setBusy(false); }
  };

  if (loading) return <Card className="mx-auto mt-10 flex max-w-2xl items-center gap-2"><Loader2 className="h-4 w-4 animate-spin"/>Loading secure document…</Card>;
  if (error && !document) return <Card className="mx-auto mt-10 max-w-2xl text-center"><AlertCircle className="mx-auto h-7 w-7 text-danger"/><h1 className="mt-3 text-xl font-bold text-brand-950">Link unavailable</h1><p className="mt-2 text-sm text-muted">This secure link may have expired or been revoked. Ask the vendor for a new link.</p></Card>;
  if (!document) return null;

  const orderNumber = String(document.order_number ?? "");
  const items = Array.isArray(document.items) ? document.items as Array<Record<string, unknown>> : [];
  const total = Number(document.total_kobo ?? document.amount_paid_kobo ?? 0);
  const bankDetails = bankTransferDetails(document.payment_public_config);

  return <Card className="mx-auto mt-8 max-w-2xl space-y-5 p-5 sm:p-8">
    <header className="border-b border-border pb-4"><p className="text-xs font-bold uppercase tracking-widest text-muted">Zụta · {kind}</p><h1 className="mt-2 text-2xl font-extrabold text-brand-950">{String(document.invoice_number ?? document.receipt_number ?? orderNumber)}</h1><p className="mt-1 text-sm text-muted">{kind !== "order" ? `Order ${orderNumber}` : String(document.customer_name ?? "Customer order")}</p></header>
    {document.status && <p className="text-sm capitalize text-muted">Status: {String(document.status)}</p>}
    {document.order_status && <p className="text-sm capitalize text-muted">Order status: {String(document.order_status).replaceAll("_", " ")} · Payment: {String(document.payment_status).replaceAll("_", " ")}</p>}
    <div className="divide-y divide-border">{items.map((item,index)=><div key={index} className="flex justify-between gap-4 py-3 text-sm"><span>{String(item.name)}{item.variant ? ` · ${String(item.variant)}` : ""} × {String(item.quantity)}<span className="block text-xs text-muted">{String(item.sku ?? "")}</span></span><span className="font-semibold">{formatNairaFromKobo(Number(item.line_total_kobo ?? 0))}</span></div>)}</div>
    <div className="flex justify-between border-t border-border pt-4 text-lg font-extrabold text-brand-950"><span>{kind === "receipt" ? "Paid" : "Total"}</span><span>{formatNairaFromKobo(total)}</span></div>
    {document.payment_method_label && <section className="rounded-xl bg-surface p-4"><h2 className="font-bold text-brand-950">Payment instructions</h2><p className="mt-1 text-sm text-muted">{String(document.payment_method_label)}</p>{bankDetails && <div className="mt-2 space-y-0.5 text-sm text-brand-950"><p>{bankDetails.bank_name}</p><p>{bankDetails.account_name}</p><p className="font-semibold">{bankDetails.account_number}</p></div>}{document.payment_instructions && <p className="mt-2 whitespace-pre-wrap text-sm text-brand-950">{String(document.payment_instructions)}</p>}</section>}
    {kind === "order" && document.payment_status === "pending_confirmation" && <p role="status" className="rounded-lg bg-success/10 p-3 text-sm text-brand-950">Payment details received. The vendor will confirm your payment.</p>}
    {kind === "order" && document.payment_status === "unpaid" && document.order_status !== "cancelled" && ["bank_transfer","custom_instructions"].includes(String(document.payment_method_type ?? "")) && (submitted ? <p role="status" className="rounded-lg bg-success/10 p-3 text-sm text-brand-950">Payment details sent to the vendor for confirmation.</p> : <form onSubmit={submitPayment} className="space-y-3 border-t border-border pt-4"><h2 className="font-bold text-brand-950">Submit payment details</h2><Input label="Transfer reference" required maxLength={120} value={reference} onChange={(event)=>setReference(event.target.value)}/><Input label="Note (optional)" maxLength={500} value={note} onChange={(event)=>setNote(event.target.value)}/>{error && <p role="alert" className="text-sm text-danger">{error}</p>}<Button disabled={busy}>{busy?<Loader2 className="h-4 w-4 animate-spin"/>:<Send className="h-4 w-4"/>}Send for confirmation</Button></form>)}
  </Card>;
}
