import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import { AlertCircle, Check, CircleDollarSign, Loader2, PackageCheck, Plus, RefreshCw, RotateCcw, Search, Settings2, Truck, X } from "lucide-react";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails, defaultPaymentMethodLabel, nextPaymentMethodLabel, validateBankTransferDetails, type PaymentMethodType } from "../../lib/paymentMethods";
import { isCurrentStorefrontRequest, type StorefrontRequestScope } from "../../lib/storefrontRequestScope";
import type { DashboardVendor } from "../dashboard/DashboardOverview";

type OrderLine = { id: string; product_name_snapshot: string; variant_name_snapshot: string | null; sku_snapshot: string; quantity: number; line_total_kobo: number; inventory_state: string };
type OrderRow = { id: string; vendor_id: string; storefront_id: string; order_number: string; order_status: string; payment_status: string; allow_unpaid_fulfillment: boolean; confirmed_at: string | null; total_kobo: number; customer_name_snapshot: string; customer_phone_snapshot: string | null; delivery_method: string; placed_at: string; order_items: OrderLine[]; order_payments: Array<{ id: string; status: string; reference: string | null; is_current: boolean }>; invoices: Array<{ id: string; invoice_number: string }>; receipts: Array<{ id: string; receipt_number: string }> };
type Method = { id: string; vendor_id: string; method_type: string; label: string; instructions: string | null; public_config: Record<string, unknown>; is_active: boolean; allow_unpaid_fulfillment: boolean };
type Variant = { id: string; sku: string | null; name: string | null; price_kobo: number; sale_price_kobo: number | null; is_default: boolean; is_active: boolean; deleted_at: string | null };
type Product = { id: string; name: string; product_type: string; status: string; product_variants: Variant[] };
type CartLine = { productId: string; variantId: string; quantity: number };
type Props = { vendors: DashboardVendor[]; selectedVendorId: string; onSelectVendor: (id: string) => void; loadError?: string; onRetry?: () => void };

const emptyLine = (): CartLine => ({ productId: "", variantId: "", quantity: 1 });
const messageOf = (error: unknown) => error instanceof Error ? error.message : "Something went wrong. Please try again.";

