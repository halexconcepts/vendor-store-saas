import type { SupabaseClient } from "@supabase/supabase-js";

export type AnalyticsDateRange = {
  from: string;
  to: string;
};

export type AnalyticsOrderItem = {
  product_id: string;
  product_name_snapshot: string;
  quantity: number;
  line_total_kobo: number | string;
};

export type AnalyticsOrder = {
  id: string;
  customer_id: string | null;
  order_number: string;
  order_status: string;
  payment_status: string;
  total_kobo: number | string;
  amount_paid_kobo: number | string;
  placed_at: string;
  paid_at: string | null;
  customer_name_snapshot: string;
  order_items?: AnalyticsOrderItem[] | null;
};

export type DashboardAnalyticsData = {
  canViewOrders: boolean;
  productCount: number;
  placedOrders: AnalyticsOrder[];
  paidOrders: AnalyticsOrder[];
};

const PAGE_SIZE = 500;
const ORDER_SELECT = `
  id,
  customer_id,
  order_number,
  order_status,
  payment_status,
  total_kobo,
  amount_paid_kobo,
  placed_at,
  paid_at,
  customer_name_snapshot,
  order_items!order_items_vendor_id_order_id_fkey (
    product_id,
    product_name_snapshot,
    quantity,
    line_total_kobo
  )
`;

type VendorMember = {
  role?: string;
  status?: string;
  permissions?: Record<string, unknown> | null;
};

async function fetchOrderPages(
  supabase: SupabaseClient,
  vendorId: string,
  storefrontId: string,
  range: AnalyticsDateRange,
  paidAtRange: boolean,
): Promise<AnalyticsOrder[]> {
  const from = startOfLagosDay(range.from);
  const to = startOfLagosDay(addDays(range.to, 1));
  const orders: AnalyticsOrder[] = [];

  for (let offset = 0; ; offset += PAGE_SIZE) {
    let query = supabase
      .from("orders")
      .select(ORDER_SELECT)
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId);

    query = paidAtRange
      ? query
          .eq("payment_status", "paid")
          .neq("order_status", "cancelled")
          .gte("paid_at", from)
          .lt("paid_at", to)
          .order("paid_at", { ascending: true })
          .order("id", { ascending: true })
      : query
          .gte("placed_at", from)
          .lt("placed_at", to)
          .order("placed_at", { ascending: true })
          .order("id", { ascending: true });

    const { data, error } = await query.range(offset, offset + PAGE_SIZE - 1);
    if (error) throw new Error("We couldn't load Storefront order analytics.");

    const page = (Array.isArray(data) ? data : []) as unknown as AnalyticsOrder[];
    orders.push(...page);
    if (page.length < PAGE_SIZE) break;
  }

  return orders;
}

function addDays(date: string, days: number): string {
  const [year, month, day] = date.split("-").map(Number);
  const next = new Date(Date.UTC(year, month - 1, day + days));
  return `${next.getUTCFullYear()}-${String(next.getUTCMonth() + 1).padStart(2, "0")}-${String(next.getUTCDate()).padStart(2, "0")}`;
}

function startOfLagosDay(date: string): string {
  const [year, month, day] = date.split("-").map(Number);
  return new Date(Date.UTC(year, month - 1, day) - 60 * 60 * 1000).toISOString();
}

export async function fetchDashboardAnalytics(
  supabase: SupabaseClient,
  params: {
    vendorId: string;
    storefrontId: string;
    ownerUserId: string | null;
    range: AnalyticsDateRange;
  },
): Promise<DashboardAnalyticsData> {
  const { vendorId, storefrontId, ownerUserId, range } = params;
  if (!vendorId || !storefrontId) {
    throw new Error("Select an available Storefront to view its analytics.");
  }

  const [userResult, productResult] = await Promise.all([
    supabase.auth.getUser(),
    supabase
      .from("products")
      .select("id", { count: "exact", head: true })
      .eq("vendor_id", vendorId)
      .eq("storefront_id", storefrontId)
      .neq("status", "archived"),
  ]);
  if (userResult.error) {
    throw new Error("We couldn't verify your signed-in analytics access.");
  }
  if (productResult.error) {
    throw new Error("We couldn't load Storefront product totals.");
  }

  const userId = userResult.data.user?.id;
  let canViewOrders = Boolean(userId && ownerUserId && userId === ownerUserId);
  if (!canViewOrders && userId) {
    const { data, error } = await supabase
      .from("vendor_members")
      .select("role,status,permissions")
      .eq("vendor_id", vendorId)
      .eq("user_id", userId)
      .maybeSingle();
    if (error) throw new Error("We couldn't verify your Storefront analytics access.");
    const member = data as VendorMember | null;
    const isVendorAdmin = member?.status === "active" && member.role === "admin";
    const hasVendorOrderPermission = Boolean(
      member?.status === "active" && member.permissions?.["orders:manage"] === true,
    );
    if (isVendorAdmin) {
      canViewOrders = true;
    } else if (hasVendorOrderPermission) {
      const { data: storefrontMember, error: storefrontMemberError } = await supabase
        .from("storefront_members")
        .select("status")
        .eq("vendor_id", vendorId)
        .eq("storefront_id", storefrontId)
        .eq("user_id", userId)
        .maybeSingle();
      if (storefrontMemberError) {
        throw new Error("We couldn't verify your Storefront analytics access.");
      }
      canViewOrders = storefrontMember?.status === "active";
    }
  }

  if (!canViewOrders) {
    return {
      canViewOrders: false,
      productCount: productResult.count ?? 0,
      placedOrders: [],
      paidOrders: [],
    };
  }

  const [placedOrders, paidOrders] = await Promise.all([
    fetchOrderPages(supabase, vendorId, storefrontId, range, false),
    fetchOrderPages(supabase, vendorId, storefrontId, range, true),
  ]);

  return {
    canViewOrders: true,
    productCount: productResult.count ?? 0,
    placedOrders,
    paidOrders,
  };
}
