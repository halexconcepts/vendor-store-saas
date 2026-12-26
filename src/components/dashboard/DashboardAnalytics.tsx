import { useEffect, useMemo, useState } from "react";
import { AlertCircle, BarChart3, CalendarDays, RefreshCw, ShoppingBag, TrendingUp } from "lucide-react";
import type { DashboardVendor } from "./DashboardOverview";
import type { InventoryOverview } from "../../lib/inventory";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  fetchDashboardAnalytics,
  type AnalyticsDateRange,
  type AnalyticsOrder,
  type DashboardAnalyticsData,
} from "../../lib/dashboardAnalytics";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Select from "../ui/Select";

type RangePreset = "today" | "7d" | "30d" | "90d" | "custom";

type DashboardAnalyticsProps = {
  vendor: DashboardVendor;
  inventory: InventoryOverview | null;
  inventoryLoading: boolean;
  inventoryError: string;
  onRetryInventory: () => void;
};

type ProductMetric = { id: string; name: string; units: number; revenueKobo: number };
type ChartBucket = { key: string; label: string; revenueKobo: number; orders: number };

const ORDER_STATUSES = [
  { key: "pending", label: "Pending", color: "#D97706" },
  { key: "processing", label: "Processing", color: "#2563EB" },
  { key: "on_hold", label: "On hold", color: "#7C3AED" },
  { key: "completed", label: "Completed", color: "#16A34A" },
  { key: "cancelled", label: "Cancelled", color: "#DC2626" },
] as const;

const numberFormat = new Intl.NumberFormat("en-NG");
const nairaFormat = new Intl.NumberFormat("en-NG", {
  style: "currency",
  currency: "NGN",
  maximumFractionDigits: 0,
});

function todayInLagos(): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Africa/Lagos",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date());
  const get = (type: string) => parts.find((part) => part.type === type)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

function shiftDate(date: string, amount: number): string {
  const [year, month, day] = date.split("-").map(Number);
  const shifted = new Date(Date.UTC(year, month - 1, day + amount));
  return `${shifted.getUTCFullYear()}-${String(shifted.getUTCMonth() + 1).padStart(2, "0")}-${String(shifted.getUTCDate()).padStart(2, "0")}`;
}

function dateKeyInLagos(value: string): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Africa/Lagos",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date(value));
  const get = (type: string) => parts.find((part) => part.type === type)?.value ?? "";
  return `${get("year")}-${get("month")}-${get("day")}`;
}

function dateRange(preset: RangePreset, custom: AnalyticsDateRange): AnalyticsDateRange {
  const today = todayInLagos();
  if (preset === "today") return { from: today, to: today };
  const days = preset === "7d" ? 7 : preset === "90d" ? 90 : 30;
  if (preset !== "custom") return { from: shiftDate(today, 1 - days), to: today };
  return custom;
}

function moneyFromKobo(value: number): string {
  return nairaFormat.format(value / 100);
}

function numberValue(value: number | string | null | undefined): number {
  const parsed = typeof value === "number" ? value : Number(value ?? 0);
  return Number.isFinite(parsed) ? parsed : 0;
}

function shortDate(value: string): string {
  const date = new Date(`${value}T12:00:00+01:00`);
  return new Intl.DateTimeFormat("en-NG", { day: "numeric", month: "short", timeZone: "Africa/Lagos" }).format(date);
}

function currencyCompact(kobo: number): string {
  const amount = kobo / 100;
  if (amount >= 1_000_000) return `₦${(amount / 1_000_000).toFixed(1)}m`;
  if (amount >= 1_000) return `₦${(amount / 1_000).toFixed(0)}k`;
  return `₦${Math.round(amount)}`;
}

function makeBuckets(range: AnalyticsDateRange): ChartBucket[] {
  const dayCount = Math.max(
    1,
    Math.round((Date.parse(`${range.to}T00:00:00Z`) - Date.parse(`${range.from}T00:00:00Z`)) / 86_400_000) + 1,
  );
  const stepDays = dayCount > 90 ? Math.ceil(dayCount / 90) : 1;
  const buckets: ChartBucket[] = [];
  for (let offset = 0; offset < dayCount; offset += stepDays) {
    const key = shiftDate(range.from, offset);
    const last = Math.min(dayCount - 1, offset + stepDays - 1);
    const end = shiftDate(range.from, last);
    buckets.push({
      key,
      label: stepDays === 1 ? shortDate(key) : `${shortDate(key)} – ${shortDate(end)}`,
      revenueKobo: 0,
      orders: 0,
    });
  }
  return buckets;
}

