import { useState } from "react";
import type { FormEvent } from "react";
import { CheckCircle2, Loader2 } from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import Select from "../ui/Select";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  describeInventoryError,
  formatSignedQuantity,
  getInventoryStatus,
  getInventoryVariantLabel,
  parseStockAdjustmentQuantity,
  STOCK_REASON_OPTIONS,
  validateStockPreview,
  type InventoryAdjustmentResult,
  type InventoryAdjustmentType,
  type InventoryItem,
} from "../../lib/inventory";
import { adjustInventory } from "../../lib/inventoryOperations";

type StockAdjustmentModalProps = {
  vendorId: string;
  storefrontId: string;
  item: InventoryItem;
  onClose: () => void;
  onAdjusted: (result: InventoryAdjustmentResult) => void;
};

export default function StockAdjustmentModal({
  vendorId,
  storefrontId,
  item,
  onClose,
  onAdjusted,
}: StockAdjustmentModalProps) {
  const [adjustmentType, setAdjustmentType] =
    useState<InventoryAdjustmentType>("restock");
  const [quantityInput, setQuantityInput] = useState("");
  const [quantityError, setQuantityError] = useState("");
  const [reason, setReason] = useState("supplier_restock");
  const [note, setNote] = useState("");
  const [formError, setFormError] = useState("");
  const [saving, setSaving] = useState(false);

  const parsedQuantity = quantityInput.trim()
    ? parseStockAdjustmentQuantity(quantityInput, adjustmentType)
    : null;
  const preview =
    parsedQuantity?.ok
      ? validateStockPreview(item, parsedQuantity.value)
      : null;

  function handleTypeChange(nextType: InventoryAdjustmentType) {
    setAdjustmentType(nextType);
    setQuantityInput("");
    setQuantityError("");
    setFormError("");
    setReason(
      nextType === "restock" ? "supplier_restock" : "stock_count",
    );
    setNote("");
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (saving) return;

    setQuantityError("");
    setFormError("");

    if (item.vendorId !== vendorId || item.storefrontId !== storefrontId) {
      setFormError(
        "This variation no longer belongs to the selected Storefront. Close and refresh inventory.",
      );
      return;
    }

    if (!item.trackInventory) {
      setFormError(
        "Stock tracking is turned off for this variation. Enable it in stock settings before adjusting stock.",
      );
      return;
    }

    const parsed = parseStockAdjustmentQuantity(quantityInput, adjustmentType);
    if (!parsed.ok) {
      setQuantityError(parsed.error);
      return;
    }

    const checked = validateStockPreview(item, parsed.value);
    if (!checked.ok) {
      setQuantityError(checked.error);
      return;
    }

    if (reason.trim().length > 80) {
      setFormError("Reason must be 80 characters or fewer.");
      return;
    }

    if (note.trim().length > 500) {
      setFormError("Note must be 500 characters or fewer.");
      return;
    }

    setSaving(true);

    try {
      const supabase = createSupabaseBrowserClient();
      const result = await adjustInventory(supabase, {
        vendorId,
        storefrontId,
        variantId: item.variantId,
        onHandDelta: parsed.value,
        movementType: adjustmentType,
        reason,
        note,
      });
      onAdjusted(result);
    } catch (error) {
      setFormError(
        error instanceof Error
          ? error.message
          : describeInventoryError(
              error,
              "We couldn't adjust stock. Please try again.",
            ),
      );
    } finally {
      setSaving(false);
    }
  }

  const nextStatus =
    preview?.ok
      ? getInventoryStatus(
          item.trackInventory,
          preview.newOnHand,
          item.quantityReserved,
          item.lowStockThreshold,
          item.effectiveLowStockThreshold,
        )
      : null;

  return (
    <Modal
      title="Adjust stock"
      description={`${item.productName} · ${getInventoryVariantLabel(item)}`}
      onClose={() => {
        if (!saving) onClose();
      }}
      size="md"
      footer={
        <div className="flex flex-col-reverse gap-3 sm:flex-row sm:justify-end">
          <Button
            type="button"
            variant="outline"
            onClick={onClose}
            disabled={saving}
          >
            Cancel
          </Button>
          <Button
            type="submit"
            form="stock-adjustment-form"
            disabled={saving || !item.trackInventory}
          >
            {saving && (
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
            )}
            {saving ? "Saving adjustment..." : "Save adjustment"}
          </Button>
        </div>
      }
    >
      <form
        id="stock-adjustment-form"
        className="space-y-5"
        onSubmit={handleSubmit}
        noValidate
      >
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

        <fieldset className="space-y-2" disabled={saving}>
          <legend className="text-sm font-semibold text-brand-950">
            Adjustment type
          </legend>
          <div className="grid gap-3 sm:grid-cols-2">
            <label
              className={`
                flex cursor-pointer items-start gap-3 rounded-xl border p-3 transition-colors
                ${
                  adjustmentType === "restock"
                    ? "border-accent-500 bg-amber-50/60 ring-2 ring-accent-500/15"
                    : "border-border bg-white hover:bg-gray-50"
                }
              `}
            >
              <input
                type="radio"
                name="adjustmentType"
                value="restock"
                checked={adjustmentType === "restock"}
                onChange={() => handleTypeChange("restock")}
                className="mt-0.5 h-4 w-4 accent-accent-500"
              />
              <span>
                <span className="block text-sm font-bold text-brand-950">
                  Restock
                </span>
                <span className="mt-0.5 block text-xs leading-5 text-muted">
                  Add new stock from a supplier or production run.
                </span>
              </span>
            </label>

            <label
              className={`
                flex cursor-pointer items-start gap-3 rounded-xl border p-3 transition-colors
                ${
                  adjustmentType === "manual_adjustment"
                    ? "border-accent-500 bg-amber-50/60 ring-2 ring-accent-500/15"
                    : "border-border bg-white hover:bg-gray-50"
                }
              `}
            >
              <input
                type="radio"
                name="adjustmentType"
                value="manual_adjustment"
                checked={adjustmentType === "manual_adjustment"}
                onChange={() => handleTypeChange("manual_adjustment")}
                className="mt-0.5 h-4 w-4 accent-accent-500"
              />
              <span>
                <span className="block text-sm font-bold text-brand-950">
                  Manual adjustment
                </span>
                <span className="mt-0.5 block text-xs leading-5 text-muted">
                  Correct stock after a count, damage, or loss.
                </span>
              </span>
            </label>
          </div>
        </fieldset>

        <Input
          label={
            adjustmentType === "restock"
              ? "Quantity added"
              : "Stock change"
          }
          name="stockQuantity"
          value={quantityInput}
          onChange={(event) => {
            setQuantityInput(event.target.value);
            setQuantityError("");
            setFormError("");
          }}
          placeholder={adjustmentType === "restock" ? "e.g. 20" : "e.g. -3 or +5"}
          hint={
            adjustmentType === "restock"
              ? "Enter a positive whole number to add to on-hand stock."
              : "Use a negative number to reduce stock or a positive number to add stock."
          }
          error={quantityError}
          inputMode="text"
          autoComplete="off"
          autoFocus
          disabled={saving}
          required
        />

        {parsedQuantity?.ok && preview && !preview.ok && (
          <p
            role="alert"
            className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-800"
          >
            {preview.error}
          </p>
        )}

        {preview?.ok && nextStatus && (
          <div
            role="status"
            aria-live="polite"
            className="rounded-xl border border-green-200 bg-green-50 p-3 text-sm text-green-900"
          >
            <div className="flex items-start gap-2">
              <CheckCircle2
                className="mt-0.5 h-4 w-4 shrink-0"
                aria-hidden="true"
              />
              <div className="space-y-1">
                <p className="font-semibold">
                  New stock after adjustment:{" "}
                  {preview.newOnHand.toLocaleString("en-NG")} on hand
                </p>
                <p className="text-xs leading-5 text-green-800">
                  {preview.newAvailable.toLocaleString("en-NG")} available ·{" "}
                  {formatSignedQuantity(parsedQuantity.value)} change ·{" "}
                  <Badge
                    variant={
                      nextStatus === "in_stock"
                        ? "success"
                        : nextStatus === "low_stock"
                          ? "warning"
                          : "danger"
                    }
                  >
                    {nextStatus === "in_stock"
                      ? "In stock"
                      : nextStatus === "low_stock"
                        ? "Low stock"
                        : "Out of stock"}
                  </Badge>
                </p>
              </div>
            </div>
          </div>
        )}

        <Select
          label="Reason"
          name="stockReason"
          value={reason}
          onChange={(event) => setReason(event.target.value)}
          disabled={saving}
          hint="This reason is stored in the inventory history for auditing."
        >
          {STOCK_REASON_OPTIONS.map((option) => (
            <option key={option.value} value={option.value}>
              {option.label}
            </option>
          ))}
        </Select>

        <div className="space-y-2">
          <label
            htmlFor="stockAdjustmentNote"
            className="block text-sm font-semibold text-brand-950"
          >
            Note{" "}
            <span className="font-normal text-muted">(optional)</span>
          </label>
          <textarea
            id="stockAdjustmentNote"
            name="stockNote"
            rows={3}
            maxLength={500}
            value={note}
            onChange={(event) => {
              setNote(event.target.value);
              setFormError("");
            }}
            disabled={saving}
            placeholder="Add a short note for your records, such as supplier name or reason for correction."
            className="w-full rounded-lg border border-border bg-white px-4 py-3 text-sm text-brand-950 outline-none transition-colors placeholder:text-gray-400 focus:border-accent-500 focus:ring-2 focus:ring-accent-500/10 disabled:cursor-not-allowed disabled:bg-gray-100"
          />
          <p className="text-right text-xs text-muted">
            {note.length}/500
          </p>
        </div>

        {formError && (
          <p
            role="alert"
            className="rounded-lg border border-red-200 bg-red-50 px-3 py-2 text-sm text-red-800"
          >
            {formError}
          </p>
        )}
      </form>
    </Modal>
  );
}
