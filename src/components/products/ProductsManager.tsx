import { useEffect, useState } from "react";
import {
  AlertCircle,
  Archive,
  Building2,
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Edit3,
  Eye,
  Loader2,
  Package,
  Plus,
  RefreshCw,
  RotateCcw,
  Search,
  X,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  describeCatalogError,
  formatPriceRange,
  PRODUCT_STATUS_LABELS,
  PRODUCT_TYPE_LABELS,
  PRODUCT_VISIBILITY_LABELS,
  type CatalogCategory,
  type CatalogLookups,
  type CatalogTag,
  type ProductStatusFilter,
  type ProductSummary,
  type ProductTypeFilter,
} from "../../lib/catalog";
import {
  fetchCatalogLookups,
  fetchProductsPage,
  setProductArchived,
} from "../../lib/catalogOperations";
import ProductDetailModal from "./ProductDetailModal";
import ProductForm from "./ProductForm";
import type { DashboardVendor } from "../dashboard/DashboardOverview";

type ProductsManagerProps = {
  vendors: DashboardVendor[];
  selectedVendorId: string;
  onSelectVendor: (vendorId: string) => void;
  loadError?: string;
  onRetry?: () => void;
};

type ModalState =
  | { kind: "create" }
  | { kind: "detail"; productId: string }
  | { kind: "edit"; productId: string }
  | null;

type PendingArchive = {
  productId: string;
  productName: string;
  archive: boolean;
};

const PAGE_SIZE = 8;
const EMPTY_LOOKUPS: CatalogLookups = {
  categories: [],
  tags: [],
  attributes: [],
};

function statusBadgeVariant(
  status: ProductSummary["status"],
): "success" | "warning" | "neutral" {
  if (status === "published") return "success";
  if (status === "draft") return "warning";
  return "neutral";
}

function getProductPrices(product: ProductSummary): {
  min: number | null;
  max: number | null;
} {
  if (product.minPriceKobo !== null || product.maxPriceKobo !== null) {
    return { min: product.minPriceKobo, max: product.maxPriceKobo };
  }

  const activePrices = product.variants
    .filter((variant) => variant.isActive && variant.deletedAt === null)
    .map((variant) => variant.salePriceKobo ?? variant.priceKobo);

  if (activePrices.length === 0) return { min: null, max: null };

  return {
    min: Math.min(...activePrices),
    max: Math.max(...activePrices),
  };
}

function getSkuSummary(product: ProductSummary): string {
  const skus = product.variants
    .map((variant) => variant.sku?.trim())
    .filter((sku): sku is string => Boolean(sku));

  if (product.productType === "variable") {
    if (skus.length === 0) return "No variation SKUs yet";
    if (skus.length === 1) return `SKU: ${skus[0]}`;
    return `${skus.length} variation SKUs`;
  }

  return skus[0] ? `SKU: ${skus[0]}` : "No SKU yet";
}

function sortCategories(categories: CatalogCategory[]): CatalogCategory[] {
  return [...categories].sort(
    (a, b) => a.position - b.position || a.name.localeCompare(b.name),
  );
}

function sortTags(tags: CatalogTag[]): CatalogTag[] {
  return [...tags].sort((a, b) => a.name.localeCompare(b.name));
}

