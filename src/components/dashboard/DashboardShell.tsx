import { useEffect, useRef, useState } from "react";
import type { CSSProperties, PointerEvent as ReactPointerEvent } from "react";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { LucideIcon } from "lucide-react";
import {
  Boxes,
  ChevronLeft,
  ChevronRight,
  LayoutDashboard,
  Loader2,
  LogOut,
  Menu,
  Package,
  Settings,
  ShieldCheck,
  ShoppingCart,
  Store,
  Users,
  X,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Select from "../ui/Select";
import DashboardOverview from "./DashboardOverview";
import type { DashboardStorefront, DashboardVendor } from "./DashboardOverview";
import ProductsManager from "../products/ProductsManager";
import InventoryManager from "../inventory/InventoryManager";
import OrdersManager from "../orders/OrdersManager";
import StorefrontManager from "../storefront/StorefrontManager";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  accessibleStorefrontsForVendor,
  readPreferredStorefrontSelection,
  resolveStorefrontSelection,
  storefrontSelectionOptions,
} from "../../lib/dashboardStorefrontSelection";

type DashboardPage = "overview" | "products" | "inventory" | "orders" | "storefront";

type NavItem = {
  label: string;
  icon: LucideIcon;
  page?: DashboardPage;
  href?: string;
  adminOnly?: boolean;
};

const NAV_ITEMS: NavItem[] = [
  { label: "Overview", icon: LayoutDashboard, page: "overview", href: "/dashboard" },
  { label: "Products", icon: Package, page: "products", href: "/products" },
  { label: "Inventory", icon: Boxes, page: "inventory", href: "/inventory" },
  { label: "Orders", icon: ShoppingCart, page: "orders", href: "/orders" },
  { label: "Customers", icon: Users },
  { label: "Storefront", icon: Store, page: "storefront", href: "/storefront" },
  { label: "Settings", icon: Settings },
  { label: "Plan administration", icon: ShieldCheck, href: "/admin/subscriptions", adminOnly: true },
];

const ACTIVE_VENDOR_KEY = "zuta_active_vendor";
const SIDEBAR_WIDTH_KEY = "zuta_dashboard_sidebar_width";
const SIDEBAR_COLLAPSED_KEY = "zuta_dashboard_sidebar_collapsed";
const SIDEBAR_MIN_WIDTH = 208;
const SIDEBAR_MAX_WIDTH = 360;
const SIDEBAR_COLLAPSED_WIDTH = 76;

type VendorProfileRelation = {
  business_category?: string | null;
  contact_phone?: string | null;
};

type VendorStorefrontRelation = {
  id?: string | null;
  vendor_id?: string | null;
  display_name?: string | null;
  slug?: string | null;
  status?: string | null;
  deleted_at?: string | null;
  tagline?: string | null;
  about?: string | null;
  whatsapp_number?: string | null;
  contact_email?: string | null;
  contact_phone?: string | null;
  announcement?: string | null;
  shipping_policy?: string | null;
  return_policy?: string | null;
  seo_title?: string | null;
  seo_description?: string | null;
  brand_primary_color?: string | null;
  brand_accent_color?: string | null;
  theme_key?: string | null;
  social_links?: unknown;
};

type VendorQueryRow = {
  id?: string | null;
  owner_user_id?: string | null;
  business_name?: string | null;
  status?: string | null;
  vendor_profiles?:
    | VendorProfileRelation
    | VendorProfileRelation[]
    | null;
};

type VendorMembershipRow = { vendor_id: string; role: string; permissions: Record<string, boolean> | null };
type StorefrontMembershipRow = { vendor_id: string; storefront_id: string; status: string };

type DashboardShellProps = {
  title?: string;
  page?: DashboardPage;
};

function firstRelated<T>(value: T | T[] | null | undefined): T | null {
  if (Array.isArray(value)) return value[0] ?? null;
  return value ?? null;
}

function textOrNull(value: unknown): string | null {
  return typeof value === "string" ? value : null;
}

