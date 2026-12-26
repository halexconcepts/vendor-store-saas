import { useEffect, useMemo, useState } from "react";
import {
  AlertCircle,
  AlertTriangle,
  Boxes,
  Building2,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  ClipboardList,
  Loader2,
  PackageCheck,
  PackagePlus,
  PackageSearch,
  PackageX,
  RefreshCw,
  ScrollText,
  Search,
  Settings,
  X,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  DEFAULT_LOW_STOCK_THRESHOLD,
  describeInventoryError,
  EMPTY_INVENTORY_SUMMARY,
  formatInventoryDate,
  formatSignedQuantity,
  getInventoryVariantLabel,
  getStockReasonLabel,
  INVENTORY_MOVEMENT_TYPE_LABELS,
  INVENTORY_STATUS_LABELS,
  type InventoryAdjustmentResult,
  type InventoryItem,
  type InventoryMovement,
  type InventoryMovementType,
  type InventoryOverview,
  type InventorySettingsResult,
  type InventoryStatus,
  type InventoryStatusFilter,
} from "../../lib/inventory";
import {
  fetchInventoryMovements,
  fetchInventoryOverview,
} from "../../lib/inventoryOperations";
import type { DashboardVendor } from "../dashboard/DashboardOverview";
import StockAdjustmentModal from "./StockAdjustmentModal";
import InventorySettingsModal from "./InventorySettingsModal";
import InventoryHistoryModal from "./InventoryHistoryModal";

type InventoryManagerProps = {
  vendors: DashboardVendor[];
  selectedVendorId: string;
  onSelectVendor: (vendorId: string) => void;
  loadError?: string;
  onRetry?: () => void;
};

type ModalState =
  | { kind: "adjust"; variantId: string }
  | { kind: "settings"; variantId: string }
  | { kind: "history"; variantId: string }
  | null;

const PAGE_SIZE = 8;
const RECENT_HISTORY_SIZE = 6;

const EMPTY_OVERVIEW: InventoryOverview = {
  items: [],
  summary: EMPTY_INVENTORY_SUMMARY,
  defaultLowStockThreshold: DEFAULT_LOW_STOCK_THRESHOLD,
};

function inventoryStatusBadgeVariant(
  status: InventoryStatus,
): "success" | "warning" | "danger" | "neutral" {
  if (status === "in_stock") return "success";
  if (status === "low_stock") return "warning";
  if (status === "out_of_stock") return "danger";
  return "neutral";
}

function movementBadgeVariant(
  type: InventoryMovementType,
): "success" | "warning" | "danger" | "neutral" {
  if (
    type === "restock" ||
    type === "opening_stock" ||
    type === "return_restore" ||
    type === "cancellation_restore" ||
    type === "reservation_release"
  ) {
    return "success";
  }
  if (type === "manual_adjustment" || type === "reservation") return "warning";
  if (type === "sale_deduction") return "danger";
  return "neutral";
}

function alertSortOrder(a: InventoryItem, b: InventoryItem): number {
  if (a.status !== b.status) {
    if (a.status === "out_of_stock") return -1;
    if (b.status === "out_of_stock") return 1;
  }
  return a.quantityAvailable - b.quantityAvailable;
}

