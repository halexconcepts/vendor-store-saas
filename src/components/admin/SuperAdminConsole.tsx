import { useCallback, useEffect, useMemo, useState } from "react";
import { ArrowLeft, Check, CircleAlert, Loader2, Plus, RefreshCw, ShieldCheck, Trash2 } from "lucide-react";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";

type Plan = { id: string; plan_key: string; name: string; description: string | null; is_active: boolean; trial_days: number; archived_at: string | null };
type Price = { id: string; plan_id: string; billing_interval: string; amount_kobo: number; currency: string; is_active: boolean };
type Entitlement = { plan_id: string; feature_key: string; is_enabled: boolean; limits: Record<string, unknown> };
type Subscription = { vendor_id: string; status: string; plan_id: string | null; billing_interval: string | null; expires_at: string | null; trial_ends_at: string | null; next_renewal_at: string | null; updated_at: string };
type Override = { id: string; vendor_id: string; feature_key: string; is_enabled: boolean | null; limits: Record<string, unknown>; grant_type: string; reason: string; starts_at: string; ends_at: string | null; revoked_at: string | null; created_at: string };
type GlobalControl = { feature_key: string; is_enabled: boolean | null; limits: Record<string, unknown>; starts_at: string; ends_at: string | null; updated_at: string };
type History = { id: string; vendor_id: string; event_type: string; from_status: string | null; to_status: string | null; plan_key_snapshot: string | null; billing_interval: string | null; amount_kobo: number | null; actor_type: string; created_at: string };
type Payment = { id: string; vendor_id: string; plan_id: string; billing_interval: string; amount_kobo: number; currency: string; status: string; paystack_reference: string; initiated_at: string; verified_at: string | null; paid_at: string | null };
type Audit = { id: string; actor_user_id: string; action: string; subject_type: string; subject_id: string | null; vendor_id: string | null; created_at: string; details: Record<string, unknown> };
type FeatureDraft = { key: string; enabled: boolean; limits: Array<{ key: string; value: string }> };
type Tab = "plans" | "subscriptions" | "entitlements" | "roles";

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const inputClass = "w-full rounded-lg border border-border bg-white px-3 py-2.5 text-sm text-brand-950 outline-none focus:border-accent-500 focus:ring-2 focus:ring-accent-500/10 disabled:bg-gray-100";
const labelClass = "mb-1.5 block text-xs font-bold uppercase tracking-wide text-muted";

function formatNaira(kobo: number | null | undefined): string {
  if (kobo == null || !Number.isFinite(Number(kobo))) return "Not configured";
  return new Intl.NumberFormat("en-NG", { style: "currency", currency: "NGN", maximumFractionDigits: 2 }).format(Number(kobo) / 100);
}

function dateText(value: string | null | undefined): string {
  if (!value) return "—";
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? "—" : date.toLocaleString();
}

function limitsPayload(rows: FeatureDraft[]): Record<string, { enabled: boolean; limits: Record<string, number> }> {
  const result: Record<string, { enabled: boolean; limits: Record<string, number> }> = {};
  const seenLimits = new Set<string>();
  for (const feature of rows) {
    const featureKey = feature.key.trim();
    if (!/^[a-z][a-z0-9_.:-]{0,99}$/.test(featureKey)) throw new Error(`Feature key “${featureKey || "(blank)"}” is invalid.`);
    if (result[featureKey]) throw new Error(`Feature “${featureKey}” appears more than once.`);
    const limits: Record<string, number> = {};
    for (const entry of feature.limits) {
      const key = entry.key.trim();
      if (!key && !entry.value) continue;
      if (!/^[a-z][a-z0-9_.:-]{0,99}$/.test(key)) throw new Error(`Limit key “${key || "(blank)"}” is invalid.`);
      if (seenLimits.has(key)) throw new Error(`Limit “${key}” can only be configured once per plan.`);
      const value = Number(entry.value);
      if (!/^(0|[1-9][0-9]*)$/.test(entry.value) || !Number.isSafeInteger(value)) throw new Error(`Limit “${key}” must be a whole number greater than or equal to zero.`);
      seenLimits.add(key);
      limits[key] = value;
    }
    result[featureKey] = { enabled: feature.enabled, limits };
  }
  return result;
}

function parseLimits(value: string): Record<string, number> {
  const limits: Record<string, number> = {};
  const lines = value.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
  for (const line of lines) {
    const [rawKey, rawValue, ...rest] = line.split("=").map((part) => part.trim());
    if (rest.length || !/^[a-z][a-z0-9_.:-]{0,99}$/.test(rawKey ?? "") || !/^(0|[1-9][0-9]*)$/.test(rawValue ?? "") || !Number.isSafeInteger(Number(rawValue))) {
      throw new Error(`Invalid limit “${line}”. Use one key=whole_number entry per line.`);
    }
    if (Object.hasOwn(limits, rawKey!)) throw new Error(`Limit “${rawKey}” appears more than once.`);
    limits[rawKey!] = Number(rawValue);
  }
  return limits;
}

function textCell(value: unknown): string {
  return typeof value === "string" ? value : "—";
}

function Table({ headers, children }: { headers: string[]; children: React.ReactNode }) {
  return <div className="overflow-x-auto rounded-xl border border-border bg-white"><table className="min-w-full divide-y divide-border text-left text-sm"><thead className="bg-gray-50"><tr>{headers.map((header) => <th key={header} className="whitespace-nowrap px-3 py-3 text-xs font-bold uppercase tracking-wide text-muted">{header}</th>)}</tr></thead><tbody className="divide-y divide-border">{children}</tbody></table></div>;
}

function DataCell({ children, mono = false }: { children: React.ReactNode; mono?: boolean }) {
  return <td className={`max-w-64 px-3 py-3 align-top text-brand-950 ${mono ? "font-mono text-xs break-all" : ""}`}>{children}</td>;
}

