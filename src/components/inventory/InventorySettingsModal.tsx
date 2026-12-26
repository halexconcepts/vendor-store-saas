import { useState } from "react";
import type { FormEvent } from "react";
import { Loader2 } from "lucide-react";
import Button from "../ui/Button";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  describeInventoryError,
  getInventoryVariantLabel,
  parseOptionalLowStockThreshold,
  type InventoryItem,
  type InventorySettingsResult,
} from "../../lib/inventory";
import { updateInventorySettings } from "../../lib/inventoryOperations";

type InventorySettingsModalProps = {
  vendorId: string;
  storefrontId: string;
  item: InventoryItem;
  defaultLowStockThreshold: number;
  onClose: () => void;
  onSaved: (result: InventorySettingsResult) => void;
};

export default function InventorySettingsModal({
  vendorId,
  storefrontId,
  item,
  defaultLowStockThreshold,
  onClose,
  onSaved,
}: InventorySettingsModalProps) {
  const [trackInventory, setTrackInventory] = useState(item.trackInventory);
  const [thresholdInput, setThresholdInput] = useState(
    item.lowStockThreshold === null ? "" : String(item.lowStockThreshold),
  );
  const [thresholdError, setThresholdError] = useState("");
  const [formError, setFormError] = useState("");
  const [saving, setSaving] = useState(false);

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (saving) return;

    setThresholdError("");
    setFormError("");

    if (item.vendorId !== vendorId || item.storefrontId !== storefrontId) {
      setFormError(
        "This variation no longer belongs to the selected Storefront. Close and refresh inventory.",
      );
      return;
    }

    const parsedThreshold = parseOptionalLowStockThreshold(thresholdInput);
    if (!parsedThreshold.ok) {
      setThresholdError(parsedThreshold.error);
      return;
    }

    setSaving(true);

    try {
      const supabase = createSupabaseBrowserClient();
      const result = await updateInventorySettings(supabase, {
        vendorId,
        storefrontId,
        variantId: item.variantId,
        trackInventory,
        lowStockThreshold: parsedThreshold.value,
      });
      onSaved(result);
    } catch (error) {
      setFormError(
        error instanceof Error
          ? error.message
          : describeInventoryError(
              error,
              "We couldn't update inventory settings. Please try again.",
            ),
      );
    } finally {
      setSaving(false);
    }
  }

  return (
    <Modal
      title="Stock settings"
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
            form="inventory-settings-form"
            disabled={saving}
          >
            {saving && (
              <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
            )}
            {saving ? "Saving settings..." : "Save settings"}
          </Button>
        </div>
      }
    >
      <form
        id="inventory-settings-form"
        className="space-y-5"
        onSubmit={handleSubmit}
        noValidate
      >
        {item.productType === "digital" && (
          <p className="rounded-lg border border-blue-200 bg-blue-50 px-3 py-2 text-sm leading-6 text-blue-900">
            Digital products start with stock tracking turned off. You can turn
            it on if this digital item has limited availability.
          </p>
        )}

        {item.quantityReserved > 0 && trackInventory && (
          <p className="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-sm leading-6 text-amber-900">
            {item.quantityReserved.toLocaleString("en-NG")} unit
            {item.quantityReserved === 1 ? " is" : "s are"} currently reserved.
            Stock tracking cannot be turned off until those reservations are
            released.
          </p>
        )}

        <label className="flex cursor-pointer items-start gap-3 rounded-xl border border-border bg-white p-4">
          <input
            type="checkbox"
            name="trackInventory"
            checked={trackInventory}
            onChange={(event) => {
              setTrackInventory(event.target.checked);
              setFormError("");
            }}
            disabled={saving}
            className="mt-0.5 h-4 w-4 accent-accent-500"
          />
          <span>
            <span className="block text-sm font-bold text-brand-950">
              Track stock for this variation
            </span>
            <span className="mt-1 block text-xs leading-5 text-muted">
              When tracking is on, stock levels, adjustments, and low-stock
              alerts are active. When tracking is off, checkout ignores stock
              and stock adjustments are disabled.
            </span>
          </span>
        </label>

        <Input
          label="Low-stock threshold"
          name="lowStockThreshold"
          value={thresholdInput}
          onChange={(event) => {
            setThresholdInput(event.target.value);
            setThresholdError("");
            setFormError("");
          }}
          placeholder={`Default: ${defaultLowStockThreshold}`}
          hint={`Leave blank to use the vendor default of ${defaultLowStockThreshold}. A tracked variation is marked low stock when available stock is above 0 and at or below this threshold. Set 0 to only alert when out of stock.`}
          error={thresholdError}
          inputMode="numeric"
          autoComplete="off"
          disabled={saving || !trackInventory}
        />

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
