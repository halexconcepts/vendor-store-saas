import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import {
  AlertCircle,
  ImageOff,
  Loader2,
  Plus,
  RefreshCw,
  Trash2,
} from "lucide-react";
import Badge from "../ui/Badge";
import Button from "../ui/Button";
import Card from "../ui/Card";
import Input from "../ui/Input";
import Modal from "../ui/Modal";
import Select from "../ui/Select";
import Textarea from "../ui/Textarea";
import { createSupabaseBrowserClient } from "../../lib/supabase/client";
import {
  createLocalKey,
  describeCatalogError,
  isValidSlug,
  parseNairaToKobo,
  parseOptionalPositiveDecimal,
  parseOptionalPositiveInteger,
  slugifyCatalogName,
  type CatalogCategory,
  type CatalogLookups,
  type CatalogTag,
  type ProductDetail,
  type ProductOptionInput,
  type ProductSaveInput,
  type ProductStatus,
  type ProductType,
  type ProductVariantInput,
  type VariantFieldsInput,
} from "../../lib/catalog";
import {
  ensureCategory,
  ensureTag,
  fetchProductDetail,
  saveProduct,
} from "../../lib/catalogOperations";

type ProductFormProps = {
  mode: "create" | "edit";
  productId?: string;
  vendorId: string;
  storefrontId: string;
  lookups: CatalogLookups;
  onClose: () => void;
  onSaved: (productId: string, mode: "create" | "edit") => void;
  onCategoryCreated: (category: CatalogCategory) => void;
  onTagCreated: (tag: CatalogTag) => void;
};

type FormOptionValue = {
  key: string;
  id: string | null;
  value: string;
  selected: boolean;
};

type FormOption = {
  key: string;
  attributeId: string | null;
  name: string;
  values: FormOptionValue[];
};

type VariantFieldStrings = {
  sku: string;
  price: string;
  salePrice: string;
  weightGrams: string;
  lengthCm: string;
  widthCm: string;
  heightCm: string;
  isActive: boolean;
};

type FormVariant = VariantFieldStrings & {
  key: string;
  optionValueKeys: Array<{
    optionKey: string;
    valueKey: string;
  }>;
};

type VariantFieldErrors = Partial<
  Record<"sku" | "price" | "salePrice" | "weightGrams" | "lengthCm" | "widthCm" | "heightCm", string>
>;

type FormFieldErrors = {
  name?: string;
  slug?: string;
  shortDescription?: string;
  description?: string;
  defaultVariant?: VariantFieldErrors;
  options?: string;
  variants?: string;
};

function emptyVariantFields(isActive = true): VariantFieldStrings {
  return {
    sku: "",
    price: "",
    salePrice: "",
    weightGrams: "",
    lengthCm: "",
    widthCm: "",
    heightCm: "",
    isActive,
  };
}

function fieldsFromVariant(variant: FormVariant): VariantFieldStrings {
  return {
    sku: variant.sku,
    price: variant.price,
    salePrice: variant.salePrice,
    weightGrams: variant.weightGrams,
    lengthCm: variant.lengthCm,
    widthCm: variant.widthCm,
    heightCm: variant.heightCm,
    isActive: variant.isActive,
  };
}

function variantToFields(variant: ProductDetail["variants"][number]): VariantFieldStrings {
  return {
    sku: variant.sku ?? "",
    price: variant.priceKobo % 100 === 0 ? String(variant.priceKobo / 100) : (variant.priceKobo / 100).toFixed(2).replace(/0$/, ""),
    salePrice:
      variant.salePriceKobo === null
        ? ""
        : variant.salePriceKobo % 100 === 0
          ? String(variant.salePriceKobo / 100)
          : (variant.salePriceKobo / 100).toFixed(2).replace(/0$/, ""),
    weightGrams:
      variant.weightGrams === null ? "" : String(variant.weightGrams),
    lengthCm: variant.lengthCm === null ? "" : String(variant.lengthCm),
    widthCm: variant.widthCm === null ? "" : String(variant.widthCm),
    heightCm: variant.heightCm === null ? "" : String(variant.heightCm),
    isActive: variant.isActive,
  };
}

function combinationSignature(
  optionValueKeys: Array<{ optionKey: string; valueKey: string }>,
): string {
  return [...optionValueKeys]
    .sort((a, b) => a.optionKey.localeCompare(b.optionKey))
    .map((entry) => `${entry.optionKey}=${entry.valueKey}`)
    .join("|");
}

function generateVariants(
  options: FormOption[],
  cache: Map<string, VariantFieldStrings>,
  defaults: VariantFieldStrings,
): FormVariant[] {
  const selectedByOption = options.map((option) => ({
    option,
    values: option.values.filter(
      (value) => value.selected && (value.id || value.value.trim()),
    ),
  }));

  if (
    selectedByOption.length === 0 ||
    selectedByOption.some((entry) => entry.values.length === 0)
  ) {
    return [];
  }

  let combinations: Array<
    Array<{ option: FormOption; value: FormOptionValue }>
  > = [[]];

  for (const entry of selectedByOption) {
    const next: Array<
      Array<{ option: FormOption; value: FormOptionValue }>
    > = [];
    for (const combination of combinations) {
      for (const value of entry.values) {
        next.push([...combination, { option: entry.option, value }]);
      }
    }
    combinations = next;
  }

  return combinations.map((combination) => {
    const optionValueKeys = combination.map((entry) => ({
      optionKey: entry.option.key,
      valueKey: entry.value.key,
    }));
    const key = combinationSignature(optionValueKeys);
    const cached = cache.get(key);
    const fields = cached
      ? { ...cached }
      : { ...defaults, sku: "" };

    if (!cached) {
      cache.set(key, fields);
    }

    return {
      key,
      optionValueKeys,
      ...fields,
    };
  });
}

