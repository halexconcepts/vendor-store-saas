import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import { AlertCircle, Check, CircleDollarSign, Download, Eye, Loader2, PackageCheck, Plus, RotateCcw, Search, Settings2, X } from "lucide-react";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails, defaultPaymentMethodLabel, nextPaymentMethodLabel, validateBankTransferDetails, type PaymentMethodType } from "../../lib/paymentMethods";
import {
  formatProofBytes,
  paymentProofStatusLabel,
  paymentProofTypeLabel,
  sanitizePaymentProofFilename,
} from "../../lib/orderPaymentProofs";
import { isCurrentStorefrontRequest, type StorefrontRequestScope } from "../../lib/storefrontRequestScope";
import type { DashboardVendor } from "../dashboard/DashboardOverview";

type OrderLine = { id: string; product_name_snapshot: string; variant_name_snapshot: string | null; sku_snapshot: string; quantity: number; line_total_kobo: number; inventory_state: string };
type OrderPayment = { id: string; status: string; reference: string | null; is_current: boolean };
type OrderRow = { id: string; vendor_id: string; storefront_id: string; order_number: string; order_status: string; payment_status: string; allow_unpaid_fulfillment: boolean; confirmed_at: string | null; total_kobo: number; customer_name_snapshot: string; customer_phone_snapshot: string | null; delivery_method: string; placed_at: string; order_items: OrderLine[]; order_payments: OrderPayment[]; invoices: Array<{ id: string; invoice_number: string }>; receipts: Array<{ id: string; receipt_number: string }> };
type Method = { id: string; vendor_id: string; method_type: string; label: string; instructions: string | null; public_config: Record<string, unknown>; is_active: boolean; allow_unpaid_fulfillment: boolean };
type Variant = { id: string; sku: string | null; name: string | null; price_kobo: number; sale_price_kobo: number | null; is_default: boolean; is_active: boolean; deleted_at: string | null };
type Product = { id: string; name: string; product_type: string; status: string; product_variants: Variant[] };
type PaymentProof = { id: string; order_id: string; order_payment_id: string; original_filename: string; content_type: string; size_bytes: number; status: string; uploaded_at: string | null; superseded_at: string | null; rejected_at: string | null; rejection_reason: string | null; created_at: string };
type PaymentEvent = { id: string; order_payment_id: string; order_payment_proof_id: string | null; previous_status: string | null; new_status: string; actor_type: string; actor_user_id: string | null; reference: string | null; note: string | null; created_at: string };
type CartLine = { productId: string; variantId: string; quantity: number };
type Props = { vendors: DashboardVendor[]; selectedVendorId: string; onSelectVendor: (id: string) => void; loadError?: string; onRetry?: () => void };
type ReasonAction = { rpc: "transition_order_status" | "cancel_order" | "restore_returned_order_stock"; params: Record<string, unknown>; title: string; description: string; notice: string };
type ProofPreview = { proof: PaymentProof; url: string; fileName: string };

const emptyLine = (): CartLine => ({ productId: "", variantId: "", quantity: 1 });
const messageOf = (error: unknown) => error instanceof Error ? error.message : "Something went wrong. Please try again.";
const labelize = (value: string) => value.replaceAll("_", " ").replace(/^\w/, (letter) => letter.toUpperCase());
const formatDateTime = (value: string | null) => {
  if (!value) return "—";
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? "—" : date.toLocaleString("en-NG");
};
const isOrderGateOpen = (order: OrderRow) => order.payment_status === "paid" || order.allow_unpaid_fulfillment;
const proofBadgeClass = (status: string) => {
  if (status === "uploaded") return "bg-success/10 text-brand-950";
  if (status === "rejected") return "bg-danger/10 text-danger";
  if (status === "pending") return "bg-warning/10 text-brand-950";
  return "bg-surface text-muted";
};