function axisLabelIndexes(length: number): number[] {
  return [...new Set([0, Math.floor((length - 1) / 2), length - 1])];
}

function bucketIndex(range: AnalyticsDateRange, value: string, stepDays: number, length: number): number {
  const key = dateKeyInLagos(value);
  const difference = Math.floor(
    (Date.parse(`${key}T00:00:00Z`) - Date.parse(`${range.from}T00:00:00Z`)) / 86_400_000,
  );
  return Math.max(0, Math.min(length - 1, Math.floor(difference / stepDays)));
}

function buildProductMetrics(orders: AnalyticsOrder[]): ProductMetric[] {
  const metrics = new Map<string, ProductMetric>();
  for (const order of orders) {
    for (const item of order.order_items ?? []) {
      const id = item.product_id || item.product_name_snapshot;
      const current = metrics.get(id) ?? {
        id,
        name: item.product_name_snapshot || "Product no longer in catalogue",
        units: 0,
        revenueKobo: 0,
      };
      current.units += Math.max(0, Math.trunc(numberValue(item.quantity)));
      current.revenueKobo += numberValue(item.line_total_kobo);
      metrics.set(id, current);
    }
  }
  return [...metrics.values()];
}

function MetricCard({ label, value, detail, icon: Icon }: {
  label: string;
  value: string;
  detail: string;
  icon: typeof ShoppingBag;
}) {
  return (
    <Card padding="md" className="min-w-0">
      <div className="flex items-center justify-between gap-3">
        <p className="text-sm font-semibold text-muted">{label}</p>
        <Icon className="h-4 w-4 shrink-0 text-brand-800" aria-hidden="true" />
      </div>
      <p className="mt-2 truncate text-2xl font-extrabold tracking-tight text-brand-950">{value}</p>
      <p className="mt-1 text-xs leading-5 text-muted">{detail}</p>
    </Card>
  );
}

function EmptyChart({ title, description }: { title: string; description: string }) {
  return (
    <div className="flex min-h-48 flex-col items-center justify-center rounded-lg bg-background px-5 text-center">
      <BarChart3 className="h-6 w-6 text-muted" aria-hidden="true" />
      <p className="mt-2 text-sm font-bold text-brand-950">{title}</p>
      <p className="mt-1 max-w-xs text-xs leading-5 text-muted">{description}</p>
    </div>
  );
}