function parseVariantFieldStrings(
  fields: VariantFieldStrings,
  label: string,
  isPublished: boolean,
): { parsed: VariantFieldsInput | null; errors: VariantFieldErrors } {
  const errors: VariantFieldErrors = {};

  let priceKobo: number | null = null;
  if (!fields.price.trim()) {
    errors.price = "Enter a regular price.";
  } else {
    priceKobo = parseNairaToKobo(fields.price);
    if (priceKobo === null) {
      errors.price = "Use a valid amount with up to 2 decimal places.";
    }
  }

  let salePriceKobo: number | null = null;
  if (fields.salePrice.trim()) {
    salePriceKobo = parseNairaToKobo(fields.salePrice);
    if (salePriceKobo === null) {
      errors.salePrice = "Use a valid amount with up to 2 decimal places.";
    } else if (priceKobo !== null && salePriceKobo >= priceKobo) {
      errors.salePrice = "Sale price must be lower than the regular price.";
    }
  }

  const sku = fields.sku.trim();
  if (isPublished && !sku) {
    errors.sku = "SKU is required before publishing.";
  }

  const weight = parseOptionalPositiveInteger(fields.weightGrams);
  if (!weight.ok) {
    errors.weightGrams = "Enter a positive whole number.";
  }

  const length = parseOptionalPositiveDecimal(fields.lengthCm);
  if (!length.ok) {
    errors.lengthCm = "Enter a positive number with up to 2 decimals.";
  }
  const width = parseOptionalPositiveDecimal(fields.widthCm);
  if (!width.ok) {
    errors.widthCm = "Enter a positive number with up to 2 decimals.";
  }
  const height = parseOptionalPositiveDecimal(fields.heightCm);
  if (!height.ok) {
    errors.heightCm = "Enter a positive number with up to 2 decimals.";
  }

  if (Object.keys(errors).length > 0 || priceKobo === null) {
    return { parsed: null, errors };
  }

  return {
    parsed: {
      sku,
      priceKobo,
      salePriceKobo,
      weightGrams: weight.value,
      lengthCm: length.value,
      widthCm: width.value,
      heightCm: height.value,
      isActive: fields.isActive,
    },
    errors: {},
  };
}

function VariantFieldsEditor({
  fields,
  errors = {},
  isPublished,
  showActive,
  onChange,
}: {
  fields: VariantFieldStrings;
  errors?: VariantFieldErrors;
  isPublished: boolean;
  showActive: boolean;
  onChange: (patch: Partial<VariantFieldStrings>) => void;
}) {
  return (
    <div className="space-y-4">
      <div className="grid gap-4 sm:grid-cols-2">
        <Input
          label="Regular price (₦)"
          name="price"
          inputMode="decimal"
          value={fields.price}
          error={errors.price}
          placeholder="0.00"
          onChange={(event) => onChange({ price: event.target.value })}
        />
        <Input
          label="Sale price (₦)"
          name="salePrice"
          inputMode="decimal"
          value={fields.salePrice}
          error={errors.salePrice}
          hint="Optional. Must be lower than the regular price."
          placeholder="0.00"
          onChange={(event) => onChange({ salePrice: event.target.value })}
        />
      </div>

      <Input
        label="SKU"
        name="sku"
        value={fields.sku}
        error={errors.sku}
        hint={
          isPublished
            ? "Required for published products."
            : "Optional for drafts. Required before publishing."
        }
        placeholder="e.g. ZTA-SHIRT-BLK-M"
        onChange={(event) => onChange({ sku: event.target.value })}
      />

      <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
        <Input
          label="Weight (g)"
          name="weightGrams"
          inputMode="numeric"
          value={fields.weightGrams}
          error={errors.weightGrams}
          placeholder="Optional"
          onChange={(event) => onChange({ weightGrams: event.target.value })}
        />
        <Input
          label="Length (cm)"
          name="lengthCm"
          inputMode="decimal"
          value={fields.lengthCm}
          error={errors.lengthCm}
          placeholder="Optional"
          onChange={(event) => onChange({ lengthCm: event.target.value })}
        />
        <Input
          label="Width (cm)"
          name="widthCm"
          inputMode="decimal"
          value={fields.widthCm}
          error={errors.widthCm}
          placeholder="Optional"
          onChange={(event) => onChange({ widthCm: event.target.value })}
        />
        <Input
          label="Height (cm)"
          name="heightCm"
          inputMode="decimal"
          value={fields.heightCm}
          error={errors.heightCm}
          placeholder="Optional"
          onChange={(event) => onChange({ heightCm: event.target.value })}
        />
      </div>

      {showActive && (
        <label className="flex items-center gap-2 text-sm font-medium text-brand-950">
          <input
            type="checkbox"
            checked={fields.isActive}
            onChange={(event) => onChange({ isActive: event.target.checked })}
            className="h-4 w-4 rounded border-border accent-accent-500"
          />
          Active for sale
        </label>
      )}
    </div>
  );
}