export default function ProductsManager({
  vendors,
  selectedVendorId,
  onSelectVendor,
  loadError,
  onRetry,
}: ProductsManagerProps) {
  const selectedStorefrontId = vendors.find((vendor) => vendor.id === selectedVendorId)?.storefront?.id ?? "";
  const [lookups, setLookups] = useState<CatalogLookups>(EMPTY_LOOKUPS);
  const [lookupsLoading, setLookupsLoading] = useState(false);
  const [lookupsError, setLookupsError] = useState("");
  const [lookupsReloadToken, setLookupsReloadToken] = useState(0);

  const [searchInput, setSearchInput] = useState("");
  const [debouncedSearch, setDebouncedSearch] = useState("");
  const [statusFilter, setStatusFilter] =
    useState<ProductStatusFilter>("active");
  const [typeFilter, setTypeFilter] = useState<ProductTypeFilter>("all");
  const [categoryFilter, setCategoryFilter] = useState("");
  const [page, setPage] = useState(0);

  const [products, setProducts] = useState<ProductSummary[]>([]);
  const [count, setCount] = useState(0);
  const [listLoading, setListLoading] = useState(false);
  const [listError, setListError] = useState("");
  const [listReloadToken, setListReloadToken] = useState(0);

  const [modal, setModal] = useState<ModalState>(null);
  const [successMessage, setSuccessMessage] = useState("");
  const [pendingArchive, setPendingArchive] = useState<PendingArchive | null>(
    null,
  );
  const [archiveBusy, setArchiveBusy] = useState(false);
  const [archiveError, setArchiveError] = useState("");

  useEffect(() => {
    setSearchInput("");
    setDebouncedSearch("");
    setStatusFilter("active");
    setTypeFilter("all");
    setCategoryFilter("");
    setPage(0);
    setModal(null);
    setSuccessMessage("");
    setPendingArchive(null);
    setArchiveError("");
  }, [selectedVendorId]);

  useEffect(() => {
    const timer = window.setTimeout(() => {
      setDebouncedSearch(searchInput);
      setPage(0);
    }, 300);

    return () => window.clearTimeout(timer);
  }, [searchInput]);

  useEffect(() => {
    if (!successMessage) return;
    const timer = window.setTimeout(() => setSuccessMessage(""), 6000);
    return () => window.clearTimeout(timer);
  }, [successMessage]);

  useEffect(() => {
    if (!selectedVendorId || !selectedStorefrontId) {
      setLookups(EMPTY_LOOKUPS);
      setLookupsLoading(false);
      setLookupsError("");
      return;
    }

    let cancelled = false;

    async function loadLookups() {
      setLookupsLoading(true);
      setLookupsError("");
      try {
        const supabase = createSupabaseBrowserClient();
        const loaded = await fetchCatalogLookups(supabase, selectedVendorId, selectedStorefrontId);
        if (cancelled) return;
        setLookups(loaded);
      } catch (error) {
        if (cancelled) return;
        setLookups(EMPTY_LOOKUPS);
        setLookupsError(
          error instanceof Error
            ? error.message
            : describeCatalogError(
                error,
                "We couldn't load product setup. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setLookupsLoading(false);
      }
    }

    void loadLookups();
    return () => {
      cancelled = true;
    };
  }, [selectedVendorId, selectedStorefrontId, lookupsReloadToken]);

  useEffect(() => {
    if (!selectedVendorId || !selectedStorefrontId) {
      setProducts([]);
      setCount(0);
      setListLoading(false);
      setListError("");
      return;
    }

    let cancelled = false;

    async function loadProducts() {
      setListLoading(true);
      setListError("");
      try {
        const supabase = createSupabaseBrowserClient();
        const result = await fetchProductsPage(supabase, {
          vendorId: selectedVendorId,
          storefrontId: selectedStorefrontId,
          search: debouncedSearch,
          status: statusFilter,
          productType: typeFilter,
          categoryId: categoryFilter,
          page,
          pageSize: PAGE_SIZE,
        });

        if (cancelled) return;

        setProducts(result.products);
        setCount(result.count);

        if (result.count > 0 && page * PAGE_SIZE >= result.count) {
          setPage(Math.max(0, Math.ceil(result.count / PAGE_SIZE) - 1));
        }
      } catch (error) {
        if (cancelled) return;
        setProducts([]);
        setCount(0);
        setListError(
          error instanceof Error
            ? error.message
            : describeCatalogError(
                error,
                "We couldn't load your products. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setListLoading(false);
      }
    }

    void loadProducts();
    return () => {
      cancelled = true;
    };
  }, [
    selectedVendorId,
    selectedStorefrontId,
    debouncedSearch,
    statusFilter,
    typeFilter,
    categoryFilter,
    page,
    listReloadToken,
  ]);

  function handleCategoryCreated(category: CatalogCategory) {
    setLookups((previous) => {
      const exists = previous.categories.some(
        (entry) => entry.id === category.id,
      );
      const categories = exists
        ? previous.categories.map((entry) =>
            entry.id === category.id ? category : entry,
          )
        : [...previous.categories, category];
      return { ...previous, categories: sortCategories(categories) };
    });
  }

  function handleTagCreated(tag: CatalogTag) {
    setLookups((previous) => {
      const exists = previous.tags.some((entry) => entry.id === tag.id);
      const tags = exists
        ? previous.tags.map((entry) => (entry.id === tag.id ? tag : entry))
        : [...previous.tags, tag];
      return { ...previous, tags: sortTags(tags) };
    });
  }

  function handleSaved(_productId: string, mode: "create" | "edit") {
    setModal(null);
    setSuccessMessage(
      mode === "create"
        ? "Product created successfully."
        : "Product updated successfully.",
    );
    if (mode === "create") setPage(0);
    setListReloadToken((value) => value + 1);
    setLookupsReloadToken((value) => value + 1);
  }

  function requestArchive(
    productId: string,
    productName: string,
    archive: boolean,
  ) {
    setPendingArchive({ productId, productName, archive });
    setArchiveError("");
  }

  async function confirmArchive() {
    if (!pendingArchive || archiveBusy) return;
    setArchiveBusy(true);
    setArchiveError("");

    try {
      const supabase = createSupabaseBrowserClient();
      await setProductArchived(
        supabase,
        selectedVendorId,
        selectedStorefrontId,
        pendingArchive.productId,
        pendingArchive.archive,
      );
      setPendingArchive(null);
      setModal(null);
      setSuccessMessage(
        pendingArchive.archive
          ? "Product deleted and moved to Archived."
          : "Product restored as a draft.",
      );
      setListReloadToken((value) => value + 1);
    } catch (error) {
      setArchiveError(
        error instanceof Error
          ? error.message
          : describeCatalogError(
              error,
              "We couldn't update this product. Please try again.",
            ),
      );
    } finally {
      setArchiveBusy(false);
    }
  }

  function clearFilters() {
    setSearchInput("");
    setDebouncedSearch("");
    setStatusFilter("active");
    setTypeFilter("all");
    setCategoryFilter("");
    setPage(0);
  }

  const selectedVendor =
    vendors.find((vendor) => vendor.id === selectedVendorId) ?? null;
  const catalogReady = !lookupsLoading && !lookupsError;
  const hasActiveFilters =
    searchInput.trim() !== "" ||
    statusFilter !== "active" ||
    typeFilter !== "all" ||
    categoryFilter !== "";

  if (loadError) {
    return (
      <Card padding="lg" role="alert" className="text-center">
        <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
          <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
        </div>
        <h2 className="mt-4 text-lg font-bold text-brand-950">
          We couldn't load your products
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
            Product catalogue
          </h2>
          <p className="text-sm leading-6 text-muted">
            Set up a vendor account and storefront before adding products.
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
            Create your vendor profile and storefront to start adding products
            to your catalogue.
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
          Choose one of your vendor accounts to manage its products.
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

  if (lookupsError) {
    return (
      <Card padding="lg" role="alert" className="text-center">
        <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
          <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
        </div>
        <h2 className="mt-4 text-lg font-bold text-brand-950">
          We couldn't load product setup
        </h2>
        <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
          {lookupsError}
        </p>
        <div className="mt-5 flex justify-center">
          <Button
            type="button"
            onClick={() => setLookupsReloadToken((value) => value + 1)}
          >
            <RefreshCw className="h-4 w-4" aria-hidden="true" />
            Try again
          </Button>
        </div>
      </Card>
    );
  }

  const totalPages = Math.max(1, Math.ceil(count / PAGE_SIZE));
  const startItem = count === 0 ? 0 : page * PAGE_SIZE + 1;
  const endItem = Math.min(count, (page + 1) * PAGE_SIZE);

  return (
    <div className="space-y-6">
      <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
        <div className="space-y-1">
          <h2 className="text-xl font-extrabold tracking-tight text-brand-950 sm:text-2xl">
            Product catalogue
          </h2>
          <p className="text-sm leading-6 text-muted">
            Create and manage products for{" "}
            <span className="font-semibold text-brand-950">
              {selectedVendor.businessName}
            </span>
            .
          </p>
        </div>

        <Button
          type="button"
          onClick={() => setModal({ kind: "create" })}
          disabled={!catalogReady}
          title={!catalogReady ? "Loading product setup..." : undefined}
          className="shrink-0"
        >
          {lookupsLoading ? (
            <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
          ) : (
            <Plus className="h-4 w-4" aria-hidden="true" />
          )}
          Add product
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
                  <span className="font-mono">{selectedVendor.storefront.slug}</span>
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

      <Card padding="md">
        <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
          <Input
            label="Search products"
            name="productSearch"
            value={searchInput}
            leadingIcon={<Search className="h-4 w-4" aria-hidden="true" />}
            placeholder="Name, description, slug, or SKU"
            onChange={(event) => setSearchInput(event.target.value)}
          />

          <Select
            label="Status"
            name="statusFilter"
            value={statusFilter}
            onChange={(event) => {
              setStatusFilter(event.target.value as ProductStatusFilter);
              setPage(0);
            }}
          >
            <option value="active">Active (not archived)</option>
            <option value="all">All statuses</option>
            <option value="draft">Draft</option>
            <option value="published">Published</option>
            <option value="archived">Archived</option>
          </Select>

          <Select
            label="Product type"
            name="typeFilter"
            value={typeFilter}
            onChange={(event) => {
              setTypeFilter(event.target.value as ProductTypeFilter);
              setPage(0);
            }}
          >
            <option value="all">All types</option>
            <option value="simple">Simple</option>
            <option value="variable">Variable</option>
            <option value="digital">Digital</option>
          </Select>

          <Select
            label="Category"
            name="categoryFilter"
            value={categoryFilter}
            onChange={(event) => {
              setCategoryFilter(event.target.value);
              setPage(0);
            }}
          >
            <option value="">All categories</option>
            {lookups.categories.map((category) => (
              <option key={category.id} value={category.id}>
                {category.name}
              </option>
            ))}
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

      <section aria-label="Products" aria-busy={listLoading} className="space-y-3">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
            Products
          </h3>
          {!listLoading && !listError && (
            <p className="text-xs font-medium text-muted">
              {count === 0
                ? "No products"
                : `Showing ${startItem}–${endItem} of ${count} product${count === 1 ? "" : "s"}`}
            </p>
          )}
        </div>

        {listLoading ? (
          <Card padding="lg">
            <div className="flex items-center justify-center gap-2 py-10 text-sm text-muted">
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
              Loading products...
            </div>
          </Card>
        ) : listError ? (
          <Card padding="lg" role="alert" className="text-center">
            <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
              <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
            </div>
            <h3 className="mt-4 text-base font-bold text-brand-950">
              We couldn't load your products
            </h3>
            <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
              {listError}
            </p>
            <div className="mt-5 flex justify-center">
              <Button
                type="button"
                onClick={() => setListReloadToken((value) => value + 1)}
              >
                <RefreshCw className="h-4 w-4" aria-hidden="true" />
                Try again
              </Button>
            </div>
          </Card>
        ) : products.length === 0 ? (
          <Card padding="lg" className="text-center">
            <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-brand-950/5">
              <Package className="h-6 w-6 text-brand-950" aria-hidden="true" />
            </div>
            <h3 className="mt-4 text-lg font-bold text-brand-950">
              {hasActiveFilters
                ? "No products match your filters"
                : "No products yet"}
            </h3>
            <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
              {hasActiveFilters
                ? "Try a different search or clear the filters to see more products."
                : "Create your first product to start building this vendor's catalogue."}
            </p>
            <div className="mt-5 flex justify-center">
              {hasActiveFilters ? (
                <Button type="button" variant="outline" onClick={clearFilters}>
                  Clear filters
                </Button>
              ) : (
                <Button
                  type="button"
                  onClick={() => setModal({ kind: "create" })}
                  disabled={!catalogReady}
                >
                  <Plus className="h-4 w-4" aria-hidden="true" />
                  Add first product
                </Button>
              )}
            </div>
          </Card>
        ) : (
          <div className="space-y-3">
            {products.map((product) => {
              const prices = getProductPrices(product);
              const priceLabel = formatPriceRange(prices.min, prices.max);
              const activeVariants = product.variants.filter(
                (variant) => variant.isActive,
              ).length;

              return (
                <Card key={product.id} padding="md">
                  <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
                    <div className="flex min-w-0 gap-3 sm:gap-4">
                      <div className="hidden h-12 w-12 shrink-0 items-center justify-center rounded-xl bg-brand-950/5 sm:flex">
                        <Package
                          className="h-5 w-5 text-brand-950"
                          aria-hidden="true"
                        />
                      </div>

                      <div className="min-w-0 space-y-2">
                        <div className="flex flex-wrap items-center gap-2">
                          <button
                            type="button"
                            onClick={() =>
                              setModal({ kind: "detail", productId: product.id })
                            }
                            className="break-words text-left text-base font-extrabold tracking-tight text-brand-950 transition-colors hover:text-accent-600"
                          >
                            {product.name}
                          </button>
                          <Badge variant={statusBadgeVariant(product.status)}>
                            {PRODUCT_STATUS_LABELS[product.status]}
                          </Badge>
                          <Badge variant="neutral">
                            {PRODUCT_TYPE_LABELS[product.productType]}
                          </Badge>
                          {product.isFeatured && (
                            <Badge variant="accent">Featured</Badge>
                          )}
                          {product.visibility === "hidden" && (
                            <Badge variant="neutral">
                              {PRODUCT_VISIBILITY_LABELS.hidden}
                            </Badge>
                          )}
                        </div>

                        <p className="break-all text-xs text-muted">
                          <span className="font-mono">{product.slug}</span>
                          {product.categoryName ? (
                            <>
                              {" · "}
                              {product.categoryName}
                            </>
                          ) : null}
                        </p>

                        {product.tags.length > 0 && (
                          <div className="flex flex-wrap gap-1.5">
                            {product.tags.map((tag) => (
                              <Badge key={tag.id} variant="neutral">
                                #{tag.name}
                              </Badge>
                            ))}
                          </div>
                        )}

                        {product.shortDescription && (
                          <p className="line-clamp-2 text-sm leading-6 text-muted">
                            {product.shortDescription}
                          </p>
                        )}

                        <div className="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm">
                          <span className="font-bold text-brand-950">
                            {priceLabel}
                          </span>
                          <span className="text-xs text-muted sm:text-sm">
                            {getSkuSummary(product)}
                          </span>
                          {product.productType === "variable" && (
                            <span className="text-xs text-muted sm:text-sm">
                              {activeVariants} of {product.variants.length} active
                            </span>
                          )}
                        </div>
                      </div>
                    </div>

                    <div className="flex shrink-0 flex-wrap gap-2 sm:flex-col sm:items-stretch lg:flex-row lg:items-center">
                      <button
                        type="button"
                        onClick={() =>
                          setModal({ kind: "detail", productId: product.id })
                        }
                        className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                      >
                        <Eye className="h-3.5 w-3.5" aria-hidden="true" />
                        View
                      </button>

                      <button
                        type="button"
                        onClick={() =>
                          setModal({ kind: "edit", productId: product.id })
                        }
                        disabled={!catalogReady}
                        className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30 disabled:cursor-not-allowed disabled:opacity-50"
                      >
                        <Edit3 className="h-3.5 w-3.5" aria-hidden="true" />
                        Edit
                      </button>

                      {product.status === "archived" ? (
                        <button
                          type="button"
                          onClick={() =>
                            requestArchive(product.id, product.name, false)
                          }
                          className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          <RotateCcw className="h-3.5 w-3.5" aria-hidden="true" />
                          Restore
                        </button>
                      ) : (
                        <button
                          type="button"
                          onClick={() =>
                            requestArchive(product.id, product.name, true)
                          }
                          className="inline-flex items-center justify-center gap-1.5 rounded-lg border border-red-200 bg-white px-3 py-2 text-xs font-semibold text-danger transition-colors hover:bg-red-50 focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          <Archive className="h-3.5 w-3.5" aria-hidden="true" />
                          Delete
                        </button>
                      )}
                    </div>
                  </div>
                </Card>
              );
            })}
          </div>
        )}

        {!listLoading && !listError && count > PAGE_SIZE && (
          <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
            <p className="text-xs font-medium text-muted">
              Page {page + 1} of {totalPages}
            </p>
            <div className="flex gap-2">
              <button
                type="button"
                onClick={() => setPage((value) => Math.max(0, value - 1))}
                disabled={page === 0}
                className="inline-flex items-center gap-1 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
              >
                <ChevronLeft className="h-4 w-4" aria-hidden="true" />
                Previous
              </button>
              <button
                type="button"
                onClick={() =>
                  setPage((value) => Math.min(totalPages - 1, value + 1))
                }
                disabled={page + 1 >= totalPages}
                className="inline-flex items-center gap-1 rounded-lg border border-border bg-white px-3 py-2 text-xs font-semibold text-brand-950 transition-colors hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
              >
                Next
                <ChevronRight className="h-4 w-4" aria-hidden="true" />
              </button>
            </div>
          </div>
        )}
      </section>

      {(modal?.kind === "create" || modal?.kind === "edit") && (
        <ProductForm
          key={`${modal.kind}-${modal.kind === "edit" ? modal.productId : "new"}-${selectedVendorId}`}
          mode={modal.kind}
          productId={modal.kind === "edit" ? modal.productId : undefined}
          vendorId={selectedVendorId}
          storefrontId={selectedStorefrontId}
          lookups={lookups}
          onClose={() => setModal(null)}
          onSaved={handleSaved}
          onCategoryCreated={handleCategoryCreated}
          onTagCreated={handleTagCreated}
        />
      )}

      {modal?.kind === "detail" && (
        <ProductDetailModal
          vendorId={selectedVendorId}
          storefrontId={selectedStorefrontId}
          productId={modal.productId}
          canEdit={catalogReady}
          onClose={() => setModal(null)}
          onEdit={(productId) => setModal({ kind: "edit", productId })}
          onArchiveRequest={requestArchive}
        />
      )}

      {pendingArchive && (
        <Modal
          title={pendingArchive.archive ? "Delete product?" : "Restore product?"}
          onClose={() => {
            if (!archiveBusy) {
              setPendingArchive(null);
              setArchiveError("");
            }
          }}
          size="sm"
          footer={
            <div className="flex flex-col-reverse gap-3 sm:flex-row sm:justify-end">
              <Button
                type="button"
                variant="outline"
                onClick={() => {
                  setPendingArchive(null);
                  setArchiveError("");
                }}
                disabled={archiveBusy}
              >
                Cancel
              </Button>
              <Button
                type="button"
                variant={pendingArchive.archive ? "danger" : "primary"}
                onClick={confirmArchive}
                disabled={archiveBusy}
              >
                {archiveBusy && (
                  <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                )}
                {archiveBusy
                  ? "Saving..."
                  : pendingArchive.archive
                    ? "Delete product"
                    : "Restore as draft"}
              </Button>
            </div>
          }
        >
          <div className="space-y-3">
            <p className="text-sm leading-6 text-brand-950">
              {pendingArchive.archive
                ? `Delete "${pendingArchive.productName}"?`
                : `Restore "${pendingArchive.productName}"?`}
            </p>
            <p className="text-sm leading-6 text-muted">
              {pendingArchive.archive
                ? "This moves the product to Archived and hides it from active products. You can restore it as a draft later. Products are archived instead of permanently deleted so catalogue history stays intact."
                : "This restores the product as a draft so you can review it before publishing it again."}
            </p>
            {archiveError && (
              <p
                role="alert"
                className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-800"
              >
                {archiveError}
              </p>
            )}
          </div>
        </Modal>
      )}
    </div>
  );
}