function RevenueLineChart({ buckets }: { buckets: ChartBucket[] }) {
  if (!buckets.some((bucket) => bucket.revenueKobo > 0)) {
    return <EmptyChart title="No confirmed revenue in this period" description="Revenue appears here when an order payment is confirmed." />;
  }
  const width = 640;
  const height = 210;
  const left = 48;
  const top = 12;
  const plotWidth = 572;
  const plotHeight = 150;
  const max = Math.max(...buckets.map((bucket) => bucket.revenueKobo), 1);
  const points = buckets.map((bucket, index) => {
    const x = left + (buckets.length === 1 ? plotWidth / 2 : (index / (buckets.length - 1)) * plotWidth);
    const y = top + plotHeight - (bucket.revenueKobo / max) * plotHeight;
    return `${x},${y}`;
  }).join(" ");
  const labels = axisLabelIndexes(buckets.length);
  return (
    <figure className="min-w-0" aria-label="Confirmed revenue over time">
      <div className="overflow-hidden">
        <svg viewBox={`0 0 ${width} ${height}`} role="img" aria-label="Line chart of confirmed revenue by date" className="h-auto w-full">
          {[0, 0.5, 1].map((fraction) => {
            const y = top + plotHeight * fraction;
            return <g key={fraction}><line x1={left} x2={left + plotWidth} y1={y} y2={y} stroke="#E5E7EB" strokeDasharray="3 4" /><text x={left - 7} y={y + 4} textAnchor="end" fill="#64748B" fontSize="10">{currencyCompact(max * (1 - fraction))}</text></g>;
          })}
          <polyline points={points} fill="none" stroke="#D97706" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
          {buckets.map((bucket, index) => {
            const x = left + (buckets.length === 1 ? plotWidth / 2 : (index / (buckets.length - 1)) * plotWidth);
            const y = top + plotHeight - (bucket.revenueKobo / max) * plotHeight;
            return <circle key={bucket.key} cx={x} cy={y} r="3.5" fill="#FFFFFF" stroke="#D97706" strokeWidth="2"><title>{bucket.label}: {moneyFromKobo(bucket.revenueKobo)}</title></circle>;
          })}
          {labels.map((index) => <text key={buckets[index]?.key} x={left + (buckets.length === 1 ? plotWidth / 2 : (index / (buckets.length - 1)) * plotWidth)} y={height - 12} textAnchor={index === 0 ? "start" : index === buckets.length - 1 ? "end" : "middle"} fill="#64748B" fontSize="10">{buckets[index]?.label}</text>)}
        </svg>
      </div>
      <figcaption className="mt-1 text-xs text-muted">Revenue is grouped by confirmed payment date.</figcaption>
    </figure>
  );
}

function OrdersBarChart({ buckets }: { buckets: ChartBucket[] }) {
  if (!buckets.some((bucket) => bucket.orders > 0)) {
    return <EmptyChart title="No orders placed in this period" description="Orders will appear here as customers place them." />;
  }
  const width = 640;
  const height = 210;
  const left = 24;
  const top = 12;
  const plotWidth = 596;
  const plotHeight = 150;
  const max = Math.max(...buckets.map((bucket) => bucket.orders), 1);
  const slot = plotWidth / buckets.length;
  const barWidth = Math.max(2, Math.min(18, slot * 0.65));
  const labels = axisLabelIndexes(buckets.length);
  return (
    <figure className="min-w-0" aria-label="Orders placed over time">
      <div className="overflow-hidden">
        <svg viewBox={`0 0 ${width} ${height}`} role="img" aria-label="Bar chart of orders placed by date" className="h-auto w-full">
          {[0, 0.5, 1].map((fraction) => {
            const y = top + plotHeight * fraction;
            return <g key={fraction}><line x1={left} x2={left + plotWidth} y1={y} y2={y} stroke="#E5E7EB" strokeDasharray="3 4" /><text x={left - 7} y={y + 4} textAnchor="end" fill="#64748B" fontSize="10">{Math.round(max * (1 - fraction))}</text></g>;
          })}
          {buckets.map((bucket, index) => {
            const barHeight = (bucket.orders / max) * plotHeight;
            const x = left + index * slot + (slot - barWidth) / 2;
            return <rect key={bucket.key} x={x} y={top + plotHeight - barHeight} width={barWidth} height={barHeight} rx="2" fill="#374151"><title>{bucket.label}: {bucket.orders} orders</title></rect>;
          })}
          {labels.map((index) => <text key={buckets[index]?.key} x={left + (buckets.length === 1 ? plotWidth / 2 : (index / (buckets.length - 1)) * plotWidth)} y={height - 12} textAnchor={buckets.length === 1 ? "middle" : index === 0 ? "start" : index === buckets.length - 1 ? "end" : "middle"} fill="#64748B" fontSize="10">{buckets[index]?.label}</text>)}
        </svg>
      </div>
      <figcaption className="mt-1 text-xs text-muted">Each order is counted once by its placed date.</figcaption>
    </figure>
  );
}

