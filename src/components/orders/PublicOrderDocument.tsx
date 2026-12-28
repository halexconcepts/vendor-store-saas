import { useEffect, useState, type ChangeEvent, type FormEvent } from "react";
import { AlertCircle, CheckCircle2, Download, Loader2, Send, Upload } from "lucide-react";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails } from "../../lib/paymentMethods";
import {
  PAYMENT_PROOF_ACCEPT,
  formatProofBytes,
  paymentProofStatusLabel,
  validatePaymentProofFile,
} from "../../lib/orderPaymentProofs";
import {
  isCheckoutAccessToken,
  orderJourneyPaths,
  publicDocumentRpc,
  type PublicDocumentAccess,
  type PublicDocumentKind,
} from "../../lib/orderJourney";

type Kind = Exclude<PublicDocumentKind, "thank-you">;
type Props = { kind: Kind; token: string; access?: PublicDocumentAccess };
type DocumentData = Record<string, unknown>;

export default function PublicOrderDocument({ kind, token, access = "document-token" }: Props) {
  const [document, setDocument] = useState<DocumentData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [reference, setReference] = useState("");
  const [note, setNote] = useState("");
  const [file, setFile] = useState<File | null>(null);
  const [busy, setBusy] = useState(false);
  const [reloadKey, setReloadKey] = useState(0);

  useEffect(() => {
    if (!isCheckoutAccessToken(token)) {
      setDocument(null);
      setError("This link is invalid, expired, or has been revoked.");
      setLoading(false);
      return;
    }
    let cancelled = false;
    setLoading(true);
    void (async () => {
      const rpc = publicDocumentRpc(kind, access);
      const params = access === "order-token" && kind !== "order"
        ? { p_order_token: token }
        : { p_token: token };
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc(rpc, params);
      if (cancelled) return;
      if (rpcError || !data) {
        setDocument(null);
        setError("This link is invalid, expired, or has been revoked.");
      } else {
        setDocument(data as DocumentData);
        setError("");
      }
      setLoading(false);
    })();
    return () => { cancelled = true; };
  }, [kind, token, access, reloadKey]);

  const submitPaymentDetails = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      const response = await fetch("/api/orders/payment-details", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ token, reference: reference.trim(), note: note.trim() || null }),
      });
      const result = await response.json() as { error?: string; submitted?: boolean };
      if (!response.ok || result.submitted !== true) throw new Error(result.error || "We couldn't submit the payment details.");
      setReference("");
      setNote("");
      setReloadKey((value) => value + 1);
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : "We couldn't submit the payment details.");
    } finally {
      setBusy(false);
    }
  };

  const submitBankProof = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      if (!file) throw new Error("Choose a payment proof to upload.");
      const bytes = new Uint8Array(await file.arrayBuffer());
      const checked = validatePaymentProofFile({ bytes, fileName: file.name, declaredType: file.type });
      if (!checked.ok) throw new Error(checked.error);
      const form = new FormData();
      form.append("token", token);
      form.append("reference", reference.trim());
      form.append("note", note.trim());
      form.append("file", file, checked.fileName);
      const response = await fetch("/api/orders/payment-proofs", { method: "POST", body: form });
      const result = await response.json() as { error?: string; submitted?: boolean };
      if (!response.ok || result.submitted !== true) throw new Error(result.error || "We couldn't upload your payment proof.");
      setReference("");
      setNote("");
      setFile(null);
      setReloadKey((value) => value + 1);
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : "We couldn't upload your payment proof.");
    } finally {
      setBusy(false);
    }
  };

  const onFileChange = (event: ChangeEvent<HTMLInputElement>) => {
    setFile(event.target.files?.[0] ?? null);
    if (error) setError("");
  };

  if (loading) {
    return <Card className="mx-auto mt-10 flex max-w-2xl items-center gap-2"><Loader2 className="h-4 w-4 animate-spin"/>Loading secure document…</Card>;
  }
  if (error && !document) {
    return <Card className="mx-auto mt-10 max-w-2xl text-center"><AlertCircle className="mx-auto h-7 w-7 text-danger"/><h1 className="mt-3 text-xl font-bold text-brand-950">Link unavailable</h1><p className="mt-2 text-sm text-muted">This secure link may have expired or been revoked. Ask the vendor for a new link.</p></Card>;
  }
  if (!document) return null;

  const orderNumber = String(document.order_number ?? "");
  const items = Array.isArray(document.items) ? document.items as Array<Record<string, unknown>> : [];
  const total = Number(kind === "receipt"
    ? document.amount_paid_kobo ?? document.total_kobo ?? 0
    : document.total_kobo ?? document.amount_paid_kobo ?? 0);
  const bankDetails = bankTransferDetails(document.payment_public_config);
  const orderStatus = String(document.order_status ?? "");
  const paymentStatus = String(document.payment_status ?? "");
  const paymentType = String(document.payment_method_type ?? "");
  const proofStatus = typeof document.payment_proof_status === "string" ? document.payment_proof_status : "";
  const rejectionReason = typeof document.payment_rejection_reason === "string" ? document.payment_rejection_reason : "";
  const canSubmit = kind === "order" && paymentStatus === "unpaid" && orderStatus !== "cancelled";
  const awaitingConfirmation = kind === "order" && paymentStatus === "pending_confirmation";
  const orderTokenPaths = kind === "order" ? orderJourneyPaths(token) : null;
  const hasInvoice = typeof document.invoice_number === "string" && document.invoice_number.length > 0;
  const hasReceipt = typeof document.receipt_number === "string" && document.receipt_number.length > 0;

  return <Card className="mx-auto mt-8 max-w-2xl space-y-5 p-5 sm:p-8">
    <header className="flex items-start justify-between gap-4 border-b border-border pb-4">
      <div>
        <p className="text-xs font-bold uppercase tracking-widest text-muted">Zụta · {kind}</p>
        <h1 className="mt-2 text-2xl font-extrabold text-brand-950">{String(document.invoice_number ?? document.receipt_number ?? orderNumber)}</h1>
        <p className="mt-1 text-sm text-muted">{kind !== "order" ? `Order ${orderNumber}` : String(document.customer_name ?? "Customer order")}</p>
      </div>
      {kind !== "order" && <button
        type="button"
        onClick={() => window.print()}
        className="inline-flex shrink-0 items-center justify-center gap-2 rounded-lg border border-border bg-white px-4 py-2 text-sm font-semibold text-brand-950 hover:bg-gray-50 print:hidden"
      >
        <Download className="h-4 w-4" aria-hidden="true" />Print / save PDF
      </button>}
    </header>
    {document.status && <p className="text-sm capitalize text-muted">Status: {String(document.status)}</p>}
    {document.order_status && (
      <p className="text-sm capitalize text-muted">
        Order status: {orderStatus.replaceAll("_", " ")} · Payment: {paymentStatus.replaceAll("_", " ")}
      </p>
    )}
    <div className="divide-y divide-border">
      {items.map((item, index) => <div key={index} className="flex justify-between gap-4 py-3 text-sm">
        <span>{String(item.name)}{item.variant ? ` · ${String(item.variant)}` : ""} × {String(item.quantity)}<span className="block text-xs text-muted">{String(item.sku ?? "")}</span></span>
        <span className="font-semibold">{formatNairaFromKobo(Number(item.line_total_kobo ?? 0))}</span>
      </div>)}
    </div>
    <div className="flex justify-between border-t border-border pt-4 text-lg font-extrabold text-brand-950">
      <span>{kind === "receipt" ? "Paid" : "Total"}</span><span>{formatNairaFromKobo(total)}</span>
    </div>
    {orderTokenPaths && (hasInvoice || hasReceipt) && <div className="flex flex-wrap gap-2 print:hidden">
      {hasInvoice && <a href={orderTokenPaths.invoice} className="inline-flex items-center justify-center gap-2 rounded-lg border border-border bg-white px-4 py-2 text-sm font-semibold text-brand-950 hover:bg-gray-50">
        <Download className="h-4 w-4" aria-hidden="true" />View invoice
      </a>}
      {hasReceipt && <a href={orderTokenPaths.receipt} className="inline-flex items-center justify-center gap-2 rounded-lg border border-border bg-white px-4 py-2 text-sm font-semibold text-brand-950 hover:bg-gray-50">
        <Download className="h-4 w-4" aria-hidden="true" />View receipt
      </a>}
    </div>}
    {document.payment_method_label && <section className="rounded-xl bg-surface p-4">
      <h2 className="font-bold text-brand-950">Payment instructions</h2>
      <p className="mt-1 text-sm text-muted">{String(document.payment_method_label)}</p>
      {bankDetails && <div className="mt-2 space-y-0.5 text-sm text-brand-950">
        <p>{bankDetails.bank_name}</p><p>{bankDetails.account_name}</p><p className="font-semibold">{bankDetails.account_number}</p>
      </div>}
      {document.payment_instructions && <p className="mt-2 whitespace-pre-wrap text-sm text-brand-950">{String(document.payment_instructions)}</p>}
    </section>}

    {awaitingConfirmation && <div role="status" className="flex gap-3 rounded-lg bg-success/10 p-3 text-sm text-brand-950">
      <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
      <p><span className="font-semibold">Payment submitted.</span> {proofStatus ? `Proof status: ${paymentProofStatusLabel(proofStatus)}. ` : ""}The vendor will confirm your payment.</p>
    </div>}

    {canSubmit && rejectionReason && <div role="alert" className="flex gap-3 rounded-lg bg-danger/10 p-3 text-sm text-brand-950">
      <AlertCircle className="mt-0.5 h-4 w-4 shrink-0 text-danger" aria-hidden="true" />
      <p><span className="font-semibold">Your last proof needs attention:</span> {rejectionReason}</p>
    </div>}

    {canSubmit && paymentType === "bank_transfer" && <form onSubmit={submitBankProof} className="space-y-4 border-t border-border pt-4">
      <div>
        <h2 className="font-bold text-brand-950">Upload payment proof</h2>
        <p className="mt-1 text-sm text-muted">Upload your transfer receipt or bank confirmation so the vendor can verify your payment.</p>
      </div>
      <div className="space-y-2">
        <label htmlFor="payment-proof-file" className="block text-sm font-semibold text-brand-950">Payment proof</label>
        <input
          id="payment-proof-file"
          name="file"
          type="file"
          accept={PAYMENT_PROOF_ACCEPT}
          required
          disabled={busy}
          onChange={onFileChange}
          className="block w-full cursor-pointer rounded-lg border border-border bg-white text-sm text-brand-950 file:mr-3 file:cursor-pointer file:border-0 file:bg-surface file:px-4 file:py-3 file:font-semibold file:text-brand-950 hover:file:bg-gray-100 disabled:cursor-not-allowed disabled:opacity-60"
        />
        <p className="text-xs text-muted">JPG, PNG, WebP, or PDF. Maximum 5 MB. {file ? `Selected: ${file.name} (${formatProofBytes(file.size)})` : ""}</p>
      </div>
      <Input label="Transfer reference" required maxLength={120} value={reference} onChange={(event) => setReference(event.target.value)} placeholder="e.g. bank transaction reference" disabled={busy} />
      <Input label="Note (optional)" maxLength={500} value={note} onChange={(event) => setNote(event.target.value)} disabled={busy} />
      {error && <p role="alert" className="text-sm text-danger">{error}</p>}
      <Button type="submit" fullWidth disabled={busy}>
        {busy ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" /> : <Upload className="h-4 w-4" aria-hidden="true" />}
        {busy ? "Uploading proof…" : "Upload payment proof"}
      </Button>
    </form>}

    {canSubmit && paymentType === "custom_instructions" && <form onSubmit={submitPaymentDetails} className="space-y-3 border-t border-border pt-4">
      <h2 className="font-bold text-brand-950">Submit payment details</h2>
      <Input label="Payment reference" required maxLength={120} value={reference} onChange={(event) => setReference(event.target.value)} disabled={busy} />
      <Input label="Note (optional)" maxLength={500} value={note} onChange={(event) => setNote(event.target.value)} disabled={busy} />
      {error && <p role="alert" className="text-sm text-danger">{error}</p>}
      <Button type="submit" fullWidth disabled={busy}>
        {busy ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" /> : <Send className="h-4 w-4" aria-hidden="true" />}
        {busy ? "Sending…" : "Send for confirmation"}
      </Button>
    </form>}

    {canSubmit && paymentType === "cash_on_delivery" && <p className="border-t border-border pt-4 text-sm text-muted">Pay in cash when you receive your order.</p>}
  </Card>;
}
