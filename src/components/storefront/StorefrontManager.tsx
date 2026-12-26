import { useEffect, useState } from "react";
import type { FormEvent } from "react";
import { ExternalLink, Loader2, Store } from "lucide-react";
import type {
  DashboardStorefront,
  DashboardVendor,
} from "../dashboard/DashboardOverview";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Select from "../ui/Select";
import Textarea from "../ui/Textarea";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  initialStorefrontSlugState,
  storefrontSlugAfterInput,
  storefrontSlugAfterNameChange,
} from "../../lib/storefrontSlug";
import {
  SOCIAL_LINK_FIELDS,
  STOREFRONT_THEME_OPTIONS,
  buildStorefrontSettingsPatch,
  formatNairaInputFromKobo,
  mergeSocialLinks,
  parseOptionalHexColor,
  parseStorefrontSettingsRow,
} from "../../lib/storefrontConfiguration";

type StorefrontManagerProps = {
  vendor: DashboardVendor | null;
  vendors: DashboardVendor[];
  onSelectVendor: (vendorId: string) => void;
  onStorefrontUpdated?: (patch: Partial<DashboardStorefront>) => void;
};

function socialInputValues(socialLinks: Record<string, unknown>): Record<string, string> {
  const values: Record<string, string> = {};
  for (const field of SOCIAL_LINK_FIELDS) {
    const existing = socialLinks[field.key];
    values[field.key] = typeof existing === "string" ? existing : "";
  }
  return values;
}

function pickerValue(value: string, fallback: string): string {
  const parsed = parseOptionalHexColor(value);
  return parsed.ok && parsed.value ? parsed.value : fallback;
}

function BrandColorField({
  label,
  value,
  fallback,
  hint,
  onChange,
}: {
  label: string;
  value: string;
  fallback: string;
  hint: string;
  onChange: (value: string) => void;
}) {
  return (
    <div className="space-y-2">
      <label className="block text-sm font-semibold text-brand-950">{label}</label>
      <div className="flex items-start gap-2">
        <input
          type="color"
          aria-label={`Pick ${label.toLowerCase()}`}
          value={pickerValue(value, fallback)}
          onChange={(event) => onChange(event.target.value.toUpperCase())}
          className="h-11 w-14 shrink-0 cursor-pointer rounded-lg border border-border bg-white p-1"
        />
        <Input
          aria-label={`${label} hex value`}
          value={value}
          onChange={(event) => onChange(event.target.value)}
          placeholder={fallback}
          maxLength={7}
          pattern="#[0-9A-Fa-f]{6}"
        />
      </div>
      <p className="text-xs text-muted">{hint}</p>
    </div>
  );
}