export default function ProductForm({
  mode,
  productId,
  vendorId,
  storefrontId,
  lookups,
  onClose,
  onSaved,
  onCategoryCreated,
  onTagCreated,
}: ProductFormProps) {
  const [loading, setLoading] = useState(mode === "edit");
  const [loadError, setLoadError] = useState("");
  const [loadToken, setLoadToken] = useState(0);

  const [name, setName] = useState("");
  const [slug, setSlug] = useState("");
  const [slugTouched, setSlugTouched] = useState(mode === "edit");
  const [productType, setProductType] = useState<ProductType>("simple");
  const [status, setStatus] = useState<ProductStatus>("draft");
  const [visibility, setVisibility] = useState<"public" | "hidden">("public");
  const [isFeatured, setIsFeatured] = useState(false);
  const [categoryId, setCategoryId] = useState("");
  const [newCategoryName, setNewCategoryName] = useState("");
  const [categorySaving, setCategorySaving] = useState(false);
  const [categoryError, setCategoryError] = useState("");
  const [selectedTagIds, setSelectedTagIds] = useState<string[]>([]);
  const [newTagName, setNewTagName] = useState("");
  const [tagSaving, setTagSaving] = useState(false);
  const [tagError, setTagError] = useState("");
  const [shortDescription, setShortDescription] = useState("");
  const [description, setDescription] = useState("");
  const [defaultVariant, setDefaultVariant] = useState<VariantFieldStrings>(
    emptyVariantFields(),
  );
  const [options, setOptions] = useState<FormOption[]>([]);
  const [variants, setVariants] = useState<FormVariant[]>([]);
  const [optionValueInputs, setOptionValueInputs] = useState<
    Record<string, string>
  >({});

  const [fieldErrors, setFieldErrors] = useState<FormFieldErrors>({});
  const [variantErrors, setVariantErrors] = useState<
    Record<string, VariantFieldErrors>
  >({});
  const [formError, setFormError] = useState("");
  const [saving, setSaving] = useState(false);

  const variantFieldCache = useRef(new Map<string, VariantFieldStrings>());
  const attributesRef = useRef(lookups.attributes);
  attributesRef.current = lookups.attributes;

  useEffect(() => {
    if (mode !== "edit" || !productId) {
      setLoading(false);
      return;
    }

    let cancelled = false;

    async function loadProduct() {
      setLoading(true);
      setLoadError("");

      try {
        const supabase = createSupabaseBrowserClient();
        const detail = await fetchProductDetail(supabase, vendorId, storefrontId, productId);
        if (cancelled) return;
        if (!detail) {
          throw new Error(
            "The product was not found or you don't have permission to view it.",
          );
        }

        hydrateForm(detail);
      } catch (error) {
        if (cancelled) return;
        setLoadError(
          error instanceof Error
            ? error.message
            : describeCatalogError(
                error,
                "We couldn't load this product. Please try again.",
              ),
        );
      } finally {
        if (!cancelled) setLoading(false);
      }
    }

    function hydrateForm(detail: ProductDetail) {
      setName(detail.name);
      setSlug(detail.slug);
      setSlugTouched(true);
      setProductType(detail.productType);
      setStatus(detail.status);
      setVisibility(detail.visibility);
      setIsFeatured(detail.isFeatured);
      setCategoryId(detail.categoryId ?? "");
      setSelectedTagIds(detail.tags.map((tag) => tag.id));
      setShortDescription(detail.shortDescription ?? "");
      setDescription(detail.description ?? "");
      setFieldErrors({});
      setVariantErrors({});
      setFormError("");

      if (detail.productType === "simple" || detail.productType === "digital") {
        const defaultVariantRow =
          detail.variants.find((variant) => variant.isDefault) ??
          detail.variants[0];
        setDefaultVariant(
          defaultVariantRow
            ? variantToFields(defaultVariantRow)
            : emptyVariantFields(),
        );
        setOptions([]);
        setVariants([]);
        variantFieldCache.current = new Map();
        return;
      }

      const catalogAttributeById = new Map(
        attributesRef.current.map((attribute) => [attribute.id, attribute]),
      );

      const optionDrafts: FormOption[] = detail.options.map((option) => {
        const catalogAttribute = catalogAttributeById.get(option.attributeId);
        const selectedIds = new Set(
          option.values.map((value) => value.attributeValueId),
        );
        const values: FormOptionValue[] = catalogAttribute
          ? catalogAttribute.values.map((value) => ({
              key: value.id,
              id: value.id,
              value: value.value,
              selected: selectedIds.has(value.id),
            }))
          : option.values.map((value) => ({
              key: value.attributeValueId,
              id: value.attributeValueId,
              value: value.value,
              selected: true,
            }));

        for (const selectedValue of option.values) {
          if (!values.some((value) => value.id === selectedValue.attributeValueId)) {
            values.push({
              key: selectedValue.attributeValueId,
              id: selectedValue.attributeValueId,
              value: selectedValue.value,
              selected: true,
            });
          }
        }

        return {
          key: option.attributeId,
          attributeId: option.attributeId,
          name: catalogAttribute?.name ?? option.attributeName,
          values,
        };
      });

      const optionIdToAttrId = new Map(
        detail.options.map((option) => [option.id, option.attributeId]),
      );
      const cache = new Map<string, VariantFieldStrings>();

      for (const variant of detail.variants) {
        const signature = combinationSignature(
          variant.optionValueIds.map((entry) => ({
            optionKey:
              optionIdToAttrId.get(entry.productOptionId) ?? entry.productOptionId,
            valueKey: entry.attributeValueId,
          })),
        );
        cache.set(signature, variantToFields(variant));
      }

      variantFieldCache.current = cache;
      const generated = generateVariants(
        optionDrafts,
        cache,
        emptyVariantFields(),
      );
      setOptions(optionDrafts);
      setVariants(generated);
    }

    void loadProduct();
    return () => {
      cancelled = true;
    };
  }, [mode, productId, vendorId, storefrontId, loadToken]);

  function getDefaultsForNewVariants(): VariantFieldStrings {
    const first = variants[0];
    if (!first) return emptyVariantFields(true);
    const fields = fieldsFromVariant(first);
    return { ...fields, sku: "" };
  }

  function applyOptions(nextOptions: FormOption[]) {
    setOptions(nextOptions);
    setVariants(
      generateVariants(
        nextOptions,
        variantFieldCache.current,
        getDefaultsForNewVariants(),
      ),
    );
    setFieldErrors((previous) => ({
      ...previous,
      options: undefined,
      variants: undefined,
    }));
  }

  function updateOption(optionKey: string, updater: (option: FormOption) => FormOption) {
    applyOptions(
      options.map((option) =>
        option.key === optionKey ? updater(option) : option,
      ),
    );
  }

  function addOption() {
    applyOptions([
      ...options,
      {
        key: createLocalKey("option"),
        attributeId: null,
        name: "",
        values: [],
      },
    ]);
    setFieldErrors((previous) => ({ ...previous, options: undefined }));
  }

  function removeOption(optionKey: string) {
    applyOptions(options.filter((option) => option.key !== optionKey));
    setOptionValueInputs((previous) => {
      const next = { ...previous };
      delete next[optionKey];
      return next;
    });
  }

  function handleSelectAttribute(optionKey: string, value: string) {
    if (value === "__new__") {
      updateOption(optionKey, (option) => ({
        ...option,
        key: option.attributeId ? option.key : option.key,
        attributeId: null,
        name: "",
        values: [],
      }));
      return;
    }

    const attribute = lookups.attributes.find((entry) => entry.id === value);
    updateOption(optionKey, (option) => ({
      ...option,
      attributeId: attribute?.id ?? null,
      name: attribute?.name ?? "",
      values: attribute
        ? attribute.values.map((attributeValue) => ({
            key: attributeValue.id,
            id: attributeValue.id,
            value: attributeValue.value,
            selected: false,
          }))
        : [],
    }));
  }

  function toggleOptionValue(optionKey: string, valueKey: string) {
    updateOption(optionKey, (option) => ({
      ...option,
      values: option.values.map((value) =>
        value.key === valueKey
          ? { ...value, selected: !value.selected }
          : value,
      ),
    }));
  }

  function removeNewOptionValue(optionKey: string, valueKey: string) {
    updateOption(optionKey, (option) => ({
      ...option,
      values: option.values.filter((value) => value.key !== valueKey),
    }));
  }

  function addNewOptionValue(optionKey: string) {
    const rawValue = (optionValueInputs[optionKey] ?? "").trim();
    if (!rawValue) return;

    const option = options.find((entry) => entry.key === optionKey);
    if (!option) return;

    const normalized = slugifyCatalogName(rawValue, "value");
    const existing = option.values.find(
      (value) =>
        value.id &&
        slugifyCatalogName(value.value, "value") === normalized,
    );

    if (existing) {
      updateOption(optionKey, (current) => ({
        ...current,
        values: current.values.map((value) =>
          value.key === existing.key ? { ...value, selected: true } : value,
        ),
      }));
      setOptionValueInputs((previous) => ({ ...previous, [optionKey]: "" }));
      return;
    }

    updateOption(optionKey, (current) => ({
      ...current,
      values: [
        ...current.values,
        {
          key: createLocalKey("value"),
          id: null,
          value: rawValue,
          selected: true,
        },
      ],
    }));
    setOptionValueInputs((previous) => ({ ...previous, [optionKey]: "" }));
  }

  function updateVariantFields(
    variantKey: string,
    patch: Partial<VariantFieldStrings>,
  ) {
    setVariants((current) =>
      current.map((variant) => {
        if (variant.key !== variantKey) return variant;
        const next = { ...variant, ...patch };
        variantFieldCache.current.set(variantKey, fieldsFromVariant(next));
        return next;
      }),
    );
    setVariantErrors((previous) => {
      if (!previous[variantKey]) return previous;
      const next = { ...previous };
      delete next[variantKey];
      return next;
    });
  }

  async function handleAddCategory() {
    if (categorySaving) return;
    const trimmed = newCategoryName.trim();
    if (!trimmed) {
      setCategoryError("Enter a category name first.");
      return;
    }

    setCategorySaving(true);
    setCategoryError("");
    try {
      const supabase = createSupabaseBrowserClient();
      const category = await ensureCategory(supabase, vendorId, storefrontId, trimmed);
      onCategoryCreated(category);
      setCategoryId(category.id);
      setNewCategoryName("");
    } catch (error) {
      setCategoryError(
        error instanceof Error
          ? error.message
          : describeCatalogError(
              error,
              "We couldn't create that category. Please try again.",
            ),
      );
    } finally {
      setCategorySaving(false);
    }
  }

  async function handleAddTag() {
    if (tagSaving) return;
    const trimmed = newTagName.trim();
    if (!trimmed) {
      setTagError("Enter a tag name first.");
      return;
    }

    setTagSaving(true);
    setTagError("");
    try {
      const supabase = createSupabaseBrowserClient();
      const tag = await ensureTag(supabase, vendorId, storefrontId, trimmed);
      onTagCreated(tag);
      setSelectedTagIds((current) =>
        current.includes(tag.id) ? current : [...current, tag.id],
      );
      setNewTagName("");
    } catch (error) {
      setTagError(
        error instanceof Error
          ? error.message
          : describeCatalogError(
              error,
              "We couldn't create that tag. Please try again.",
            ),
      );
    } finally {
      setTagSaving(false);
    }
  }

  function toggleSelectedTag(tagId: string) {
    setSelectedTagIds((current) =>
      current.includes(tagId)
        ? current.filter((id) => id !== tagId)
        : [...current, tagId],
    );
  }

  function variantLabel(variant: FormVariant): string {
    const values = variant.optionValueKeys.map((selection) => {
      const option = options.find(
        (entry) => entry.key === selection.optionKey,
      );
      const value = option?.values.find(
        (entry) => entry.key === selection.valueKey,
      );
      return value?.value || "Value";
    });
    return values.join(" / ") || "Variation";
  }

  function validateForm(): {
    input: ProductSaveInput | null;
    fieldErrors: FormFieldErrors;
    variantErrors: Record<string, VariantFieldErrors>;
  } {
    const errors: FormFieldErrors = {};
    const nextVariantErrors: Record<string, VariantFieldErrors> = {};
    const trimmedName = name.trim();
    const trimmedSlug = slug.trim().toLowerCase();
    const isPublished = status === "published";

    if (!trimmedName) {
      errors.name = "Enter a product name.";
    } else if (trimmedName.length > 180) {
      errors.name = "Product name must be 180 characters or fewer.";
    }

    if (!trimmedSlug) {
      errors.slug = "Enter a product slug.";
    } else if (!isValidSlug(trimmedSlug)) {
      errors.slug =
        "Use lowercase letters, numbers, and hyphens only, without spaces.";
    }

    if (shortDescription.trim().length > 300) {
      errors.shortDescription = "Keep the short description under 300 characters.";
    }
    if (description.trim().length > 10000) {
      errors.description = "Keep the description under 10,000 characters.";
    }

    if (productType === "simple" || productType === "digital") {
      const parsed = parseVariantFieldStrings(
        defaultVariant,
        "Product",
        isPublished,
      );
      if (!parsed.parsed) {
        errors.defaultVariant = parsed.errors;
      }

      if (Object.keys(errors).length > 0 || !parsed.parsed) {
        return { input: null, fieldErrors: errors, variantErrors: nextVariantErrors };
      }

      return {
        input: {
          productId: mode === "edit" ? productId : undefined,
          vendorId,
          storefrontId,
          name: trimmedName,
          slug: trimmedSlug,
          productType,
          status,
          visibility,
          isFeatured,
          categoryId: categoryId || null,
          shortDescription: shortDescription.trim(),
          description: description.trim(),
          tagIds: selectedTagIds,
          defaultVariant: {
            ...parsed.parsed,
            isActive: true,
          },
        },
        fieldErrors: {},
        variantErrors: {},
      };
    }

    if (options.length === 0) {
      errors.options = "Add at least one option for a variable product.";
    }

    const seenAttributeIds = new Set<string>();
    const optionInputs: ProductOptionInput[] = [];

    for (const [index, option] of options.entries()) {
      const selectedValues = option.values.filter(
        (value) => value.selected && (value.id || value.value.trim()),
      );

      if (!option.attributeId && !option.name.trim()) {
        errors.options = `Enter a name for option ${index + 1}.`;
        break;
      }
      if (option.attributeId) {
        if (seenAttributeIds.has(option.attributeId)) {
          errors.options = "Each option must use a different attribute.";
          break;
        }
        seenAttributeIds.add(option.attributeId);
      }
      if (selectedValues.length === 0) {
        errors.options = `Select or add at least one value for ${option.name || `option ${index + 1}`}.`;
        break;
      }

      optionInputs.push({
        key: option.key,
        attributeId: option.attributeId,
        name: option.name.trim(),
        values: selectedValues.map((value) => ({
          key: value.key,
          id: value.id,
          value: value.value.trim(),
        })),
      });
    }

    if (!errors.options && variants.length === 0) {
      errors.options =
        "Select at least one value for every option to generate variations.";
    }

    const variantInputs: ProductVariantInput[] = [];
    for (const [index, variant] of variants.entries()) {
      const label = variantLabel(variant) || `Variation ${index + 1}`;
      const parsed = parseVariantFieldStrings(variant, label, isPublished);
      if (!parsed.parsed) {
        nextVariantErrors[variant.key] = parsed.errors;
        continue;
      }

      variantInputs.push({
        optionValues: variant.optionValueKeys,
        fields: parsed.parsed,
      });
    }

    if (Object.keys(nextVariantErrors).length > 0) {
      errors.variants = "Fix the highlighted variation fields before saving.";
    }

    if (
      status === "published" &&
      variants.length > 0 &&
      !variants.some((variant) => variant.isActive)
    ) {
      errors.variants = "At least one variation must be active before publishing.";
    }

    if (
      Object.keys(errors).length > 0 ||
      Object.keys(nextVariantErrors).length > 0
    ) {
      return { input: null, fieldErrors: errors, variantErrors: nextVariantErrors };
    }

    return {
      input: {
        productId: mode === "edit" ? productId : undefined,
        vendorId,
        storefrontId,
        name: trimmedName,
        slug: trimmedSlug,
        productType,
        status,
        visibility,
        isFeatured,
        categoryId: categoryId || null,
        shortDescription: shortDescription.trim(),
        description: description.trim(),
        tagIds: selectedTagIds,
        options: optionInputs,
        variants: variantInputs,
      },
      fieldErrors: {},
      variantErrors: {},
    };
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (saving) return;

    setFormError("");
    const validation = validateForm();
    setFieldErrors(validation.fieldErrors);
    setVariantErrors(validation.variantErrors);

    if (!validation.input) {
      setFormError("Please fix the highlighted fields before saving.");
      return;
    }

    setSaving(true);
    try {
      const supabase = createSupabaseBrowserClient();
      const result = await saveProduct(supabase, validation.input);
      onSaved(result.productId, mode);
    } catch (error) {
      setFormError(
        error instanceof Error
          ? error.message
          : describeCatalogError(
              error,
              "We couldn't save this product. Please try again.",
            ),
      );
    } finally {
      setSaving(false);
    }
  }

  const isPublished = status === "published";
  const availableAttributesForOption = (currentOption: FormOption) =>
    lookups.attributes.filter(
      (attribute) =>
        attribute.id === currentOption.attributeId ||
        !options.some(
          (option) =>
            option.key !== currentOption.key &&
            option.attributeId === attribute.id,
        ),
    );

  const footer = (
    <div className="flex flex-col-reverse gap-3 sm:flex-row sm:justify-end">
      <Button type="button" variant="outline" onClick={onClose} disabled={saving}>
        Cancel
      </Button>
      <Button
        type="submit"
        form="product-form"
        disabled={saving || loading || Boolean(loadError)}
      >
        {saving && <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />}
        {saving
          ? "Saving product..."
          : mode === "create"
            ? "Create product"
            : "Save changes"}
      </Button>
    </div>
  );

  return (
    <Modal
      title={mode === "create" ? "New product" : "Edit product"}
      description={
        mode === "create"
          ? "Add product details, pricing, and variations to this vendor's catalogue."
          : "Update product details, pricing, and variations."
      }
      onClose={onClose}
      size="xl"
      footer={footer}
    >
      {loading ? (
        <div className="flex items-center justify-center gap-2 py-16 text-sm text-muted">
          <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
          Loading product...
        </div>
      ) : loadError ? (
        <div className="py-10 text-center" role="alert">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-danger/10">
            <AlertCircle className="h-6 w-6 text-danger" aria-hidden="true" />
          </div>
          <p className="mt-4 text-base font-bold text-brand-950">
            We couldn't load this product
          </p>
          <p className="mx-auto mt-1 max-w-md text-sm leading-6 text-muted">
            {loadError}
          </p>
          <div className="mt-5 flex justify-center gap-3">
            <Button
              type="button"
              variant="outline"
              onClick={() => setLoadToken((value) => value + 1)}
            >
              <RefreshCw className="h-4 w-4" aria-hidden="true" />
              Try again
            </Button>
          </div>
        </div>
      ) : (
        <form id="product-form" onSubmit={handleSubmit} className="space-y-6" noValidate>
          {formError && (
            <div
              role="alert"
              className="flex items-start gap-3 rounded-xl border border-red-200 bg-red-50 px-4 py-3 text-sm text-red-800"
            >
              <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
              <p className="leading-6">{formError}</p>
            </div>
          )}

          <section aria-label="Product details" className="space-y-4">
            <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
              Product details
            </h3>

            <div className="grid gap-4 sm:grid-cols-2">
              <Input
                label="Product name"
                name="name"
                value={name}
                error={fieldErrors.name}
                maxLength={180}
                placeholder="e.g. Ankara print dress"
                onChange={(event) => {
                  const value = event.target.value;
                  setName(value);
                  if (mode === "create" && !slugTouched) {
                    setSlug(value.trim() ? slugifyCatalogName(value, "product") : "");
                  }
                }}
              />
              <Input
                label="Product slug"
                name="slug"
                value={slug}
                error={fieldErrors.slug}
                hint="Lowercase letters, numbers, and hyphens only."
                placeholder="ankara-print-dress"
                onChange={(event) => {
                  setSlug(event.target.value.toLowerCase());
                  setSlugTouched(true);
                }}
              />
            </div>

            <div className="grid gap-4 sm:grid-cols-3">
              <Select
                label="Product type"
                name="productType"
                value={productType}
                disabled={mode === "edit"}
                hint={
                  mode === "edit"
                    ? "Product type can't be changed after creation."
                    : undefined
                }
                onChange={(event) =>
                  setProductType(event.target.value as ProductType)
                }
              >
                <option value="simple">Simple product</option>
                <option value="variable">Variable product (options)</option>
                <option value="digital">Digital product</option>
              </Select>

              <Select
                label="Status"
                name="status"
                value={status}
                onChange={(event) =>
                  setStatus(event.target.value as ProductStatus)
                }
              >
                <option value="draft">Draft</option>
                <option value="published">Published</option>
                {mode === "edit" && <option value="archived">Archived</option>}
              </Select>

              <Select
                label="Visibility"
                name="visibility"
                value={visibility}
                onChange={(event) =>
                  setVisibility(event.target.value as "public" | "hidden")
                }
              >
                <option value="public">Public</option>
                <option value="hidden">Hidden</option>
              </Select>
            </div>

            <label className="flex items-center gap-2 text-sm font-medium text-brand-950">
              <input
                type="checkbox"
                checked={isFeatured}
                onChange={(event) => setIsFeatured(event.target.checked)}
                className="h-4 w-4 rounded border-border accent-accent-500"
              />
              Feature this product in the storefront
            </label>

            <Textarea
              label="Short description"
              name="shortDescription"
              rows={2}
              value={shortDescription}
              error={fieldErrors.shortDescription}
              maxLength={300}
              hint={`${shortDescription.length}/300 characters`}
              placeholder="A short summary shown on product listings."
              onChange={(event) => setShortDescription(event.target.value)}
            />

            <Textarea
              label="Description"
              name="description"
              rows={5}
              value={description}
              error={fieldErrors.description}
              maxLength={10000}
              placeholder="Describe the product, materials, sizing, or delivery details."
              onChange={(event) => setDescription(event.target.value)}
            />
          </section>

          <section aria-label="Organisation" className="space-y-4">
            <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
              Category and tags
            </h3>

            <div className="grid gap-4 sm:grid-cols-2">
              <div className="space-y-3">
                <Select
                  label="Category"
                  name="categoryId"
                  value={categoryId}
                  placeholder="No category"
                  onChange={(event) => setCategoryId(event.target.value)}
                >
                  {lookups.categories.map((category) => (
                    <option key={category.id} value={category.id}>
                      {category.name}
                      {category.isActive ? "" : " (inactive)"}
                    </option>
                  ))}
                </Select>

                <div className="flex items-start gap-2">
                  <div className="min-w-0 flex-1">
                    <Input
                      aria-label="New category name"
                      name="newCategoryName"
                      value={newCategoryName}
                      placeholder="Add a new category"
                      onChange={(event) => {
                        setNewCategoryName(event.target.value);
                        setCategoryError("");
                      }}
                    />
                  </div>
                  <Button
                    type="button"
                    variant="outline"
                    onClick={handleAddCategory}
                    disabled={categorySaving}
                    className="shrink-0 px-3 py-3"
                  >
                    {categorySaving ? (
                      <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                    ) : (
                      <Plus className="h-4 w-4" aria-hidden="true" />
                    )}
                    Add
                  </Button>
                </div>
                {categoryError && (
                  <p role="alert" className="text-xs font-medium text-danger">
                    {categoryError}
                  </p>
                )}
              </div>

              <div className="space-y-3">
                <div>
                  <p className="mb-2 text-sm font-semibold text-brand-950">Tags</p>
                  {lookups.tags.length === 0 ? (
                    <p className="text-xs text-muted">
                      No tags yet. Add one to group products.
                    </p>
                  ) : (
                    <div className="flex flex-wrap gap-2">
                      {lookups.tags.map((tag) => {
                        const selected = selectedTagIds.includes(tag.id);
                        return (
                          <button
                            key={tag.id}
                            type="button"
                            aria-pressed={selected}
                            onClick={() => toggleSelectedTag(tag.id)}
                            className={`
                              rounded-full border px-3 py-1.5 text-xs font-semibold transition-colors
                              ${
                                selected
                                  ? "border-accent-500 bg-amber-50 text-accent-600"
                                  : "border-border bg-white text-muted hover:border-accent-500/50 hover:text-brand-950"
                              }
                            `}
                          >
                            #{tag.name}
                          </button>
                        );
                      })}
                    </div>
                  )}
                </div>

                <div className="flex items-start gap-2">
                  <div className="min-w-0 flex-1">
                    <Input
                      aria-label="New tag name"
                      name="newTagName"
                      value={newTagName}
                      placeholder="Add a new tag"
                      onChange={(event) => {
                        setNewTagName(event.target.value);
                        setTagError("");
                      }}
                    />
                  </div>
                  <Button
                    type="button"
                    variant="outline"
                    onClick={handleAddTag}
                    disabled={tagSaving}
                    className="shrink-0 px-3 py-3"
                  >
                    {tagSaving ? (
                      <Loader2 className="h-4 w-4 animate-spin" aria-hidden="true" />
                    ) : (
                      <Plus className="h-4 w-4" aria-hidden="true" />
                    )}
                    Add
                  </Button>
                </div>
                {tagError && (
                  <p role="alert" className="text-xs font-medium text-danger">
                    {tagError}
                  </p>
                )}
              </div>
            </div>
          </section>

          {productType === "simple" || productType === "digital" ? (
            <section aria-label="Pricing and shipping" className="space-y-4">
              <div className="flex flex-wrap items-center gap-2">
                <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
                  Pricing and SKU
                </h3>
                {isPublished && <Badge variant="warning">Published</Badge>}
              </div>
              <Card padding="md">
                <VariantFieldsEditor
                  fields={defaultVariant}
                  errors={fieldErrors.defaultVariant}
                  isPublished={isPublished}
                  showActive={false}
                  onChange={(patch) => {
                    setDefaultVariant((current) => ({ ...current, ...patch }));
                    setFieldErrors((previous) => ({
                      ...previous,
                      defaultVariant: undefined,
                    }));
                  }}
                />
              </Card>
              <p className="text-xs leading-5 text-muted">
                The regular price is required. A sale price is optional and must
                be lower than the regular price. SKU is required before
                publishing.
              </p>
            </section>
          ) : (
            <section aria-label="Options and variations" className="space-y-4">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <div>
                  <h3 className="text-sm font-bold uppercase tracking-wider text-muted">
                    Options and variations
                  </h3>
                  <p className="mt-1 text-xs leading-5 text-muted">
                    Add options such as Size or Colour, then select the values
                    customers can choose. Variations are generated from every
                    combination.
                  </p>
                </div>
                <Button type="button" variant="outline" onClick={addOption}>
                  <Plus className="h-4 w-4" aria-hidden="true" />
                  Add option
                </Button>
              </div>

              {isPublished && mode === "edit" && (
                <div className="rounded-xl border border-amber-200 bg-amber-50 px-4 py-3 text-sm leading-6 text-amber-900">
                  This product is published. Set its status to Draft before
                  changing options or variation combinations.
                </div>
              )}

              {fieldErrors.options && (
                <p role="alert" className="text-sm font-medium text-danger">
                  {fieldErrors.options}
                </p>
              )}

              {options.length === 0 ? (
                <Card padding="md" className="text-center">
                  <p className="text-sm font-semibold text-brand-950">
                    No options added yet
                  </p>
                  <p className="mt-1 text-sm text-muted">
                    Add an option to create variations with their own price and
                    SKU.
                  </p>
                  <div className="mt-4 flex justify-center">
                    <Button type="button" onClick={addOption}>
                      <Plus className="h-4 w-4" aria-hidden="true" />
                      Add first option
                    </Button>
                  </div>
                </Card>
              ) : (
                <div className="space-y-4">
                  {options.map((option, optionIndex) => (
                    <Card key={option.key} padding="md" className="space-y-4">
                      <div className="flex flex-wrap items-start gap-3">
                        <div className="min-w-0 flex-1">
                          <Select
                            label={`Option ${optionIndex + 1}`}
                            name={`option-${option.key}`}
                            value={option.attributeId ?? "__new__"}
                            onChange={(event) =>
                              handleSelectAttribute(option.key, event.target.value)
                            }
                          >
                            {availableAttributesForOption(option).map((attribute) => (
                              <option key={attribute.id} value={attribute.id}>
                                {attribute.name}
                              </option>
                            ))}
                            <option value="__new__">Create new option</option>
                          </Select>
                        </div>
                        <button
                          type="button"
                          onClick={() => removeOption(option.key)}
                          aria-label={`Remove option ${optionIndex + 1}`}
                          className="mt-7 rounded-lg border border-border bg-white p-3 text-muted transition-colors hover:border-danger/40 hover:text-danger focus:outline-none focus:ring-2 focus:ring-accent-500/30"
                        >
                          <Trash2 className="h-4 w-4" aria-hidden="true" />
                        </button>
                      </div>

                      {!option.attributeId && (
                        <Input
                          label="Option name"
                          name={`option-name-${option.key}`}
                          value={option.name}
                          placeholder="e.g. Size, Colour, Material"
                          onChange={(event) => {
                            const value = event.target.value;
                            updateOption(option.key, (current) => ({
                              ...current,
                              name: value,
                            }));
                          }}
                        />
                      )}

                      <div className="space-y-2">
                        <p className="text-sm font-semibold text-brand-950">
                          Values for {option.name || `option ${optionIndex + 1}`}
                        </p>

                        {option.values.length > 0 && (
                          <div className="flex flex-wrap gap-2">
                            {option.values.map((value) => (
                              <span
                                key={value.key}
                                className={`
                                  inline-flex items-center gap-1 rounded-full border text-xs font-semibold
                                  ${
                                    value.selected
                                      ? "border-accent-500 bg-amber-50 text-accent-600"
                                      : "border-border bg-white text-muted"
                                  }
                                `}
                              >
                                <button
                                  type="button"
                                  aria-pressed={value.selected}
                                  onClick={() =>
                                    toggleOptionValue(option.key, value.key)
                                  }
                                  className="py-1.5 pl-3 pr-1"
                                >
                                  {value.value || "New value"}
                                </button>
                                {value.id === null && (
                                  <button
                                    type="button"
                                    aria-label={`Remove ${value.value || "new value"}`}
                                    onClick={() =>
                                      removeNewOptionValue(option.key, value.key)
                                    }
                                    className="py-1.5 pr-2.5 text-current hover:text-danger"
                                  >
                                    ×
                                  </button>
                                )}
                              </span>
                            ))}
                          </div>
                        )}

                        <div className="flex items-start gap-2">
                          <div className="min-w-0 flex-1">
                            <Input
                              aria-label={`Add a value for ${option.name || `option ${optionIndex + 1}`}`}
                              name={`option-value-${option.key}`}
                              value={optionValueInputs[option.key] ?? ""}
                              placeholder="Add a value"
                              onChange={(event) =>
                                setOptionValueInputs((previous) => ({
                                  ...previous,
                                  [option.key]: event.target.value,
                                }))
                              }
                              onKeyDown={(event) => {
                                if (event.key === "Enter") {
                                  event.preventDefault();
                                  addNewOptionValue(option.key);
                                }
                              }}
                            />
                          </div>
                          <Button
                            type="button"
                            variant="outline"
                            onClick={() => addNewOptionValue(option.key)}
                            className="shrink-0 px-3 py-3"
                          >
                            <Plus className="h-4 w-4" aria-hidden="true" />
                            Add value
                          </Button>
                        </div>
                        <p className="text-xs text-muted">
                          Click values to select or deselect them. New values
                          start selected.
                        </p>
                      </div>
                    </Card>
                  ))}
                </div>
              )}

              {fieldErrors.variants && (
                <p role="alert" className="text-sm font-medium text-danger">
                  {fieldErrors.variants}
                </p>
              )}

              {variants.length > 0 && (
                <div className="space-y-4">
                  <div className="flex flex-wrap items-center gap-2">
                    <h4 className="text-sm font-bold text-brand-950">
                      Variations ({variants.length})
                    </h4>
                    <Badge variant={isPublished ? "success" : "neutral"}>
                      {isPublished ? "Published pricing rules" : "Draft pricing rules"}
                    </Badge>
                  </div>

                  <div className="space-y-4">
                    {variants.map((variant) => (
                      <Card key={variant.key} padding="md" className="space-y-4">
                        <div className="flex flex-wrap items-center justify-between gap-2">
                          <h5 className="text-sm font-extrabold text-brand-950">
                            {variantLabel(variant)}
                          </h5>
                          <Badge variant={variant.isActive ? "success" : "neutral"}>
                            {variant.isActive ? "Active" : "Inactive"}
                          </Badge>
                        </div>
                        <VariantFieldsEditor
                          fields={variant}
                          errors={variantErrors[variant.key]}
                          isPublished={isPublished}
                          showActive
                          onChange={(patch) =>
                            updateVariantFields(variant.key, patch)
                          }
                        />
                      </Card>
                    ))}
                  </div>
                </div>
              )}
            </section>
          )}

          <section aria-label="Product images">
            <div className="flex items-start gap-3 rounded-xl border border-dashed border-border bg-background px-4 py-4">
              <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-brand-950/5">
                <ImageOff className="h-5 w-5 text-brand-950" aria-hidden="true" />
              </div>
              <div>
                <h3 className="text-sm font-bold text-brand-950">
                  Image uploads are not connected yet
                </h3>
                <p className="mt-1 text-sm leading-6 text-muted">
                  Product images require Cloudflare R2 storage and signed upload
                  endpoints. This form does not upload or attach images yet, and
                  the catalogue does not show placeholder product photos.
                </p>
              </div>
            </div>
          </section>
        </form>
      )}
    </Modal>
  );
}