function OrderStatusChart({ orders }: { orders: AnalyticsOrder[] }) {
  const counts = ORDER_STATUSES.map((status) => ({ ...status, count: orders.filter((order) => order.order_status === status.key).length }));
  if (orders.length === 0) return <EmptyChart title="No order status data" description="Status distribution will appear after an order is placed." />;
  const total = orders.length;
  const circumference = 2 * Math.PI * 44;
  let offset = 0;
  return (
    <div className="flex flex-col items-center gap-5 sm:flex-row sm:items-center">
      <svg viewBox="0 0 120 120" role="img" aria-label={`Donut chart of order status for ${total} orders`} className="h-36 w-36 shrink-0 -rotate-90">
        <circle cx="60" cy="60" r="44" fill="none" stroke="#E5E7EB" strokeWidth="16" />
        {counts.filter((item) => item.count > 0).map((item) => {
          const length = (item.count / total) * circumference;
          const circle = <circle key={item.key} cx="60" cy="60" r="44" fill="none" stroke={item.color} strokeWidth="16" strokeDasharray={`${length} ${circumference - length}`} strokeDashoffset={-offset}><title>{item.label}: {item.count}</title></circle>;
          offset += length;
          return circle;
        })}
        <text x="60" y="57" textAnchor="middle" transform="rotate(90 60 60)" fill="#111827" fontSize="20" fontWeight="700">{total}</text>
        <text x="60" y="72" textAnchor="middle" transform="rotate(90 60 60)" fill="#64748B" fontSize="9">orders</text>
      </svg>
      <ul className="grid w-full grid-cols-2 gap-x-3 gap-y-2 text-xs">
        {counts.map((item) => <li key={item.key} className="flex min-w-0 items-center gap-2"><span className="h-2.5 w-2.5 shrink-0 rounded-full" style={{ backgroundColor: item.color }} aria-hidden="true" /><span className="min-w-0 flex-1 truncate text-muted">{item.label}</span><span className="font-bold text-brand-950">{item.count}</span></li>)}
      </ul>
    </div>
  );
}

function ProductRanking({ title, products, metric }: { title: string; products: ProductMetric[]; metric: "units" | "revenueKobo" }) {
  const ranked = [...products].sort((a, b) => b[metric] - a[metric]).slice(0, 5);
  if (!ranked.length) return <EmptyChart title="No confirmed product sales" description="Products appear here after an order payment is confirmed." />;
  const max = Math.max(...ranked.map((product) => product[metric]), 1);
  return (
    <div className="space-y-4" aria-label={title}>
      {ranked.map((product, index) => {
        const value = product[metric];
        return <div key={product.id} className="space-y-1.5"><div className="flex items-center gap-3"><span className="w-5 shrink-0 text-xs font-bold text-muted">{index + 1}.</span><span className="min-w-0 flex-1 truncate text-sm font-semibold text-brand-950">{product.name}</span><span className="shrink-0 text-xs font-bold text-brand-800">{metric === "units" ? `${numberFormat.format(value)} units` : moneyFromKobo(value)}</span></div><div className="ml-8 h-1.5 overflow-hidden rounded-full bg-background"><div className="h-full rounded-full bg-accent-500" style={{ width: `${Math.max(value > 0 ? 3 : 0, (value / max) * 100)}%` }} /></div></div>;
      })}
    </div>
  );
}