export default function InventoryManager({
  vendors,
  selectedVendorId,
  onSelectVendor,
  loadError,
  onRetry,
}: InventoryManagerProps) {
  const selectedVendor = useMemo(
    () => vendors.find((vendor) => vendor.id === selectedVendorId) ?? null,
    [vendors, selectedVendorId],
  );
  const selectedStorefrontId =
    selectedVendor?.storefront && !selectedVendor.storefront.deletedAt
      ? selectedVendor.storefront.id
      : "";
  const [overview, setOverview] = useState<InventoryOverview>(EMPTY_OVERVIEW);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const [reloadToken, setReloadToken] = useState(0);

  const [searchInput, setSearchInput] = useState("");
  const [statusFilter, setStatusFilter] =
    useState<InventoryStatusFilter>("all");
  const [page, setPage] = useState(0);

  const [recentMovements, setRecentMovements] = useState<InventoryMovement[]>(
    [],
  );
  const [recentLoading, setRecentLoading] = useState(false);
  const [recentError, setRecentError] = useState("");
  const [recentReloadToken, setRecentReloadToken] = useState(0);

  const [modal, setModal] = useState<ModalState>(null);
  const [successMessage, setSuccessMessage] = useState("");

  useEffect(() => {
    setSearchInput("");
    setStatusFilter("all");
    setPage(0);
    setModal(null);
    setSuccessMessage("");
    setOverview(EMPTY_OVERVIEW);
    setRecentMovements([]);
    setRecentError("");
  }, [selectedVendorId, selectedStorefrontId]);

  useEffect(() => {
    if (!successMessage) return;
    const timer = window.setTimeout(() => setSuccessMessage(""), 6000);
    return () => window.clearTimeout(timer);
  }, [successMessage]);

  useEffect(() => {
    if (!selectedVendorId || !selectedStorefrontId) {
      setOverview(EMPTY_OVERVIEW);
      setLoading(false);
      setError("");
      return;
    }

    let cancelled = false;

    async function loadOverview() {
      setLoading(true);
      setError("");

      try {
        const supabase = createSupabaseBrowserClient();
        const result = await fetchInventoryOverview(
          supabase,
          selectedVendorId,
          selectedStorefrontId,
        );
        if (cancelled) return;
        setOverview(result);
      } catch (loadError) {
        if (cancelled) return;
        setOverview(EMPTY_OVERVIEW);
        setError(
          loadError instanceof Error
            ? loadError.message
            : describeInventoryError(
                loadError,
                "We couldn't load your inventory. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setLoading(false);
      }
    }

    void loadOverview();
    return () => {
      cancelled = true;
    };
  }, [selectedVendorId, selectedStorefrontId, reloadToken]);

  useEffect(() => {
    if (!selectedVendorId || !selectedStorefrontId) {
      setRecentMovements([]);
      setRecentLoading(false);
      setRecentError("");
      return;
    }

    let cancelled = false;

    async function loadRecentMovements() {
      setRecentLoading(true);
      setRecentError("");

      try {
        const supabase = createSupabaseBrowserClient();
        const result = await fetchInventoryMovements(supabase, {
          vendorId: selectedVendorId,
          storefrontId: selectedStorefrontId,
          page: 0,
          pageSize: RECENT_HISTORY_SIZE,
        });
        if (cancelled) return;
        setRecentMovements(result.movements);
      } catch (loadError) {
        if (cancelled) return;
        setRecentMovements([]);
        setRecentError(
          loadError instanceof Error
            ? loadError.message
            : describeInventoryError(
                loadError,
                "We couldn't load recent stock movements. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setRecentLoading(false);
      }
    }

    void loadRecentMovements();
    return () => {
      cancelled = true;
    };
  }, [selectedVendorId, selectedStorefrontId, recentReloadToken]);

  const itemLookup = useMemo(
    () => new Map(overview.items.map((item) => [item.variantId, item])),
    [overview.items],
  );

  const visibleItems = useMemo(
    () => overview.items.filter((item) => item.variantDeletedAt === null),
    [overview.items],
  );

  const normalizedSearch = searchInput.trim().toLowerCase();
  const searchTerms = normalizedSearch
    ? normalizedSearch.split(/\s+/).filter(Boolean)
    : [];

  const filteredItems = useMemo(() => {
    return visibleItems.filter((item) => {
      if (statusFilter !== "all" && item.status !== statusFilter) {
        return false;
      }

      if (searchTerms.length === 0) return true;

      const haystack = [
        item.productName,
        item.variantName ?? "",
        item.variantKey,
        item.sku ?? "",
        getInventoryVariantLabel(item),
      ]
        .join(" ")
        .toLowerCase();

      return searchTerms.every((term) => haystack.includes(term));
    });
  }, [visibleItems, statusFilter, searchTerms]);

  const alerts = useMemo(
    () =>
      visibleItems
        .filter(
          (item) =>
            item.status === "low_stock" || item.status === "out_of_stock",
        )
        .sort(alertSortOrder),
    [visibleItems],
  );

  const summary = overview.summary;
  const totalPages = Math.max(1, Math.ceil(filteredItems.length / PAGE_SIZE));
  const safePage = Math.min(page, totalPages - 1);
  const startIndex =
    filteredItems.length === 0 ? 0 : safePage * PAGE_SIZE + 1;
  const endIndex = Math.min(
    filteredItems.length,
    (safePage + 1) * PAGE_SIZE,
  );
  const pageItems = filteredItems.slice(
    safePage * PAGE_SIZE,
    (safePage + 1) * PAGE_SIZE,
  );
  const hasActiveFilters =
    searchInput.trim() !== "" || statusFilter !== "all";

  function clearFilters() {
    setSearchInput("");
    setStatusFilter("all");
    setPage(0);
  }

  function handleAdjusted(result: InventoryAdjustmentResult) {
    if (
      !selectedVendorId ||
      !selectedStorefrontId ||
      result.vendorId !== selectedVendorId ||
      result.storefrontId !== selectedStorefrontId
    ) {
      setModal(null);
      setSuccessMessage("");
      setError(
        "The inventory update did not match the selected Storefront. Refresh and try again.",
      );
      return;
    }
    const item = itemLookup.get(result.variantId);
    setModal(null);
    setSuccessMessage(
      item
        ? `Stock updated for ${item.productName} (${getInventoryVariantLabel(item)}): ${formatSignedQuantity(result.onHandDelta)} on hand, ${result.quantityAvailable.toLocaleString("en-NG")} available.`
        : `Stock updated: ${result.quantityAvailable.toLocaleString("en-NG")} available.`,
    );
    setReloadToken((value) => value + 1);
    setRecentReloadToken((value) => value + 1);
  }

  function handleSettingsSaved(result: InventorySettingsResult) {
    if (
      !selectedVendorId ||
      !selectedStorefrontId ||
      result.vendorId !== selectedVendorId ||
      result.storefrontId !== selectedStorefrontId
    ) {
      setModal(null);
      setSuccessMessage("");
      setError(
        "The inventory settings update did not match the selected Storefront. Refresh and try again.",
      );
      return;
    }
    const item = itemLookup.get(result.variantId);
    setModal(null);
    setSuccessMessage(
      item
        ? `Stock settings updated for ${item.productName} (${getInventoryVariantLabel(item)}).`
        : "Stock settings updated.",
    );
    setReloadToken((value) => value + 1);
  }

  if (loadError) {
    return (
      <Card padding="lg" role="alert" className="text-center">
        <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
          <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
        </div>
        <h2 className="mt-4 text-lg font-bold text-brand-950">
          We couldn't load your inventory
        </h2>
        <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
          {loadError}
        </p>
        {onRetry && (
          <div className="mt-5 flex justify-center">
            <Button type="button" onClick={onRetry}>
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button>
          </div>
        )}
      </Card>
    );
  }

  if (vendors.length === 0) {
    return (
      <div className="space-y-6">
        <div className="space-y-1">
          <h2 className="text-xl font-extrabold tracking-tight text-brand-950 sm:text-2xl">
            Inventory
          </h2>
          <p className="text-sm leading-6 text-muted">
            Set up a vendor account and add products before managing stock.
          </p>
        </div>

        <Card padding="lg" className="text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-brand-950/5">
            <Building2
              className="h-6 w-6 text-brand-950"
              aria-hidden="true"
            />
          </div>
          <h3 className="mt-4 text-lg font-bold text-brand-950">
            No vendor account yet
          </h3>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            Create your vendor profile and storefront to start tracking stock
            for your products.
          </p>
          <div className="mt-5 flex justify-center">
            <a
              href="/onboarding"
              className="inline-flex items-center justify-center gap-2 rounded-lg bg-brand-950 px-5 py-3 text-sm font-semibold text-white transition-colors duration-200 hover:bg-brand-800"
            >
              Set up your business
            </a>
          </div>
        </Card>
      </div>
    );
  }

  if (!selectedVendor) {
    return (
      <Card padding="lg" role="alert" className="text-center">
        <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
          <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
        </div>
        <h2 className="mt-4 text-lg font-bold text-brand-950">
          We couldn't select a vendor
        </h2>
        <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
          Choose one of your vendor accounts to manage its inventory.
        </p>
        {onRetry && (
          <div className="mt-5 flex justify-center">
            <Button type="button" onClick={onRetry}>
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Reload vendors
            </Button>
          </div>
        )}
      </Card>
    );
  }

  if (!selectedStorefrontId) {
    return (
      <div className="space-y-6">
        <div className="space-y-1">
          <h2 className="text-xl font-extrabold tracking-tight text-brand-950 sm:text-2xl">
            Inventory
          </h2>
          <p className="text-sm leading-6 text-muted">
            Track stock levels and recent adjustments for{" "}
            <span className="font-semibold text-brand-950">
              {selectedVendor.businessName}
            </span>
            .
          </p>
        </div>

        <Card padding="lg" className="text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-brand-950/5">
            <Building2
              className="h-6 w-6 text-brand-950"
              aria-hidden="true"
            />
          </div>
          <h3 className="mt-4 text-lg font-bold text-brand-950">
            No active Storefront
          </h3>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            Inventory is managed per Storefront. Create or restore a Storefront
            for this vendor before managing stock.
          </p>
          <div className="mt-5 flex justify-center">
            <a
              href="/dashboard"
              className="inline-flex items-center justify-center gap-2 rounded-lg bg-brand-950 px-5 py-3 text-sm font-semibold text-white transition-colors duration-200 hover:bg-brand-800"
            >
              Go to dashboard
            </a>
          </div>
        </Card>
      </div>
    );
  }

  const modalItemCandidate = modal
    ? itemLookup.get(modal.variantId) ?? null
    : null;
  const modalItem =
    modalItemCandidate &&
    modalItemCandidate.vendorId === selectedVendorId &&
    modalItemCandidate.storefrontId === selectedStorefrontId
      ? modalItemCandidate
      : null;

  return (
    <div className="space-y-6">
      <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
        <div className="space-y-1">
          <h2 className="text-xl font-extrabold tracking-tight text-brand-950 sm:text-2xl">
            Inventory
          </h2>
          <p className="text-sm leading-6 text-muted">
            Track stock levels and recent adjustments for{" "}
            <span className="font-semibold text-brand-950">
              {selectedVendor.businessName}
            </span>{" "}
            ·{" "}
            <span className="font-semibold text-brand-950">
              {selectedVendor.storefront?.displayName ??
                selectedVendor.storefront?.slug ??
                "Selected Storefront"}
            </span>
            .
          </p>
        </div>

        <Button
          type="button"
          variant="outline"
          onClick={() => {
            setReloadToken((value) => value + 1);
            setRecentReloadToken((value) => value + 1);
          }}
          disabled={loading || recentLoading}
          className="shrink-0"
        >
          <RefreshCw
            className={`h-4 w-4 ${loading || recentLoading ? "animate-spin" : ""}`}
            aria-hidden="true"
          />
          Refresh stock
        </Button>
      </div>

      <Card padding="md">
        <div className="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
          <div className="min-w-0 space-y-1">
            <p className="text-xs font-bold uppercase tracking-wider text-muted">
              Active vendor
            </p>
            <h3 className="break-words text-lg font-extrabold tracking-tight text-brand-950">
              {selectedVendor.businessName}
            </h3>
            <p className="break-words text-sm text-muted">
              {selectedVendor.storefront?.displayName ?? "Storefront name not set"}
              {selectedVendor.storefront?.slug ? (
                <>
                  {" · "}
                  <span className="font-mono">
                    {selectedVendor.storefront.slug}
                  </span>
                </>
              ) : null}
            </p>
          </div>

          {vendors.length > 1 && (
            <div className="w-full sm:w-64">
              <Select
                label="Switch vendor"
                name="activeVendor"
                value={selectedVendor.id}
                onChange={(event) => onSelectVendor(event.target.value)}
              >
                {vendors.map((vendor) => (
                  <option key={vendor.id} value={vendor.id}>
                    {vendor.businessName}
                  </option>
                ))}
              </Select>
            </div>
          )}
        </div>
      </Card>

      {successMessage && (
        <div
          role="status"
          aria-live="polite"
          className="flex items-start gap-3 rounded-xl border border-green-200 bg-green-50 px-4 py-3 text-sm text-green-800"
        >
          <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
          <p className="flex-1 leading-6">{successMessage}</p>
          <button
            type="button"
            onClick={() => setSuccessMessage("")}
            aria-label="Dismiss message"
            className="rounded p-0.5 text-green-700 hover:text-green-900"
          >
            <X className="h-4 w-4" aria-hidden="true" />
          </button>
        </div>
      )}

      {error && !loading ? (
        <Card padding="lg" role="alert" className="text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
            <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
          </div>
          <h3 className="mt-4 text-base font-bold text-brand-950">
            We couldn't load your inventory
          </h3>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            {error}
          </p>
          <div className="mt-5 flex justify-center">
            <Button
              type="button"
              onClick={() => setReloadToken((value) => value + 1)}
            >
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button>
          </div>
        </Card>
      ) : loading ? (
        <Card padding="lg">
          <div className="flex items-center justify-center gap-2 py-10 text-sm text-muted">
            <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
            Loading inventory...
          </div>
        </Card>
      ) : visibleItems.length === 0 ? (
        <Card padding="lg" className="text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-brand-950/5">
            <Boxes className="h-6 w-6 text-brand-950" aria-hidden="true" />
          </div>
          <h3 className="mt-4 text-lg font-bold text-brand-950">
            No variations to track yet
          </h3>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            Inventory is created automatically for each product variation. Add
            a product in the catalogue to start tracking stock.
          </p>
          <div className="mt-5 flex justify-center">
            <a
              href="/products"
              className="inline-flex items-center justify-center gap-2 rounded-lg bg-brand-950 px-5 py-3 text-sm font-semibold text-white transition-colors duration-200 hover:bg-brand-800"
            >
              <PackagePlus className="h-4 w-4" aria-hidden="true" />
              Go to products
            </a>
          </div>
        </Card>
      ) : (
        <>
          <section aria-label="Inventory summary" className="space-y-3">
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
                Stock summary
              </h3>
              <Badge variant="neutral">
                {summary.totalItems} variation
                {summary.totalItems === 1 ? "" : "s"}
              </Badge>
            </div>

            <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
              <Card padding="md">
                <div className="flex items-center gap-2 text-sm font-medium text-muted">
                  <Boxes className="h-4 w-4" aria-hidden="true" />
                  Total on hand
                </div>
                <p className="mt-2 text-2xl font-extrabold tracking-tight text-brand-950">
                  {summary.totalOnHand.toLocaleString("en-NG")}
                </p>
                <p className="mt-1 text-xs leading-5 text-muted">
                  Across {summary.trackedItems} tracked variation
                  {summary.trackedItems === 1 ? "" : "s"}
                </p>
              </Card>

              <Card padding="md">
                <div className="flex items-center gap-2 text-sm font-medium text-muted">
                  <PackageCheck className="h-4 w-4" aria-hidden="true" />
                  Available to sell
                </div>
                <p className="mt-2 text-2xl font-extrabold tracking-tight text-brand-950">
                  {summary.totalAvailable.toLocaleString("en-NG")}
                </p>
                <p className="mt-1 text-xs leading-5 text-muted">
                  {summary.totalReserved.toLocaleString("en-NG")} reserved
                  {" · "}
                  {summary.inStockCount} in stock
                </p>
              </Card>

              <Card padding="md">
                <div className="flex items-center gap-2 text-sm font-medium text-muted">
                  <AlertTriangle
                    className="h-4 w-4 text-amber-600"
                    aria-hidden="true"
                  />
                  Low stock
                </div>
                <p className="mt-2 text-2xl font-extrabold tracking-tight text-amber-700">
                  {summary.lowStockCount.toLocaleString("en-NG")}
                </p>
                <p className="mt-1 text-xs leading-5 text-muted">
                  At or below the low-stock threshold
                </p>
              </Card>

              <Card padding="md">
                <div className="flex items-center gap-2 text-sm font-medium text-muted">
                  <PackageX
                    className="h-4 w-4 text-danger"
                    aria-hidden="true"
                  />
                  Out of stock
                </div>
                <p className="mt-2 text-2xl font-extrabold tracking-tight text-danger">
                  {summary.outOfStockCount.toLocaleString("en-NG")}
                </p>
                <p className="mt-1 text-xs leading-5 text-muted">
                  {summary.notTrackedItems} untracked variation
                  {summary.notTrackedItems === 1 ? "" : "s"}
                </p>
              </Card>
            </div>
          </section>

          {alerts.length > 0 && (
            <div
              role="status"
              className="rounded-xl border border-amber-200 bg-amber-50 p-4 sm:p-5"
            >
              <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
                <div className="flex gap-3">
                  <AlertTriangle
                    className="mt-0.5 h-5 w-5 shrink-0 text-amber-700"
                    aria-hidden="true"
                  />
                  <div>
                    <h3 className="text-sm font-extrabold text-amber-950">
                      Stock needs attention
                    </h3>
                    <p className="mt-1 max-w-xl text-sm leading-6 text-amber-900">
                      {summary.lowStockCount} low-stock and{" "}
                      {summary.outOfStockCount} out-of-stock variation
                      {summary.lowStockCount + summary.outOfStockCount === 1
                        ? " needs"
                        : "s need"}{" "}
                      attention. Restock soon so customers can keep ordering.
                    </p>
                  </div>
                </div>

                <div className="flex shrink-0 flex-wrap gap-2">
                  {summary.lowStockCount > 0 && (
                    <button
                      type="button"
                      onClick={() => {
                        setStatusFilter("low_stock");
                        setPage(0);
                      }}
                      className="rounded-lg border border-amber-300 bg-white px-3 py-2 text-xs font-semibold text-amber-900 transition-colors hover:bg-amber-100 focus:outline-none focus:ring-2 focus:ring-amber-500/30"
                    >
                      Show low stock
                    </button>
                  )}
                  {summary.outOfStockCount > 0 && (
                    <button
                      type="button"
                      onClick={() => {
                        setStatusFilter("out_of_stock");
                        setPage(0);
                      }}
                      className="rounded-lg border border-amber-300 bg-white px-3 py-2 text-xs font-semibold text-amber-900 transition-colors hover:bg-amber-100 focus:outline-none focus:ring-2 focus:ring-amber-500/30"
                    >
                      Show out of stock
                    </button>
                  )}
                </div>
              </div>

              <ul className="mt-4 divide-y divide-amber-200 rounded-lg border border-amber-200 bg-white/70">
                {alerts.slice(0, 5).map((item) => (
                  <li
                    key={item.id}
                    className="flex flex-col gap-1 px-3 py-2.5 sm:flex-row sm:items-center sm:justify-between sm:gap-3"
                  >
                    <div className="min-w-0">
                      <p className="break-words text-sm font-semibold text-brand-950">
                        {item.productName}
                      </p>
                      <p className="break-words text-xs text-muted">
                        {getInventoryVariantLabel(item)}
                        {item.sku ? ` · ${item.sku}` : ""}
                      </p>
                    </div>
                    <div className="flex shrink-0 items-center gap-2">
                      <span className="text-xs font-semibold text-muted">
                        {item.quantityAvailable.toLocaleString("en-NG")}{" "}
                        available
                      </span>
                      <Badge variant={inventoryStatusBadgeVariant(item.status)}>
                        {INVENTORY_STATUS_LABELS[item.status]}
                      </Badge>
                    </div>
                  </li>
                ))}
              </ul>
              {alerts.length > 5 && (
                <p className="mt-2 text-xs font-medium text-amber-900">
                  +{alerts.length - 5} more variation
                  {alerts.length - 5 === 1 ? "" : "s"} need attention. Use the
                  status filter to see all of them.
                </p>
              )}
            </div>
          )}

          <Card padding="md">
            <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
              <div className="sm:col-span-2">
                <Input
                  label="Search inventory"
                  name="inventorySearch"
                  value={searchInput}
                  leadingIcon={<Search className="h-4 w-4" aria-hidden="true" />}
                  placeholder="Product, variation, or SKU"
                  onChange={(event) => {
                    setSearchInput(event.target.value);
                    setPage(0);
                  }}
                />
              </div>

              <Select
                label="Stock status"
                name="inventoryStatusFilter"
                value={statusFilter}
                onChange={(event) => {
                  setStatusFilter(
                    event.target.value as InventoryStatusFilter,
                  );
                  setPage(0);
                }}
              >
                <option value="all">All statuses</option>
                <option value="in_stock">In stock</option>
                <option value="low_stock">Low stock</option>
                <option value="out_of_stock">Out of stock</option>
                <option value="not_tracked">Not tracked</option>
              </Select>
            </div>

            {hasActiveFilters && (
              <div className="mt-4 flex justify-end border-t border-border pt-4">
                <button
                  type="button"
                  onClick={clearFilters}
                  className="text-xs font-semibold text-accent-600 hover:text-accent-500"
                >
                  Clear search and filters
                </button>
              </div>
            )}
          </Card>

          <section
            aria-label="Stock items"
            aria-busy={loading}
            className="space-y-3"
          >
            <div className="flex flex-wrap items-center justify-between gap-2">
              <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
                Stock items
              </h3>
              {!loading && !error && (
                <p className="text-xs font-medium text-muted">
                  {filteredItems.length === 0
                    ? "No matching variations"
                    : `Showing ${startIndex}–${endIndex} of ${filteredItems.length} variation${filteredItems.length === 1 ? "" : "s"}`}
                </p>
              )}
            </div>

            {filteredItems.length === 0 ? (
              <Card padding="lg" className="text-center">
                <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-brand-950/5">
                  <PackageSearch
                    className="h-6 w-6 text-brand-950"
                    aria-hidden="true"
                  />
                </div>
                <h3 className="mt-4 text-lg font-bold text-brand-950">
                  No stock items match your filters
                </h3>
                <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
                  Try a different search or clear the filters to see all
                  variations.
                </p>
                <div className="mt-5 flex justify-center">
                  <Button type="button" variant="outline" onClick={clearFilters}>
                    Clear filters
                  </Button>
                </div>
              </Card>
            ) : (
              <div className="space-y-3">
                {pageItems.map((item) => (
                  <Card key={item.id} padding="md">
                    <div className="flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
                      <div className="flex min-w-0 gap-3 sm:gap-4">
                        <div className="hidden h-12 w-12 shrink-0 items-center justify-center rounded-xl bg-brand-950/5 sm:flex">
                          <Boxes
                            className="h-5 w-5 text-brand-950"
                            aria-hidden="true"
                          />
                        </div>

                        <div className="min-w-0 flex-1 space-y-2">
                          <div className="flex flex-wrap items-center gap-2">
                            <h4 className="break-words text-base font-extrabold tracking-tight text-brand-950">
                              {item.productName}
                            </h4>
                            <Badge
                              variant={inventoryStatusBadgeVariant(item.status)}
                            >
                              {INVENTORY_STATUS_LABELS[item.status]}
                            </Badge>
                            {item.productType === "digital" && (
                              <Badge variant="neutral">Digital</Badge>
                            )}
                            {!item.isVariantActive && (
                              <Badge variant="neutral">
                                Inactive variation
                              </Badge>
                            )}
                          </div>

                          <p className="break-words text-sm text-muted">
                            <span className="font-semibold text-brand-950">
                              {getInventoryVariantLabel(item)}
                            </span>
                            {item.sku ? (
                              <>
                                {" · SKU: "}
                                <span className="font-mono">{item.sku}</span>
                              </>
                            ) : null}
                          </p>

                          {item.trackInventory ? (
                            <>
                              <dl className="mt-3 grid grid-cols-2 gap-3 rounded-xl border border-border bg-white p-3 sm:grid-cols-4">
                                <div>
                                  <dt className="text-[11px] font-bold uppercase tracking-wider text-muted">
                                    On hand
                                  </dt>
                                  <dd className="mt-0.5 text-base font-extrabold text-brand-950">
                                    {item.quantityOnHand.toLocaleString("en-NG")}
                                  </dd>
                                </div>
                                <div>
                                  <dt className="text-[11px] font-bold uppercase tracking-wider text-muted">
                                    Reserved
                                  </dt>
                                  <dd className="mt-0.5 text-base font-extrabold text-brand-950">
                                    {item.quantityReserved.toLocaleString(
                                      "en-NG",
                                    )}
                                  </dd>
                                </div>
                                <div>
                                  <dt className="text-[11px] font-bold uppercase tracking-wider text-muted">
                                    Available
                                  </dt>
                                  <dd
                                    className={`mt-0.5 text-base font-extrabold ${
                                      item.quantityAvailable <= 0
                                        ? "text-danger"
                                        : item.status === "low_stock"
                                          ? "text-amber-700"
                                          : "text-brand-950"
                                    }`}
                                  >
                                    {item.quantityAvailable.toLocaleString(
                                      "en-NG",
                                    )}
                                  </dd>
                                </div>
                                <div>
                                  <dt className="text-[11px] font-bold uppercase tracking-wider text-muted">
                                    Low-stock at
                                  </dt>
                                  <dd className="mt-0.5 break-words text-xs font-semibold leading-5 text-brand-950">
                                    {item.lowStockThreshold === null
                                      ? `Default (${item.effectiveLowStockThreshold})`
                                      : item.lowStockThreshold.toLocaleString(
                                          "en-NG",
                                        )}
                                  </dd>
                                </div>
                              </dl>
                              <p className="text-[11px] text-muted">
                                Updated {formatInventoryDate(item.updatedAt)}
                              </p>
                            </>
                          ) : (
                            <p className="mt-2 rounded-lg border border-border bg-gray-50 px-3 py-2 text-xs leading-5 text-muted">
                              Stock tracking is off. Checkout will not limit
                              orders based on stock for this variation.
                            </p>
                          )}
                        </div>
                      </div>

                      <div className="flex shrink-0 flex-wrap gap-2 lg:flex-col lg:items-stretch xl:flex-row xl:items-center">
                        <button
                          type="button"
                          onClick={() =>
                            setModal({ kind: "adjust", variantId: item.variantId })
                          }
                          disabled={!item.trackInventory}
                          title={
                            !item.trackInventory
                              ? "Turn on stock tracking in settings before adjusting stock."
                              : undefined
                          }
                          className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30 disabled:cursor-not-allowed disabled:opacity-50"
                        >
                          <PackagePlus
                            className="h-3.5 w-3.5"
                            aria-hidden="true"
                          />
                          Adjust stock
                        </button>

                        <button
                          type="button"
                          onClick={() =>
                            setModal({
                              kind: "settings",
                              variantId: item.variantId,
                            })
                          }
                          className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          <Settings
                            className="h-3.5 w-3.5"
                            aria-hidden="true"
                          />
                          Settings
                        </button>

                        <button
                          type="button"
                          onClick={() =>
                            setModal({ kind: "history", variantId: item.variantId })
                          }
                          className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          <ScrollText
                            className="h-3.5 w-3.5"
                            aria-hidden="true"
                          />
                          History
                        </button>
                      </div>
                    </div>
                  </Card>
                ))}
              </div>
            )}

            {filteredItems.length > PAGE_SIZE && (
              <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
                <p className="text-xs font-medium text-muted">
                  Page {safePage + 1} of {totalPages}
                </p>
                <div className="flex gap-2">
                  <button
                    type="button"
                    onClick={() =>
                      setPage((value) => Math.max(0, Math.min(value, safePage) - 1))
                    }
                    disabled={safePage === 0}
                    className="inline-flex items-center gap-1 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    <ChevronLeft className="h-4 w-4" aria-hidden="true" />
                    Previous
                  </button>
                  <button
                    type="button"
                    onClick={() =>
                      setPage(Math.min(totalPages - 1, safePage + 1))
                    }
                    disabled={safePage + 1 >= totalPages}
                    className="inline-flex items-center gap-1 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
                  >
                    Next
                    <ChevronRight className="h-4 w-4" aria-hidden="true" />
                  </button>
                </div>
              </div>
            )}
          </section>
        </>
      )}

      <section aria-label="Recent stock movements" className="space-y-3">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-2">
            <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
              Recent stock movements
            </h3>
            <Badge variant="neutral">
              <ClipboardList className="mr-1 h-3 w-3" aria-hidden="true" />
              Ledger
            </Badge>
          </div>
        </div>

        {recentLoading ? (
          <Card padding="lg">
            <div className="flex items-center justify-center gap-2 py-6 text-sm text-muted">
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
              Loading stock movements...
            </div>
          </Card>
        ) : recentError ? (
          <Card padding="lg" role="alert" className="text-center">
            <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
              <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
            </div>
            <h3 className="mt-4 text-base font-bold text-brand-950">
              We couldn't load recent stock movements
            </h3>
            <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
              {recentError}
            </p>
            <div className="mt-5 flex justify-center">
              <Button
                type="button"
                onClick={() => setRecentReloadToken((value) => value + 1)}
              >
                <RefreshCw className="h-4 w-4" aria-hidden="true" />
                Try again
              </Button>
            </div>
          </Card>
        ) : recentMovements.length === 0 ? (
          <Card padding="md">
            <div className="flex flex-col items-center justify-center py-6 text-center">
              <div className="flex h-11 w-11 items-center justify-center rounded-full bg-brand-950/5">
                <ScrollText
                  className="h-5 w-5 text-brand-950"
                  aria-hidden="true"
                />
              </div>
              <p className="mt-3 text-sm font-bold text-brand-950">
                No stock movements yet
              </p>
              <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
                Restocks and stock adjustments will appear here with a full
                history for each variation.
              </p>
            </div>
          </Card>
        ) : (
          <Card padding="md">
            <div className="divide-y divide-border">
              {recentMovements.map((movement) => {
                const item = itemLookup.get(movement.variantId) ?? null;

                return (
                  <div
                    key={movement.id}
                    className="flex flex-col gap-2 py-3 first:pt-0 last:pb-0 sm:flex-row sm:items-start sm:justify-between sm:gap-4"
                  >
                    <div className="min-w-0">
                      <div className="flex flex-wrap items-center gap-2">
                        <Badge variant={movementBadgeVariant(movement.movementType)}>
                          {INVENTORY_MOVEMENT_TYPE_LABELS[movement.movementType]}
                        </Badge>
                        <span className="text-xs text-muted">
                          {formatInventoryDate(movement.createdAt)}
                        </span>
                      </div>
                      <p className="mt-1 break-words text-sm font-semibold text-brand-950">
                        {item
                          ? `${item.productName} · ${getInventoryVariantLabel(item)}`
                          : "Deleted or unavailable variation"}
                      </p>
                      <p className="break-words text-xs leading-5 text-muted">
                        {getStockReasonLabel(movement.reason)}
                        {movement.note ? ` · ${movement.note}` : ""}
                      </p>
                    </div>

                    <div className="flex shrink-0 items-center gap-3 sm:justify-end">
                      <span
                        className={`text-sm font-extrabold ${
                          movement.onHandDelta > 0
                            ? "text-green-700"
                            : movement.onHandDelta < 0
                              ? "text-danger"
                              : "text-muted"
                        }`}
                      >
                        {formatSignedQuantity(movement.onHandDelta)} on hand
                      </span>
                      {item && (
                        <button
                          type="button"
                          onClick={() =>
                            setModal({ kind: "history", variantId: item.variantId })
                          }
                          className="rounded-lg border border-border bg-white px-2.5 py-1.5 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          History
                        </button>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </Card>
        )}
      </section>

      {modal?.kind === "adjust" && modalItem && (
        <StockAdjustmentModal
          key={`adjust-${selectedVendorId}-${selectedStorefrontId}-${modalItem.variantId}`}
          vendorId={selectedVendorId}
          storefrontId={selectedStorefrontId}
          item={modalItem}
          onClose={() => setModal(null)}
          onAdjusted={handleAdjusted}
        />
      )}

      {modal?.kind === "settings" && modalItem && (
        <InventorySettingsModal
          key={`settings-${selectedVendorId}-${selectedStorefrontId}-${modalItem.variantId}`}
          vendorId={selectedVendorId}
          storefrontId={selectedStorefrontId}
          item={modalItem}
          defaultLowStockThreshold={overview.defaultLowStockThreshold}
          onClose={() => setModal(null)}
          onSaved={handleSettingsSaved}
        />
      )}

      {modal?.kind === "history" && modalItem && (
        <InventoryHistoryModal
          key={`history-${selectedVendorId}-${selectedStorefrontId}-${modalItem.variantId}`}
          vendorId={selectedVendorId}
          storefrontId={selectedStorefrontId}
          item={modalItem}
          onClose={() => setModal(null)}
        />
      )}
    </div>
  );
}