function normalizeStorefront(row: VendorStorefrontRelation): DashboardStorefront | null {
  if (typeof row.id !== "string" || typeof row.slug !== "string") return null;
  return {
    id: row.id,
    displayName: textOrNull(row.display_name),
    slug: row.slug,
    status: textOrNull(row.status) ?? "unknown",
    deletedAt: textOrNull(row.deleted_at),
    tagline: textOrNull(row.tagline),
    about: textOrNull(row.about),
    whatsappNumber: textOrNull(row.whatsapp_number),
    contactEmail: textOrNull(row.contact_email),
    contactPhone: textOrNull(row.contact_phone),
    announcement: textOrNull(row.announcement),
    shippingPolicy: textOrNull(row.shipping_policy),
    returnPolicy: textOrNull(row.return_policy),
    seoTitle: textOrNull(row.seo_title),
    seoDescription: textOrNull(row.seo_description),
    brandPrimaryColor: textOrNull(row.brand_primary_color),
    brandAccentColor: textOrNull(row.brand_accent_color),
    themeKey: textOrNull(row.theme_key),
    socialLinks:
      row.social_links !== null
      && typeof row.social_links === "object"
      && !Array.isArray(row.social_links)
        ? (row.social_links as Record<string, unknown>)
        : {},
  };
}

function normalizeVendor(
  row: VendorQueryRow,
  storefrontRows: VendorStorefrontRelation[],
): DashboardVendor {
  const profile = firstRelated(row.vendor_profiles);
  const storefronts = storefrontRows.flatMap((storefrontRow) => {
    const storefront = normalizeStorefront(storefrontRow);
    return storefront ? [storefront] : [];
  });

  return {
    id: typeof row.id === "string" ? row.id : "",
    ownerUserId: typeof row.owner_user_id === "string" ? row.owner_user_id : null,
    businessName:
      typeof row.business_name === "string"
        ? row.business_name
        : "Unnamed business",
    status: typeof row.status === "string" ? row.status : "unknown",
    category:
      typeof profile?.business_category === "string"
        ? profile.business_category
        : null,
    phone:
      typeof profile?.contact_phone === "string"
        ? profile.contact_phone
        : null,
    storefronts,
    storefront: storefronts[0] ?? null,
    canManageStorefront: false,
  };
}

function readPreferredSelection() {
  try {
    const stored = window.localStorage.getItem(ACTIVE_VENDOR_KEY);
    if (!stored) return null;
    return readPreferredStorefrontSelection(JSON.parse(stored));
  } catch {}

  return null;
}

function persistActiveVendor(vendor: DashboardVendor, storefront: DashboardStorefront | null): void {
  try {
    window.localStorage.setItem(
      ACTIVE_VENDOR_KEY,
      JSON.stringify({
        vendor_id: vendor.id,
        storefront_id: storefront?.id ?? null,
        slug: storefront?.slug ?? "",
        status: vendor.status,
      }),
    );
  } catch {}
}

function clearActiveVendor(): void {
  try {
    window.localStorage.removeItem(ACTIVE_VENDOR_KEY);
  } catch {}
}

function NavList({
  activePage,
  onSelect,
  collapsed = false,
  isPlatformAdmin = false,
}: {
  activePage: DashboardPage;
  onSelect?: () => void;
  collapsed?: boolean;
  isPlatformAdmin?: boolean;
}) {
  return (
    <nav className="space-y-1" aria-label="Dashboard">
      {NAV_ITEMS.filter((item) => !item.adminOnly || isPlatformAdmin).map((item) => {
        const Icon = item.icon;

        if (item.href) {
          const isActive = item.page === activePage;

          if (isActive) {
            return (
              <a
                key={item.label}
                href={item.href}
                onClick={onSelect}
                aria-current="page"
                title={collapsed ? item.label : undefined}
                className={`flex w-full items-center rounded-lg bg-accent-500 py-2.5 text-sm font-semibold text-white transition-colors hover:bg-accent-600 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/80 ${collapsed ? "justify-center px-2" : "gap-3 px-3"}`}
              >
                <Icon className="h-5 w-5 shrink-0 text-white" aria-hidden="true" />
                {!collapsed && item.label}
                {collapsed && <span className="sr-only">{item.label}</span>}
              </a>
            );
          }

          return (
            <a
              key={item.label}
              href={item.href}
              onClick={onSelect}
              title={collapsed ? item.label : undefined}
              className={`flex w-full items-center rounded-lg py-2.5 text-sm font-medium text-slate-200 transition-colors hover:bg-white/10 hover:text-white focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/70 ${collapsed ? "justify-center px-2" : "gap-3 px-3"}`}
            >
              <Icon className="h-5 w-5 shrink-0" aria-hidden="true" />
              {!collapsed && item.label}
              {collapsed && <span className="sr-only">{item.label}</span>}
            </a>
          );
        }

        return (
          <span
            key={item.label}
            aria-disabled="true"
            title={collapsed ? `${item.label} — Coming soon` : undefined}
            className={`flex w-full cursor-not-allowed items-center py-2.5 text-sm font-medium text-slate-400 ${collapsed ? "justify-center px-2" : "gap-3 px-3"}`}
          >
            <Icon className="h-5 w-5 shrink-0" aria-hidden="true" />
            {!collapsed && item.label}
            {collapsed && <span className="sr-only">{item.label}, coming soon</span>}
            {!collapsed && <span className="ml-auto"><Badge variant="accent">Soon</Badge></span>}
          </span>
        );
      })}
    </nav>
  );
}

