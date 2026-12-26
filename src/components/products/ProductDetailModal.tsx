import { useEffect, useState } from "react";
import {
  AlertCircle,
  Archive,
  Edit3,
  ImageOff,
  Loader2,
  RefreshCw,
  RotateCcw,
  Star,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Modal from "../ui/Modal";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  describeCatalogError,
  formatNairaFromKobo,
  formatPriceRange,
  PRODUCT_STATUS_LABELS,
  PRODUCT_TYPE_LABELS,
  PRODUCT_VISIBILITY_LABELS,
  type ProductDetail,
  type ProductStatus,
} from "../../lib/catalog";
import { fetchProductDetail } from "../../lib/catalogOperations";

type ProductDetailModalProps = {
  vendorId: string;
  storefrontId: string;
  productId: string;
  onClose: () => void;
  onEdit: (productId: string) => void;
  canEdit?: boolean;
  onArchiveRequest: (productId: string, productName: string, archived: boolean) => void;
};

function statusVariant(status: ProductStatus): "success" | "warning" | "neutral" {
  if (status === "published") return "success";
  if (status === "draft") return "warning";
  return "neutral";
}

function formatDate(value: string | null): string {
  if (!value) return "Not set";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return value;
  return new Intl.DateTimeFormat("en-NG", {
    dateStyle: "medium",
    timeStyle: "short",
  }).format(date);
}

function DetailRow({
  label,
  children,
}: {
  label: string;
  children: React.ReactNode;
}) {
  return (
    <div className="min-w-0">
      <dt className="text-xs font-bold uppercase tracking-wider text-muted">
        {label}
      </dt>
      <dd className="mt-1 break-words text-sm font-semibold text-brand-950">
        {children}
      </dd>
    </div>
  );
}