export default function OrdersManager({ vendors, selectedVendorId, onSelectVendor, loadError, onRetry }: Props) {
  const selectedStorefrontId = vendors.find((vendor) => vendor.id === selectedVendorId)?.storefront?.id ?? "";
  const [orders, setOrders] = useState<OrderRow[]>([]);
  const [proofs, setProofs] = useState<PaymentProof[]>([]);
  const [methods, setMethods] = useState<Method[]>([]);
  const [products, setProducts] = useState<Product[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [search, setSearch] = useState("");
  const [statusFilter, setStatusFilter] = useState("all");
  const [paymentFilter, setPaymentFilter] = useState("all");
  const [showCreate, setShowCreate] = useState(false);
  const [showMethod, setShowMethod] = useState(false);
  const [editingMethodId, setEditingMethodId] = useState<string | null>(null);
  const [customerName, setCustomerName] = useState("");
  const [customerPhone, setCustomerPhone] = useState("");
  const [customerEmail, setCustomerEmail] = useState("");
  const [delivery, setDelivery] = useState("pickup");
  const [address, setAddress] = useState("");
  const [city, setCity] = useState("");
  const [state, setState] = useState("");
  const [paymentMethodId, setPaymentMethodId] = useState("");
  const [channel, setChannel] = useState("manual");
  const [lines, setLines] = useState<CartLine[]>([emptyLine()]);
  const [methodType, setMethodType] = useState("bank_transfer");
  const [methodLabel, setMethodLabel] = useState(defaultPaymentMethodLabel("bank_transfer"));
  const [methodInstructions, setMethodInstructions] = useState("");
  const [bankName, setBankName] = useState("");
  const [accountName, setAccountName] = useState("");
  const [accountNumber, setAccountNumber] = useState("");
  const [reviewOrderId, setReviewOrderId] = useState<string | null>(null);
  const [reviewEvents, setReviewEvents] = useState<PaymentEvent[]>([]);
  const [reviewLoading, setReviewLoading] = useState(false);
  const [reviewError, setReviewError] = useState("");
  const [proofError, setProofError] = useState("");
  const [proofActionId, setProofActionId] = useState("");
  const [rejecting, setRejecting] = useState(false);
  const [rejectReason, setRejectReason] = useState("");
  const [preview, setPreview] = useState<ProofPreview | null>(null);
  const [reasonAction, setReasonAction] = useState<ReasonAction | null>(null);
  const [reasonText, setReasonText] = useState("");
  const [reasonError, setReasonError] = useState("");
  const idempotencyKey = useRef<string | null>(null);
  const requestVersion = useRef(0);
  const currentScope = useRef<StorefrontRequestScope>({ vendorId: selectedVendorId, storefrontId: selectedStorefrontId });
  currentScope.current = { vendorId: selectedVendorId, storefrontId: selectedStorefrontId };

  useEffect(() => {
    const url = preview?.url;
    return () => { if (url) URL.revokeObjectURL(url); };
  }, [preview?.url]);

  const loadData = useCallback(async () => {
    if (!selectedVendorId || !selectedStorefrontId) return;
    const requestScope = { vendorId: selectedVendorId, storefrontId: selectedStorefrontId };
    const version = ++requestVersion.current;
    const isCurrent = () => isCurrentStorefrontRequest(requestScope, currentScope.current, version, requestVersion.current);
    setLoading(true); setError("");
    const db = createSupabaseBrowserClient();
    try {
      await db.rpc("expire_vendor_order_reservations", { p_storefront_id: selectedStorefrontId, p_vendor_id: selectedVendorId, p_limit: 100 });
      const [orderResult, proofResult, methodResult, productResult] = await Promise.all([
        db.from("orders").select("id,vendor_id,storefront_id,order_number,order_status,payment_status,allow_unpaid_fulfillment,confirmed_at,total_kobo,customer_name_snapshot,customer_phone_snapshot,delivery_method,placed_at,order_items!order_items_vendor_id_order_id_fkey(id,product_name_snapshot,variant_name_snapshot,sku_snapshot,quantity,line_total_kobo,inventory_state),order_payments!order_payments_vendor_id_order_id_fkey(id,status,reference,is_current),invoices!invoices_vendor_id_order_id_fkey(id,invoice_number),receipts!receipts_vendor_id_order_id_fkey(id,receipt_number)").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).order("placed_at", { ascending: false }).limit(100),
        db.from("order_payment_proofs").select("id,order_id,order_payment_id,original_filename,content_type,size_bytes,status,uploaded_at,superseded_at,rejected_at,rejection_reason,created_at").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).order("created_at", { ascending: false }).limit(500),
        db.from("vendor_payment_methods").select("id,vendor_id,storefront_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).order("created_at"),
        db.from("products").select("id,name,product_type,status,product_variants!product_variants_vendor_id_product_id_fkey(id,sku,name,price_kobo,sale_price_kobo,is_default,is_active,deleted_at)").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).eq("status", "published").order("name").limit(300),
      ]);
      if (orderResult.error) throw orderResult.error;
      if (proofResult.error) throw proofResult.error;
      if (methodResult.error) throw methodResult.error;
      if (productResult.error) throw productResult.error;
      if (!isCurrent()) return;
      setOrders((orderResult.data ?? []) as unknown as OrderRow[]);
      setProofs((proofResult.data ?? []) as unknown as PaymentProof[]);
      setMethods((methodResult.data ?? []) as unknown as Method[]);
      setProducts((productResult.data ?? []) as unknown as Product[]);
      setPaymentMethodId((current) => current || methodResult.data?.find((method) => method.is_active)?.id || "");
    } catch (caught) { if (isCurrent()) setError(messageOf(caught)); }
    finally { if (isCurrent()) setLoading(false); }
  }, [selectedVendorId, selectedStorefrontId]);

  useEffect(() => { void loadData(); }, [loadData]);

  const proofsByOrder = useMemo(() => {
    const map = new Map<string, PaymentProof[]>();
    for (const proof of proofs) {
      const list = map.get(proof.order_id) ?? [];
      list.push(proof);
      map.set(proof.order_id, list);
    }
    return map;
  }, [proofs]);

  const visibleOrders = useMemo(() => {
    const term = search.trim().toLowerCase();
    return orders.filter((order) => {
      if (statusFilter !== "all" && order.order_status !== statusFilter) return false;
      if (paymentFilter !== "all" && order.payment_status !== paymentFilter) return false;
      return !term || `${order.order_number} ${order.customer_name_snapshot} ${order.customer_phone_snapshot ?? ""} ${order.order_status.replaceAll("_", " ")} ${order.payment_status.replaceAll("_", " ")}`.toLowerCase().includes(term);
    });
  }, [orders, search, statusFilter, paymentFilter]);

  const reviewOrder = reviewOrderId ? orders.find((order) => order.id === reviewOrderId) ?? null : null;
  const reviewProofs = reviewOrder ? proofsByOrder.get(reviewOrder.id) ?? [] : [];
  const currentPayment = reviewOrder?.order_payments?.find((entry) => entry.is_current);

  const selectedProduct = (id: string) => products.find((product) => product.id === id);
  const variantsFor = (productId: string) => (selectedProduct(productId)?.product_variants ?? []).filter((variant) => variant.is_active && !variant.deleted_at);
  const updateLine = (index: number, changes: Partial<CartLine>) => setLines((current) => current.map((line, position) => position === index ? { ...line, ...changes } : line));

  const makeLink = (kind: string, token: string) => `${window.location.origin}/${kind}/${encodeURIComponent(token)}`;
  const showCreatedLinks = (result: Record<string, unknown>, fallbackKind?: "order" | "invoice" | "receipt") => {
    const tokenFor = (kind: "order" | "invoice" | "receipt") => {
      const direct = result[`${kind}_access_token`];
      return typeof direct === "string" ? direct : fallbackKind === kind && typeof result.access_token === "string" ? result.access_token : "";
    };
    const links = [
      tokenFor("order") ? `Order: ${makeLink("order", tokenFor("order"))}` : "",
      tokenFor("invoice") ? `Invoice: ${makeLink("invoice", tokenFor("invoice"))}` : "",
      tokenFor("receipt") ? `Receipt: ${makeLink("receipt", tokenFor("receipt"))}` : "",
    ].filter(Boolean);
    setNotice(links.length ? `Secure links (copy now; tokens are shown once):\n${links.join("\n")}` : "Order updated.");
  };

  const callRpc = async (name: string, params: Record<string, unknown>) => {
    const { data, error: rpcError } = await createSupabaseBrowserClient().rpc(name, params);
    if (rpcError) throw rpcError;
    return data;
  };

  const executeAction = async (name: string, params: Record<string, unknown>, options?: { linkKind?: "order" | "invoice" | "receipt"; notice?: string }) => {
    const data = await callRpc(name, params);
    if (options?.linkKind) showCreatedLinks((data ?? {}) as Record<string, unknown>, options.linkKind);
    else setNotice(options?.notice ?? "Order updated successfully.");
    await loadData();
    return data;
  };

  const runAction = async (name: string, params: Record<string, unknown>, options?: { linkKind?: "order" | "invoice" | "receipt"; notice?: string }) => {
    setBusy(true); setError("");
    try { await executeAction(name, params, options); }
    catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const createOrder = async (event: FormEvent) => {
    event.preventDefault(); setBusy(true); setError("");
    try {
      idempotencyKey.current ??= crypto.randomUUID();
      const validLines = lines.filter((line) => line.productId && line.variantId && line.quantity > 0);
      if (validLines.length === 0) throw new Error("Add at least one product variation.");
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc("create_vendor_order", {
        p_storefront_id: selectedStorefrontId, p_vendor_id: selectedVendorId, p_channel: channel,
        p_customer: { name: customerName, phone: customerPhone || null, email: customerEmail || null },
        p_delivery: { method: delivery, address_line1: address || null, city: city || null, state: state || null },
        p_payment_method_id: paymentMethodId,
        p_lines: validLines.map((line) => ({ product_id: line.productId, variant_id: line.variantId, quantity: line.quantity })),
        p_idempotency_key: idempotencyKey.current,
        p_order_access_token: null,
        p_invoice_access_token: null,
      });
      if (rpcError) throw rpcError;
      idempotencyKey.current = null;
      setShowCreate(false); showCreatedLinks((data ?? {}) as Record<string, unknown>);
      setCustomerName(""); setCustomerPhone(""); setCustomerEmail(""); setAddress(""); setCity(""); setState(""); setLines([emptyLine()]);
      await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const openNewMethod = () => {
    setEditingMethodId(null); setMethodType("bank_transfer"); setMethodLabel(defaultPaymentMethodLabel("bank_transfer"));
    setMethodInstructions(""); setBankName(""); setAccountName(""); setAccountNumber(""); setShowMethod(true);
  };

  const editMethod = (method: Method) => {
    const config = bankTransferDetails(method.public_config);
    setEditingMethodId(method.id); setMethodType(method.method_type); setMethodLabel(method.label);
    setMethodInstructions(method.instructions ?? ""); setBankName(config?.bank_name ?? "");
    setAccountName(config?.account_name ?? ""); setAccountNumber(config?.account_number ?? ""); setShowMethod(true);
  };

  const saveMethod = async (event: FormEvent) => {
    event.preventDefault(); setBusy(true); setError("");
    try {
      const config = methodType === "bank_transfer"
        ? { bank_name: bankName.trim(), account_name: accountName.trim(), account_number: accountNumber.trim() }
        : {};
      if (methodType === "bank_transfer") {
        const validationError = validateBankTransferDetails(config);
        if (validationError) throw new Error(validationError);
      }
      await callRpc("save_vendor_payment_method", {
        p_vendor_id: selectedVendorId, p_storefront_id: selectedStorefrontId, p_method_id: editingMethodId, p_method_type: methodType, p_label: methodLabel,
        p_instructions: methodInstructions || null, p_public_config: config, p_is_active: true,
        p_allow_unpaid: methodType === "cash_on_delivery",
      });
      setShowMethod(false); setEditingMethodId(null); setMethodType("bank_transfer"); setMethodLabel(defaultPaymentMethodLabel("bank_transfer")); setMethodInstructions(""); setBankName(""); setAccountName(""); setAccountNumber("");
      await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const toggleMethod = async (method: Method) => {
    setBusy(true); setError("");
    try {
      await callRpc("save_vendor_payment_method", {
        p_vendor_id: selectedVendorId, p_storefront_id: selectedStorefrontId, p_method_id: method.id,
        p_method_type: method.method_type, p_label: method.label, p_instructions: method.instructions,
        p_public_config: method.public_config, p_is_active: !method.is_active, p_allow_unpaid: method.allow_unpaid_fulfillment,
      });
      await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const shareDoc = async (kind: "invoice" | "receipt", id: string) => {
    await runAction("manage_document_token", { p_kind: kind, p_document_id: id, p_action: "rotate" }, { linkKind: kind });
  };

  const openReasonAction = (action: ReasonAction) => {
    setReasonText(""); setReasonError(""); setReasonAction(action);
  };

  const submitReasonAction = async (event: FormEvent) => {
    event.preventDefault();
    if (!reasonAction) return;
    const reason = reasonText.trim();
    if (!reason) { setReasonError("Enter a reason before continuing."); return; }
    setBusy(true); setReasonError("");
    try {
      await executeAction(reasonAction.rpc, { ...reasonAction.params, p_reason: reason }, { notice: reasonAction.notice });
      setReasonAction(null); setReasonText("");
    } catch (caught) { setReasonError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const requestStatusChange = async (order: OrderRow, nextStatus: string) => {
    if (nextStatus === order.order_status) return;
    setError("");
    if (nextStatus === "cancelled") {
      openReasonAction({
        rpc: "cancel_order", params: { p_storefront_id: selectedStorefrontId, p_order_id: order.id },
        title: `Cancel ${order.order_number}`, description: "Cancelling releases unpaid stock reservations. Paid orders keep their payment record and restore deducted stock.", notice: "Order cancelled.",
      });
      return;
    }
    if (order.order_status === "pending" && nextStatus === "processing") {
      if (isOrderGateOpen(order)) {
        await runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "start_processing", p_reason: null, p_unpaid_override: false }, { notice: "Order is now processing." });
      } else {
        openReasonAction({
          rpc: "transition_order_status", params: { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "start_processing", p_unpaid_override: true },
          title: `Start unpaid order ${order.order_number}`, description: "This order is not paid and its payment method does not allow unpaid fulfilment. This override is permission-checked and recorded.", notice: "Unpaid override recorded. Order is now processing.",
        });
      }
      return;
    }
    if (order.order_status === "processing" && nextStatus === "on_hold") {
      openReasonAction({
        rpc: "transition_order_status", params: { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "put_on_hold", p_unpaid_override: false },
        title: `Put ${order.order_number} on hold`, description: "Reserved stock stays held while the order is paused.", notice: "Order put on hold.",
      });
      return;
    }
    if (order.order_status === "processing" && nextStatus === "completed") {
      await runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "complete", p_reason: null, p_unpaid_override: false }, { notice: "Order completed." });
      return;
    }
    if (order.order_status === "on_hold" && nextStatus === "processing") {
      if (isOrderGateOpen(order) || Boolean(order.confirmed_at)) {
        await runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "resume_processing", p_reason: null, p_unpaid_override: false }, { notice: "Order resumed." });
      } else {
        openReasonAction({
          rpc: "transition_order_status", params: { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "resume_processing", p_unpaid_override: true },
          title: `Resume unpaid order ${order.order_number}`, description: "This order is still unpaid and has no recorded unpaid-fulfilment override. Resuming is permission-checked and recorded.", notice: "Unpaid override recorded. Order resumed.",
        });
      }
    }
  };

  const statusChoicesFor = (order: OrderRow): string[] => {
    if (order.order_status === "pending") return ["pending", "processing", "cancelled"];
    if (order.order_status === "processing") return isOrderGateOpen(order) ? ["processing", "on_hold", "completed", "cancelled"] : ["processing", "on_hold", "cancelled"];
    if (order.order_status === "on_hold") return ["on_hold", "processing", "cancelled"];
    return [order.order_status];
  };

  const statusChoiceLabel = (order: OrderRow, status: string): string => {
    if (status === order.order_status) return labelize(status);
    if (status === "cancelled") return "Cancel order";
    if (status === "completed") return "Complete order";
    if (status === "on_hold") return "Put on hold";
    if (status === "processing") {
      if (order.order_status === "pending") return isOrderGateOpen(order) ? "Start processing" : "Start unpaid (override)";
      if (order.order_status === "on_hold") return isOrderGateOpen(order) || order.confirmed_at ? "Resume processing" : "Resume unpaid (override)";
    }
    return labelize(status);
  };

  const openReview = (order: OrderRow) => {
    setReviewOrderId(order.id); setReviewEvents([]); setReviewError(""); setProofError("");
    setRejecting(false); setRejectReason(""); setReviewLoading(true);
    void (async () => {
      try {
        const { data, error: eventsError } = await createSupabaseBrowserClient()
          .from("order_payment_events")
          .select("id,order_payment_id,order_payment_proof_id,previous_status,new_status,actor_type,actor_user_id,reference,note,created_at")
          .eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).eq("order_id", order.id)
          .order("created_at", { ascending: false }).limit(100);
        if (eventsError) throw eventsError;
        setReviewEvents((data ?? []) as unknown as PaymentEvent[]);
      } catch (caught) { setReviewError(messageOf(caught)); }
      finally { setReviewLoading(false); }
    })();
  };

  const submitReject = async (event: FormEvent) => {
    event.preventDefault();
    if (!reviewOrder) return;
    const reason = rejectReason.trim();
    if (!reason) { setReviewError("Enter a reason for rejecting this payment proof."); return; }
    setBusy(true); setReviewError("");
    try {
      await executeAction("reject_order_payment", { p_storefront_id: selectedStorefrontId, p_order_id: reviewOrder.id, p_reason: reason }, { notice: "Payment rejected. The customer can upload a new proof." });
      setRejecting(false); setRejectReason("");
    } catch (caught) { setReviewError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const confirmPayment = async () => {
    if (!reviewOrder) return;
    setBusy(true); setReviewError("");
    try {
      await executeAction("confirm_order_payment", {
        p_storefront_id: selectedStorefrontId, p_order_id: reviewOrder.id,
        p_reference: currentPayment?.reference ?? null, p_note: "Vendor confirmed payment after proof review",
      }, { linkKind: "receipt" });
      setReviewOrderId(null);
    } catch (caught) { setReviewError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const fetchProofBlob = async (proof: PaymentProof) => {
    setProofActionId(proof.id); setProofError("");
    try {
      const db = createSupabaseBrowserClient();
      const { data: { session }, error: sessionError } = await db.auth.getSession();
      if (sessionError || !session?.access_token) throw new Error("Your session expired. Sign in again to view payment proofs.");
      const response = await fetch(`/api/orders/payment-proofs/${encodeURIComponent(proof.id)}`, {
        headers: { Authorization: `Bearer ${session.access_token}` }, cache: "no-store",
      });
      if (!response.ok) {
        let message = "We couldn't load this payment proof.";
        try { const body = await response.json() as { error?: string }; if (body.error) message = body.error; } catch { /* keep generic message */ }
        throw new Error(message);
      }
      return await response.blob();
    } finally { setProofActionId(""); }
  };

  const viewProof = async (proof: PaymentProof) => {
    try {
      const blob = await fetchProofBlob(proof);
      const url = URL.createObjectURL(blob);
      setPreview({ proof, url, fileName: sanitizePaymentProofFilename(proof.original_filename) ?? "payment-proof" });
    } catch (caught) { setProofError(messageOf(caught)); }
  };

  const downloadProof = async (proof: PaymentProof) => {
    try {
      const blob = await fetchProofBlob(proof);
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url; link.download = sanitizePaymentProofFilename(proof.original_filename) ?? "payment-proof";
      document.body.appendChild(link); link.click(); link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    } catch (caught) { setProofError(messageOf(caught)); }
  };

  if (!vendors.length) return <Card><p className="text-sm text-muted">Create a vendor account before managing orders.</p></Card>;

  return <section className="space-y-5">
    <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
      <div><h2 className="text-2xl font-extrabold text-brand-950">Orders</h2><p className="mt-1 text-sm text-muted">Manage customer orders, payments, fulfilment, invoices, and receipts.</p></div>
      <div className="flex flex-wrap gap-2">
        <Select aria-label="Selected business" value={selectedVendorId} onChange={(event) => onSelectVendor(event.target.value)} className="min-w-44">
          {vendors.map((vendor) => <option key={vendor.id} value={vendor.id}>{vendor.businessName}</option>)}
        </Select>
        <Button variant="outline" onClick={openNewMethod}><Settings2 className="h-4 w-4"/>Payment methods</Button>
        <Button onClick={() => setShowCreate(true)}><Plus className="h-4 w-4"/>Create order</Button>
      </div>
    </div>
    {methods.length > 0 && <Card className="space-y-2">
      <h3 className="font-bold text-brand-950">Customer payment methods</h3>
      {methods.map((method) => <div key={method.id} className="flex flex-wrap items-center justify-between gap-2 border-t border-border py-2 text-sm">
        <span><strong>{method.label}</strong><span className="ml-2 capitalize text-muted">{method.method_type.replaceAll("_", " ")}{method.is_active ? " · active" : " · inactive"}</span></span>
        <div className="flex gap-2"><Button variant="outline" onClick={() => editMethod(method)}>Edit</Button><Button variant="outline" disabled={busy} onClick={() => void toggleMethod(method)}>{method.is_active ? "Disable" : "Enable"}</Button></div>
      </div>)}
    </Card>}
    {loadError && <Card className="border-warning/30"><p className="text-sm text-muted">{loadError}</p>{onRetry && <Button className="mt-3" variant="outline" onClick={onRetry}>Retry</Button>}</Card>}
    {error && <div role="alert" className="flex items-start gap-2 rounded-xl border border-danger/20 bg-danger/5 p-3 text-sm text-danger"><AlertCircle className="mt-0.5 h-4 w-4 shrink-0"/>{error}</div>}
    {notice && <div role="status" className="whitespace-pre-wrap rounded-xl border border-success/20 bg-success/5 p-3 text-sm text-brand-950">{notice}<button className="ml-2 text-muted underline" onClick={() => setNotice("")}>Dismiss</button></div>}
    <Card className="p-3 sm:p-4">
      <div className="grid gap-3 sm:grid-cols-[1fr_190px_190px]">
        <div className="relative"><Search className="absolute left-3 top-1/2 z-10 h-4 w-4 -translate-y-1/2 text-muted" aria-hidden="true"/><Input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search order number, customer, or status" className="pl-9" aria-label="Search orders"/></div>
        <Select aria-label="Filter by order status" value={statusFilter} onChange={(event) => setStatusFilter(event.target.value)}>
          <option value="all">All order statuses</option><option value="pending">Pending</option><option value="processing">Processing</option><option value="on_hold">On hold</option><option value="completed">Completed</option><option value="cancelled">Cancelled</option>
        </Select>
        <Select aria-label="Filter by payment status" value={paymentFilter} onChange={(event) => setPaymentFilter(event.target.value)}>
          <option value="all">All payment statuses</option><option value="unpaid">Unpaid</option><option value="pending_confirmation">Pending confirmation</option><option value="paid">Paid</option>
        </Select>
      </div>
    </Card>
    {loading ? <Card className="flex items-center gap-2"><Loader2 className="h-4 w-4 animate-spin"/>Loading orders…</Card> : visibleOrders.length === 0 ? <Card className="py-10 text-center">
      <PackageCheck className="mx-auto h-8 w-8 text-muted"/><h3 className="mt-3 font-bold text-brand-950">{orders.length ? "No orders match these filters" : "No orders yet"}</h3>
      <p className="mt-1 text-sm text-muted">{orders.length ? "Try another search or clear the filters." : "Create a manual or WhatsApp order to get started."}</p>
      {orders.length > 0 && <Button className="mt-4" variant="outline" onClick={() => { setSearch(""); setStatusFilter("all"); setPaymentFilter("all"); }}>Clear filters</Button>}
    </Card> : <div className="space-y-3">{visibleOrders.map((order) => {
      const orderProofs = proofsByOrder.get(order.id) ?? [];
      const latestProof = orderProofs[0];
      const choices = statusChoicesFor(order);
      const terminal = ["completed", "cancelled"].includes(order.order_status);
      return <Card key={order.id} className="space-y-4 p-4 sm:p-5">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <p className="font-extrabold text-brand-950">{order.order_number}</p>
            <p className="mt-1 text-sm text-muted">{order.customer_name_snapshot}{order.customer_phone_snapshot ? ` · ${order.customer_phone_snapshot}` : ""}</p>
            <p className="mt-1 text-xs text-muted">{formatDateTime(order.placed_at)} · {order.delivery_method}</p>
          </div>
          <div className="flex w-full items-end justify-between gap-3 sm:w-auto sm:flex-col sm:items-end">
            <div className="text-left sm:text-right"><p className="font-extrabold text-brand-950">{formatNairaFromKobo(order.total_kobo)}</p><p className="mt-1 text-xs capitalize text-muted">{labelize(order.order_status)} · {labelize(order.payment_status)}</p></div>
            <div className="w-44"><Select aria-label={`Order status for ${order.order_number}`} value={order.order_status} disabled={busy || terminal} onChange={(event) => void requestStatusChange(order, event.target.value)} className="py-2 text-xs">
              {choices.map((status) => <option key={status} value={status} disabled={status === order.order_status}>{statusChoiceLabel(order, status)}</option>)}
            </Select></div>
          </div>
        </div>
        <div className="divide-y divide-border rounded-lg border border-border">{order.order_items?.map((line) => <div key={line.id} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2 text-sm"><span>{line.product_name_snapshot}{line.variant_name_snapshot ? ` · ${line.variant_name_snapshot}` : ""} × {line.quantity}</span><span className="font-semibold">{formatNairaFromKobo(line.line_total_kobo)}</span></div>)}</div>
        {latestProof && <div className="flex flex-wrap items-center gap-2 rounded-lg bg-surface px-3 py-2 text-xs text-muted">
          <span className={`rounded-full px-2 py-0.5 font-semibold ${proofBadgeClass(latestProof.status)}`}>{paymentProofStatusLabel(latestProof.status)}</span>
          <span>Payment proof: <strong className="font-semibold text-brand-950">{latestProof.original_filename}</strong> · {formatProofBytes(latestProof.size_bytes)}</span>
          {latestProof.status === "rejected" && latestProof.rejection_reason && <span className="w-full text-danger">Reason: {latestProof.rejection_reason}</span>}
        </div>}
        <div className="flex flex-wrap gap-2">
          <Button disabled={busy} variant="outline" onClick={() => openReview(order)}><Eye className="h-4 w-4"/>Payment &amp; proofs</Button>
          {order.order_status !== "cancelled" && <Button disabled={busy} variant="outline" onClick={() => void runAction("manage_order_access_token", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "rotate" }, { linkKind: "order" })}>Share order</Button>}
          {order.invoices?.[0] && <Button disabled={busy} variant="outline" onClick={() => void shareDoc("invoice", order.invoices[0].id)}>Share invoice</Button>}
          {order.receipts?.[0] && <Button disabled={busy} variant="outline" onClick={() => void shareDoc("receipt", order.receipts[0].id)}>Share receipt</Button>}
          {order.order_status === "completed" && order.payment_status === "paid" && order.order_items?.filter((line) => line.inventory_state === "deducted").map((line) => <Button key={line.id} disabled={busy} variant="outline" onClick={() => openReasonAction({
            rpc: "restore_returned_order_stock", params: { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_order_item_id: line.id },
            title: `Restore returned stock · ${order.order_number}`, description: `Confirm ${line.quantity} returned unit(s) of ${line.product_name_snapshot}. Stock restoration is recorded once per item.`, notice: "Returned stock restored.",
          })}><RotateCcw className="h-4 w-4"/>Restore returned stock</Button>)}
        </div>
      </Card>;
    })}</div>}

    {showCreate && <Modal title="Create order" description="Prices and stock are calculated securely from this vendor’s catalogue." onClose={() => setShowCreate(false)} footer={<div className="flex justify-end gap-2"><Button variant="outline" onClick={() => setShowCreate(false)}>Close</Button><Button type="submit" form="create-order" disabled={busy || !paymentMethodId}>{busy ? <Loader2 className="h-4 w-4 animate-spin"/> : <Plus className="h-4 w-4"/>}Save order</Button></div>}>
      <form id="create-order" onSubmit={createOrder} className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-2"><Input label="Customer name" required value={customerName} onChange={(event) => setCustomerName(event.target.value)}/><Input label="Phone" value={customerPhone} onChange={(event) => setCustomerPhone(event.target.value)}/><Input label="Email" type="email" value={customerEmail} onChange={(event) => setCustomerEmail(event.target.value)}/><Select label="Order channel" value={channel} onChange={(event) => setChannel(event.target.value)}><option value="manual">Manual</option><option value="whatsapp">WhatsApp</option></Select></div>
        <div className="grid gap-3 sm:grid-cols-2"><Select label="Delivery method" value={delivery} onChange={(event) => setDelivery(event.target.value)}><option value="pickup">Pickup</option><option value="delivery">Delivery</option><option value="digital">Digital</option></Select><Select label="Customer payment method" required value={paymentMethodId} onChange={(event) => setPaymentMethodId(event.target.value)}><option value="">Select a method</option>{methods.filter((method) => method.is_active).map((method) => <option key={method.id} value={method.id}>{method.label}</option>)}</Select></div>
        {delivery === "delivery" && <div className="grid gap-3 sm:grid-cols-3"><Input label="Address" required value={address} onChange={(event) => setAddress(event.target.value)}/><Input label="City" required value={city} onChange={(event) => setCity(event.target.value)}/><Input label="State" required value={state} onChange={(event) => setState(event.target.value)}/></div>}
        <div className="space-y-3"><div className="flex items-center justify-between"><h3 className="font-bold text-brand-950">Items</h3><Button type="button" variant="outline" onClick={() => setLines((current) => [...current, emptyLine()])}><Plus className="h-4 w-4"/>Add item</Button></div>{lines.map((line, index) => <div key={index} className="grid gap-2 rounded-lg border border-border p-3 sm:grid-cols-[1fr_1fr_100px_auto]"><Select aria-label="Product" value={line.productId} onChange={(event) => { const productId = event.target.value; const first = variantsFor(productId)[0]; updateLine(index, { productId, variantId: first?.id ?? "" }); }}><option value="">Choose product</option>{products.map((product) => <option key={product.id} value={product.id}>{product.name}</option>)}</Select><Select aria-label="Variation" value={line.variantId} onChange={(event) => updateLine(index, { variantId: event.target.value })}><option value="">Choose variation</option>{variantsFor(line.productId).map((variant) => <option key={variant.id} value={variant.id}>{variant.name || variant.sku || "Default"} · {formatNairaFromKobo(variant.sale_price_kobo ?? variant.price_kobo)}</option>)}</Select><Input aria-label="Quantity" type="number" min={1} max={1000} value={line.quantity} onChange={(event) => updateLine(index, { quantity: Number(event.target.value) })}/><Button type="button" variant="outline" aria-label="Remove item" onClick={() => setLines((current) => current.length > 1 ? current.filter((_, position) => position !== index) : [emptyLine()])}><X className="h-4 w-4"/></Button></div>)}</div>
      </form>
    </Modal>}

    {showMethod && <Modal title={editingMethodId ? "Edit payment method" : "Add payment method"} description="Customer order payment methods are separate from Zụta subscription payments." onClose={() => { setShowMethod(false); setEditingMethodId(null); }} footer={<div className="flex justify-end gap-2"><Button variant="outline" onClick={() => { setShowMethod(false); setEditingMethodId(null); }}>Close</Button><Button type="submit" form="payment-method" disabled={busy}>Save method</Button></div>}>
      <form id="payment-method" onSubmit={saveMethod} className="space-y-4"><Select label="Method type" value={methodType} onChange={(event) => { const nextType = event.target.value as PaymentMethodType; setMethodLabel((current) => nextPaymentMethodLabel(current, methodType as PaymentMethodType, nextType)); setMethodType(nextType); }}><option value="bank_transfer">Bank transfer</option><option value="cash_on_delivery">Cash on delivery</option><option value="custom_instructions">Custom instructions</option></Select><Input label="Customer-facing label" required maxLength={80} value={methodLabel} onChange={(event) => setMethodLabel(event.target.value)}/>{methodType === "bank_transfer" && <div className="grid gap-3 sm:grid-cols-2"><Input label="Bank name" required minLength={2} maxLength={100} value={bankName} onChange={(event) => setBankName(event.target.value)}/><Input label="Account name" required minLength={2} maxLength={100} value={accountName} onChange={(event) => setAccountName(event.target.value)}/><Input label="Account number" required inputMode="numeric" pattern="[0-9 -]{10,12}" minLength={10} maxLength={12} value={accountNumber} onChange={(event) => setAccountNumber(event.target.value)}/></div>}<label className="block space-y-1.5 text-sm font-medium text-brand-950">Instructions<textarea className="min-h-24 w-full rounded-lg border border-border bg-white px-3 py-2" maxLength={2000} value={methodInstructions} onChange={(event) => setMethodInstructions(event.target.value)}/></label>{methodType === "cash_on_delivery" && <p className="text-xs text-muted">Cash on delivery permits fulfilment before payment; stock stays reserved until cash is confirmed.</p>}</form>
    </Modal>}

    {reviewOrder && <Modal title={`Payment & proofs · ${reviewOrder.order_number}`} description={`${reviewOrder.customer_name_snapshot} · ${formatNairaFromKobo(reviewOrder.total_kobo)}`} onClose={() => { setReviewOrderId(null); setRejecting(false); setRejectReason(""); }} size="lg" footer={<div className="flex justify-end"><Button variant="outline" onClick={() => { setReviewOrderId(null); setRejecting(false); setRejectReason(""); }}>Close</Button></div>}>
      <div className="space-y-5">
        <dl className="grid gap-3 rounded-xl bg-white p-4 text-sm sm:grid-cols-2">
          <div><dt className="text-xs font-semibold uppercase tracking-wide text-muted">Order status</dt><dd className="mt-1 font-semibold text-brand-950">{labelize(reviewOrder.order_status)}</dd></div>
          <div><dt className="text-xs font-semibold uppercase tracking-wide text-muted">Payment status</dt><dd className="mt-1 font-semibold text-brand-950">{labelize(reviewOrder.payment_status)}</dd></div>
          <div><dt className="text-xs font-semibold uppercase tracking-wide text-muted">Current payment attempt</dt><dd className="mt-1 font-semibold text-brand-950">{currentPayment ? labelize(currentPayment.status) : "None"}</dd></div>
          <div><dt className="text-xs font-semibold uppercase tracking-wide text-muted">Transfer reference</dt><dd className="mt-1 break-words font-semibold text-brand-950">{currentPayment?.reference || "Not provided"}</dd></div>
        </dl>
        {reviewError && <p role="alert" className="rounded-lg bg-danger/10 p-3 text-sm text-danger">{reviewError}</p>}
        {reviewOrder.payment_status !== "paid" && reviewOrder.order_status !== "cancelled" && !rejecting && <div className="flex flex-wrap gap-2">
          <Button disabled={busy} variant="secondary" onClick={() => void confirmPayment()}><CircleDollarSign className="h-4 w-4"/>{busy ? "Confirming…" : "Confirm payment"}</Button>
          {reviewOrder.payment_status === "pending_confirmation" && <Button disabled={busy} variant="outline" onClick={() => { setRejecting(true); setRejectReason(""); setReviewError(""); }}><X className="h-4 w-4"/>Reject payment</Button>}
        </div>}
        {rejecting && <form onSubmit={submitReject} className="space-y-3 rounded-xl border border-danger/20 bg-danger/5 p-4">
          <label htmlFor="reject-payment-reason" className="block text-sm font-semibold text-brand-950">Reason for rejecting this payment proof</label>
          <textarea id="reject-payment-reason" required maxLength={500} value={rejectReason} onChange={(event) => setRejectReason(event.target.value)} placeholder="Explain what was wrong with the proof so the customer can correct it." className="min-h-24 w-full rounded-lg border border-border bg-white px-3 py-2 text-sm text-brand-950" />
          <p className="text-xs text-muted">The customer sees this reason on their secure order page and can upload a new proof.</p>
          <div className="flex flex-wrap gap-2"><Button type="submit" variant="danger" disabled={busy}>{busy ? "Rejecting…" : "Reject payment"}</Button><Button type="button" variant="outline" disabled={busy} onClick={() => { setRejecting(false); setRejectReason(""); setReviewError(""); }}>Cancel</Button></div>
        </form>}

        <section className="space-y-3">
          <h3 className="font-bold text-brand-950">Payment proofs</h3>
          {proofError && <p role="alert" className="rounded-lg bg-danger/10 p-3 text-sm text-danger">{proofError}</p>}
          {reviewProofs.length === 0 ? <p className="rounded-lg border border-dashed border-border p-4 text-sm text-muted">No payment proof has been uploaded for this order.</p> : <div className="space-y-2">{reviewProofs.map((proof) => {
            const viewable = ["uploaded", "rejected", "superseded"].includes(proof.status);
            const working = proofActionId === proof.id;
            return <div key={proof.id} className="rounded-xl border border-border bg-white p-3">
              <div className="flex flex-wrap items-start justify-between gap-3">
                <div className="min-w-0">
                  <p className="break-words text-sm font-semibold text-brand-950">{proof.original_filename}</p>
                  <p className="mt-1 text-xs text-muted">{paymentProofTypeLabel(proof.content_type)} · {formatProofBytes(proof.size_bytes)} · Uploaded {formatDateTime(proof.uploaded_at ?? proof.created_at)}</p>
                </div>
                <span className={`rounded-full px-2.5 py-1 text-xs font-semibold ${proofBadgeClass(proof.status)}`}>{paymentProofStatusLabel(proof.status)}</span>
              </div>
              {proof.status === "rejected" && proof.rejection_reason && <p className="mt-2 rounded-lg bg-danger/5 p-2 text-xs text-danger">Rejected {formatDateTime(proof.rejected_at)}: {proof.rejection_reason}</p>}
              {proof.status === "superseded" && <p className="mt-2 text-xs text-muted">Replaced {formatDateTime(proof.superseded_at)} by a newer proof.</p>}
              {viewable && <div className="mt-3 flex flex-wrap gap-2">
                <Button variant="outline" className="px-3 py-2" disabled={Boolean(proofActionId)} onClick={() => void viewProof(proof)}>{working ? <Loader2 className="h-4 w-4 animate-spin"/> : <Eye className="h-4 w-4"/>}View</Button>
                <Button variant="outline" className="px-3 py-2" disabled={Boolean(proofActionId)} onClick={() => void downloadProof(proof)}>{working ? <Loader2 className="h-4 w-4 animate-spin"/> : <Download className="h-4 w-4"/>}Download</Button>
              </div>}
            </div>;
          })}</div>}
        </section>

        <section className="space-y-3">
          <h3 className="font-bold text-brand-950">Payment history</h3>
          {reviewLoading ? <p className="flex items-center gap-2 text-sm text-muted"><Loader2 className="h-4 w-4 animate-spin"/>Loading payment history…</p> : reviewEvents.length === 0 ? <p className="rounded-lg border border-dashed border-border p-4 text-sm text-muted">No payment history recorded yet.</p> : <ol className="space-y-2">{reviewEvents.map((event) => <li key={event.id} className="rounded-lg border border-border bg-white p-3 text-sm">
            <div className="flex flex-wrap items-center justify-between gap-2"><p className="font-semibold text-brand-950">{event.previous_status ? `${labelize(event.previous_status)} → ` : ""}{labelize(event.new_status)}</p><p className="text-xs text-muted">{formatDateTime(event.created_at)}</p></div>
            <p className="mt-1 text-xs text-muted">{labelize(event.actor_type)}{event.reference ? ` · Ref: ${event.reference}` : ""}{event.note ? ` · ${event.note}` : ""}</p>
          </li>)}</ol>}
        </section>
      </div>
    </Modal>}

    {preview && <Modal title={preview.fileName} description={`${paymentProofTypeLabel(preview.proof.content_type)} · ${formatProofBytes(preview.proof.size_bytes)}`} onClose={() => setPreview(null)} size="xl" footer={<div className="flex flex-wrap justify-end gap-2"><a href={preview.url} download={preview.fileName} className="inline-flex items-center justify-center gap-2 rounded-lg border border-border bg-white px-5 py-3 text-sm font-semibold text-brand-950 hover:bg-gray-50"><Download className="h-4 w-4"/>Download</a><Button variant="outline" onClick={() => setPreview(null)}>Close</Button></div>}>
      {preview.proof.content_type.startsWith("image/") ? <img src={preview.url} alt={`Payment proof ${preview.fileName}`} className="mx-auto max-h-[70vh] w-auto max-w-full rounded-lg border border-border object-contain" /> : <div className="rounded-xl border border-border bg-white p-8 text-center"><p className="font-semibold text-brand-950">PDF payment proof</p><p className="mt-2 text-sm text-muted">Open the PDF in a new tab to review it, or download it from the button below.</p><a href={preview.url} target="_blank" rel="noopener noreferrer" className="mt-4 inline-flex items-center justify-center rounded-lg bg-brand-950 px-5 py-3 text-sm font-semibold text-white hover:bg-brand-800">Open PDF</a></div>}
    </Modal>}

    {reasonAction && <Modal title={reasonAction.title} description={reasonAction.description} onClose={() => { if (!busy) { setReasonAction(null); setReasonText(""); setReasonError(""); } }} size="sm" footer={<div className="flex justify-end gap-2"><Button variant="outline" disabled={busy} onClick={() => { setReasonAction(null); setReasonText(""); setReasonError(""); }}>Close</Button><Button type="submit" form="reason-action-form" disabled={busy}>{busy ? <Loader2 className="h-4 w-4 animate-spin"/> : <Check className="h-4 w-4"/>}Confirm</Button></div>}>
      <form id="reason-action-form" onSubmit={submitReasonAction} className="space-y-3">
        <label htmlFor="reason-action-text" className="block text-sm font-semibold text-brand-950">Reason (required)</label>
        <textarea id="reason-action-text" required maxLength={500} value={reasonText} onChange={(event) => setReasonText(event.target.value)} className="min-h-28 w-full rounded-lg border border-border bg-white px-3 py-2 text-sm text-brand-950" />
        <p className="text-xs text-muted">This reason is recorded in the Order history.</p>
        {reasonError && <p role="alert" className="text-sm text-danger">{reasonError}</p>}
      </form>
    </Modal>}
  </section>;
}