export default function SuperAdminConsole() {
  const [tab, setTab] = useState<Tab>("plans");
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [adminEmail, setAdminEmail] = useState("");
  const [plans, setPlans] = useState<Plan[]>([]);
  const [prices, setPrices] = useState<Price[]>([]);
  const [entitlements, setEntitlements] = useState<Entitlement[]>([]);
  const [subscriptions, setSubscriptions] = useState<Subscription[]>([]);
  const [overrides, setOverrides] = useState<Override[]>([]);
  const [globalControls, setGlobalControls] = useState<GlobalControl[]>([]);
  const [history, setHistory] = useState<History[]>([]);
  const [payments, setPayments] = useState<Payment[]>([]);
  const [audit, setAudit] = useState<Audit[]>([]);
  const [editingPlanId, setEditingPlanId] = useState<string | null>(null);
  const [planKey, setPlanKey] = useState("");
  const [planName, setPlanName] = useState("");
  const [planDescription, setPlanDescription] = useState("");
  const [planActive, setPlanActive] = useState(false);
  const [trialDays, setTrialDays] = useState("0");
  const [monthlyPrice, setMonthlyPrice] = useState("");
  const [annualPrice, setAnnualPrice] = useState("");
  const [featureRows, setFeatureRows] = useState<FeatureDraft[]>([]);
  const [vendorId, setVendorId] = useState("");
  const [grantPlanId, setGrantPlanId] = useState("");
  const [accessType, setAccessType] = useState<"trialing" | "complimentary">("trialing");
  const [grantReason, setGrantReason] = useState("");
  const [complimentaryExpiry, setComplimentaryExpiry] = useState("");
  const [overrideVendorId, setOverrideVendorId] = useState("");
  const [overrideFeature, setOverrideFeature] = useState("");
  const [overrideEnabled, setOverrideEnabled] = useState("true");
  const [overrideLimits, setOverrideLimits] = useState("");
  const [overrideGrantType, setOverrideGrantType] = useState("custom");
  const [overrideReason, setOverrideReason] = useState("");
  const [overrideStartsAt, setOverrideStartsAt] = useState("");
  const [overrideEndsAt, setOverrideEndsAt] = useState("");
  const [globalFeature, setGlobalFeature] = useState("");
  const [globalEnabled, setGlobalEnabled] = useState("true");
  const [globalLimits, setGlobalLimits] = useState("");
  const [globalStartsAt, setGlobalStartsAt] = useState("");
  const [globalEndsAt, setGlobalEndsAt] = useState("");
  const [roleTargetId, setRoleTargetId] = useState("");
  const [workerRoleConfigured, setWorkerRoleConfigured] = useState<boolean | null>(null);

  const supabase = useMemo(() => createSupabaseBrowserClient(), []);

  const loadData = useCallback(async () => {
    setLoading(true);
    setError("");
    try {
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError || !authData.user || authData.user.app_metadata?.platform_role !== "super_admin") {
        setError("Your trusted Super Admin access is missing or expired. Sign in again or ask another Super Admin to restore access.");
        setLoading(false);
        return;
      }
      setAdminEmail(authData.user.email ?? "Super Admin");
      const results = await Promise.all([
        supabase.from("subscription_plans").select("id,plan_key,name,description,is_active,trial_days,archived_at,created_at,updated_at").order("created_at", { ascending: false }),
        supabase.from("subscription_plan_prices").select("id,plan_id,billing_interval,amount_kobo,currency,is_active"),
        supabase.from("subscription_plan_entitlements").select("plan_id,feature_key,is_enabled,limits"),
        supabase.from("vendor_subscriptions").select("vendor_id,status,plan_id,billing_interval,expires_at,trial_ends_at,next_renewal_at,updated_at").order("updated_at", { ascending: false }),
        supabase.from("vendor_entitlement_overrides").select("id,vendor_id,feature_key,is_enabled,limits,grant_type,reason,starts_at,ends_at,revoked_at,created_at").order("created_at", { ascending: false }),
        supabase.from("subscription_global_entitlement_controls").select("feature_key,is_enabled,limits,starts_at,ends_at,updated_at").order("feature_key"),
        supabase.from("subscription_history").select("id,vendor_id,event_type,from_status,to_status,plan_key_snapshot,billing_interval,amount_kobo,actor_type,created_at").order("created_at", { ascending: false }).limit(100),
        supabase.from("subscription_payments").select("id,vendor_id,plan_id,billing_interval,amount_kobo,currency,status,paystack_reference,initiated_at,verified_at,paid_at").order("initiated_at", { ascending: false }).limit(100),
        supabase.from("subscription_admin_audit").select("id,actor_user_id,action,subject_type,subject_id,vendor_id,created_at,details").order("created_at", { ascending: false }).limit(100),
      ]);
      const failed = results.find((result) => result.error);
      if (failed?.error) throw new Error(failed.error.message);
      setPlans((results[0].data ?? []) as Plan[]);
      setPrices((results[1].data ?? []) as Price[]);
      setEntitlements((results[2].data ?? []) as Entitlement[]);
      setSubscriptions((results[3].data ?? []) as Subscription[]);
      setOverrides((results[4].data ?? []) as Override[]);
      setGlobalControls((results[5].data ?? []) as GlobalControl[]);
      setHistory((results[6].data ?? []) as History[]);
      setPayments((results[7].data ?? []) as Payment[]);
      setAudit((results[8].data ?? []) as Audit[]);
    } catch {
      setError("The control centre could not load all platform subscription records. Check the connection and try again.");
    } finally {
      setLoading(false);
    }
  }, [supabase]);

  useEffect(() => { void loadData(); }, [loadData]);

  useEffect(() => {
    if (tab !== "roles") return;
    let cancelled = false;
    setWorkerRoleConfigured(null);
    void (async () => {
      try {
        const { data } = await supabase.auth.getSession();
        const token = data.session?.access_token;
        if (!token) throw new Error("Sign in again.");
        const response = await fetch("/api/admin/platform-role", { headers: { Authorization: `Bearer ${token}` } });
        const result = await response.json() as { configured?: boolean };
        if (!response.ok || typeof result.configured !== "boolean") throw new Error("Worker status unavailable.");
        if (!cancelled) setWorkerRoleConfigured(result.configured);
      } catch {
        if (!cancelled) setWorkerRoleConfigured(false);
      }
    })();
    return () => { cancelled = true; };
  }, [supabase, tab]);

  function resetPlanForm() {
    setEditingPlanId(null); setPlanKey(""); setPlanName(""); setPlanDescription(""); setPlanActive(false);
    setTrialDays("0"); setMonthlyPrice(""); setAnnualPrice(""); setFeatureRows([]);
  }

  function editPlan(plan: Plan) {
    setEditingPlanId(plan.id); setPlanKey(plan.plan_key); setPlanName(plan.name); setPlanDescription(plan.description ?? "");
    setPlanActive(plan.is_active); setTrialDays(String(plan.trial_days ?? 0));
    const monthly = prices.find((price) => price.plan_id === plan.id && price.billing_interval === "monthly" && price.is_active);
    const annual = prices.find((price) => price.plan_id === plan.id && price.billing_interval === "annual" && price.is_active);
    setMonthlyPrice(monthly ? String(Number(monthly.amount_kobo) / 100) : "");
    setAnnualPrice(annual ? String(Number(annual.amount_kobo) / 100) : "");
    setFeatureRows(entitlements.filter((entry) => entry.plan_id === plan.id).map((entry) => ({
      key: entry.feature_key,
      enabled: entry.is_enabled,
      limits: Object.entries(entry.limits ?? {}).map(([key, value]) => ({ key, value: String(value) })),
    })));
    setError(""); setNotice("");
    window.scrollTo({ top: 0, behavior: "smooth" });
  }

  async function savePlan(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault(); setSaving(true); setError(""); setNotice("");
    try {
      const key = planKey.trim();
      if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(key)) throw new Error("Plan key must use lowercase letters, numbers, and single hyphens.");
      const name = planName.trim();
      if (!name || name.length > 120) throw new Error("Enter a plan name from 1 to 120 characters.");
      if (!/^(0|[1-9][0-9]*)$/.test(trialDays) || !Number.isSafeInteger(Number(trialDays))) throw new Error("Trial days must be a whole number greater than or equal to zero.");
      const amount = (value: string, interval: string) => {
        if (!value.trim()) return null;
        const parsed = Number(value);
        if (!Number.isFinite(parsed) || parsed < 0 || Math.round(parsed * 100) > Number.MAX_SAFE_INTEGER) throw new Error(`${interval} price must be a non-negative NGN amount.`);
        const kobo = Math.round(parsed * 100);
        if (Math.abs(parsed * 100 - kobo) > 0.00001) throw new Error(`${interval} price supports up to two decimal places.`);
        return kobo;
      };
      const { error: rpcError } = await supabase.rpc("admin_save_subscription_plan", {
        p_action: editingPlanId ? "update" : "create", p_plan_id: editingPlanId, p_plan_key: key,
        p_name: name, p_description: planDescription.trim() || null, p_is_active: planActive,
        p_monthly_amount_kobo: amount(monthlyPrice, "Monthly"), p_annual_amount_kobo: amount(annualPrice, "Annual"),
        p_trial_days: Number(trialDays), p_entitlements: limitsPayload(featureRows),
      });
      if (rpcError) throw new Error(rpcError.message);
      setNotice(editingPlanId ? "Plan configuration saved." : "Plan created.");
      resetPlanForm(); await loadData();
    } catch (caught) {
      setError(caught instanceof Error ? caught.message : "Plan configuration could not be saved.");
    } finally { setSaving(false); }
  }

  async function changePlanState(plan: Plan, action: "activate" | "deactivate" | "archive") {
    const message = action === "archive" ? `Archive “${plan.name}”? Existing subscriptions and history will remain.` : `${action === "activate" ? "Activate" : "Deactivate"} “${plan.name}”?`;
    if (!window.confirm(message)) return;
    setSaving(true); setError(""); setNotice("");
    const { error: rpcError } = await supabase.rpc("admin_save_subscription_plan", { p_action: action, p_plan_id: plan.id });
    setSaving(false);
    if (rpcError) setError(rpcError.message); else { setNotice(`Plan ${action}d.`); await loadData(); }
  }

  async function grantSubscription(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault(); setSaving(true); setError(""); setNotice("");
    try {
      if (!UUID_RE.test(vendorId.trim())) throw new Error("Enter a valid Vendor ID.");
      if (!grantPlanId) throw new Error("Choose a configured plan.");
      if (grantReason.trim().length < 1 || grantReason.trim().length > 1000) throw new Error("Enter a reason up to 1,000 characters.");
      const expiry = accessType === "complimentary" && complimentaryExpiry ? new Date(complimentaryExpiry).toISOString() : null;
      const { error: rpcError } = await supabase.rpc("admin_grant_vendor_subscription", {
        p_vendor_id: vendorId.trim(), p_plan_id: grantPlanId, p_access_type: accessType,
        p_reason: grantReason.trim(), p_complimentary_expires_at: expiry,
      });
      if (rpcError) throw new Error(rpcError.message);
      setNotice(`${accessType === "trialing" ? "Trial" : "Complimentary access"} granted to Vendor ${vendorId.trim()}.`);
      setGrantReason(""); await loadData();
    } catch (caught) { setError(caught instanceof Error ? caught.message : "Subscription access could not be granted."); }
    finally { setSaving(false); }
  }

  async function grantOverride(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault(); setSaving(true); setError(""); setNotice("");
    try {
      if (!UUID_RE.test(overrideVendorId.trim())) throw new Error("Enter a valid Vendor ID.");
      if (!/^[a-z][a-z0-9_.:-]{0,99}$/.test(overrideFeature.trim())) throw new Error("Feature key is invalid.");
      if (overrideReason.trim().length < 1 || overrideReason.trim().length > 1000) throw new Error("Enter a reason up to 1,000 characters.");
      const startsAt = overrideStartsAt ? new Date(overrideStartsAt).toISOString() : new Date().toISOString();
      const endsAt = overrideEndsAt ? new Date(overrideEndsAt).toISOString() : null;
      const { error: rpcError } = await supabase.rpc("admin_set_vendor_entitlement_override", {
        p_action: "grant", p_vendor_id: overrideVendorId.trim(), p_feature_key: overrideFeature.trim(),
        p_is_enabled: overrideEnabled === "unset" ? null : overrideEnabled === "true", p_limits: parseLimits(overrideLimits),
        p_grant_type: overrideGrantType, p_reason: overrideReason.trim(), p_starts_at: startsAt, p_ends_at: endsAt,
      });
      if (rpcError) throw new Error(rpcError.message);
      setNotice("Vendor entitlement override saved."); setOverrideReason(""); await loadData();
    } catch (caught) { setError(caught instanceof Error ? caught.message : "Vendor override could not be saved."); }
    finally { setSaving(false); }
  }

  async function revokeOverride(override: Override) {
    if (!window.confirm(`Revoke the ${override.feature_key} override for Vendor ${override.vendor_id}?`)) return;
    setSaving(true); setError(""); setNotice("");
    const { error: rpcError } = await supabase.rpc("admin_set_vendor_entitlement_override", { p_action: "revoke", p_override_id: override.id });
    setSaving(false);
    if (rpcError) setError(rpcError.message); else { setNotice("Override revoked; its audit history remains."); await loadData(); }
  }

  async function saveGlobalControl(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault(); setSaving(true); setError(""); setNotice("");
    try {
      if (!/^[a-z][a-z0-9_.:-]{0,99}$/.test(globalFeature.trim())) throw new Error("Feature key is invalid.");
      const startsAt = globalStartsAt ? new Date(globalStartsAt).toISOString() : new Date().toISOString();
      const endsAt = globalEndsAt ? new Date(globalEndsAt).toISOString() : null;
      const { error: rpcError } = await supabase.rpc("admin_set_global_entitlement", {
        p_feature_key: globalFeature.trim(), p_is_enabled: globalEnabled === "unset" ? null : globalEnabled === "true",
        p_limits: parseLimits(globalLimits), p_starts_at: startsAt, p_ends_at: endsAt,
      });
      if (rpcError) throw new Error(rpcError.message);
      setNotice("Global entitlement control saved."); await loadData();
    } catch (caught) { setError(caught instanceof Error ? caught.message : "Global entitlement could not be saved."); }
    finally { setSaving(false); }
  }

  async function provisionRole(event: React.FormEvent<HTMLFormElement>, enabled: boolean) {
    event.preventDefault(); setSaving(true); setError(""); setNotice("");
    try {
      const id = roleTargetId.trim();
      if (!UUID_RE.test(id)) throw new Error("Enter a valid Auth user ID.");
      const { data: sessionData } = await supabase.auth.getSession();
      const token = sessionData.session?.access_token;
      if (!token) throw new Error("Your session expired. Sign in again.");
      const response = await fetch("/api/admin/platform-role", {
        method: "POST", headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ targetUserId: id, enabled }),
      });
      const result = await response.json() as { error?: string };
      if (!response.ok) throw new Error(result.error ?? "Trusted platform role update failed.");
      setNotice(enabled ? "Trusted Super Admin role granted. The user may need to refresh their session." : "Trusted Super Admin role revoked. The user may need to sign in again for existing JWTs to expire.");
      setRoleTargetId("");
    } catch (caught) { setError(caught instanceof Error ? caught.message : "Trusted platform role could not be changed."); }
    finally { setSaving(false); }
  }

  const planById = useMemo(() => new Map(plans.map((plan) => [plan.id, plan])), [plans]);
  const priceByPlan = useMemo(() => new Map(plans.map((plan) => [plan.id, prices.filter((price) => price.plan_id === plan.id)])), [plans, prices]);
  const subCount = subscriptions.length;
  const enabledPlans = plans.filter((plan) => plan.is_active && !plan.archived_at).length;
  const tabs: Array<{ id: Tab; label: string }> = [
    { id: "plans", label: "Plans" }, { id: "subscriptions", label: "Vendor subscriptions" },
    { id: "entitlements", label: "Entitlements" }, { id: "roles", label: "Admin access" },
  ];

  return <main className="min-h-screen bg-background px-4 py-5 sm:px-7 lg:px-10">
    <div className="mx-auto max-w-7xl space-y-5">
      <header className="flex flex-wrap items-start justify-between gap-4 rounded-2xl bg-brand-950 p-5 text-white sm:p-7">
        <div>
          <a href="/dashboard" className="mb-4 inline-flex items-center gap-2 text-sm text-slate-300 hover:text-white"><ArrowLeft className="h-4 w-4" />Dashboard</a>
          <div className="flex items-center gap-3"><span className="flex h-10 w-10 items-center justify-center rounded-xl bg-white/10"><ShieldCheck className="h-5 w-5" /></span><div><p className="text-xs font-bold uppercase tracking-[0.16em] text-slate-300">Zá»¥ta platform administration</p><h1 className="mt-1 text-2xl font-extrabold sm:text-3xl">Plan and Entitlement Control Centre</h1></div></div>
          <p className="mt-3 text-sm text-slate-300">Signed in as {adminEmail}. Changes use audited database RPCs and trusted Auth administration.</p>
        </div>
        <button type="button" onClick={() => void loadData()} disabled={loading || saving} className="inline-flex items-center gap-2 rounded-lg border border-white/20 px-3 py-2 text-sm font-semibold hover:bg-white/10 disabled:opacity-50"><RefreshCw className={`h-4 w-4 ${loading ? "animate-spin" : ""}`} />Refresh records</button>
      </header>

      <section className="grid gap-3 sm:grid-cols-3">
        <div className="rounded-xl border border-border bg-white p-4"><p className="text-xs font-bold uppercase tracking-wide text-muted">Configured plans</p><p className="mt-2 text-2xl font-extrabold text-brand-950">{plans.length}</p><p className="text-xs text-muted">{enabledPlans} active · no defaults seeded</p></div>
        <div className="rounded-xl border border-border bg-white p-4"><p className="text-xs font-bold uppercase tracking-wide text-muted">Vendor subscriptions</p><p className="mt-2 text-2xl font-extrabold text-brand-950">{subCount}</p><p className="text-xs text-muted">Existing legacy and configured records</p></div>
        <div className="rounded-xl border border-border bg-white p-4"><p className="text-xs font-bold uppercase tracking-wide text-muted">Active overrides</p><p className="mt-2 text-2xl font-extrabold text-brand-950">{overrides.filter((item) => !item.revoked_at && (!item.ends_at || new Date(item.ends_at).getTime() > Date.now())).length}</p><p className="text-xs text-muted">Global controls: {globalControls.length}</p></div>
      </section>

      {(error || notice) && <div role={error ? "alert" : "status"} className={`flex items-start gap-2 rounded-xl border px-4 py-3 text-sm ${error ? "border-red-200 bg-red-50 text-red-800" : "border-green-200 bg-green-50 text-green-800"}`}>
        {error ? <CircleAlert className="mt-0.5 h-4 w-4 shrink-0" /> : <Check className="mt-0.5 h-4 w-4 shrink-0" />}{error || notice}
      </div>}

      <nav className="flex gap-1 overflow-x-auto rounded-xl border border-border bg-white p-1" aria-label="Control centre sections">
        {tabs.map((item) => <button key={item.id} type="button" onClick={() => setTab(item.id)} aria-current={tab === item.id ? "page" : undefined} className={`whitespace-nowrap rounded-lg px-3 py-2.5 text-sm font-semibold ${tab === item.id ? "bg-brand-950 text-white" : "text-muted hover:bg-gray-100 hover:text-brand-950"}`}>{item.label}</button>)}
      </nav>

      {loading ? <div className="flex min-h-56 items-center justify-center gap-2 rounded-xl border border-border bg-white text-sm text-muted"><Loader2 className="h-4 w-4 animate-spin" />Loading protected subscription records…</div> : <>
        {tab === "plans" && <section className="grid gap-5 xl:grid-cols-[minmax(0,1.15fr)_minmax(360px,0.85fr)]">
          <div className="space-y-3"><div><h2 className="text-xl font-extrabold text-brand-950">Configured plans</h2><p className="mt-1 text-sm text-muted">Create only product-approved plans and prices. Archiving keeps historical prices and subscription records.</p></div>
            {plans.length ? plans.map((plan) => {
              const planPrices = priceByPlan.get(plan.id) ?? [];
              const planFeatures = entitlements.filter((entry) => entry.plan_id === plan.id);
              return <article key={plan.id} className="rounded-xl border border-border bg-white p-4">
                <div className="flex flex-wrap items-start justify-between gap-3"><div><div className="flex flex-wrap items-center gap-2"><h3 className="text-lg font-bold text-brand-950">{plan.name}</h3><span className={`rounded-full px-2 py-0.5 text-xs font-bold ${plan.archived_at ? "bg-gray-100 text-gray-600" : plan.is_active ? "bg-green-100 text-green-800" : "bg-amber-100 text-amber-800"}`}>{plan.archived_at ? "Archived" : plan.is_active ? "Active" : "Inactive"}</span></div><p className="mt-1 font-mono text-xs text-muted">{plan.plan_key} · {plan.trial_days} trial days</p>{plan.description && <p className="mt-2 max-w-2xl text-sm text-muted">{plan.description}</p>}</div>
                  <div className="flex flex-wrap gap-2">{!plan.archived_at && <><button type="button" disabled={saving} onClick={() => editPlan(plan)} className="rounded-lg border border-border px-3 py-2 text-xs font-bold hover:bg-gray-50">Edit</button><button type="button" disabled={saving} onClick={() => void changePlanState(plan, plan.is_active ? "deactivate" : "activate")} className="rounded-lg border border-border px-3 py-2 text-xs font-bold hover:bg-gray-50">{plan.is_active ? "Deactivate" : "Activate"}</button><button type="button" disabled={saving} onClick={() => void changePlanState(plan, "archive")} className="rounded-lg border border-red-200 px-3 py-2 text-xs font-bold text-red-700 hover:bg-red-50">Archive</button></>}</div>
                </div>
                <div className="mt-3 flex flex-wrap gap-2 text-xs">{planPrices.filter((price) => price.is_active).map((price) => <span key={price.id} className="rounded-md bg-gray-100 px-2 py-1 font-semibold text-brand-950">{price.billing_interval}: {formatNaira(price.amount_kobo)}</span>)}</div>
                {planFeatures.length > 0 && <div className="mt-3 flex flex-wrap gap-2">{planFeatures.map((feature) => <span key={feature.feature_key} className={`rounded-md px-2 py-1 text-xs ${feature.is_enabled ? "bg-blue-50 text-blue-900" : "bg-gray-100 text-gray-500"}`}><b>{feature.feature_key}</b>{Object.entries(feature.limits ?? {}).map(([key, value]) => <span key={key}> · {key}: {String(value)}</span>)}</span>)}</div>}
              </article>;
            }) : <div className="rounded-xl border border-dashed border-border bg-white p-8 text-center"><p className="font-bold text-brand-950">No plans configured</p><p className="mt-1 text-sm text-muted">Create one after product approves the offering. No default plan or price is added here.</p></div>}
          </div>

          <form onSubmit={savePlan} className="space-y-4 rounded-xl border border-border bg-white p-4 sm:p-5">
            <div className="flex items-center justify-between gap-2"><div><h2 className="text-lg font-extrabold text-brand-950">{editingPlanId ? "Edit plan" : "Create plan"}</h2><p className="text-xs text-muted">Prices are NGN; blank disables that billing interval.</p></div>{editingPlanId && <button type="button" onClick={resetPlanForm} className="text-xs font-bold text-muted underline">Cancel edit</button>}</div>
            <div className="grid gap-3 sm:grid-cols-2"><label><span className={labelClass}>Plan key</span><input required maxLength={100} pattern="[a-z0-9]+(-[a-z0-9]+)*" value={planKey} onChange={(event) => setPlanKey(event.target.value)} className={inputClass} placeholder="approved-plan-key" /></label><label><span className={labelClass}>Plan name</span><input required maxLength={120} value={planName} onChange={(event) => setPlanName(event.target.value)} className={inputClass} /></label></div>
            <label className="block"><span className={labelClass}>Description</span><textarea maxLength={4000} rows={2} value={planDescription} onChange={(event) => setPlanDescription(event.target.value)} className={inputClass} /></label>
            <div className="grid gap-3 sm:grid-cols-3"><label><span className={labelClass}>Monthly price (₦)</span><input inputMode="decimal" value={monthlyPrice} onChange={(event) => setMonthlyPrice(event.target.value)} className={inputClass} placeholder="Leave blank to disable" /></label><label><span className={labelClass}>Annual price (₦)</span><input inputMode="decimal" value={annualPrice} onChange={(event) => setAnnualPrice(event.target.value)} className={inputClass} placeholder="Leave blank to disable" /></label><label><span className={labelClass}>Trial days</span><input type="number" min="0" step="1" required value={trialDays} onChange={(event) => setTrialDays(event.target.value)} className={inputClass} /></label></div>
            <label className="flex items-center gap-2 text-sm font-semibold text-brand-950"><input type="checkbox" checked={planActive} onChange={(event) => setPlanActive(event.target.checked)} className="h-4 w-4 accent-brand-950" />Active for plan selection</label>
            <div className="space-y-3 border-t border-border pt-4"><div className="flex items-center justify-between gap-3"><div><h3 className="font-bold text-brand-950">Feature entitlements and limits</h3><p className="text-xs text-muted">Use database feature and limit keys; each limit key must be unique within a plan.</p></div><button type="button" onClick={() => setFeatureRows((rows) => [...rows, { key: "", enabled: true, limits: [] }])} className="inline-flex items-center gap-1 rounded-lg border border-border px-2.5 py-2 text-xs font-bold"><Plus className="h-3.5 w-3.5" />Feature</button></div>
              {featureRows.map((feature, index) => <div key={index} className="space-y-2 rounded-lg border border-border p-3"><div className="flex items-end gap-2"><label className="min-w-0 flex-1"><span className={labelClass}>Feature key</span><input value={feature.key} onChange={(event) => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, key: event.target.value } : row))} className={inputClass} placeholder="catalogue" /></label><label className="flex h-10 items-center gap-1.5 whitespace-nowrap text-xs font-semibold"><input type="checkbox" checked={feature.enabled} onChange={(event) => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, enabled: event.target.checked } : row))} className="accent-brand-950" />Enabled</label><button type="button" aria-label="Remove feature" onClick={() => setFeatureRows((rows) => rows.filter((_, i) => i !== index))} className="rounded-lg p-2 text-red-700 hover:bg-red-50"><Trash2 className="h-4 w-4" /></button></div>
                {feature.limits.map((limit, limitIndex) => <div key={limitIndex} className="grid grid-cols-[1fr_0.8fr_auto] items-end gap-2"><label><span className={labelClass}>Limit key</span><input value={limit.key} onChange={(event) => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, limits: row.limits.map((item, n) => n === limitIndex ? { ...item, key: event.target.value } : item) } : row))} className={inputClass} placeholder="products" /></label><label><span className={labelClass}>Limit value</span><input type="number" min="0" step="1" value={limit.value} onChange={(event) => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, limits: row.limits.map((item, n) => n === limitIndex ? { ...item, value: event.target.value } : item) } : row))} className={inputClass} /></label><button type="button" aria-label="Remove limit" onClick={() => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, limits: row.limits.filter((_, n) => n !== limitIndex) } : row))} className="rounded-lg p-2 text-red-700 hover:bg-red-50"><Trash2 className="h-4 w-4" /></button></div>)}
                <button type="button" onClick={() => setFeatureRows((rows) => rows.map((row, i) => i === index ? { ...row, limits: [...row.limits, { key: "", value: "" }] } : row))} className="text-xs font-bold text-accent-700">+ Add limit</button>
              </div>)}
              {!featureRows.length && <p className="rounded-lg bg-gray-50 p-3 text-xs text-muted">No features configured for this plan.</p>}
            </div>
            <button type="submit" disabled={saving} className="inline-flex w-full items-center justify-center gap-2 rounded-lg bg-brand-950 px-4 py-3 text-sm font-bold text-white hover:bg-brand-900 disabled:opacity-60">{saving && <Loader2 className="h-4 w-4 animate-spin" />}{editingPlanId ? "Save plan configuration" : "Create configured plan"}</button>
          </form>
        </section>}

        {tab === "subscriptions" && <section className="space-y-5">
          <div><h2 className="text-xl font-extrabold text-brand-950">Vendor subscriptions and history</h2><p className="mt-1 text-sm text-muted">Vendor IDs are shown directly from protected subscription records. Access changes preserve payment and subscription history.</p></div>
          <form onSubmit={grantSubscription} className="grid gap-3 rounded-xl border border-border bg-white p-4 sm:grid-cols-2 xl:grid-cols-5"><label><span className={labelClass}>Vendor ID</span><input required value={vendorId} onChange={(event) => setVendorId(event.target.value)} className={inputClass} placeholder="UUID" /></label><label><span className={labelClass}>Configured plan</span><select required value={grantPlanId} onChange={(event) => setGrantPlanId(event.target.value)} className={inputClass}><option value="">Choose plan</option>{plans.filter((plan) => !plan.archived_at).map((plan) => <option key={plan.id} value={plan.id}>{plan.name}{plan.is_active ? " · active" : " · inactive"}</option>)}</select></label><label><span className={labelClass}>Access type</span><select value={accessType} onChange={(event) => setAccessType(event.target.value as "trialing" | "complimentary")} className={inputClass}><option value="trialing">Configured trial</option><option value="complimentary">Complimentary</option></select></label>{accessType === "complimentary" && <label><span className={labelClass}>Optional expiry</span><input type="datetime-local" value={complimentaryExpiry} onChange={(event) => setComplimentaryExpiry(event.target.value)} className={inputClass} /></label>}<label><span className={labelClass}>Reason</span><input required maxLength={1000} value={grantReason} onChange={(event) => setGrantReason(event.target.value)} className={inputClass} /></label><div className="sm:col-span-2 xl:col-span-5"><button disabled={saving} className="rounded-lg bg-brand-950 px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50">Grant configured {accessType === "trialing" ? "trial" : "complimentary access"}</button></div></form>
          <Table headers={["Vendor", "Status", "Plan", "Interval", "Trial / expiry", "Next renewal", "Updated"]}>{subscriptions.map((row) => <tr key={row.vendor_id}><DataCell mono>{row.vendor_id}</DataCell><DataCell>{row.status}</DataCell><DataCell>{row.plan_id ? textCell(planById.get(row.plan_id)?.name) : "—"}</DataCell><DataCell>{row.billing_interval ?? "—"}</DataCell><DataCell>{dateText(row.trial_ends_at ?? row.expires_at)}</DataCell><DataCell>{dateText(row.next_renewal_at)}</DataCell><DataCell>{dateText(row.updated_at)}</DataCell></tr>)}{!subscriptions.length && <tr><DataCell>No subscription rows found.</DataCell></tr>}</Table>
          <h3 className="text-lg font-bold text-brand-950">Subscription payments</h3><Table headers={["Vendor", "Status", "Plan", "Interval", "Amount", "Reference", "Initiated", "Paid"]}>{payments.map((row) => <tr key={row.id}><DataCell mono>{row.vendor_id}</DataCell><DataCell>{row.status}</DataCell><DataCell>{textCell(planById.get(row.plan_id)?.name)}</DataCell><DataCell>{row.billing_interval}</DataCell><DataCell>{formatNaira(row.amount_kobo)}</DataCell><DataCell mono>{row.paystack_reference}</DataCell><DataCell>{dateText(row.initiated_at)}</DataCell><DataCell>{dateText(row.paid_at)}</DataCell></tr>)}{!payments.length && <tr><DataCell>No subscription payments found.</DataCell></tr>}</Table>
          <h3 className="text-lg font-bold text-brand-950">Subscription history</h3><Table headers={["Vendor", "Event", "Transition", "Plan", "Interval", "Amount", "Actor", "Created"]}>{history.map((row) => <tr key={row.id}><DataCell mono>{row.vendor_id}</DataCell><DataCell>{row.event_type}</DataCell><DataCell>{row.from_status ?? "—"} → {row.to_status ?? "—"}</DataCell><DataCell>{row.plan_key_snapshot ?? "—"}</DataCell><DataCell>{row.billing_interval ?? "—"}</DataCell><DataCell>{row.amount_kobo == null ? "—" : formatNaira(row.amount_kobo)}</DataCell><DataCell>{row.actor_type}</DataCell><DataCell>{dateText(row.created_at)}</DataCell></tr>)}{!history.length && <tr><DataCell>No history found.</DataCell></tr>}</Table>
        </section>}

        {tab === "entitlements" && <section className="space-y-6">
          <div><h2 className="text-xl font-extrabold text-brand-950">Global and Vendor entitlements</h2><p className="mt-1 text-sm text-muted">Limits use one key=value pair per line. Empty or unset feature state leaves the feature flag unspecified.</p></div>
          <form onSubmit={saveGlobalControl} className="grid gap-3 rounded-xl border border-border bg-white p-4 sm:grid-cols-2 xl:grid-cols-5"><label><span className={labelClass}>Global feature key</span><input required value={globalFeature} onChange={(event) => setGlobalFeature(event.target.value)} className={inputClass} placeholder="analytics" /></label><label><span className={labelClass}>Feature state</span><select value={globalEnabled} onChange={(event) => setGlobalEnabled(event.target.value)} className={inputClass}><option value="unset">No flag override</option><option value="true">Enabled</option><option value="false">Disabled</option></select></label><label className="xl:col-span-2"><span className={labelClass}>Limits (key=value per line)</span><textarea rows={2} value={globalLimits} onChange={(event) => setGlobalLimits(event.target.value)} className={inputClass} placeholder="products=100&#10;team_members=5" /></label><label><span className={labelClass}>Start (optional)</span><input type="datetime-local" value={globalStartsAt} onChange={(event) => setGlobalStartsAt(event.target.value)} className={inputClass} /></label><label><span className={labelClass}>End (optional)</span><input type="datetime-local" value={globalEndsAt} onChange={(event) => setGlobalEndsAt(event.target.value)} className={inputClass} /></label><button disabled={saving} className="rounded-lg bg-brand-950 px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50 sm:col-span-2 xl:col-span-5">Save global entitlement</button></form>
          <Table headers={["Feature", "State", "Limits", "Starts", "Ends", "Updated"]}>{globalControls.map((row) => <tr key={row.feature_key}><DataCell>{row.feature_key}</DataCell><DataCell>{row.is_enabled == null ? "No flag override" : row.is_enabled ? "Enabled" : "Disabled"}</DataCell><DataCell>{Object.entries(row.limits ?? {}).map(([key, value]) => `${key}=${String(value)}`).join(", ") || "—"}</DataCell><DataCell>{dateText(row.starts_at)}</DataCell><DataCell>{dateText(row.ends_at)}</DataCell><DataCell>{dateText(row.updated_at)}</DataCell></tr>)}{!globalControls.length && <tr><DataCell>No global controls configured.</DataCell></tr>}</Table>
          <form onSubmit={grantOverride} className="grid gap-3 rounded-xl border border-border bg-white p-4 sm:grid-cols-2 xl:grid-cols-4"><div className="sm:col-span-2 xl:col-span-4"><h3 className="text-lg font-bold text-brand-950">Vendor-specific override</h3></div><label><span className={labelClass}>Vendor ID</span><input required value={overrideVendorId} onChange={(event) => setOverrideVendorId(event.target.value)} className={inputClass} placeholder="UUID" /></label><label><span className={labelClass}>Feature key</span><input required value={overrideFeature} onChange={(event) => setOverrideFeature(event.target.value)} className={inputClass} placeholder="catalogue" /></label><label><span className={labelClass}>Feature state</span><select value={overrideEnabled} onChange={(event) => setOverrideEnabled(event.target.value)} className={inputClass}><option value="unset">No flag override</option><option value="true">Enabled</option><option value="false">Disabled</option></select></label><label><span className={labelClass}>Grant type</span><select value={overrideGrantType} onChange={(event) => setOverrideGrantType(event.target.value)} className={inputClass}><option value="custom">Custom</option><option value="temporary">Temporary</option><option value="complimentary">Complimentary</option></select></label><label className="xl:col-span-2"><span className={labelClass}>Limits (key=value per line)</span><textarea rows={2} value={overrideLimits} onChange={(event) => setOverrideLimits(event.target.value)} className={inputClass} placeholder="products=25" /></label><label><span className={labelClass}>Starts (optional)</span><input type="datetime-local" value={overrideStartsAt} onChange={(event) => setOverrideStartsAt(event.target.value)} className={inputClass} /></label><label><span className={labelClass}>Ends (optional)</span><input type="datetime-local" value={overrideEndsAt} onChange={(event) => setOverrideEndsAt(event.target.value)} className={inputClass} /></label><label className="sm:col-span-2 xl:col-span-4"><span className={labelClass}>Reason</span><input required maxLength={1000} value={overrideReason} onChange={(event) => setOverrideReason(event.target.value)} className={inputClass} /></label><button disabled={saving} className="rounded-lg bg-brand-950 px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50 sm:col-span-2 xl:col-span-4">Grant Vendor override</button></form>
          <Table headers={["Vendor", "Feature", "State", "Limits", "Type", "Reason", "Starts", "Ends", "Revoked", "Action"]}>{overrides.map((row) => <tr key={row.id}><DataCell mono>{row.vendor_id}</DataCell><DataCell>{row.feature_key}</DataCell><DataCell>{row.is_enabled == null ? "No flag override" : row.is_enabled ? "Enabled" : "Disabled"}</DataCell><DataCell>{Object.entries(row.limits ?? {}).map(([key, value]) => `${key}=${String(value)}`).join(", ") || "—"}</DataCell><DataCell>{row.grant_type}</DataCell><DataCell>{row.reason}</DataCell><DataCell>{dateText(row.starts_at)}</DataCell><DataCell>{dateText(row.ends_at)}</DataCell><DataCell>{dateText(row.revoked_at)}</DataCell><DataCell>{!row.revoked_at && <button type="button" disabled={saving} onClick={() => void revokeOverride(row)} className="rounded border border-red-200 px-2 py-1 text-xs font-bold text-red-700">Revoke</button>}</DataCell></tr>)}{!overrides.length && <tr><DataCell>No Vendor overrides configured.</DataCell></tr>}</Table>
        </section>}

        {tab === "roles" && <section className="space-y-5">
          <div className="rounded-xl border border-amber-200 bg-amber-50 p-4 text-sm text-amber-950"><b>Trusted role security.</b> Access is read only from signed Auth <code>app_metadata.platform_role</code>. Vendor roles and user-editable <code>user_metadata</code> do not grant platform access. First Super Admin bootstrap must be performed through trusted Supabase Auth administration; this page can grant or revoke later roles through a server-only service key. Self-revocation is blocked.</div>
          <div role="status" className={`rounded-xl border p-4 text-sm ${workerRoleConfigured ? "border-green-200 bg-green-50 text-green-900" : "border-amber-200 bg-amber-50 text-amber-950"}`}>Worker service-role secret: <b>{workerRoleConfigured === null ? "Checking configuration…" : workerRoleConfigured ? "Configured (secret value hidden)" : "Missing or unavailable; role changes fail closed"}</b></div>
          <form onSubmit={(event) => void provisionRole(event, true)} className="space-y-3 rounded-xl border border-border bg-white p-4 sm:p-5"><h2 className="text-xl font-extrabold text-brand-950">Grant trusted Super Admin role</h2><p className="text-sm text-muted">Use an existing Auth user ID. Do not enter passwords, access tokens, or service credentials.</p><label className="block"><span className={labelClass}>Auth user ID</span><input required pattern={UUID_RE.source} value={roleTargetId} onChange={(event) => setRoleTargetId(event.target.value)} className={inputClass} placeholder="UUID" /></label><button disabled={saving} className="rounded-lg bg-brand-950 px-4 py-2.5 text-sm font-bold text-white disabled:opacity-50">Grant trusted platform role</button></form>
          <form onSubmit={(event) => void provisionRole(event, false)} className="space-y-3 rounded-xl border border-red-200 bg-white p-4 sm:p-5"><h2 className="text-xl font-extrabold text-brand-950">Revoke trusted Super Admin role</h2><label className="block"><span className={labelClass}>Auth user ID</span><input required pattern={UUID_RE.source} value={roleTargetId} onChange={(event) => setRoleTargetId(event.target.value)} className={inputClass} placeholder="UUID" /></label><button disabled={saving} className="rounded-lg border border-red-300 px-4 py-2.5 text-sm font-bold text-red-700 hover:bg-red-50 disabled:opacity-50">Revoke trusted platform role</button></form>
          <div><h2 className="mb-2 text-lg font-bold text-brand-950">Recent subscription administration audit</h2><Table headers={["Actor user", "Action", "Subject", "Subject ID", "Vendor", "Created"]}>{audit.map((row) => <tr key={row.id}><DataCell mono>{row.actor_user_id}</DataCell><DataCell>{row.action}</DataCell><DataCell>{row.subject_type}</DataCell><DataCell mono>{row.subject_id ?? "—"}</DataCell><DataCell mono>{row.vendor_id ?? "—"}</DataCell><DataCell>{dateText(row.created_at)}</DataCell></tr>)}{!audit.length && <tr><DataCell>No platform subscription audit events found.</DataCell></tr>}</Table></div>
        </section>}
      </>}
      {saving && <p className="fixed bottom-4 right-4 inline-flex items-center gap-2 rounded-full bg-brand-950 px-4 py-2 text-xs font-bold text-white shadow-lg"><Loader2 className="h-3.5 w-3.5 animate-spin" />Saving protected change…</p>}
    </div>
  </main>;
}