export default function DashboardShell({
  title = "Overview",
  page = "overview",
}: DashboardShellProps) {
  const [ready, setReady] = useState(false);
  const [userEmail, setUserEmail] = useState("");
  const [isPlatformAdmin, setIsPlatformAdmin] = useState(false);
  const [vendors, setVendors] = useState<DashboardVendor[]>([]);
  const [selectedVendorId, setSelectedVendorId] = useState("");
  const [selectedStorefrontId, setSelectedStorefrontId] = useState("");
  const [loadError, setLoadError] = useState("");
  const [reloadToken, setReloadToken] = useState(0);
  const [drawerOpen, setDrawerOpen] = useState(false);
  const [signingOut, setSigningOut] = useState(false);
  const [sidebarWidth, setSidebarWidth] = useState(260);
  const [sidebarCollapsed, setSidebarCollapsed] = useState(false);
  const [resizingSidebar, setResizingSidebar] = useState(false);
  const menuButtonRef = useRef<HTMLButtonElement>(null);
  const drawerRef = useRef<HTMLDivElement>(null);
  const resizePointerRef = useRef<number | null>(null);

  useEffect(() => {
    try {
      const savedWidth = Number(window.localStorage.getItem(SIDEBAR_WIDTH_KEY));
      if (Number.isFinite(savedWidth) && savedWidth >= SIDEBAR_MIN_WIDTH && savedWidth <= SIDEBAR_MAX_WIDTH) {
        setSidebarWidth(savedWidth);
      }
      setSidebarCollapsed(window.localStorage.getItem(SIDEBAR_COLLAPSED_KEY) === "true");
    } catch {}
  }, []);

  useEffect(() => {
    try {
      window.localStorage.setItem(SIDEBAR_WIDTH_KEY, String(sidebarWidth));
      window.localStorage.setItem(SIDEBAR_COLLAPSED_KEY, String(sidebarCollapsed));
    } catch {}
  }, [sidebarCollapsed, sidebarWidth]);

  useEffect(() => {
    let cancelled = false;

    async function loadDashboard() {
      setReady(false);
      setLoadError("");

      let supabase: SupabaseClient;
      let userId = "";

      try {
        supabase = createSupabaseBrowserClient();
        const { data: sessionData, error: sessionError } =
          await supabase.auth.getSession();

        if (cancelled) return;

        if (sessionError || !sessionData.session) {
          window.location.replace("/login");
          return;
        }

        setUserEmail(sessionData.session.user.email ?? "");
        setIsPlatformAdmin(sessionData.session.user.app_metadata?.platform_role === "super_admin");
        userId = sessionData.session.user.id;
      } catch {
        if (!cancelled) {
          window.location.replace("/login");
        }
        return;
      }

      try {
        const { data, error } = await supabase
          .from("vendors")
          .select(
            `
              id,
              owner_user_id,
              business_name,
              status,
              created_at,
              vendor_profiles ( business_category, contact_phone )
            `,
          )
          .order("created_at", { ascending: true });

        if (cancelled) return;

        if (error) {
          setVendors([]);
          setSelectedVendorId("");
          setSelectedStorefrontId("");
          setLoadError(
            "We couldn't load your vendor information. Please try again.",
          );
          setReady(true);
          return;
        }

        const vendorRows = Array.isArray(data) ? (data as VendorQueryRow[]) : [];
        const vendorIds = vendorRows
          .map((row) => (typeof row.id === "string" ? row.id : ""))
          .filter(Boolean);
        let vendorMemberships: VendorMembershipRow[] = [];
        let storefrontMemberships: StorefrontMembershipRow[] = [];
        let storefrontRows: VendorStorefrontRelation[] = [];
        if (vendorIds.length) {
          const [vendorMembershipResult, storefrontMembershipResult, storefrontResult] = await Promise.all([
            supabase.from("vendor_members").select("vendor_id, role, permissions").eq("user_id", userId).eq("status", "active").in("vendor_id", vendorIds),
            supabase.from("storefront_members").select("vendor_id, storefront_id, status").eq("user_id", userId).eq("status", "active").in("vendor_id", vendorIds),
            supabase
              .from("storefronts")
              .select(
                "id, vendor_id, display_name, slug, status, deleted_at, tagline, about, whatsapp_number, contact_email, contact_phone, announcement, shipping_policy, return_policy, seo_title, seo_description, brand_primary_color, brand_accent_color, theme_key, social_links",
              )
              .in("vendor_id", vendorIds)
              .is("deleted_at", null)
              .order("created_at", { ascending: true }),
          ]);
          if (cancelled) return;
          if (storefrontResult.error) {
            setVendors([]);
            setSelectedVendorId("");
            setSelectedStorefrontId("");
            setLoadError(
              "We couldn't load your Storefront information. Please try again.",
            );
            setReady(true);
            return;
          }
          vendorMemberships = (vendorMembershipResult.data ?? []) as VendorMembershipRow[];
          storefrontMemberships = (storefrontMembershipResult.data ?? []) as StorefrontMembershipRow[];
          storefrontRows = (storefrontResult.data ?? []) as VendorStorefrontRelation[];
        }
        const storefrontsByVendor = new Map<string, VendorStorefrontRelation[]>();
        for (const storefrontRow of storefrontRows) {
          if (
            typeof storefrontRow.id === "string"
            && typeof storefrontRow.vendor_id === "string"
            && !storefrontRow.deleted_at
          ) {
            const current = storefrontsByVendor.get(storefrontRow.vendor_id) ?? [];
            current.push(storefrontRow);
            storefrontsByVendor.set(storefrontRow.vendor_id, current);
          }
        }
        const loadedVendors = vendorRows
          .map((row) =>
            normalizeVendor(
              row,
              typeof row.id === "string" ? storefrontsByVendor.get(row.id) ?? [] : [],
            ),
          )
          .filter((vendor) => Boolean(vendor.id));
        for (const vendor of loadedVendors) {
          const membership = vendorMemberships.find((row) => row.vendor_id === vendor.id);
          const selectionVendor = {
            id: vendor.id,
            ownerUserId: vendor.ownerUserId,
            businessName: vendor.businessName,
            storefronts: vendor.storefronts.map((storefront) => ({
              id: storefront.id,
              vendorId: vendor.id,
              vendorName: vendor.businessName,
              displayName: storefront.displayName,
              slug: storefront.slug,
            })),
          };
          const visibleIds = new Set(
            accessibleStorefrontsForVendor(
              selectionVendor,
              userId,
              membership ? [{ vendorId: vendor.id, role: membership.role, status: "active" }] : [],
              storefrontMemberships.map((assignment) => ({
                vendorId: assignment.vendor_id,
                storefrontId: assignment.storefront_id,
                status: assignment.status,
              })),
            ).map((storefront) => storefront.id),
          );
          vendor.storefronts = vendor.storefronts.filter((storefront) => visibleIds.has(storefront.id));
          vendor.storefront = vendor.storefronts[0] ?? null;
          const isOwner = vendor.ownerUserId === userId;
          const isAdmin = membership?.role === "admin";
          vendor.canManageStorefront = isOwner || isAdmin || Boolean(
            membership?.permissions?.["storefront:manage"] === true
            && (vendor.storefronts.length > 0 || (storefrontsByVendor.get(vendor.id)?.length ?? 0) === 0),
          );
        }
        const selectionVendors = loadedVendors.map((vendor) => ({
          id: vendor.id,
          ownerUserId: vendor.ownerUserId,
          businessName: vendor.businessName,
          storefronts: vendor.storefronts.map((storefront) => ({
            id: storefront.id,
            vendorId: vendor.id,
            vendorName: vendor.businessName,
            displayName: storefront.displayName,
            slug: storefront.slug,
          })),
        }));
        const selection = resolveStorefrontSelection(
          selectionVendors,
          readPreferredSelection() ?? { vendorId: null, storefrontId: null },
        );
        const selectedVendor = selection
          ? loadedVendors.find((vendor) => vendor.id === selection.vendorId) ?? null
          : loadedVendors[0] ?? null;
        const selectedStorefront = selectedVendor?.storefronts.find(
          (storefront) => storefront.id === selection?.storefrontId,
        ) ?? selectedVendor?.storefronts[0] ?? null;

        setVendors(loadedVendors);
        setSelectedVendorId(selectedVendor?.id ?? "");
        setSelectedStorefrontId(selectedStorefront?.id ?? "");

        if (selectedVendor) {
          persistActiveVendor(selectedVendor, selectedStorefront ?? null);
        } else {
          clearActiveVendor();
        }

        setReady(true);
      } catch {
        if (cancelled) return;
        setVendors([]);
        setSelectedVendorId("");
        setSelectedStorefrontId("");
        setLoadError(
          "We couldn't load your vendor information. Check your connection and try again.",
        );
        setReady(true);
      }
    }

    void loadDashboard();

    return () => {
      cancelled = true;
    };
  }, [reloadToken]);

  useEffect(() => {
    if (!drawerOpen) return;

    function onKeyDown(event: KeyboardEvent) {
      if (event.key === "Escape") {
        setDrawerOpen(false);
        return;
      }
      if (event.key === "Tab" && drawerRef.current) {
        const focusable = Array.from(
          drawerRef.current.querySelectorAll<HTMLElement>(
            'a[href], button:not([disabled]), select:not([disabled]), input:not([disabled]), [tabindex]:not([tabindex="-1"])',
          ),
        );
        const first = focusable[0];
        const last = focusable[focusable.length - 1];
        if (event.shiftKey && document.activeElement === first) {
          event.preventDefault();
          last?.focus();
        } else if (!event.shiftKey && document.activeElement === last) {
          event.preventDefault();
          first?.focus();
        }
      }
    }

    const previousOverflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    window.setTimeout(() => drawerRef.current?.querySelector<HTMLElement>("button")?.focus(), 0);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      document.body.style.overflow = previousOverflow;
      window.removeEventListener("keydown", onKeyDown);
      menuButtonRef.current?.focus();
    };
  }, [drawerOpen]);

  function setExpandedSidebarWidth(nextWidth: number) {
    setSidebarWidth(Math.min(SIDEBAR_MAX_WIDTH, Math.max(SIDEBAR_MIN_WIDTH, nextWidth)));
    setSidebarCollapsed(false);
  }

  function onResizePointerDown(event: ReactPointerEvent<HTMLDivElement>) {
    if (event.button !== 0) return;
    event.preventDefault();
    resizePointerRef.current = event.pointerId;
    event.currentTarget.setPointerCapture(event.pointerId);
    setResizingSidebar(true);
    setSidebarCollapsed(false);
    setSidebarWidth(Math.min(SIDEBAR_MAX_WIDTH, Math.max(SIDEBAR_MIN_WIDTH, event.clientX)));
  }

  function onResizePointerMove(event: ReactPointerEvent<HTMLDivElement>) {
    if (resizePointerRef.current !== event.pointerId) return;
    setSidebarWidth(Math.min(SIDEBAR_MAX_WIDTH, Math.max(SIDEBAR_MIN_WIDTH, event.clientX)));
  }

  function onResizePointerEnd(event: ReactPointerEvent<HTMLDivElement>) {
    if (resizePointerRef.current !== event.pointerId) return;
    resizePointerRef.current = null;
    setResizingSidebar(false);
    if (event.currentTarget.hasPointerCapture(event.pointerId)) {
      event.currentTarget.releasePointerCapture(event.pointerId);
    }
  }

  function handleSelectVendor(vendorId: string) {
    const vendor = vendors.find((entry) => entry.id === vendorId);
    if (!vendor) return;

    const nextStorefront = vendor.storefronts.find((storefront) => storefront.id === selectedStorefrontId)
      ?? vendor.storefronts[0]
      ?? null;
    setSelectedVendorId(vendor.id);
    setSelectedStorefrontId(nextStorefront?.id ?? "");
    persistActiveVendor(vendor, nextStorefront);
  }

  function handleSelectStorefront(storefrontId: string) {
    const vendor = vendors.find(
      (entry) => entry.storefronts.some((storefront) => storefront.id === storefrontId && !storefront.deletedAt),
    );
    if (!vendor) return;
    const storefront = vendor.storefronts.find((entry) => entry.id === storefrontId) ?? null;

    setSelectedVendorId(vendor.id);
    setSelectedStorefrontId(storefront?.id ?? "");
    persistActiveVendor(vendor, storefront);
  }

  function handleStorefrontUpdated(patch: Partial<DashboardStorefront>) {
    if (!selectedVendorId) return;
    setVendors((current) =>
      current.map((vendor) => {
        if (vendor.id !== selectedVendorId) return vendor;
        const storefronts = vendor.storefronts.map((storefront) =>
          storefront.id === selectedStorefrontId ? { ...storefront, ...patch } : storefront,
        );
        return {
          ...vendor,
          storefronts,
          storefront: storefronts.find((storefront) => storefront.id === selectedStorefrontId) ?? null,
        };
      }),
    );
  }

  async function handleSignOut() {
    if (signingOut) return;

    setSigningOut(true);
    clearActiveVendor();

    try {
      const supabase = createSupabaseBrowserClient();
      await supabase.auth.signOut();
    } finally {
      clearActiveVendor();
      window.location.replace("/login");
    }
  }

  if (!ready) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-background">
        <div className="flex items-center gap-2 text-sm text-muted">
          <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
          Loading your dashboard...
        </div>
      </div>
    );
  }

  const displayEmail = userEmail || "Your account";
  const initial = (userEmail.trim()[0] ?? "Z").toUpperCase();
  const desktopSidebarWidth = sidebarCollapsed ? SIDEBAR_COLLAPSED_WIDTH : sidebarWidth;
  const shellStyle = { "--dashboard-sidebar-width": `${desktopSidebarWidth}px` } as CSSProperties;
  const selectedVendorRecord = vendors.find((vendor) => vendor.id === selectedVendorId) ?? null;
  const selectedStorefront = selectedVendorRecord?.storefronts.find(
    (storefront) => storefront.id === selectedStorefrontId && !storefront.deletedAt,
  ) ?? null;
  const selectedVendor = selectedVendorRecord
    ? { ...selectedVendorRecord, storefront: selectedStorefront }
    : null;
  const contextVendors = vendors.map((vendor) =>
    vendor.id === selectedVendorId ? { ...vendor, storefront: selectedStorefront } : vendor,
  );
  const storefrontContextKey = `${selectedVendorId}:${selectedStorefrontId}`;
  const storefrontOptions = storefrontSelectionOptions(vendors.map((vendor) => ({
    id: vendor.id,
    ownerUserId: vendor.ownerUserId,
    businessName: vendor.businessName,
    storefronts: vendor.storefronts
      .filter((storefront) => !storefront.deletedAt)
      .map((storefront) => ({
        id: storefront.id,
        vendorId: vendor.id,
        vendorName: vendor.businessName,
        displayName: storefront.displayName,
        slug: storefront.slug,
      })),
  })));

  return (
    <div className={`min-h-screen bg-background ${resizingSidebar ? "select-none" : ""}`} style={shellStyle}>
      <aside
        className="fixed inset-y-0 left-0 z-40 hidden flex-col bg-brand-950 text-white shadow-sm md:flex"
        style={{ width: "var(--dashboard-sidebar-width)" }}
      >
        <div className={`flex h-16 items-center border-b border-white/10 ${sidebarCollapsed ? "justify-center px-2" : "justify-between px-4"}`}>
          {!sidebarCollapsed && (
            <a href="/dashboard" className="truncate text-base font-extrabold tracking-tight text-white" aria-label="Zụta dashboard">
              Zụta
            </a>
          )}
          <button
            type="button"
            onClick={() => setSidebarCollapsed((current) => !current)}
            aria-label={sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar"}
            aria-expanded={!sidebarCollapsed}
            title={sidebarCollapsed ? "Expand sidebar" : "Collapse sidebar"}
            className="rounded-md p-2 text-slate-300 transition-colors hover:bg-white/10 hover:text-white focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/70"
          >
            {sidebarCollapsed ? <ChevronRight className="h-4 w-4" /> : <ChevronLeft className="h-4 w-4" />}
          </button>
        </div>

        <div className={`flex-1 overflow-x-hidden overflow-y-auto pb-4 pt-3 ${sidebarCollapsed ? "px-2" : "px-3"}`}>
          {!sidebarCollapsed && <p className="mb-2 px-3 text-[11px] font-bold uppercase tracking-[0.16em] text-slate-400">Workspace</p>}
          <NavList activePage={page} collapsed={sidebarCollapsed} isPlatformAdmin={isPlatformAdmin} />
        </div>

        <div
          role="separator"
          aria-label="Resize sidebar"
          aria-orientation="vertical"
          aria-valuemin={SIDEBAR_MIN_WIDTH}
          aria-valuemax={SIDEBAR_MAX_WIDTH}
          aria-valuenow={sidebarWidth}
          tabIndex={0}
          onPointerDown={onResizePointerDown}
          onPointerMove={onResizePointerMove}
          onPointerUp={onResizePointerEnd}
          onPointerCancel={onResizePointerEnd}
          onKeyDown={(event) => {
            if (event.key === "ArrowLeft") { event.preventDefault(); setExpandedSidebarWidth(sidebarWidth - 16); }
            if (event.key === "ArrowRight") { event.preventDefault(); setExpandedSidebarWidth(sidebarWidth + 16); }
            if (event.key === "Home") { event.preventDefault(); setExpandedSidebarWidth(SIDEBAR_MIN_WIDTH); }
            if (event.key === "End") { event.preventDefault(); setExpandedSidebarWidth(SIDEBAR_MAX_WIDTH); }
          }}
          className="group absolute inset-y-0 right-0 z-50 hidden w-2 translate-x-1/2 cursor-col-resize touch-none items-center justify-center outline-none md:flex"
        >
          <span className="h-full w-px bg-transparent transition-colors group-hover:bg-accent-500 group-focus-visible:bg-accent-500" />
        </div>
      </aside>

      {drawerOpen && (
        <div className="fixed inset-0 z-50 md:hidden">
          <div
            className="absolute inset-0 bg-brand-950/40"
            onClick={() => setDrawerOpen(false)}
            aria-hidden="true"
          />

          <div
            role="dialog"
            aria-modal="true"
            aria-label="Navigation menu"
            ref={drawerRef}
            className="absolute inset-y-0 left-0 flex w-72 max-w-[85%] flex-col bg-brand-950 text-white shadow-xl"
          >
            <div className="flex h-16 items-center justify-between border-b border-white/10 px-4">
              <span className="flex items-center gap-2">
                <span className="h-2 w-2 rounded-full bg-accent-500"></span>
                <span className="text-base font-extrabold text-white">
                  Zụta
                </span>
              </span>

              <button
                type="button"
                autoFocus
                onClick={() => setDrawerOpen(false)}
                aria-label="Close navigation menu"
                className="rounded-lg border border-white/15 bg-white/5 p-2 text-white transition-colors hover:bg-white/10 focus:outline-none focus:ring-2 focus:ring-accent-500/50"
              >
                <X className="h-5 w-5" />
              </button>
            </div>

            <div className="flex-1 overflow-y-auto p-3">
              <NavList
                activePage={page}
                onSelect={() => setDrawerOpen(false)}
                isPlatformAdmin={isPlatformAdmin}
              />
            </div>

            <div className="space-y-3 border-t border-white/10 p-4">
              <p className="truncate text-sm font-semibold text-white">
                {displayEmail}
              </p>

              <Button
                fullWidth
                variant="outline"
                onClick={handleSignOut}
                disabled={signingOut}
              >
                <LogOut className="h-4 w-4" aria-hidden="true" />
                Sign out
              </Button>
            </div>
          </div>
        </div>
      )}

      <div className="transition-[padding] duration-150 md:pl-[var(--dashboard-sidebar-width)]">
        <header className="sticky top-0 z-30 flex h-16 items-center gap-3 border-b border-border bg-surface px-4 sm:px-6">
          <button
            ref={menuButtonRef}
            type="button"
            onClick={() => setDrawerOpen(true)}
            aria-label="Open navigation menu"
            aria-expanded={drawerOpen}
            className="rounded-lg border border-border bg-white p-2 text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30 md:hidden"
          >
            <Menu className="h-5 w-5" />
          </button>

          <a href="/" className="flex shrink-0 items-center gap-2">
            <span className="h-2 w-2 rounded-full bg-accent-500"></span>
            <span className="text-base font-extrabold text-brand-950">
              Zụta
            </span>
          </a>

          <span
            className="hidden h-5 w-px bg-border sm:block"
            aria-hidden="true"
          ></span>

          <h1 className="min-w-0 truncate text-base font-bold text-brand-950 sm:text-lg">
            {title}
          </h1>

          <div className="ml-auto flex shrink-0 items-center gap-2 sm:gap-3">
            <div className="hidden text-right leading-tight sm:block">
              <p className="max-w-[12rem] truncate text-sm font-semibold text-brand-950">
                {displayEmail}
              </p>
              <p className="text-[11px] text-muted">Signed in</p>
            </div>

            <span
              aria-hidden="true"
              className="flex h-9 w-9 items-center justify-center rounded-full bg-brand-950 text-sm font-bold text-white"
            >
              {initial}
            </span>

            <button
              type="button"
              onClick={handleSignOut}
              disabled={signingOut}
              aria-label="Sign out"
              className="rounded-lg border border-border bg-white p-2.5 text-muted transition-colors hover:text-brand-950 focus:outline-none focus:ring-2 focus:ring-accent-500/30 disabled:cursor-not-allowed disabled:opacity-50"
            >
              <LogOut className="h-4 w-4" />
            </button>
          </div>
        </header>

        <main className="mx-auto w-full max-w-6xl px-4 py-6 sm:px-6 lg:px-8">
          {storefrontOptions.length > 0 && (
            <div className="mb-5 flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border bg-surface px-4 py-3 shadow-sm">
              <div className="flex min-w-0 items-center gap-3">
                <span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-lg bg-brand-950/5 text-brand-950">
                  <Store className="h-4 w-4" aria-hidden="true" />
                </span>
                <div className="min-w-0">
                  <p className="text-xs font-bold uppercase tracking-wider text-muted">Active Storefront</p>
                  <p className="truncate text-sm font-semibold text-brand-950">
                    {selectedStorefront
                      ? `${selectedStorefront.displayName || selectedStorefront.slug} · /s/${selectedStorefront.slug}`
                      : "Choose a Storefront"}
                  </p>
                </div>
              </div>
              {storefrontOptions.length > 1 && (
                <div className="w-full sm:w-80">
                  <Select
                    aria-label="Switch Storefront"
                    value={selectedStorefront?.id ?? ""}
                    onChange={(event) => handleSelectStorefront(event.target.value)}
                    className="py-2"
                  >
                    {!selectedStorefront && <option value="">Choose a Storefront</option>}
                    {storefrontOptions.map((option) => (
                      <option key={`${option.vendorId}:${option.id}`} value={option.id}>
                        {option.label}
                      </option>
                    ))}
                  </Select>
                </div>
              )}
            </div>
          )}
          {page === "products" ? (
            <ProductsManager
              key={storefrontContextKey}
              vendors={contextVendors}
              selectedVendorId={selectedVendorId}
              onSelectVendor={handleSelectVendor}
              loadError={loadError || undefined}
              onRetry={() => setReloadToken((value) => value + 1)}
            />
          ) : page === "inventory" ? (
            <InventoryManager
              key={storefrontContextKey}
              vendors={contextVendors}
              selectedVendorId={selectedVendorId}
              onSelectVendor={handleSelectVendor}
              loadError={loadError || undefined}
              onRetry={() => setReloadToken((value) => value + 1)}
            />
          ) : page === "orders" ? (
            <OrdersManager
              key={storefrontContextKey}
              vendors={contextVendors}
              selectedVendorId={selectedVendorId}
              onSelectVendor={handleSelectVendor}
              loadError={loadError || undefined}
              onRetry={() => setReloadToken((value) => value + 1)}
            />
          ) : page === "storefront" ? (
            <StorefrontManager
              key={storefrontContextKey}
              vendor={selectedVendor}
              vendors={contextVendors}
              onSelectVendor={handleSelectVendor}
              onStorefrontUpdated={handleStorefrontUpdated}
            />
          ) : (
            <DashboardOverview
              key={storefrontContextKey}
              vendors={contextVendors}
              selectedVendorId={selectedVendorId}
              onSelectVendor={handleSelectVendor}
              loadError={loadError || undefined}
              onRetry={() => setReloadToken((value) => value + 1)}
            />
          )}
        </main>
      </div>
    </div>
  );
}