export default function ProductDetailModal({
  vendorId,
  storefrontId,
  productId,
  onClose,
  onEdit,
  canEdit = true,
  onArchiveRequest,
}: ProductDetailModalProps) {
  const [detail, setDetail] = useState<ProductDetail | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [reloadToken, setReloadToken] = useState(0);

  useEffect(() => {
    let cancelled = false;

    async function loadDetail() {
      setLoading(true);
      setError("");
      try {
        const supabase = createSupabaseBrowserClient();
        const loaded = await fetchProductDetail(supabase, vendorId, storefrontId, productId);
        if (cancelled) return;
        if (!loaded) {
          throw new Error(
            "The product was not found or you don't have permission to view it.",
          );
        }
        setDetail(loaded);
      } catch (loadError) {
        if (cancelled) return;
        setDetail(null);
        setError(
          loadError instanceof Error
            ? loadError.message
            : describeCatalogError(
                loadError,
                "We couldn't load this product. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setLoading(false);
      }
    }

    void loadDetail();
    return () => {
      cancelled = true;
    };
  }, [vendorId, storefrontId, productId, reloadToken]);

  const footer = detail ? (
    <div className="flex flex-col-reverse gap-3 sm:flex-row sm:items-center sm:justify-between">
      <div className="flex flex-wrap gap-2">
        {detail.status === "archived" ? (
          <Button
            type="button"
            variant="outline"
            onClick={() =>
              onArchiveRequest(detail.id, detail.name, false)
            }
          >
            <RotateCcw className="h-4 w-4" aria-hidden="true" />
            Restore as draft
          </Button>
        ) : (
          <Button
            type="button"
            variant="danger"
            onClick={() =>
              onArchiveRequest(detail.id, detail.name, true)
            }
          >
            <Archive className="h-4 w-4" aria-hidden="true" />
            Delete product
          </Button>
        )}
      </div>

      <div className="flex flex-col-reverse gap-3 sm:flex-row">
        <Button type="button" variant="outline" onClick={onClose}>
          Close
        </Button>
        <Button
          type="button"
          onClick={() => onEdit(detail.id)}
          disabled={!canEdit}
          title={!canEdit ? "Product setup is still loading." : undefined}
        >
          <Edit3 className="h-4 w-4" aria-hidden="true" />
          Edit product
        </Button>
      </div>
    </div>
  ) : (
    <div className="flex justify-end">
      <Button type="button" variant="outline" onClick={onClose}>
        Close
      </Button>
    </div>
  );

  return (
    <Modal
      title={detail ? detail.name : "Product details"}
      description={
        detail
          ? `${PRODUCT_TYPE_LABELS[detail.productType]} product · ${detail.slug}`
          : undefined
      }
      onClose={onClose}
      size="lg"
      footer={footer}
    >
      {loading ? (
        <div className="flex items-center justify-center gap-2 py-16 text-sm text-muted">
          <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
          Loading product...
        </div>
      ) : error || !detail ? (
        <div className="py-10 text-center" role="alert">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
            <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
          </div>
          <p className="mt-4 text-base font-bold text-brand-950">
            We couldn't load this product
          </p>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            {error || "Product not found."}
          </p>
          <div className="mt-5 flex justify-center">
            <Button
              type="button"
              variant="outline"
              onClick={() => setReloadToken((value) => value + 1)}
            >
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button>
          </div>
        </div>
      ) : (
        <div className="space-y-6">
          <section aria-label="Product summary" className="space-y-4">
            <div className="flex flex-wrap items-center gap-2">
              <Badge variant={statusVariant(detail.status)}>
                {PRODUCT_STATUS_LABELS[detail.status]}
              </Badge>
              <Badge variant="neutral">
                {PRODUCT_TYPE_LABELS[detail.productType]}
              </Badge>
              <Badge variant="neutral">
                {PRODUCT_VISIBILITY_LABELS[detail.visibility]}
              </Badge>
              {detail.isFeatured && (
                <Badge variant="accent">
                  <Star className="mr-1 h-3 w-3" aria-hidden="true" />
                  Featured
                </Badge>
              )}
            </div>

            <div className="rounded-xl border border-border bg-background px-4 py-4">
              <p className="text-xs font-bold uppercase tracking-wider text-muted">
                Price range
              </p>
              <p className="mt-1 text-2xl font-extrabold tracking-tight text-brand-950">
                {formatPriceRange(detail.minPriceKobo, detail.maxPriceKobo)}
              </p>
            </div>

            <dl className="grid gap-5 sm:grid-cols-2">
              <DetailRow label="Slug">
                <span className="font-mono">{detail.slug}</span>
              </DetailRow>
              <DetailRow label="Category">
                {detail.categoryName ?? "No category"}
              </DetailRow>
              <DetailRow label="Tags">
                {detail.tags.length > 0 ? (
                  <span className="flex flex-wrap gap-1.5">
                    {detail.tags.map((tag) => (
                      <Badge key={tag.id} variant="neutral">
                        #{tag.name}
                      </Badge>
                    ))}
                  </span>
                ) : (
                  "No tags"
                )}
              </DetailRow>
              <DetailRow label="Published">
                {formatDate(detail.publishedAt)}
              </DetailRow>
              <DetailRow label="Created">
                {formatDate(detail.createdAt)}
              </DetailRow>
              <DetailRow label="Last updated">
                {formatDate(detail.updatedAt)}
              </DetailRow>
            </dl>
          </section>

          <section aria-label="Descriptions" className="space-y-4">
            <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
              Description
            </h3>
            {detail.shortDescription && (
              <p className="text-sm font-semibold leading-6 text-brand-950">
                {detail.shortDescription}
              </p>
            )}
            <p className="whitespace-pre-wrap text-sm leading-7 text-muted">
              {detail.description || "No description provided."}
            </p>
          </section>

          <section aria-label="Variations" className="space-y-3">
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
                {detail.productType === "variable" ? "Variations" : "Pricing and SKU"}
              </h3>
              <Badge variant="neutral">{detail.variants.length}</Badge>
            </div>

            {detail.productType === "variable" && detail.options.length > 0 && (
              <Card padding="sm">
                <div className="space-y-2">
                  {detail.options.map((option) => (
                    <div
                      key={option.id}
                      className="flex flex-wrap items-baseline gap-2 text-sm"
                    >
                      <span className="font-bold text-brand-950">
                        {option.attributeName}:
                      </span>
                      <span className="text-muted">
                        {option.values.map((value) => value.value).join(", ")}
                      </span>
                    </div>
                  ))}
                </div>
              </Card>
            )}

            {detail.variants.length === 0 ? (
              <Card padding="md" className="text-center text-sm text-muted">
                No variations saved for this product.
              </Card>
            ) : (
              <div className="space-y-3">
                {detail.variants.map((variant) => (
                  <Card key={variant.id} padding="sm">
                    <div className="flex flex-wrap items-start justify-between gap-3">
                      <div className="min-w-0">
                        <p className="break-words text-sm font-extrabold text-brand-950">
                          {variant.name ||
                            (variant.isDefault ? "Default variation" : "Variation")}
                        </p>
                        <p className="mt-0.5 break-all font-mono text-xs text-muted">
                          {variant.sku || "No SKU"}
                        </p>
                      </div>
                      <div className="flex flex-wrap items-center gap-2">
                        {variant.isDefault && <Badge variant="neutral">Default</Badge>}
                        <Badge variant={variant.isActive ? "success" : "neutral"}>
                          {variant.isActive ? "Active" : "Inactive"}
                        </Badge>
                      </div>
                    </div>

                    <dl className="mt-4 grid gap-3 border-t border-border pt-3 text-xs sm:grid-cols-3">
                      <div>
                        <dt className="font-bold uppercase tracking-wider text-muted">
                          Regular price
                        </dt>
                        <dd className="mt-1 text-sm font-semibold text-brand-950">
                          {formatNairaFromKobo(variant.priceKobo)}
                        </dd>
                      </div>
                      <div>
                        <dt className="font-bold uppercase tracking-wider text-muted">
                          Sale price
                        </dt>
                        <dd className="mt-1 text-sm font-semibold text-brand-950">
                          {variant.salePriceKobo === null
                            ? "Not set"
                            : formatNairaFromKobo(variant.salePriceKobo)}
                        </dd>
                      </div>
                      <div>
                        <dt className="font-bold uppercase tracking-wider text-muted">
                          Weight
                        </dt>
                        <dd className="mt-1 text-sm font-semibold text-brand-950">
                          {variant.weightGrams === null
                            ? "Not set"
                            : `${variant.weightGrams} g`}
                        </dd>
                      </div>
                      <div className="sm:col-span-3">
                        <dt className="font-bold uppercase tracking-wider text-muted">
                          Dimensions (L × W × H)
                        </dt>
                        <dd className="mt-1 text-sm font-semibold text-brand-950">
                          {variant.lengthCm === null &&
                          variant.widthCm === null &&
                          variant.heightCm === null
                            ? "Not set"
                            : `${variant.lengthCm ?? "—"} × ${variant.widthCm ?? "—"} × ${variant.heightCm ?? "—"} cm`}
                        </dd>
                      </div>
                    </dl>
                  </Card>
                ))}
              </div>
            )}
          </section>

          <section aria-label="Product images">
            <div className="flex items-start gap-3 rounded-xl border border-dashed border-border bg-background px-4 py-4">
              <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-brand-950/5">
                <ImageOff className="h-5 w-5 text-brand-950" aria-hidden="true" />
              </div>
              <div>
                <h3 className="text-sm font-bold text-brand-950">
                  Product images are not available yet
                </h3>
                <p className="mt-1 text-sm leading-6 text-muted">
                  Image storage is still dependent on Cloudflare R2
                  configuration and signed upload endpoints. No product images
                  are attached to this product.
                </p>
              </div>
            </div>
          </section>
        </div>
      )}
    </Modal>
  );
}
