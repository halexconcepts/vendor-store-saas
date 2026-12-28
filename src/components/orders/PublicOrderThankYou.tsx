import { useEffect, useState } from "react";
import { AlertCircle, ArrowLeft, CheckCircle2, Download, Loader2, Send, Store } from "lucide-react";
import Card from "../ui/Card";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails, paymentMethodInstructions } from "../../lib/paymentMethods";
import {
  buildOrderWhatsAppUrl,
  orderJourneyPaths,
  orderStatusLabel,
  paymentStatusLabel,
  publicDocumentRpc,
} from "../../lib/orderJourney";

type Props = { token: string };
type DocumentData = Record<string, unknown>;

const primaryLink = "inline-flex items-center justify-center gap-2 rounded-lg bg-brand-950 px-5 py-3 text-sm font-semibold text-white transition-colors hover:bg-brand-800";
const secondaryLink = "inline-flex items-center justify-center gap-2 rounded-lg border border-border bg-white px-5 py-3 text-sm font-semibold text-brand-950 transition-colors hover:bg-gray-50";

function text(value: unknown): string {
  return typeof value === "string" ? value : "";
}

export default function PublicOrderThankYou({ token }: Props) {
  const [document, setDocument] = useState<DocumentData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [origin, setOrigin] = useState("");

  useEffect(() => {
    setOrigin(window.location.origin);
  }, []);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    void (async () => {
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc(
        publicDocumentRpc("thank-you", "order-token"),
        { p_token: token },
      );
      if (cancelled) return;
      if (rpcError || !data) {
        setDocument(null);
        setError("This order confirmation link is invalid, expired, or has been revoked.");
      } else {
        setDocument(data as DocumentData);
        setError("");
      }
      setLoading(false);
    })();
    return () => { cancelled = true; };
  }, [token]);

  if (loading) {
    return <Card className="mx-auto mt-10 flex max-w-2xl items-center gap-2">
      <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />Loading order confirmation…
    </Card>;
  }
  if (!document) {
    return <Card className="mx-auto mt-10 max-w-2xl text-center">
      <AlertCircle className="mx-auto h-7 w-7 text-danger" aria-hidden="true" />
      <h1 className="mt-3 text-xl font-bold text-brand-950">Order confirmation unavailable</h1>
      <p className="mt-2 text-sm text-muted">{error || "This secure link may have expired or been revoked. Ask the vendor for a new link."}</p>
    </Card>;
  }

  const paths = orderJourneyPaths(token);
  if (!paths) {
    return <Card className="mx-auto mt-10 max-w-2xl text-center">
      <AlertCircle className="mx-auto h-7 w-7 text-danger" aria-hidden="true" />
      <h1 className="mt-3 text-xl font-bold text-brand-950">Order confirmation unavailable</h1>
      <p className="mt-2 text-sm text-muted">This secure link is invalid. Ask the vendor for a new link.</p>
    </Card>;
  }

  const orderNumber = text(document.order_number);
  const orderStatus = text(document.order_status);
  const paymentStatus = text(document.payment_status);
  const paymentType = text(document.payment_method_type);
  const paymentLabel = text(document.payment_method_label);
  const paymentInstructions = paymentMethodInstructions(
    paymentType,
    typeof document.payment_instructions === "string" ? document.payment_instructions : null,
  );
  const bankDetails = bankTransferDetails(document.payment_public_config);
  const storefrontName = text(document.storefront_name) || "the vendor";
  const storefrontSlug = text(document.storefront_slug);
  const invoiceNumber = text(document.invoice_number);
  const receiptNumber = text(document.receipt_number);
  const rawTotal = Number(document.total_kobo ?? 0);
  const total = formatNairaFromKobo(Number.isFinite(rawTotal) ? rawTotal : 0);
  const whatsappHref = origin
    ? buildOrderWhatsAppUrl(document.whatsapp_number, {
        storefrontName,
        orderNumber,
        orderUrl: `${origin}${paths.order}`,
        total,
        paymentStatus,
      })
    : null;
  const orderCta = paymentStatus === "unpaid"
    ? paymentType === "bank_transfer"
      ? "Upload payment proof"
      : paymentType === "custom_instructions"
        ? "Submit payment details"
        : "View order details"
    : "View order details";

  return <main className="px-4 py-8 sm:px-6">
    <Card className="mx-auto max-w-2xl space-y-5 p-5 sm:p-8">
      <div className="text-center">
        <CheckCircle2 className="mx-auto h-10 w-10 text-success" aria-hidden="true" />
        <p className="mt-3 text-xs font-bold uppercase tracking-widest text-muted">Order confirmed</p>
        <h1 className="mt-1 text-3xl font-extrabold text-brand-950">Thank you for your order</h1>
        <p className="mt-2 text-sm text-muted">Order <span className="font-semibold text-brand-950">{orderNumber}</span> · {total}</p>
      </div>

      <div className="grid gap-2 rounded-xl border border-border bg-background p-4 text-sm sm:grid-cols-2">
        <p><span className="text-muted">Order status:</span> <span className="font-semibold text-brand-950">{orderStatusLabel(orderStatus)}</span></p>
        <p><span className="text-muted">Payment:</span> <span className="font-semibold text-brand-950">{paymentStatusLabel(paymentStatus)}</span></p>
      </div>

      {paymentStatus === "paid" ? <div role="status" className="rounded-xl border border-success/20 bg-success/5 p-4 text-sm text-brand-950">
        <p className="font-semibold">Payment confirmed.</p>
        <p className="mt-1 text-muted">Thank you. Your receipt is available below.</p>
      </div> : paymentStatus === "pending_confirmation" ? <div role="status" className="rounded-xl border border-warning/20 bg-warning/5 p-4 text-sm text-brand-950">
        <p className="font-semibold">Payment submitted.</p>
        <p className="mt-1 text-muted">The vendor will review and confirm your payment. You can track the latest status on your order page.</p>
      </div> : <section className="rounded-xl border border-border p-4 text-sm">
        <h2 className="font-bold text-brand-950">Complete your payment</h2>
        {paymentLabel && <p className="mt-1 text-muted">{paymentLabel}</p>}
        {bankDetails && <div className="mt-2 space-y-0.5 text-brand-950">
          <p>{bankDetails.bank_name}</p>
          <p>{bankDetails.account_name}</p>
          <p className="font-semibold">{bankDetails.account_number}</p>
        </div>}
        {paymentInstructions && <p className="mt-2 whitespace-pre-wrap text-brand-950">{paymentInstructions}</p>}
        {paymentType === "bank_transfer" && <p className="mt-3 text-muted">Upload your transfer receipt or bank confirmation so the vendor can verify your payment.</p>}
        {paymentType === "cash_on_delivery" && <p className="mt-3 text-muted">Pay in cash when you receive your order.</p>}
        {paymentType === "custom_instructions" && <p className="mt-3 text-muted">Submit your payment reference on your order page for vendor confirmation.</p>}
      </section>}

      <div className="flex flex-col gap-2 sm:flex-row sm:flex-wrap">
        <a href={paths.order} className={primaryLink}>{orderCta}</a>
        {invoiceNumber && <a href={paths.invoice} className={secondaryLink}>
          <Download className="h-4 w-4" aria-hidden="true" />View invoice
        </a>}
        {receiptNumber && <a href={paths.receipt} className={secondaryLink}>
          <Download className="h-4 w-4" aria-hidden="true" />View receipt
        </a>}
        {whatsappHref && <a href={whatsappHref} target="_blank" rel="noreferrer" className={secondaryLink}>
          <Send className="h-4 w-4" aria-hidden="true" />Send order on WhatsApp
        </a>}
      </div>

      <div className="border-t border-border pt-4 text-center text-sm text-muted">
        <p>Keep this confirmation page for your records. Need help? Contact {storefrontName}.</p>
        {storefrontSlug && <a href={`/s/${encodeURIComponent(storefrontSlug)}`} className="mt-3 inline-flex items-center justify-center gap-2 font-semibold text-accent-700 hover:underline">
          <Store className="h-4 w-4" aria-hidden="true" />Continue shopping
        </a>}
      </div>
      <a href={paths.order} className="flex items-center justify-center gap-2 text-xs font-semibold text-muted hover:text-brand-950">
        <ArrowLeft className="h-3.5 w-3.5" aria-hidden="true" />Back to order details
      </a>
    </Card>
  </main>;
}