export default function OrdersManager({ vendors, selectedVendorId, onSelectVendor, loadError, onRetry }: Props) {
  const selectedStorefrontId = vendors.find((vendor) => vendor.id === selectedVendorId)?.storefront?.id ?? "";
  const [orders, setOrders] = useState<OrderRow[]>([]);
  const [methods, setMethods] = useState<Method[]>([]);
  const [products, setProducts] = useState<Product[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [search, setSearch] = useState("");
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
  const idempotencyKey = useRef<string | null>(null);
  const requestVersion = useRef(0);
  const currentScope = useRef<StorefrontRequestScope>({ vendorId: selectedVendorId, storefrontId: selectedStorefrontId });
  currentScope.current = { vendorId: selectedVendorId, storefrontId: selectedStorefrontId };

  const loadData = useCallback(async () => {
    if (!selectedVendorId || !selectedStorefrontId) return;
    const requestScope = { vendorId: selectedVendorId, storefrontId: selectedStorefrontId };
    const version = ++requestVersion.current;
    const isCurrent = () => isCurrentStorefrontRequest(requestScope, currentScope.current, version, requestVersion.current);
    setLoading(true); setError("");
    const db = createSupabaseBrowserClient();
    try {
      await db.rpc("expire_vendor_order_reservations", { p_storefront_id: selectedStorefrontId, p_vendor_id: selectedVendorId, p_limit: 100 });
      const [orderResult, methodResult, productResult] = await Promise.all([
        db.from("orders").select("id,vendor_id,storefront_id,order_number,order_status,payment_status,allow_unpaid_fulfillment,confirmed_at,total_kobo,customer_name_snapshot,customer_phone_snapshot,delivery_method,placed_at,order_items!order_items_vendor_id_order_id_fkey(id,product_name_snapshot,variant_name_snapshot,sku_snapshot,quantity,line_total_kobo,inventory_state),order_payments!order_payments_vendor_id_order_id_fkey(id,status,reference,is_current),invoices!invoices_vendor_id_order_id_fkey(id,invoice_number),receipts!receipts_vendor_id_order_id_fkey(id,receipt_number)").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).order("placed_at", { ascending: false }).limit(100),
        db.from("vendor_payment_methods").select("id,vendor_id,storefront_id,method_type,label,instructions,public_config,is_active,allow_unpaid_fulfillment").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).order("created_at"),
        db.from("products").select("id,name,product_type,status,product_variants!product_variants_vendor_id_product_id_fkey(id,sku,name,price_kobo,sale_price_kobo,is_default,is_active,deleted_at)").eq("vendor_id", selectedVendorId).eq("storefront_id", selectedStorefrontId).eq("status", "published").order("name").limit(300),
      ]);
      if (orderResult.error) throw orderResult.error;
      if (methodResult.error) throw methodResult.error;
      if (productResult.error) throw productResult.error;
      if (!isCurrent()) return;
      setOrders((orderResult.data ?? []) as unknown as OrderRow[]);
      setMethods((methodResult.data ?? []) as unknown as Method[]);
      setProducts((productResult.data ?? []) as unknown as Product[]);
      setPaymentMethodId((current) => current || methodResult.data?.find((method) => method.is_active)?.id || "");
    } catch (caught) { if (isCurrent()) setError(messageOf(caught)); }
    finally { if (isCurrent()) setLoading(false); }
  }, [selectedVendorId, selectedStorefrontId]);

  useEffect(() => { void loadData(); }, [loadData]);

  const visibleOrders = useMemo(() => {
    const term = search.trim().toLowerCase();
    return orders.filter((order) => !term || `${order.order_number} ${order.customer_name_snapshot} ${order.customer_phone_snapshot ?? ""} ${order.order_status.replaceAll("_", " ")} ${order.payment_status.replaceAll("_", " ")}`.toLowerCase().includes(term));
  }, [orders, search]);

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
      });
      if (rpcError) throw rpcError;
      idempotencyKey.current = null;
      setShowCreate(false); showCreatedLinks((data ?? {}) as Record<string, unknown>);
      setCustomerName(""); setCustomerPhone(""); setCustomerEmail(""); setAddress(""); setCity(""); setState(""); setLines([emptyLine()]);
      await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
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
      const { error: rpcError } = await createSupabaseBrowserClient().rpc("save_vendor_payment_method", {
        p_vendor_id: selectedVendorId, p_storefront_id: selectedStorefrontId, p_method_id: editingMethodId, p_method_type: methodType, p_label: methodLabel,
        p_instructions: methodInstructions || null, p_public_config: config, p_is_active: true,
        p_allow_unpaid: methodType === "cash_on_delivery",
      });
      if (rpcError) throw rpcError;
      setShowMethod(false); setEditingMethodId(null); setMethodType("bank_transfer"); setMethodLabel(defaultPaymentMethodLabel("bank_transfer")); setMethodInstructions(""); setBankName(""); setAccountName(""); setAccountNumber(""); await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const runAction = async (name: string, params: Record<string, unknown>, linkKind?: "order" | "invoice" | "receipt") => {
    setBusy(true); setError("");
    try {
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc(name, params);
      if (rpcError) throw rpcError;
      if (linkKind) showCreatedLinks((data ?? {}) as Record<string, unknown>, linkKind); else setNotice("Order updated successfully.");
      await loadData();
    } catch (caught) { setError(messageOf(caught)); }
    finally { setBusy(false); }
  };

  const shareDoc = async (kind: "invoice" | "receipt", id: string) => {
    await runAction("manage_document_token", { p_kind: kind, p_document_id: id, p_action: "rotate" }, kind);
  };

  if (!vendors.length) return <Card><p className="text-sm text-muted">Create a vendor account before managing orders.</p></Card>;

  return <section className="space-y-5">
    <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
      <div><h2 className="text-2xl font-extrabold text-brand-950">Orders</h2><p className="mt-1 text-sm text-muted">Manage customer orders, payments, fulfilment, invoices, and receipts.</p></div>
      <div className="flex flex-wrap gap-2">
        <Select aria-label="Selected business" value={selectedVendorId} onChange={(event) => onSelectVendor(event.target.value)} className="min-w-44">
          {vendors.map((vendor) => <option key={vendor.id} value={vendor.id}>{vendor.businessName}</option>)}
        </Select>
        <Button variant="outline" onClick={() => { setEditingMethodId(null); setMethodType("bank_transfer"); setMethodLabel(defaultPaymentMethodLabel("bank_transfer")); setMethodInstructions(""); setBankName(""); setAccountName(""); setAccountNumber(""); setShowMethod(true); }}><Settings2 className="h-4 w-4"/>Payment methods</Button>
        <Button onClick={() => setShowCreate(true)}><Plus className="h-4 w-4"/>Create order</Button>
      </div>
    </div>
    {methods.length > 0 && <Card className="space-y-2"><h3 className="font-bold text-brand-950">Customer payment methods</h3>{methods.map((method) => <div key={method.id} className="flex flex-wrap items-center justify-between gap-2 border-t border-border py-2 text-sm"><span><strong>{method.label}</strong><span className="ml-2 capitalize text-muted">{method.method_type.replaceAll("_", " ")}{method.is_active ? " · active" : " · inactive"}</span></span><div className="flex gap-2"><Button variant="outline" onClick={()=>{const config=bankTransferDetails(method.public_config);setEditingMethodId(method.id);setMethodType(method.method_type);setMethodLabel(method.label);setMethodInstructions(method.instructions??"");setBankName(config?.bank_name??"");setAccountName(config?.account_name??"");setAccountNumber(config?.account_number??"");setShowMethod(true);}}>Edit</Button><Button variant="outline" disabled={busy} onClick={()=>void createSupabaseBrowserClient().rpc("save_vendor_payment_method",{p_vendor_id:selectedVendorId,p_storefront_id:selectedStorefrontId,p_method_id:method.id,p_method_type:method.method_type,p_label:method.label,p_instructions:method.instructions,p_public_config:method.public_config,p_is_active:!method.is_active,p_allow_unpaid:method.allow_unpaid_fulfillment}).then(({error:rpcError})=>{if(rpcError)setError(messageOf(rpcError));else void loadData();})}>{method.is_active?"Disable":"Enable"}</Button></div></div>)}</Card>}
    {loadError && <Card className="border-warning/30"><p className="text-sm text-muted">{loadError}</p>{onRetry && <Button className="mt-3" variant="outline" onClick={onRetry}>Retry</Button>}</Card>}
    {error && <div role="alert" className="flex items-start gap-2 rounded-xl border border-danger/20 bg-danger/5 p-3 text-sm text-danger"><AlertCircle className="mt-0.5 h-4 w-4 shrink-0"/>{error}</div>}
    {notice && <div role="status" className="whitespace-pre-wrap rounded-xl border border-success/20 bg-success/5 p-3 text-sm text-brand-950">{notice}<button className="ml-2 text-muted underline" onClick={() => setNotice("")}>Dismiss</button></div>}
    <Card className="p-3 sm:p-4"><div className="relative"><Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted"/><Input value={search} onChange={(event) => setSearch(event.target.value)} placeholder="Search order number, customer, or status" className="pl-9"/></div></Card>
    {loading ? <Card className="flex items-center gap-2"><Loader2 className="h-4 w-4 animate-spin"/>Loading orders…</Card> : visibleOrders.length === 0 ? <Card className="py-10 text-center"><PackageCheck className="mx-auto h-8 w-8 text-muted"/><h3 className="mt-3 font-bold text-brand-950">No orders yet</h3><p className="mt-1 text-sm text-muted">Create a manual or WhatsApp order to get started.</p></Card> : <div className="space-y-3">{visibleOrders.map((order) => {
      const payment = order.order_payments?.find((entry) => entry.is_current);
      const gateOpen = order.payment_status === "paid" || order.allow_unpaid_fulfillment;
      return <Card key={order.id} className="space-y-4 p-4 sm:p-5">
        <div className="flex flex-wrap items-start justify-between gap-3"><div><p className="font-extrabold text-brand-950">{order.order_number}</p><p className="mt-1 text-sm text-muted">{order.customer_name_snapshot}{order.customer_phone_snapshot ? ` · ${order.customer_phone_snapshot}` : ""}</p><p className="mt-1 text-xs text-muted">{new Date(order.placed_at).toLocaleString("en-NG")} · {order.delivery_method}</p></div><div className="text-right"><p className="font-extrabold text-brand-950">{formatNairaFromKobo(order.total_kobo)}</p><p className="mt-1 text-xs capitalize text-muted">{order.order_status.replaceAll("_", " ")} · {order.payment_status.replaceAll("_", " ")}</p></div></div>
        <div className="divide-y divide-border rounded-lg border border-border">{order.order_items?.map((line) => <div key={line.id} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2 text-sm"><span>{line.product_name_snapshot}{line.variant_name_snapshot ? ` · ${line.variant_name_snapshot}` : ""} × {line.quantity}</span><span className="font-semibold">{formatNairaFromKobo(line.line_total_kobo)}</span></div>)}</div>
        <div className="flex flex-wrap gap-2">
          {order.payment_status !== "paid" && order.order_status !== "cancelled" && <Button disabled={busy} variant="secondary" onClick={() => void runAction("confirm_order_payment", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_reference: payment?.reference ?? null, p_note: "Vendor confirmed offline payment" }, "receipt")}><CircleDollarSign className="h-4 w-4"/>Confirm payment</Button>}
          {order.order_status === "pending" && gateOpen && <Button disabled={busy} onClick={() => void runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "start_processing", p_reason: null, p_unpaid_override: false })}><PackageCheck className="h-4 w-4"/>Start processing</Button>}
          {order.order_status === "pending" && !gateOpen && <Button disabled={busy} variant="outline" onClick={() => { const reason=window.prompt("Why are you starting this unpaid order? This override is permission-checked and recorded."); if(reason?.trim()) void runAction("transition_order_status",{p_storefront_id:selectedStorefrontId,p_order_id:order.id,p_action:"start_processing",p_reason:reason,p_unpaid_override:true}); }}>Start unpaid (audited override)</Button>}
          {order.order_status === "processing" && <Button disabled={busy} variant="outline" onClick={() => { const reason=window.prompt("Why is this order being put on hold?"); if(reason?.trim()) void runAction("transition_order_status",{p_storefront_id:selectedStorefrontId,p_order_id:order.id,p_action:"put_on_hold",p_reason:reason,p_unpaid_override:false}); }}><Truck className="h-4 w-4"/>Put on hold</Button>}
          {order.order_status === "processing" && gateOpen && <Button disabled={busy} onClick={() => void runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "complete", p_reason: null, p_unpaid_override: false })}><Check className="h-4 w-4"/>Complete order</Button>}
          {order.order_status === "on_hold" && (gateOpen || order.confirmed_at) && <Button disabled={busy} onClick={() => void runAction("transition_order_status", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "resume_processing", p_reason: null, p_unpaid_override: false })}><PackageCheck className="h-4 w-4"/>Resume processing</Button>}
          {order.order_status === "on_hold" && !gateOpen && !order.confirmed_at && <Button disabled={busy} variant="outline" onClick={() => { const reason=window.prompt("Why are you resuming this unpaid order? This override is permission-checked and recorded."); if(reason?.trim()) void runAction("transition_order_status",{p_storefront_id:selectedStorefrontId,p_order_id:order.id,p_action:"resume_processing",p_reason:reason,p_unpaid_override:true}); }}>Resume unpaid (audited override)</Button>}
          {["pending","processing","on_hold"].includes(order.order_status) && <Button disabled={busy} variant="danger" onClick={() => { const reason=window.prompt("Why is this order being cancelled?"); if(reason?.trim()) void runAction("cancel_order",{p_storefront_id:selectedStorefrontId,p_order_id:order.id,p_reason:reason}); }}><X className="h-4 w-4"/>Cancel</Button>}
          {order.order_status !== "cancelled" && <Button disabled={busy} variant="outline" onClick={() => void runAction("manage_order_access_token", { p_storefront_id: selectedStorefrontId, p_order_id: order.id, p_action: "rotate" }, "order")}>Share order</Button>}
          {order.invoices?.[0] && <Button disabled={busy} variant="outline" onClick={() => void shareDoc("invoice",order.invoices[0].id)}>Share invoice</Button>}
          {order.receipts?.[0] && <Button disabled={busy} variant="outline" onClick={() => void shareDoc("receipt",order.receipts[0].id)}>Share receipt</Button>}
          {order.order_status === "completed" && order.payment_status === "paid" && order.order_items?.filter((line) => line.inventory_state === "deducted").map((line) => <Button key={line.id} disabled={busy} variant="outline" onClick={() => { const reason=window.prompt(`Confirm ${line.quantity} returned unit(s) of ${line.product_name_snapshot}. Reason:`); if(reason?.trim()) void runAction("restore_returned_order_stock",{p_storefront_id:selectedStorefrontId,p_order_id:order.id,p_order_item_id:line.id,p_reason:reason}); }}><RotateCcw className="h-4 w-4"/>Restore returned stock</Button>)}
        </div>
      </Card>;
    })}</div>}

    {showCreate && <Modal title="Create order" description="Prices and stock are calculated securely from this vendor’s catalogue." onClose={() => setShowCreate(false)} footer={<div className="flex justify-end gap-2"><Button variant="outline" onClick={() => setShowCreate(false)}>Close</Button><Button type="submit" form="create-order" disabled={busy || !paymentMethodId}>{busy ? <Loader2 className="h-4 w-4 animate-spin"/> : <Plus className="h-4 w-4"/>}Save order</Button></div>}>
      <form id="create-order" onSubmit={createOrder} className="space-y-4">
        <div className="grid gap-3 sm:grid-cols-2"><Input label="Customer name" required value={customerName} onChange={(event) => setCustomerName(event.target.value)}/><Input label="Phone" value={customerPhone} onChange={(event) => setCustomerPhone(event.target.value)}/><Input label="Email" type="email" value={customerEmail} onChange={(event) => setCustomerEmail(event.target.value)}/><Select label="Order channel" value={channel} onChange={(event) => setChannel(event.target.value)}><option value="manual">Manual</option><option value="whatsapp">WhatsApp</option></Select></div>
        <div className="grid gap-3 sm:grid-cols-2"><Select label="Delivery method" value={delivery} onChange={(event) => setDelivery(event.target.value)}><option value="pickup">Pickup</option><option value="delivery">Delivery</option><option value="digital">Digital</option></Select><Select label="Customer payment method" required value={paymentMethodId} onChange={(event) => setPaymentMethodId(event.target.value)}><option value="">Select a method</option>{methods.filter((method) => method.is_active).map((method) => <option key={method.id} value={method.id}>{method.label}</option>)}</Select></div>
        {delivery === "delivery" && <div className="grid gap-3 sm:grid-cols-3"><Input label="Address" required value={address} onChange={(event) => setAddress(event.target.value)}/><Input label="City" required value={city} onChange={(event) => setCity(event.target.value)}/><Input label="State" required value={state} onChange={(event) => setState(event.target.value)}/></div>}
        <div className="space-y-3"><div className="flex items-center justify-between"><h3 className="font-bold text-brand-950">Items</h3><Button type="button" variant="outline" onClick={() => setLines((current) => [...current, emptyLine()])}><Plus className="h-4 w-4"/>Add item</Button></div>{lines.map((line,index) => <div key={index} className="grid gap-2 rounded-lg border border-border p-3 sm:grid-cols-[1fr_1fr_100px_auto]"><Select aria-label="Product" value={line.productId} onChange={(event) => { const productId=event.target.value; const first=variantsFor(productId)[0]; updateLine(index,{productId,variantId:first?.id ?? ""}); }}><option value="">Choose product</option>{products.map((product)=><option key={product.id} value={product.id}>{product.name}</option>)}</Select><Select aria-label="Variation" value={line.variantId} onChange={(event)=>updateLine(index,{variantId:event.target.value})}><option value="">Choose variation</option>{variantsFor(line.productId).map((variant)=><option key={variant.id} value={variant.id}>{variant.name||variant.sku||"Default"} · {formatNairaFromKobo(variant.sale_price_kobo??variant.price_kobo)}</option>)}</Select><Input aria-label="Quantity" type="number" min={1} max={1000} value={line.quantity} onChange={(event)=>updateLine(index,{quantity:Number(event.target.value)})}/><Button type="button" variant="outline" aria-label="Remove item" onClick={()=>setLines((current)=>current.length>1?current.filter((_,position)=>position!==index):[emptyLine()])}><X className="h-4 w-4"/></Button></div>)}</div>
      </form>
    </Modal>}

    {showMethod && <Modal title={editingMethodId?"Edit payment method":"Add payment method"} description="Customer order payment methods are separate from Zụta subscription payments." onClose={()=>{setShowMethod(false);setEditingMethodId(null);}} footer={<div className="flex justify-end gap-2"><Button variant="outline" onClick={()=>{setShowMethod(false);setEditingMethodId(null);}}>Close</Button><Button type="submit" form="payment-method" disabled={busy}>Save method</Button></div>}>
      <form id="payment-method" onSubmit={saveMethod} className="space-y-4"><Select label="Method type" value={methodType} onChange={(event)=>{const nextType=event.target.value as PaymentMethodType;setMethodLabel((current)=>nextPaymentMethodLabel(current,methodType as PaymentMethodType,nextType));setMethodType(nextType);}}><option value="bank_transfer">Bank transfer</option><option value="cash_on_delivery">Cash on delivery</option><option value="custom_instructions">Custom instructions</option></Select><Input label="Customer-facing label" required maxLength={80} value={methodLabel} onChange={(event)=>setMethodLabel(event.target.value)}/>{methodType==="bank_transfer"&&<div className="grid gap-3 sm:grid-cols-2"><Input label="Bank name" required minLength={2} maxLength={100} value={bankName} onChange={(event)=>setBankName(event.target.value)}/><Input label="Account name" required minLength={2} maxLength={100} value={accountName} onChange={(event)=>setAccountName(event.target.value)}/><Input label="Account number" required inputMode="numeric" pattern="[0-9 -]{10,12}" minLength={10} maxLength={12} value={accountNumber} onChange={(event)=>setAccountNumber(event.target.value)}/></div>}<label className="block space-y-1.5 text-sm font-medium text-brand-950">Instructions<textarea className="min-h-24 w-full rounded-lg border border-border bg-white px-3 py-2" maxLength={2000} value={methodInstructions} onChange={(event)=>setMethodInstructions(event.target.value)}/></label>{methodType==="cash_on_delivery"&&<p className="text-xs text-muted">Cash on delivery permits fulfilment before payment; stock stays reserved until cash is confirmed.</p>}</form>
    </Modal>}
  </section>;
}