export default function DashboardAnalytics({ vendor, inventory, inventoryLoading, inventoryError, onRetryInventory }: DashboardAnalyticsProps) {
  const today = todayInLagos();
  const [preset, setPreset] = useState<RangePreset>("30d");
  const [customFrom, setCustomFrom] = useState(shiftDate(today, -29));
  const [customTo, setCustomTo] = useState(today);
  const [data, setData] = useState<DashboardAnalyticsData | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [reloadToken, setReloadToken] = useState(0);
  const range = dateRange(preset, { from: customFrom, to: customTo });
  const invalidCustomRange = preset === "custom" && (!customFrom || !customTo || customFrom > customTo);

  useEffect(() => {
    if (invalidCustomRange) {
      setLoading(false);
      setData(null);
      setError("Choose a valid start and end date.");
      return;
    }
    let cancelled = false;
    async function load() {
      setLoading(true);
      setError("");
      try {
        const result = await fetchDashboardAnalytics(createSupabaseBrowserClient(), {
          vendorId: vendor.id,
          storefrontId: vendor.storefront?.id ?? "",
          ownerUserId: vendor.ownerUserId,
          range,
        });
        if (!cancelled) setData(result);
      } catch (caught) {
        if (!cancelled) {
          setData(null);
          setError(caught instanceof Error ? caught.message : "We couldn't load Storefront analytics.");
        }
      } finally {
        if (!cancelled) setLoading(false);
      }
    }
    void load();
    return () => { cancelled = true; };
  }, [vendor.id, vendor.ownerUserId, vendor.storefront?.id, range.from, range.to, invalidCustomRange, reloadToken]);

  const derived = useMemo(() => {
    const buckets = makeBuckets(range);
    const dayCount = Math.max(1, Math.round((Date.parse(`${range.to}T00:00:00Z`) - Date.parse(`${range.from}T00:00:00Z`)) / 86_400_000) + 1);
    const stepDays = dayCount > 90 ? Math.ceil(dayCount / 90) : 1;
    const placed = data?.placedOrders ?? [];
    const paid = data?.paidOrders ?? [];
    for (const order of placed) buckets[bucketIndex(range, order.placed_at, stepDays, buckets.length)].orders += 1;
    for (const order of paid) buckets[bucketIndex(range, order.paid_at ?? order.placed_at, stepDays, buckets.length)].revenueKobo += numberValue(order.amount_paid_kobo);
    const revenueKobo = paid.reduce((sum, order) => sum + numberValue(order.amount_paid_kobo), 0);
    const customers = new Set(placed.map((order) => order.customer_id).filter((id): id is string => Boolean(id)));
    return {
      buckets,
      revenueKobo,
      averageOrderKobo: paid.length ? revenueKobo / paid.length : 0,
      customerCount: customers.size,
      pendingCount: placed.filter((order) => order.order_status === "pending").length,
      statusOrders: placed,
      products: buildProductMetrics(paid),
      recentOrders: [...placed].sort((a, b) => b.placed_at.localeCompare(a.placed_at)).slice(0, 6),
    };
  }, [data, range]);

  const lowStock = (inventory?.items ?? [])
    .filter((item) => item.status === "low_stock" || item.status === "out_of_stock")
    .sort((a, b) => a.quantityAvailable - b.quantityAvailable)
    .slice(0, 6);
  const rangeLabel = preset === "today" ? "Today" : preset === "7d" ? "Last 7 days" : preset === "90d" ? "Last 90 days" : preset === "custom" ? `${shortDate(range.from)} – ${shortDate(range.to)}` : "Last 30 days";
  const orderMetricsAvailable = loading || data?.canViewOrders === true;
  const orderMetricValue = (value: string) => loading ? "…" : orderMetricsAvailable ? value : "—";

  return (
    <section aria-label="Storefront analytics" className="space-y-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <div className="space-y-1">
          <div className="flex flex-wrap items-center gap-2">
            <h3 className="text-sm font-bold uppercase tracking-wider text-muted">Storefront analytics</h3>
            <Badge variant="neutral">{vendor.storefront?.displayName || vendor.storefront?.slug || "Storefront"}</Badge>
          </div>
          <p className="text-xs leading-5 text-muted">Order activity follows placed dates. Revenue follows confirmed payment dates.</p>
        </div>
        <div className="flex flex-col gap-2 sm:items-end">
          <Select label="Date range" value={preset} onChange={(event) => setPreset(event.target.value as RangePreset)} className="py-2">
            <option value="today">Today</option><option value="7d">Last 7 days</option><option value="30d">Last 30 days</option><option value="90d">Last 90 days</option><option value="custom">Custom range</option>
          </Select>
          {preset === "custom" && <div className="grid grid-cols-2 gap-2">
            <label className="text-xs font-semibold text-muted">From<input aria-label="Start date" type="date" value={customFrom} max={customTo || undefined} onChange={(event) => setCustomFrom(event.target.value)} className="mt-1 block w-full rounded-lg border border-border bg-white px-3 py-2 text-sm text-brand-950 focus:border-accent-500 focus:outline-none focus:ring-2 focus:ring-accent-500/10" /></label>
            <label className="text-xs font-semibold text-muted">To<input aria-label="End date" type="date" value={customTo} min={customFrom || undefined} max={today} onChange={(event) => setCustomTo(event.target.value)} className="mt-1 block w-full rounded-lg border border-border bg-white px-3 py-2 text-sm text-brand-950 focus:border-accent-500 focus:outline-none focus:ring-2 focus:ring-accent-500/10" /></label>
          </div>}
        </div>
      </div>

      {error ? <Card padding="md" role="alert" className="flex flex-col gap-3 border-danger/20 sm:flex-row sm:items-center sm:justify-between">
        <div className="flex items-start gap-3"><AlertCircle className="mt-0.5 h-5 w-5 shrink-0 text-danger" aria-hidden="true" /><div><p className="text-sm font-bold text-brand-950">Analytics unavailable</p><p className="mt-1 text-sm text-muted">{error}</p></div></div>
        <Button type="button" variant="outline" onClick={() => setReloadToken((value) => value + 1)}><RefreshCw className="h-4 w-4" aria-hidden="true" />Retry</Button>
      </Card> : <>
        <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
          <MetricCard label="Total revenue" value={orderMetricValue(moneyFromKobo(derived.revenueKobo))} detail={`Payments confirmed · ${rangeLabel}`} icon={TrendingUp} />
          <MetricCard label="Total orders" value={orderMetricValue(numberFormat.format(data?.placedOrders.length ?? 0))} detail={`Orders placed during ${rangeLabel.toLowerCase()}`} icon={ShoppingBag} />
          <MetricCard label="Total products" value={loading ? "…" : numberFormat.format(data?.productCount ?? 0)} detail="Current non-archived Storefront catalogue" icon={BarChart3} />
          <MetricCard label="Total customers" value={orderMetricValue(numberFormat.format(derived.customerCount))} detail="Unique linked customers with orders in range" icon={ShoppingBag} />
          <MetricCard label="Average order value" value={orderMetricValue(moneyFromKobo(derived.averageOrderKobo))} detail="Confirmed revenue ÷ paid orders" icon={TrendingUp} />
          <MetricCard label="Pending orders" value={orderMetricValue(numberFormat.format(derived.pendingCount))} detail="Orders still waiting to start processing" icon={CalendarDays} />
        </div>

        {!data?.canViewOrders && !loading ? <Card padding="md" role="status" className="border-amber-200 bg-amber-50"><p className="text-sm font-bold text-brand-950">Order analytics need access</p><p className="mt-1 text-sm text-muted">Your Vendor role does not include order management access. Product totals remain available; order, customer, payment, and sales data are hidden.</p></Card> : loading ? <Card padding="md" className="animate-pulse"><div className="h-4 w-36 rounded bg-background" /><div className="mt-4 h-56 rounded-lg bg-background" /><span className="sr-only">Loading Storefront analytics…</span></Card> : <>
          <div className="grid gap-4 xl:grid-cols-2">
            <Card padding="md"><div className="mb-4"><h4 className="text-sm font-bold text-brand-950">Revenue over time</h4><p className="mt-1 text-xs text-muted">Confirmed payments only</p></div><RevenueLineChart buckets={derived.buckets} /></Card>
            <Card padding="md"><div className="mb-4"><h4 className="text-sm font-bold text-brand-950">Orders over time</h4><p className="mt-1 text-xs text-muted">All orders counted once when placed</p></div><OrdersBarChart buckets={derived.buckets} /></Card>
          </div>
          <div className="grid gap-4 xl:grid-cols-2">
            <Card padding="md"><div className="mb-4"><h4 className="text-sm font-bold text-brand-950">Order status</h4><p className="mt-1 text-xs text-muted">Orders placed during {rangeLabel.toLowerCase()}</p></div><OrderStatusChart orders={derived.statusOrders} /></Card>
            <Card padding="md"><div className="mb-4"><h4 className="text-sm font-bold text-brand-950">Best-selling products</h4><p className="mt-1 text-xs text-muted">Units in paid orders during this period</p></div><ProductRanking title="Best-selling products by units" products={derived.products} metric="units" /></Card>
          </div>
          <Card padding="md"><div className="mb-4"><h4 className="text-sm font-bold text-brand-950">Top products by revenue</h4><p className="mt-1 text-xs text-muted">Paid item totals from confirmed orders; each order is counted once</p></div><ProductRanking title="Top products by revenue" products={derived.products} metric="revenueKobo" /></Card>

          <Card padding="md"><div className="mb-4 flex items-center justify-between gap-3"><div><h4 className="text-sm font-bold text-brand-950">Recent orders</h4><p className="mt-1 text-xs text-muted">Latest orders placed in the selected period</p></div><a href="/orders" className="shrink-0 text-sm font-semibold text-accent-600 hover:text-accent-700">View orders</a></div>
            {derived.recentOrders.length ? <div className="overflow-x-auto"><table className="w-full min-w-[620px] text-left text-sm"><thead><tr className="border-b border-border text-xs uppercase tracking-wide text-muted"><th className="pb-3 pr-3 font-semibold">Order</th><th className="pb-3 pr-3 font-semibold">Customer</th><th className="pb-3 pr-3 font-semibold">Placed</th><th className="pb-3 pr-3 font-semibold">Order status</th><th className="pb-3 pr-3 font-semibold">Payment</th><th className="pb-3 text-right font-semibold">Total</th></tr></thead><tbody>{derived.recentOrders.map((order) => <tr key={order.id} className="border-b border-border/70 last:border-0"><td className="py-3 pr-3 font-bold text-brand-950">{order.order_number}</td><td className="max-w-40 truncate py-3 pr-3 text-brand-800">{order.customer_name_snapshot}</td><td className="whitespace-nowrap py-3 pr-3 text-muted">{shortDate(dateKeyInLagos(order.placed_at))}</td><td className="py-3 pr-3 capitalize text-brand-800">{order.order_status.replaceAll("_", " ")}</td><td className="py-3 pr-3 capitalize text-brand-800">{order.payment_status.replaceAll("_", " ")}</td><td className="whitespace-nowrap py-3 text-right font-semibold text-brand-950">{moneyFromKobo(numberValue(order.total_kobo))}</td></tr>)}</tbody></table></div> : <EmptyChart title="No recent orders" description="New Storefront orders will appear here." />}
          </Card>
        </>}

        <Card padding="md"><div className="mb-4 flex items-center justify-between gap-3"><div><h4 className="text-sm font-bold text-brand-950">Low-stock products</h4><p className="mt-1 text-xs text-muted">Current inventory snapshot for this Storefront</p></div><a href="/inventory" className="shrink-0 text-sm font-semibold text-accent-600 hover:text-accent-700">Open inventory</a></div>
          {inventoryLoading ? <p className="py-5 text-center text-sm text-muted">Loading current stock…</p> : inventoryError ? <div role="alert" className="flex flex-col gap-3 rounded-lg bg-rose-50 p-4 sm:flex-row sm:items-center sm:justify-between"><p className="text-sm text-rose-800">Stock status is unavailable. {inventoryError}</p><button type="button" onClick={onRetryInventory} className="text-left text-sm font-bold text-rose-800 underline">Retry</button></div> : lowStock.length ? <ul className="divide-y divide-border">{lowStock.map((item) => <li key={item.id} className="flex items-center gap-3 py-3 first:pt-0 last:pb-0"><div className="min-w-0 flex-1"><p className="truncate text-sm font-semibold text-brand-950">{item.productName}</p><p className="truncate text-xs text-muted">{item.variantName || item.sku || "Default variation"}</p></div><Badge variant={item.status === "out_of_stock" ? "danger" : "warning"}>{item.status === "out_of_stock" ? "Out of stock" : "Low stock"}</Badge><span className="w-16 text-right text-sm font-bold text-brand-950">{numberFormat.format(item.quantityAvailable)} left</span></li>)}</ul> : <div className="rounded-lg bg-background px-4 py-6 text-center"><p className="text-sm font-semibold text-brand-950">{vendor.storefront && !vendor.storefront.deletedAt ? "No low-stock products" : "No active Storefront"}</p><p className="mt-1 text-xs text-muted">{vendor.storefront && !vendor.storefront.deletedAt ? "Tracked Storefront inventory is above its alert thresholds." : "Create or restore a Storefront to track inventory."}</p></div>}
        </Card>
      </>}
    </section>
  );
}
