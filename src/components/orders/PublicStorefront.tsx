import { useEffect, useMemo, useRef, useState, type CSSProperties, type FormEvent } from "react";
import { AlertCircle, Loader2, Plus, ShoppingBag, Trash2 } from "lucide-react";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import { formatNairaFromKobo } from "../../lib/catalog";
import { bankTransferDetails, paymentMethodInstructions } from "../../lib/paymentMethods";
import {
  availableFulfillmentMethods,
  defaultFulfillmentMethod,
  deliveryFeeKobo,
  parsePublicStorefrontSettings,
  whatsappUrl,
  type FulfillmentMethod,
  type PublicStorefrontSettings,
} from "../../lib/publicStorefront";
import {
  contrastTextColor,
  normalizeHexColor,
  publicSocialLinks,
} from "../../lib/storefrontConfiguration";
import {
  checkoutDraftMatches,
  clearPendingCheckout,
  createPendingCheckout,
  loadPendingCheckout,
  normalizeCheckoutDraft,
  orderJourneyPaths,
  savePendingCheckout,
  type CheckoutDraft,
  type PendingCheckout,
} from "../../lib/orderJourney";

type Variant = {
  id: string;
  name: string | null;
  sku: string | null;
  price_kobo: number;
  sale_price_kobo: number | null;
  is_default: boolean;
  is_active: boolean;
  deleted_at: string | null;
  in_stock: boolean;
  purchasable: boolean;
};
type Product = { id: string; name: string; product_type: string; short_description: string | null; product_variants: Variant[] };
type Method = { id: string; method_type: string; label: string; instructions: string | null; public_config: Record<string, unknown> };
type CartLine = { product_id: string; variant_id: string; quantity: number };
type Props = { slug: string };
const messageOf = (error: unknown) => error instanceof Error ? error.message : "We couldn't complete the request. Please try again.";

function checkoutStorage(): Storage | null {
  try {
    return window.sessionStorage;
  } catch {
    return null;
  }
}

