import { useEffect, useState } from "react";
import type { ReactNode } from "react";
import { AlertCircle, Building2, RefreshCw } from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Select from "../ui/Select";
import DashboardAnalytics from "./DashboardAnalytics";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import type { InventoryOverview } from "../../lib/inventory";
import { fetchInventoryOverview } from "../../lib/inventoryOperations";

export type DashboardStorefront = {
  id: string;
  displayName: string | null;
  slug: string;
  status: string;
  deletedAt: string | null;
  tagline: string | null;
  about: string | null;
  whatsappNumber: string | null;
  contactEmail: string | null;
  contactPhone: string | null;
  announcement: string | null;
  shippingPolicy: string | null;
  returnPolicy: string | null;
  seoTitle: string | null;
  seoDescription: string | null;
  brandPrimaryColor: string | null;
  brandAccentColor: string | null;
  themeKey: string | null;
  socialLinks: Record<string, unknown>;
};

export type DashboardVendor = {
  id: string;
  ownerUserId: string | null;
  businessName: string;
  status: string;
  category: string | null;
  phone: string | null;
  storefronts: DashboardStorefront[];
  storefront: DashboardStorefront | null;
  canManageStorefront: boolean;
};

type DashboardOverviewProps = {
  vendors: DashboardVendor[];
  selectedVendorId: string;
  onSelectVendor: (vendorId: string) => void;
  loadError?: string;
  onRetry?: () => void;
};

function formatStatus(status: string): string {
  const normalized = status.trim().replace(/_/g, " ");

  if (!normalized) return "Unknown";

  return normalized
    .split(" ")
    .map((part) => part.charAt(0).toUpperCase() + part.slice(1))
    .join(" ");
}

function vendorStatusVariant(
  status: string,
): "success" | "warning" | "danger" | "neutral" {
  if (status === "active") return "success";
  if (status === "pending") return "warning";
  if (status === "suspended") return "danger";
  return "neutral";
}

function storefrontStatusVariant(
  status: string | undefined,
): "success" | "warning" | "danger" | "neutral" {
  if (status === "published") return "success";
  if (status === "draft") return "warning";
  if (status === "suspended") return "danger";
  return "neutral";
}

function DetailItem({
  label,
  children,
}: {
  label: string;
  children: ReactNode;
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

export default function DashboardOverview({
  vendors,
  selectedVendorId,
  onSelectVendor,
  loadError,
  onRetry,
}: DashboardOverviewProps) {
  const selectedVendor =
    vendors.find((vendor) => vendor.id === selectedVendorId) ?? null;
  const storefrontId =
    selectedVendor?.storefront && !selectedVendor.storefront.deletedAt
      ? selectedVendor.storefront.id
      : "";
  const [inventory, setInventory] = useState<InventoryOverview | null>(null);
  const [inventoryLoading, setInventoryLoading] = useState(false);
  const [inventoryError, setInventoryError] = useState("");
  const [inventoryReloadToken, setInventoryReloadToken] = useState(0);

  useEffect(() => {
    if (!selectedVendorId || !storefrontId) {
      setInventory(null);
      setInventoryLoading(false);
      setInventoryError("");
      return;
    }

    let cancelled = false;

    async function loadInventory() {
      setInventory(null);
      setInventoryLoading(true);
      setInventoryError("");

      try {
        const supabase = createSupabaseBrowserClient();
        const result = await fetchInventoryOverview(
          supabase,
          selectedVendorId,
          storefrontId,
        );
        if (cancelled) return;
        setInventory(result);
      } catch (loadError) {
        if (cancelled) return;
        setInventory(null);
        setInventoryError(
          loadError instanceof Error
            ? loadError.message
            : "We couldn't load inventory levels.",
        );
      } finally {
        if (!cancelled) setInventoryLoading(false);
      }
    }

    void loadInventory();
    return () => {
      cancelled = true;
    };
  }, [selectedVendorId, storefrontId, inventoryReloadToken]);

  if (loadError) {
    return (
      <Card padding="lg" role="alert" className="text-center">
        <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
          <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
        </div>
        <h2 className="mt-4 text-lg font-bold text-brand-950">
          We couldn't load your dashboard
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
            Welcome back
          </h2>
          <p className="text-sm leading-6 text-muted">
            Your account is signed in. Set up a business to see your vendor and
            storefront details here.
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
            Create your vendor profile and storefront to start managing your
            business on Zụta.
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
          Choose one of your vendor accounts to continue.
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

  const storefront = selectedVendor.storefront;

  return (
    <div className="space-y-6">
      <div className="space-y-1">
        <h2 className="text-xl font-extrabold tracking-tight text-brand-950 sm:text-2xl">
          Welcome back
        </h2>
        <p className="text-sm leading-6 text-muted">
          Here's the vendor and storefront information connected to your
          account.
        </p>
      </div>

      <section aria-label="Vendor details" className="space-y-3">
        <div className="flex flex-wrap items-center gap-3">
          <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
            Vendor details
          </h3>
          <Badge variant={vendorStatusVariant(selectedVendor.status)}>
            {formatStatus(selectedVendor.status)}
          </Badge>
          {vendors.length > 1 && (
            <Badge variant="neutral">{vendors.length} vendors</Badge>
          )}
        </div>

        <Card padding="md">
          <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
            <div className="min-w-0 space-y-1">
              <p className="text-xs font-bold uppercase tracking-wider text-muted">
                Active vendor
              </p>
              <h3 className="break-words text-xl font-extrabold tracking-tight text-brand-950">
                {selectedVendor.businessName}
              </h3>
              <p className="break-words text-sm text-muted">
                {storefront?.displayName ?? "Storefront name not set"}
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

          <dl className="mt-6 grid gap-5 border-t border-border pt-5 sm:grid-cols-2 lg:grid-cols-3">
            <DetailItem label="Business name">
              {selectedVendor.businessName}
            </DetailItem>
            <DetailItem label="Category">
              {selectedVendor.category ?? "Not set"}
            </DetailItem>
            <DetailItem label="Phone">
              {selectedVendor.phone ?? "Not provided"}
            </DetailItem>
            <DetailItem label="Storefront name">
              {storefront?.displayName ?? "Not set"}
            </DetailItem>
            <DetailItem label="Storefront slug">
              {storefront?.slug ? (
                <span className="font-mono">{storefront.slug}</span>
              ) : (
                "Not set"
              )}
            </DetailItem>
            <DetailItem label="Vendor status">
              <Badge variant={vendorStatusVariant(selectedVendor.status)}>
                {formatStatus(selectedVendor.status)}
              </Badge>
            </DetailItem>
            <DetailItem label="Storefront status">
              {storefront ? (
                <Badge variant={storefrontStatusVariant(storefront.status)}>
                  {formatStatus(storefront.status)}
                </Badge>
              ) : (
                <Badge variant="neutral">Not created</Badge>
              )}
            </DetailItem>
          </dl>
        </Card>
      </section>

      <DashboardAnalytics
        vendor={selectedVendor}
        inventory={inventory}
        inventoryLoading={inventoryLoading}
        inventoryError={inventoryError}
        onRetryInventory={() => setInventoryReloadToken((value) => value + 1)}
      />
    </div>
  );
}