export default function StorefrontManager({
  vendor,
  vendors,
  onSelectVendor,
  onStorefrontUpdated,
}: StorefrontManagerProps) {
  const storefront = vendor?.storefront;
  const [name, setName] = useState(storefront?.displayName ?? "");
  const [tagline, setTagline] = useState("");
  const [about, setAbout] = useState("");
  const [whatsapp, setWhatsapp] = useState("");
  const [contactEmail, setContactEmail] = useState("");
  const [contactPhone, setContactPhone] = useState("");
  const [announcement, setAnnouncement] = useState("");
  const [shippingPolicy, setShippingPolicy] = useState("");
  const [returnPolicy, setReturnPolicy] = useState("");
  const [seoTitle, setSeoTitle] = useState("");
  const [seoDescription, setSeoDescription] = useState("");
  const [brandPrimaryColor, setBrandPrimaryColor] = useState("");
  const [brandAccentColor, setBrandAccentColor] = useState("");
  const [themeKey, setThemeKey] = useState("");
  const [socialValues, setSocialValues] = useState<Record<string, string>>({});
  const [slugState, setSlugState] = useState(() => initialStorefrontSlugState(storefront?.displayName ?? "", storefront?.slug));
  const slug = slugState.slug;
  const [deliveryEnabled, setDeliveryEnabled] = useState(false);
  const [pickupEnabled, setPickupEnabled] = useState(true);
  const [flatDeliveryFeeInput, setFlatDeliveryFeeInput] = useState("0");
  const [freeDeliveryThresholdInput, setFreeDeliveryThresholdInput] = useState("");
  const [settingsLoaded, setSettingsLoaded] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const canManage = vendor?.canManageStorefront ?? false;

  useEffect(() => {
    setError("");
    setNotice("");
    setName(storefront?.displayName ?? "");
    setSlugState(initialStorefrontSlugState(storefront?.displayName ?? "", storefront?.id ? storefront.slug : undefined));
    setTagline(storefront?.tagline ?? "");
    setAbout(storefront?.about ?? "");
    setWhatsapp(storefront?.whatsappNumber ?? "");
    setContactEmail(storefront?.contactEmail ?? "");
    setContactPhone(storefront?.contactPhone ?? "");
    setAnnouncement(storefront?.announcement ?? "");
    setShippingPolicy(storefront?.shippingPolicy ?? "");
    setReturnPolicy(storefront?.returnPolicy ?? "");
    setSeoTitle(storefront?.seoTitle ?? "");
    setSeoDescription(storefront?.seoDescription ?? "");
    setBrandPrimaryColor(storefront?.brandPrimaryColor ?? "");
    setBrandAccentColor(storefront?.brandAccentColor ?? "");
    setThemeKey(storefront?.themeKey ?? "");
    setSocialValues(socialInputValues(storefront?.socialLinks ?? {}));
  }, [vendor?.id, storefront?.id]);

  useEffect(() => {
    setSlugState((current) => storefrontSlugAfterNameChange(current, name));
  }, [name]);

  useEffect(() => {
    setSettingsLoaded(false);
    setDeliveryEnabled(false);
    setPickupEnabled(true);
    setFlatDeliveryFeeInput("0");
    setFreeDeliveryThresholdInput("");
    if (!vendor || !storefront || storefront.deletedAt) return;

    let cancelled = false;

    async function loadSettings() {
      const { data, error: queryError } = await createSupabaseBrowserClient()
        .from("storefront_settings")
        .select("delivery_enabled,pickup_enabled,flat_delivery_fee_kobo,free_delivery_threshold_kobo")
        .eq("vendor_id", vendor.id)
        .eq("storefront_id", storefront.id)
        .maybeSingle();
      if (cancelled) return;
      if (queryError) {
        setError("We couldn't load this Storefront's delivery and pickup settings.");
        return;
      }
      const parsed = parseStorefrontSettingsRow(data);
      if (!parsed) {
        setError("We couldn't read this Storefront's delivery and pickup settings.");
        return;
      }
      setDeliveryEnabled(parsed.deliveryEnabled);
      setPickupEnabled(parsed.pickupEnabled);
      setFlatDeliveryFeeInput(formatNairaInputFromKobo(parsed.flatDeliveryFeeKobo));
      setFreeDeliveryThresholdInput(formatNairaInputFromKobo(parsed.freeDeliveryThresholdKobo));
      setSettingsLoaded(true);
    }

    void loadSettings().catch(() => {
      if (!cancelled) {
        setError("We couldn't load this Storefront's delivery and pickup settings.");
      }
    });
    return () => {
      cancelled = true;
    };
  }, [vendor?.id, storefront?.id, storefront?.deletedAt]);

  async function createStorefront(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!vendor) return;
    await run(async () => {
      const { error: rpcError } = await createSupabaseBrowserClient().rpc("create_storefront", {
        p_vendor_id: vendor.id,
        p_display_name: name.trim(),
        p_slug: slug.trim(),
      });
      if (rpcError) throw rpcError;
      window.location.reload();
    }, "Replacement Storefront created as a private draft.");
  }

  if (!vendor) {
    return <Card padding="lg"><h2 className="text-lg font-bold text-brand-950">Storefront unavailable</h2><p className="mt-2 text-sm text-muted">Select an accessible Vendor to manage its Storefront.</p></Card>;
  }
  if (!storefront) {
    return <section className="space-y-4">
      {vendors.length > 1 && (
        <Card padding="md">
          <Select
            label="Active business"
            value={vendor.id}
            onChange={(event) => onSelectVendor(event.target.value)}
          >
            {vendors.map((entry) => (
              <option key={entry.id} value={entry.id}>{entry.businessName}</option>
            ))}
          </Select>
        </Card>
      )}
      <Card padding="lg"><h2 className="text-lg font-bold text-brand-950">No active Storefront</h2><p className="mt-2 text-sm text-muted">A replacement starts as a private draft. Your subscription limit and active Storefront limit are checked securely when it is created.</p></Card>
      {error && <div role="alert" className="rounded-lg border border-danger/30 bg-danger/10 px-4 py-3 text-sm text-danger">{error}</div>}
      {canManage ? <Card padding="md"><form onSubmit={createStorefront} className="space-y-4"><h3 className="font-bold text-brand-950">Create replacement Storefront</h3><Input label="Storefront name" value={name} onChange={(event) => setName(event.target.value)} minLength={2} maxLength={80} required/><Input label="Public address" value={slug} onChange={(event) => setSlugState((current) => storefrontSlugAfterInput(event.target.value.toLowerCase(), name))} minLength={3} maxLength={48} pattern="[a-z0-9]+(-[a-z0-9]+)*" required/><p className="text-sm text-muted">Public address preview: <span className="font-medium text-brand-950">/s/{slug || "your-storefront"}</span></p><Button type="submit" disabled={busy}>{busy ? <Loader2 className="h-4 w-4 animate-spin"/> : null}Create draft Storefront</Button></form></Card> : <Card padding="md"><p className="text-sm text-muted">You need Storefront management permission to create a replacement.</p></Card>}
    </section>;
  }

  const deleted = Boolean(storefront.deletedAt);
  const publicUrl = `/s/${storefront.slug}`;
  const themeOptions: Array<{ value: string; label: string; description: string }> =
    STOREFRONT_THEME_OPTIONS.map((option) => ({ ...option }));
  if (themeKey && !themeOptions.some((option) => option.value === themeKey)) {
    themeOptions.push({ value: themeKey, label: `${themeKey} (existing)`, description: "Existing custom theme key." });
  }

  async function run(action: () => Promise<void>, success: string) {
    if (busy) return;
    setBusy(true); setError(""); setNotice("");
    try { await action(); setNotice(success); }
    catch (caught) { setError(caught instanceof Error ? caught.message : "Storefront changes could not be saved."); }
    finally { setBusy(false); }
  }

  async function saveDetails(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    await run(async () => {
      const primary = parseOptionalHexColor(brandPrimaryColor);
      if (!primary.ok) throw new Error(primary.error);
      const accent = parseOptionalHexColor(brandAccentColor);
      if (!accent.ok) throw new Error(accent.error);
      const socialLinks = mergeSocialLinks(storefront.socialLinks, socialValues);
      const nextDetails = {
        displayName: name.trim(),
        tagline: tagline.trim() || null,
        about: about.trim() || null,
        whatsappNumber: whatsapp.trim() || null,
        contactEmail: contactEmail.trim() || null,
        contactPhone: contactPhone.trim() || null,
        announcement: announcement.trim() || null,
        shippingPolicy: shippingPolicy.trim() || null,
        returnPolicy: returnPolicy.trim() || null,
        seoTitle: seoTitle.trim() || null,
        seoDescription: seoDescription.trim() || null,
        brandPrimaryColor: primary.value,
        brandAccentColor: accent.value,
        themeKey: themeKey.trim() || null,
        socialLinks,
      };
      const supabase = createSupabaseBrowserClient();
      const { error: rpcError } = await supabase.rpc("update_storefront_details", {
        p_vendor_id: vendor.id,
        p_storefront_id: storefront.id,
        p_patch: {
          display_name: nextDetails.displayName,
          tagline: nextDetails.tagline,
          about: nextDetails.about,
          whatsapp_number: nextDetails.whatsappNumber,
          contact_email: nextDetails.contactEmail,
          contact_phone: nextDetails.contactPhone,
          announcement: nextDetails.announcement,
          shipping_policy: nextDetails.shippingPolicy,
          return_policy: nextDetails.returnPolicy,
          seo_title: nextDetails.seoTitle,
          seo_description: nextDetails.seoDescription,
          brand_primary_color: nextDetails.brandPrimaryColor,
          brand_accent_color: nextDetails.brandAccentColor,
          social_links: nextDetails.socialLinks,
          theme_key: nextDetails.themeKey,
        },
      });
      if (rpcError) throw rpcError;
      setBrandPrimaryColor(primary.value ?? "");
      setBrandAccentColor(accent.value ?? "");
      setThemeKey(nextDetails.themeKey ?? "");
      setSocialValues(socialInputValues(socialLinks));
      onStorefrontUpdated?.(nextDetails);
    }, "Storefront details saved.");
  }

  async function saveSettings(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    await run(async () => {
      const built = buildStorefrontSettingsPatch({
        deliveryEnabled,
        pickupEnabled,
        flatDeliveryFeeInput,
        freeDeliveryThresholdInput,
      });
      if (!built.ok) throw new Error(built.error);
      const { data, error: rpcError } = await createSupabaseBrowserClient().rpc("update_storefront_settings", {
        p_vendor_id: vendor.id,
        p_storefront_id: storefront.id,
        p_patch: built.value,
      });
      if (rpcError) throw rpcError;
      const saved = parseStorefrontSettingsRow(data);
      if (!saved) throw new Error("Storefront delivery settings could not be confirmed. Refresh and try again.");
      setDeliveryEnabled(saved.deliveryEnabled);
      setPickupEnabled(saved.pickupEnabled);
      setFlatDeliveryFeeInput(formatNairaInputFromKobo(saved.flatDeliveryFeeKobo));
      setFreeDeliveryThresholdInput(formatNairaInputFromKobo(saved.freeDeliveryThresholdKobo));
    }, "Delivery and pickup settings saved.");
  }

  async function changeSlug(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    await run(async () => {
      const supabase = createSupabaseBrowserClient();
      const { data, error: rpcError } = await supabase.rpc("change_storefront_slug", { p_vendor_id: vendor.id, p_new_slug: slug.trim() });
      if (rpcError) throw rpcError;
      if (typeof data === "string") setSlugState((current) => ({ ...current, slug: data, manuallyEdited: true }));
    }, "Storefront address updated.");
  }

  async function setStatus(status: "draft" | "disabled") {
    await run(async () => {
      const supabase = createSupabaseBrowserClient();
      const { error: rpcError } = await supabase.rpc("set_storefront_status", { p_vendor_id: vendor.id, p_status: status });
      if (rpcError) throw rpcError;
      window.location.reload();
    }, `Storefront set to ${status}.`);
  }

  async function publish(publishing: boolean) {
    await run(async () => {
      const supabase = createSupabaseBrowserClient();
      const { error: rpcError } = publishing
        ? await supabase.rpc("publish_storefront", { p_vendor_id: vendor.id })
        : await supabase.rpc("unpublish_storefront", { p_vendor_id: vendor.id });
      if (rpcError) throw rpcError;
      window.location.reload();
    }, publishing ? "Storefront published." : "Storefront unpublished.");
  }

  async function deleteStorefront() {
    if (!window.confirm("Delete this Storefront? If it has Orders, invoices, receipts, payment records, inventory history, or another protected dependency, its records and original ID will be retained in a private archive. If it has no protected history, the Storefront and safe dependent settings/catalogue data will be permanently deleted. Either way, its active Storefront capacity will be released.")) return;
    await run(async () => {
      const supabase = createSupabaseBrowserClient();
      const { error: rpcError } = await supabase.rpc("delete_storefront", { p_vendor_id: vendor.id, p_storefront_id: storefront.id });
      if (rpcError) throw rpcError;
      window.location.reload();
    }, "Storefront deleted. Protected historical records are retained when archival was required.");
  }

  return <section className="space-y-5">
    <div className="flex flex-wrap items-start justify-between gap-4"><div><div className="flex items-center gap-2"><Store className="h-5 w-5 text-accent-600" /><h2 className="text-xl font-bold text-brand-950">Storefront settings</h2></div><p className="mt-1 text-sm text-muted">Manage {vendor.businessName}’s Storefront. Drafts are private, published Storefronts are public, and disabled Storefronts are temporarily unavailable.</p></div>{storefront.status === "published" && <a href={publicUrl} target="_blank" rel="noreferrer" className="inline-flex items-center gap-2 rounded-lg border border-border bg-white px-3 py-2 text-sm font-semibold text-brand-950 hover:bg-background">View Storefront <ExternalLink className="h-4 w-4" /></a>}</div>
    <Card padding="md"><div className="flex flex-wrap items-center justify-between gap-4"><div><p className="text-xs font-bold uppercase tracking-wider text-muted">Current Storefront</p><p className="mt-1 font-semibold text-brand-950">{storefront.displayName || storefront.slug}</p><p className="text-sm text-muted">/{storefront.slug}</p></div>{vendors.length > 1 && <div className="w-full sm:w-64"><Select label="Active business" value={vendor.id} onChange={(event) => onSelectVendor(event.target.value)}>{vendors.map((entry) => <option key={entry.id} value={entry.id}>{entry.businessName}</option>)}</Select></div>}<span className="rounded-full bg-background px-3 py-1 text-xs font-bold capitalize text-brand-800">{storefront.status}</span></div></Card>
    {!canManage && <Card padding="md"><p className="text-sm text-muted">You can view this Storefront, but your Vendor role does not allow Storefront management.</p></Card>}
    {error && <div role="alert" className="rounded-lg border border-danger/30 bg-danger/10 px-4 py-3 text-sm text-danger">{error}</div>}
    {notice && <div role="status" className="rounded-lg border border-success/30 bg-success/10 px-4 py-3 text-sm text-brand-950">{notice}</div>}
    {deleted && <Card padding="md"><p className="text-sm font-semibold text-danger">This Storefront has been soft-deleted. Historical business records are retained.</p></Card>}
    {canManage && !deleted && <>
      <Card padding="md"><form onSubmit={saveDetails} className="space-y-5">
        <div><h3 className="font-bold text-brand-950">Storefront details and branding</h3><p className="mt-1 text-sm text-muted">Contact, content, policies, branding, and search appearance shown to customers.</p></div>
        <Input label="Storefront name" value={name} onChange={(event) => setName(event.target.value)} minLength={2} maxLength={80} required />
        <Input label="Tagline" value={tagline} onChange={(event) => setTagline(event.target.value)} maxLength={160} />
        <Textarea label="About" value={about} onChange={(event) => setAbout(event.target.value)} maxLength={5000} />
        <div className="grid gap-4 sm:grid-cols-2">
          <Input label="Storefront WhatsApp override" value={whatsapp} onChange={(event) => setWhatsapp(event.target.value)} maxLength={40} hint="Leave blank to use the Vendor default." />
          <Input label="Contact phone" value={contactPhone} onChange={(event) => setContactPhone(event.target.value)} maxLength={40} />
          <Input label="Contact email" type="email" value={contactEmail} onChange={(event) => setContactEmail(event.target.value)} maxLength={254} />
        </div>
        <Textarea label="Announcement" value={announcement} onChange={(event) => setAnnouncement(event.target.value)} maxLength={1000} />
        <div className="grid gap-4 sm:grid-cols-2">
          <Textarea label="Shipping policy" value={shippingPolicy} onChange={(event) => setShippingPolicy(event.target.value)} maxLength={5000} />
          <Textarea label="Return policy" value={returnPolicy} onChange={(event) => setReturnPolicy(event.target.value)} maxLength={5000} />
        </div>
        <div className="border-t border-border pt-5">
          <h4 className="font-bold text-brand-950">Branding and theme</h4>
          <p className="mt-1 text-sm text-muted">Brand colours are applied to the public Storefront. Leave a colour blank to use Zụta styling.</p>
          <div className="mt-4 grid gap-4 sm:grid-cols-2">
            <BrandColorField label="Primary brand colour" value={brandPrimaryColor} fallback="#111827" hint="Used for the Storefront header or accent line." onChange={setBrandPrimaryColor} />
            <BrandColorField label="Accent brand colour" value={brandAccentColor} fallback="#D97706" hint="Used for Storefront action buttons." onChange={setBrandAccentColor} />
          </div>
          <div className="mt-4">
            <Select label="Storefront theme" value={themeKey} onChange={(event) => setThemeKey(event.target.value)} hint={themeOptions.find((option) => option.value === themeKey)?.description}>
              {themeOptions.map((option) => <option key={option.value || "default"} value={option.value}>{option.label}</option>)}
            </Select>
          </div>
        </div>
        <div className="border-t border-border pt-5">
          <h4 className="font-bold text-brand-950">Social links</h4>
          <p className="mt-1 text-sm text-muted">Only valid HTTP or HTTPS links are shown publicly.</p>
          <div className="mt-4 grid gap-4 sm:grid-cols-2">
            {SOCIAL_LINK_FIELDS.map((field) => (
              <Input
                key={field.key}
                label={field.label}
                type="url"
                value={socialValues[field.key] ?? ""}
                onChange={(event) => setSocialValues((current) => ({ ...current, [field.key]: event.target.value }))}
                placeholder={field.placeholder}
                maxLength={500}
              />
            ))}
          </div>
        </div>
        <div className="border-t border-border pt-5">
          <h4 className="font-bold text-brand-950">Search appearance</h4>
          <p className="mt-1 text-sm text-muted">Optional browser title and description for the public Storefront.</p>
          <div className="mt-4 space-y-4">
            <Input label="SEO title" value={seoTitle} onChange={(event) => setSeoTitle(event.target.value)} maxLength={160} hint="Leave blank to use the Storefront name." />
            <Textarea label="SEO description" value={seoDescription} onChange={(event) => setSeoDescription(event.target.value)} maxLength={320} hint="A short summary for search and link previews." />
          </div>
        </div>
        <Button type="submit" disabled={busy}>{busy ? <Loader2 className="h-4 w-4 animate-spin" /> : null}Save details</Button>
      </form></Card>
      <Card padding="md"><form onSubmit={saveSettings} className="space-y-4">
        <div><h3 className="font-bold text-brand-950">Delivery and pickup</h3><p className="mt-1 text-sm text-muted">Choose how customers can receive this Storefront’s orders and which delivery fee applies.</p></div>
        <div className="grid gap-3 sm:grid-cols-2">
          <label className="flex cursor-pointer items-start gap-3 rounded-lg border border-border bg-white p-3">
            <input type="checkbox" checked={deliveryEnabled} onChange={(event) => setDeliveryEnabled(event.target.checked)} className="mt-1 h-4 w-4 accent-amber-600" />
            <span><span className="block text-sm font-semibold text-brand-950">Offer delivery</span><span className="mt-1 block text-xs text-muted">Customers can provide a delivery address and pay the configured fee.</span></span>
          </label>
          <label className="flex cursor-pointer items-start gap-3 rounded-lg border border-border bg-white p-3">
            <input type="checkbox" checked={pickupEnabled} onChange={(event) => setPickupEnabled(event.target.checked)} className="mt-1 h-4 w-4 accent-amber-600" />
            <span><span className="block text-sm font-semibold text-brand-950">Offer pickup</span><span className="mt-1 block text-xs text-muted">Customers can collect their order from the Vendor.</span></span>
          </label>
        </div>
        {!deliveryEnabled && !pickupEnabled && <p role="alert" className="rounded-lg border border-warning/30 bg-warning/10 px-4 py-3 text-sm text-brand-950">Both delivery and pickup are off. Customers cannot check out until at least one option is enabled.</p>}
        <div className="grid gap-4 sm:grid-cols-2">
          <Input label="Flat delivery fee (₦)" type="number" min="0" step="0.01" inputMode="decimal" value={flatDeliveryFeeInput} onChange={(event) => setFlatDeliveryFeeInput(event.target.value)} hint="Charged per delivery order when delivery is enabled." />
          <Input label="Free delivery from (₦)" type="number" min="0" step="0.01" inputMode="decimal" value={freeDeliveryThresholdInput} onChange={(event) => setFreeDeliveryThresholdInput(event.target.value)} placeholder="No threshold" hint="Leave blank if there is no free-delivery order threshold." />
        </div>
        {!settingsLoaded && <p className="text-sm text-muted">Loading delivery and pickup settings…</p>}
        <Button type="submit" disabled={busy || !settingsLoaded}>{busy ? <Loader2 className="h-4 w-4 animate-spin" /> : null}Save delivery settings</Button>
      </form></Card>
      <Card padding="md"><form onSubmit={changeSlug} className="space-y-4"><div><h3 className="font-bold text-brand-950">Public address</h3><p className="mt-1 text-sm text-muted">Previous addresses remain reserved after a change.</p></div><Input label="Slug" value={slug} onChange={(event) => setSlugState((current) => storefrontSlugAfterInput(event.target.value, name))} minLength={3} maxLength={48} pattern="[a-z0-9]+(-[a-z0-9]+)*" required /><p className="text-sm text-muted">Public address preview: <span className="font-medium text-brand-950">/s/{slug}</span></p><Button type="submit" variant="outline" disabled={busy || slug === storefront.slug}>Change address</Button></form></Card>
      <Card padding="md"><div><h3 className="font-bold text-brand-950">Publication and lifecycle</h3><p className="mt-1 text-sm text-muted">Publishing allows public access. Disabled Storefronts are temporarily unavailable. Platform suspension is managed separately by Zụta.</p></div><div className="mt-4 flex flex-wrap gap-2">{storefront.status === "draft" && <Button onClick={() => void publish(true)} disabled={busy}>Publish</Button>}{storefront.status === "published" && <Button variant="outline" onClick={() => void setStatus("draft")} disabled={busy}>Move to Draft</Button>}{storefront.status === "disabled" ? <Button onClick={() => void setStatus("draft")} disabled={busy}>Enable</Button> : <Button variant="outline" onClick={() => void setStatus("disabled")} disabled={busy}>Disable</Button>}</div><div className="mt-5 border-t border-border pt-4"><h4 className="font-semibold text-danger">Delete Storefront</h4><p className="mt-1 text-sm text-muted">The system permanently deletes safe Storefront data when no protected history exists. Orders, financial records and other protected dependencies cause archival instead.</p><Button variant="outline" className="mt-3 border-danger/40 text-danger hover:bg-danger/5" onClick={() => void deleteStorefront()} disabled={busy}>Delete Storefront</Button></div></Card>
    </>}
  </section>;
}