export default function PublicStorefront({ slug }: Props) {
  const [storefrontId, setStorefrontId] = useState("");
  const [storeName, setStoreName] = useState("");
  const [tagline, setTagline] = useState("");
  const [about, setAbout] = useState("");
  const [settings, setSettings] = useState<PublicStorefrontSettings | null>(null);
  const [products, setProducts] = useState<Product[]>([]);
  const [methods, setMethods] = useState<Method[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [result, setResult] = useState<Record<string, unknown> | null>(null);
  const [lines, setLines] = useState<CartLine[]>([]);
  const [customerName, setCustomerName] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [methodId, setMethodId] = useState("");
  const [delivery, setDelivery] = useState<FulfillmentMethod | "">("pickup");
  const [address, setAddress] = useState("");
  const [city, setCity] = useState("");
  const [region, setRegion] = useState("");
  const pendingCheckoutRef = useRef<PendingCheckout | null>(null);
  const socialLinks = useMemo(() => settings ? publicSocialLinks(settings.social_links) : [], [settings]);
  const brandPrimary = normalizeHexColor(settings?.brand_primary_color);
  const brandAccent = normalizeHexColor(settings?.brand_accent_color) ?? brandPrimary;
  const headerIsMinimal = settings?.theme_key === "minimal";
  const headerText = headerIsMinimal ? "#111827" : contrastTextColor(brandPrimary);
  const headerStyle: CSSProperties = {
    backgroundColor: headerIsMinimal ? "#FFFFFF" : brandPrimary ?? "#111827",
    color: headerText,
    ...(headerIsMinimal && brandPrimary ? { borderBottom: `4px solid ${brandPrimary}` } : {}),
  };
  const accentStyle = brandAccent
    ? ({ "--color-accent-500": brandAccent, "--color-accent-600": brandAccent } as CSSProperties)
    : undefined;
  const contactPhone = settings?.contact_phone?.trim() ?? "";
  const contactEmail = settings?.contact_email?.trim() ?? "";
  const whatsappHref = whatsappUrl(settings?.whatsapp_number);

  useEffect(() => {
    if (!settings) return;
    const previousTitle = document.title;
    const descriptionMeta = document.head.querySelector<HTMLMetaElement>('meta[name="description"]');
    const previousDescription = descriptionMeta?.getAttribute("content") ?? null;
    const themeColorMeta = document.head.querySelector<HTMLMetaElement>('meta[name="theme-color"]');
    const previousThemeColor = themeColorMeta?.getAttribute("content") ?? null;
    const seoTitle = settings.seo_title?.trim();
    const seoDescription = settings.seo_description?.trim();
    document.title = seoTitle || `${storeName || "Storefront"} | Zụta`;
    if (seoDescription && descriptionMeta) descriptionMeta.setAttribute("content", seoDescription);
    if (brandPrimary && themeColorMeta) {
      themeColorMeta.setAttribute("content", headerIsMinimal ? "#111827" : brandPrimary);
    }
    return () => {
      document.title = previousTitle;
      if (descriptionMeta) {
        if (previousDescription === null) descriptionMeta.removeAttribute("content");
        else descriptionMeta.setAttribute("content", previousDescription);
      }
      if (themeColorMeta) {
        if (previousThemeColor === null) themeColorMeta.removeAttribute("content");
        else themeColorMeta.setAttribute("content", previousThemeColor);
      }
    };
  }, [settings, storeName, brandPrimary, headerIsMinimal]);

  useEffect(() => {
    let cancelled = false;
    setLoading(true);
    setError("");
    setResult(null);
    setSettings(null);
    setProducts([]);
    setMethods([]);
    setLines([]);
    pendingCheckoutRef.current = null;
    void (async () => {
      const db = createSupabaseBrowserClient();
      const { data: storefrontData, error: storeError } = await db.rpc("get_public_storefront", { p_slug: slug });
      if (cancelled) return;
      const storefront = storefrontData as { id?: unknown; vendor_id?: unknown; display_name?: unknown; tagline?: unknown; about?: unknown; status?: unknown } | null;
      if (storeError || !storefront || typeof storefront.id !== "string" || typeof storefront.vendor_id !== "string" || storefront.status !== "published") {
        setError("This storefront is unavailable.");
        setLoading(false);
        return;
      }
      const currentVendorId = storefront.vendor_id;
      const currentStorefrontId = storefront.id;
      setStorefrontId(currentStorefrontId);
      setStoreName(typeof storefront.display_name === "string" ? storefront.display_name : "Store");
      setTagline(typeof storefront.tagline === "string" ? storefront.tagline : "");
      setAbout(typeof storefront.about === "string" ? storefront.about : "");
      const [productResult, settingsResult, methodResult] = await Promise.all([
        db.rpc("get_public_storefront_catalog", { p_slug: slug }),
        db.rpc("get_public_storefront_settings", { p_slug: slug }),
        db.from("storefront_payment_methods_public").select("id,method_type,label,instructions,public_config").eq("vendor_id", currentVendorId).eq("storefront_id", currentStorefrontId),
      ]);
      if (cancelled) return;
      const publicCatalog = productResult.data as { storefront_id?: string; products?: Product[] } | null;
      const publicSettings = parsePublicStorefrontSettings(settingsResult.data, {
        storefrontId: currentStorefrontId,
        vendorId: currentVendorId,
      });
      if (
        productResult.error
        || settingsResult.error
        || methodResult.error
        || !publicSettings
        || publicCatalog?.storefront_id !== currentStorefrontId
      ) {
        setSettings(null);
        setProducts([]);
        setMethods([]);
        setError("We couldn't load this storefront. Please refresh and try again.");
        setLoading(false);
        return;
      }
      const publicProducts = (publicCatalog.products ?? []).filter((product) => product.product_type !== "digital");
      const publicMethods = (methodResult.data ?? []) as unknown as Method[];
      setSettings(publicSettings);
      setProducts(publicProducts);
      setMethods(publicMethods);
      setMethodId(publicMethods[0]?.id ?? "");
      setDelivery(defaultFulfillmentMethod(publicSettings) ?? "");

      const storage = checkoutStorage();
      const pending = loadPendingCheckout(storage, currentStorefrontId);
      if (pending) {
        const payload = pending.payload;
        const productsByIdForRestore = new Map(publicProducts.map((product) => [product.id, product]));
        const hasRepresentableDetails = payload.customer.note == null
          && payload.delivery.recipient_name == null
          && payload.delivery.recipient_phone == null
          && payload.delivery.address_line2 == null
          && payload.delivery.landmark == null
          && payload.delivery.notes == null;
        const canRestoreLines = payload.lines.every((line) => {
          const product = productsByIdForRestore.get(line.product_id);
          const variant = product?.product_variants.find((entry) => entry.id === line.variant_id);
          return Boolean(variant && variant.is_active && !variant.deleted_at && variant.purchasable);
        });
        const canRestoreMethod = publicMethods.some((method) => method.id === payload.paymentMethodId)
          && availableFulfillmentMethods(publicSettings).includes(payload.delivery.method);
        if (hasRepresentableDetails && canRestoreLines && canRestoreMethod) {
          pendingCheckoutRef.current = pending;
          setCustomerName(payload.customer.name);
          setPhone(payload.customer.phone ?? "");
          setEmail(payload.customer.email ?? "");
          setMethodId(payload.paymentMethodId);
          setDelivery(payload.delivery.method);
          setAddress(payload.delivery.address_line1 ?? "");
          setCity(payload.delivery.city ?? "");
          setRegion(payload.delivery.state ?? "");
          setLines(payload.lines.map((line) => ({ ...line })));
        } else {
          clearPendingCheckout(storage, currentStorefrontId);
        }
      }
      setLoading(false);
    })();
    return () => { cancelled = true; };
  }, [slug]);

  const productsById = useMemo(() => new Map(products.map((product) => [product.id, product])), [products]);
  const effectivePrice = (product: Product, variant: Variant) => variant.sale_price_kobo ?? variant.price_kobo;
  const availableMethods = useMemo(() => settings ? availableFulfillmentMethods(settings) : [], [settings]);
  const subtotalKobo = useMemo(() => lines.reduce((sum, line) => {
    const product = productsById.get(line.product_id);
    const variant = product?.product_variants.find((entry) => entry.id === line.variant_id);
    return product && variant ? sum + effectivePrice(product, variant) * line.quantity : sum;
  }, 0), [lines, productsById]);
  const deliveryFee = settings && delivery === "delivery" ? deliveryFeeKobo(settings, subtotalKobo) : 0;
  const selectedMethod = methods.find((method) => method.id === methodId) ?? null;
  const selectedBankDetails = selectedMethod?.method_type === "bank_transfer"
    ? bankTransferDetails(selectedMethod.public_config)
    : null;
  const add = (product: Product, variant: Variant) => {
    if (!variant.purchasable) return;
    setLines((current) => {
      const existing = current.find((line) => line.variant_id === variant.id);
      if (existing) return current.map((line) => line.variant_id === variant.id ? { ...line, quantity: line.quantity + 1 } : line);
      return [...current, { product_id: product.id, variant_id: variant.id, quantity: 1 }];
    });
  };
  const checkout = async (event: FormEvent) => {
    event.preventDefault();
    if (!delivery || availableMethods.length === 0) {
      setError("This storefront is not accepting delivery or pickup orders right now.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      const draft: CheckoutDraft | null = normalizeCheckoutDraft({
        storefrontId,
        paymentMethodId: methodId,
        customer: {
          name: customerName,
          phone: phone.trim() || null,
          email: email.trim() || null,
          note: null,
        },
        delivery: {
          method: delivery,
          recipient_name: null,
          recipient_phone: null,
          address_line1: address.trim() || null,
          address_line2: null,
          city: city.trim() || null,
          state: region.trim() || null,
          landmark: null,
          notes: null,
        },
        lines,
      });
      if (!draft) throw new Error("Please check your checkout details and try again.");
      let pending = pendingCheckoutRef.current;
      if (!pending || !checkoutDraftMatches(pending, draft)) {
        pending = createPendingCheckout(draft);
        pendingCheckoutRef.current = pending;
      }
      const storage = checkoutStorage();
      savePendingCheckout(storage, pending);
      const response = await fetch("/api/orders/checkout", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          storefrontId: pending.payload.storefrontId,
          paymentMethodId: pending.payload.paymentMethodId,
          idempotencyKey: pending.payload.idempotencyKey,
          customer: pending.payload.customer,
          delivery: pending.payload.delivery,
          lines: pending.payload.lines,
          orderAccessToken: pending.access.orderAccessToken,
          invoiceAccessToken: pending.access.invoiceAccessToken,
        }),
      });
      const result = await response.json() as Record<string, unknown> & { error?: string };
      if (!response.ok) throw new Error(result.error || "We couldn't place this order.");
      const paths = orderJourneyPaths(pending.access.orderAccessToken);
      if (!paths) throw new Error("We couldn't open your order confirmation. Please try again.");
      clearPendingCheckout(storage, storefrontId);
      pendingCheckoutRef.current = null;
      setLines([]);
      setResult(result);
      window.location.assign(paths.thankYou);
    } catch (caught) {
      setError(messageOf(caught));
    } finally {
      setBusy(false);
    }
  };

  if (loading) return <Card className="mx-auto mt-10 flex max-w-5xl items-center gap-2"><Loader2 className="h-4 w-4 animate-spin"/>Loading storefront…</Card>;
  if (!settings) return <Card className="mx-auto mt-10 max-w-2xl text-center"><AlertCircle className="mx-auto h-7 w-7 text-danger"/><h1 className="mt-3 text-xl font-bold text-brand-950">Storefront unavailable</h1><p className="mt-2 text-sm text-muted">{error || "This storefront is unavailable."}</p></Card>;
  if (result) {
    const fallbackPaths = orderJourneyPaths(typeof result.order_access_token === "string" ? result.order_access_token : "");
    return <Card className="mx-auto mt-10 max-w-2xl space-y-4 text-center">
      <ShoppingBag className="mx-auto h-8 w-8 text-success" aria-hidden="true" />
      <h1 className="text-2xl font-extrabold text-brand-950">Order received</h1>
      <p className="text-sm text-muted">Order {String(result.order_number)} · {formatNairaFromKobo(Number(result.total_kobo))}</p>
      <p className="text-sm text-muted">Copy these secure links now. Tokens are shown once.</p>
      {fallbackPaths && <div className="space-y-2 text-left text-sm">
        <p><strong>Order confirmation:</strong> <a className="break-all text-accent-700 underline" href={fallbackPaths.thankYou}>{fallbackPaths.thankYou}</a></p>
        <p><strong>Order details:</strong> <a className="break-all text-accent-700 underline" href={fallbackPaths.order}>{fallbackPaths.order}</a></p>
        <p><strong>Invoice:</strong> <a className="break-all text-accent-700 underline" href={fallbackPaths.invoice}>{fallbackPaths.invoice}</a></p>
      </div>}
    </Card>;
  }

  return <main className="mx-auto max-w-6xl space-y-6 px-4 py-8 sm:px-6" style={accentStyle} data-theme={settings.theme_key || "classic"}>
    <header className={`rounded-2xl px-5 py-8 sm:px-8 ${headerIsMinimal ? "border border-border" : ""}`} style={headerStyle}><p className="text-xs font-bold uppercase tracking-widest opacity-70">Online storefront</p><h1 className="mt-2 text-3xl font-extrabold">{storeName}</h1>{tagline&&<p className="mt-2 text-lg opacity-80">{tagline}</p>}{about&&<p className="mt-4 max-w-3xl text-sm leading-6 opacity-80">{about}</p>}</header>
    {settings.announcement&&<p className="rounded-xl border border-border bg-background p-3 text-sm text-brand-950"><strong>Announcement:</strong> {settings.announcement}</p>}
    {error&&<p role="alert" className="rounded-xl border border-danger/20 bg-danger/5 p-3 text-sm text-danger">{error}</p>}
    <div className="grid gap-6 lg:grid-cols-[1fr_380px]">
      <section className="grid gap-3 sm:grid-cols-2">{products.map((product)=>{const variants=product.product_variants.filter((variant)=>variant.is_active&&!variant.deleted_at);return <Card key={product.id} className="space-y-3"><h2 className="font-bold text-brand-950">{product.name}</h2>{product.short_description&&<p className="text-sm text-muted">{product.short_description}</p>}{variants.map((variant)=><div key={variant.id} className="flex items-center justify-between gap-2 border-t border-border pt-2 text-sm"><span>{variant.name||variant.sku||"Default"}<span className="ml-2 font-semibold">{formatNairaFromKobo(effectivePrice(product,variant))}</span></span><Button type="button" variant="outline" disabled={!variant.purchasable} onClick={()=>add(product,variant)}>{variant.purchasable?<><Plus className="h-4 w-4"/>Add</>: "Out of stock"}</Button></div>)}</Card>;})}{products.length===0&&<Card className="sm:col-span-2 text-center text-sm text-muted">No products are available right now.</Card>}</section>
      <Card className="h-fit space-y-4"><h2 className="text-xl font-extrabold text-brand-950">Checkout</h2>{lines.length===0?<p className="text-sm text-muted">Add products to your order.</p>:<div className="space-y-2">{lines.map((line)=>{const product=productsById.get(line.product_id);const variant=product?.product_variants.find((entry)=>entry.id===line.variant_id);return <div key={line.variant_id} className="flex items-center justify-between gap-2 border-b border-border pb-2 text-sm"><span>{product?.name} × {line.quantity}<span className="block text-xs text-muted">{formatNairaFromKobo(variant?effectivePrice(product!,variant)*line.quantity:0)}</span></span><button type="button" aria-label={`Remove ${product?.name}`} onClick={()=>setLines((current)=>current.filter((item)=>item.variant_id!==line.variant_id))}><Trash2 className="h-4 w-4 text-muted"/></button></div>;})}<div className="space-y-1 border-t border-border pt-2 text-sm"><p className="flex justify-between"><span>Subtotal</span><span>{formatNairaFromKobo(subtotalKobo)}</span></p>{delivery==="delivery"&&<><p className="flex justify-between"><span>Delivery</span><span>{deliveryFee>0?formatNairaFromKobo(deliveryFee):"Free"}</span></p><p className="flex justify-between font-semibold"><span>Total</span><span>{formatNairaFromKobo(subtotalKobo+deliveryFee)}</span></p></>}</div></div>}
        <form onSubmit={checkout} className="space-y-3"><Input label="Full name" required value={customerName} onChange={(event)=>setCustomerName(event.target.value)}/><Input label="Phone" value={phone} onChange={(event)=>setPhone(event.target.value)}/><Input label="Email" type="email" value={email} onChange={(event)=>setEmail(event.target.value)}/>{availableMethods.length===0?<p role="alert" className="rounded-xl border border-danger/20 bg-danger/5 p-3 text-sm text-danger">This storefront is not accepting delivery or pickup orders right now.</p>:<Select label="Delivery or pickup" value={delivery} onChange={(event)=>setDelivery(event.target.value as FulfillmentMethod)}>{availableMethods.map((method)=><option key={method} value={method}>{method==="delivery"?"Delivery":"Pickup"}</option>)}</Select>}{delivery==="delivery"&&<><Input label="Address" required value={address} onChange={(event)=>setAddress(event.target.value)}/><Input label="City" required value={city} onChange={(event)=>setCity(event.target.value)}/><Input label="State" required value={region} onChange={(event)=>setRegion(event.target.value)}/></>}<Select label="Payment method" required value={methodId} onChange={(event)=>setMethodId(event.target.value)}><option value="">Choose payment method</option>{methods.map((method)=><option key={method.id} value={method.id}>{method.label}</option>)}</Select>{selectedBankDetails&&<div className="rounded-lg border border-border bg-background p-3 text-sm"><p className="font-semibold text-brand-950">Bank transfer details</p><p className="mt-1">{selectedBankDetails.bank_name}</p><p>{selectedBankDetails.account_name}</p><p className="font-semibold">{selectedBankDetails.account_number}</p></div>}{selectedMethod&&paymentMethodInstructions(selectedMethod.method_type,selectedMethod.instructions)&&<p className="text-xs text-muted">{paymentMethodInstructions(selectedMethod.method_type,selectedMethod.instructions)}</p>}<Button fullWidth disabled={busy||lines.length===0||!methodId||availableMethods.length===0||!delivery}>{busy?<Loader2 className="h-4 w-4 animate-spin"/>:<ShoppingBag className="h-4 w-4"/>}Place order</Button></form>
      </Card>
    </div>
    {(contactPhone || contactEmail || whatsappHref || socialLinks.length > 0) && <section aria-label="Contact and social links" className="flex flex-wrap items-center gap-x-4 gap-y-2 rounded-xl border border-border bg-surface p-4 text-sm"><span className="font-semibold text-brand-950">Contact</span>{contactPhone && <a className="text-accent-600 hover:underline" href={`tel:${contactPhone.replace(/[^\d+]/g, "")}`}>{contactPhone}</a>}{contactEmail && <a className="break-all text-accent-600 hover:underline" href={`mailto:${contactEmail}`}>{contactEmail}</a>}{whatsappHref && <a className="font-semibold text-accent-600 hover:underline" href={whatsappHref} target="_blank" rel="noreferrer">WhatsApp</a>}{socialLinks.map((link) => <a key={link.key} className="font-semibold text-accent-600 hover:underline" href={link.url} target="_blank" rel="noreferrer">{link.label}</a>)}</section>}
    {(settings.shipping_policy||settings.return_policy)&&<section className="grid gap-3 sm:grid-cols-2">{settings.shipping_policy&&<Card><h2 className="font-bold text-brand-950">Shipping policy</h2><p className="mt-2 whitespace-pre-line text-sm text-muted">{settings.shipping_policy}</p></Card>}{settings.return_policy&&<Card><h2 className="font-bold text-brand-950">Return policy</h2><p className="mt-2 whitespace-pre-line text-sm text-muted">{settings.return_policy}</p></Card>}</section>}
  </main>;
}
