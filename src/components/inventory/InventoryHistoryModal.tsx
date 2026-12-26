import { useEffect, useState } from "react";
import {
  AlertCircle,
  ChevronLeft,
  ChevronRight,
  Loader2,
  RefreshCw,
  ScrollText,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Modal from "../ui/Modal";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  describeInventoryError,
  formatInventoryDate,
  formatSignedQuantity,
  getInventoryVariantLabel,
  getStockReasonLabel,
  INVENTORY_MOVEMENT_TYPE_LABELS,
  type InventoryItem,
  type InventoryMovement,
  type InventoryMovementType,
} from "../../lib/inventory";
import { fetchInventoryMovements } from "../../lib/inventoryOperations";

type InventoryHistoryModalProps = {
  vendorId: string;
  storefrontId: string;
  item: InventoryItem;
  onClose: () => void;
};

const PAGE_SIZE = 10;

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
  if (type === "manual_adjustment" || type === "reservation") {
    return "warning";
  }
  if (type === "sale_deduction") return "danger";
  return "neutral";
}

function actorLabel(movement: InventoryMovement): string {
  if (movement.actorType === "vendor") return "Vendor";
  if (movement.actorType === "gateway") return "Payment gateway";
  return "System";
}

export default function InventoryHistoryModal({
  vendorId,
  storefrontId,
  item,
  onClose,
}: InventoryHistoryModalProps) {
  const [movements, setMovements] = useState<InventoryMovement[]>([]);
  const [count, setCount] = useState(0);
  const [page, setPage] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [reloadToken, setReloadToken] = useState(0);

  useEffect(() => {
    setPage(0);
    setMovements([]);
    setCount(0);
  }, [vendorId, storefrontId, item.variantId]);

  useEffect(() => {
    let cancelled = false;

    async function load() {
      setLoading(true);
      setError("");

      if (item.vendorId !== vendorId || item.storefrontId !== storefrontId) {
        setMovements([]);
        setCount(0);
        setError(
          "This variation no longer belongs to the selected Storefront. Close and refresh inventory.",
        );
        setLoading(false);
        return;
      }

      try {
        const supabase = createSupabaseBrowserClient();
        const result = await fetchInventoryMovements(supabase, {
          vendorId,
          storefrontId,
          variantId: item.variantId,
          page,
          pageSize: PAGE_SIZE,
        });

        if (cancelled) return;
        setMovements(result.movements);
        setCount(result.count);

        if (result.count > 0 && page * PAGE_SIZE >= result.count) {
          setPage(Math.max(0, Math.ceil(result.count / PAGE_SIZE) - 1));
        }
      } catch (loadError) {
        if (cancelled) return;
        setMovements([]);
        setCount(0);
        setError(
          loadError instanceof Error
            ? loadError.message
            : describeInventoryError(
                loadError,
                "We couldn't load inventory history. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setLoading(false);
      }
    }

    void load();
    return () => {
      cancelled = true;
    };
  }, [vendorId, storefrontId, item.vendorId, item.storefrontId, item.variantId, page, reloadToken]);

  const totalPages = Math.max(1, Math.ceil(count / PAGE_SIZE));
  const startItem = count === 0 ? 0 : page * PAGE_SIZE + 1;
  const endItem = Math.min(count, (page + 1) * PAGE_SIZE);

  return (
    <Modal
      title="Inventory history"
      description={`${item.productName} · ${getInventoryVariantLabel(item)}`}
      onClose={onClose}
      size="lg"
      footer={
        <div className="flex justify-end">
          <Button type="button" variant="outline" onClick={onClose}>
            Close
          </Button>
        </div>
      }
    >
      <div className="space-y-4">
        <div className="grid grid-cols-3 gap-3 rounded-xl border border-border bg-white p-3">
          <div>
            <p className="text-[11px] font-bold uppercase tracking-wider text-muted">
              On hand
            </p>
            <p className="mt-1 text-lg font-extrabold text-brand-950">
              {item.quantityOnHand.toLocaleString("en-NG")}
            </p>
          </div>
          <div>
            <p className="text-[11px] font-bold uppercase tracking-wider text-muted">
              Reserved
            </p>
            <p className="mt-1 text-lg font-extrabold text-brand-950">
              {item.quantityReserved.toLocaleString("en-NG")}
            </p>
          </div>
          <div>
            <p className="text-[11px] font-bold uppercase tracking-wider text-muted">
              Available
            </p>
            <p className="mt-1 text-lg font-extrabold text-brand-950">
              {item.quantityAvailable.toLocaleString("en-NG")}
            </p>
          </div>
        </div>

        {!item.trackInventory && (
          <p className="rounded-lg border border-border bg-white px-3 py-2 text-sm leading-6 text-muted">
            Stock tracking is currently turned off for this variation. Past
            movements are still shown for your records.
          </p>
        )}

        {loading ? (
          <div className="flex items-center justify-center gap-2 rounded-xl border border-border bg-white py-10 text-sm text-muted">
            <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
            Loading inventory history...
          </div>
        ) : error ? (
          <div
            role="alert"
            className="rounded-xl border border-red-200 bg-red-50 px-4 py-6 text-center"
          >
            <AlertCircle
              className="mx-auto h-5 w-5 text-danger"
              aria-hidden="true"
            />
            <p className="mt-2 text-sm font-semibold text-brand-950">
              We couldn't load inventory history
            </p>
            <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
              {error}
            </p>
            <div className="mt-4 flex justify-center">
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
        ) : movements.length === 0 ? (
          <div className="rounded-xl border border-border bg-white px-4 py-10 text-center">
            <div className="mx-auto flex h-11 w-11 items-center justify-center rounded-full bg-brand-950/5">
              <ScrollText
                className="h-5 w-5 text-brand-950"
                aria-hidden="true"
              />
            </div>
            <p className="mt-3 text-sm font-bold text-brand-950">
              No stock movements yet
            </p>
            <p className="mx-auto mt-1 max-w-sm text-sm leading-6 text-muted">
              Stock adjustments and restocks for this variation will appear
              here with the quantity before and after.
            </p>
          </div>
        ) : (
          <>
            <div className="space-y-2">
              {movements.map((movement) => {
                const afterAvailable =
                  movement.onHandAfter - movement.reservedAfter;

                return (
                  <div
                    key={movement.id}
                    className="rounded-xl border border-border bg-white p-4"
                  >
                    <div className="flex flex-col gap-2 sm:flex-row sm:items-start sm:justify-between">
                      <div className="min-w-0 space-y-1">
                        <div className="flex flex-wrap items-center gap-2">
                          <Badge variant={movementBadgeVariant(movement.movementType)}>
                            {INVENTORY_MOVEMENT_TYPE_LABELS[movement.movementType]}
                          </Badge>
                          <span className="text-xs text-muted">
                            {formatInventoryDate(movement.createdAt)}
                          </span>
                        </div>
                        <p className="text-xs text-muted">
                          {getStockReasonLabel(movement.reason)} ·{" "}
                          {actorLabel(movement)}
                        </p>
                      </div>

                      <div className="shrink-0 text-left sm:text-right">
                        <p
                          className={`text-sm font-extrabold ${
                            movement.onHandDelta > 0
                              ? "text-green-700"
                              : movement.onHandDelta < 0
                                ? "text-danger"
                                : "text-muted"
                          }`}
                        >
                          {formatSignedQuantity(movement.onHandDelta)} on hand
                        </p>
                        {movement.reservedDelta !== 0 && (
                          <p className="text-xs font-semibold text-muted">
                            {formatSignedQuantity(movement.reservedDelta)}{" "}
                            reserved
                          </p>
                        )}
                      </div>
                    </div>

                    {movement.note && (
                      <p className="mt-2 break-words rounded-lg bg-gray-50 px-3 py-2 text-xs leading-5 text-brand-950">
                        {movement.note}
                      </p>
                    )}

                    <p className="mt-2 text-xs text-muted">
                      After: {movement.onHandAfter.toLocaleString("en-NG")} on
                      hand · {movement.reservedAfter.toLocaleString("en-NG")}{" "}
                      reserved · {afterAvailable.toLocaleString("en-NG")}{" "}
                      available
                    </p>
                  </div>
                );
              })}
            </div>

            {count > PAGE_SIZE && (
              <div className="flex flex-col gap-3 border-t border-border pt-4 sm:flex-row sm:items-center sm:justify-between">
                <p className="text-xs font-medium text-muted">
                  Showing {startItem}–{endItem} of {count} movement
                  {count === 1 ? "" : "s"} · Page {page + 1} of {totalPages}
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
          </>
        )}
      </div>
    </Modal>
  );
}
