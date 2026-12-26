
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Loader2 } from "lucide-react";
import Button from "./ui/Button";
import Input from "./ui/Input";
import Select from "./ui/Select";
import Card from "./ui/Card";
import { createSupabaseBrowserClient } from "../lib/supabase/client";
import { normalizeNigerianPhone } from "../lib/phone";

type Step = 1 | 2 | 3;

type FieldName =
  | "businessName"
  | "category"
  | "phone"
  | "storefrontName"
  | "slug";

type FieldErrors = Partial<Record<FieldName, string>>;

type SlugAvailability =
  | "idle"
  | "checking"
  | "available"
  | "unavailable"
  | "error";

type CreatedVendorAccount = {
  vendor_id: string;
  storefront_id: string;
  slug: string;
  status: string;
};

type MappedCreateError = {
  message: string;
  field?: FieldName;
  step?: Step;
  slugUnavailable?: boolean;
};

const STEPS: { step: Step; label: string; heading: string; subtext: string }[] =
  [
    {
      step: 1,
      label: "Business details",
      heading: "Business details",
      subtext: "Tell us the basics about your business.",
    },
    {
      step: 2,
      label: "Storefront",
      heading: "Your storefront",
      subtext: "Choose the name and address customers will see.",
    },
    {
      step: 3,
      label: "Review",
      heading: "Review your details",
      subtext: "Check everything before creating your account.",
    },
  ];

const CATEGORIES = [
  "Fashion & Clothing",
  "Food & Groceries",
  "Beauty & Personal Care",
  "Electronics & Accessories",
  "Home & Living",
  "Health & Pharmacy",
  "Arts & Handmade",
  "Services",
  "Other",
];

const RESERVED_SLUGS = new Set([
  "admin",
  "api",
  "app",
  "dashboard",
  "login",
  "signup",
  "store",
  "products",
  "orders",
  "checkout",
  "support",
  "docs",
  "terms",
  "privacy",
  "www",
  "assets",
]);

const ACTIVE_VENDOR_KEY = "zuta_active_vendor";
const LEGACY_DRAFT_KEY = "zuta_onboarding_draft";
const LEGACY_TEMP_FLOW_KEY = "zuta_onboarding_temp_flow";

const SLUG_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

function slugify(value: string): string {
  return value
    .toLowerCase()
    .trim()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 48);
}

function isLocallyValidSlug(value: string): boolean {
  return (
    value.length >= 3 &&
    value.length <= 48 &&
    SLUG_PATTERN.test(value) &&
    !RESERVED_SLUGS.has(value)
  );
}

function mapCreateVendorError(
  message: string,
  code?: string,
): MappedCreateError {
  const normalized = message.toLowerCase();

  if (message === "Business name must be 2 to 100 characters") {
    return {
      field: "businessName",
      step: 1,
      message: "Business name must be 2 to 100 characters.",
    };
  }

  if (message === "Choose a valid business category") {
    return {
      field: "category",
      step: 1,
      message: "Choose a valid business category.",
    };
  }

  if (message === "Enter a valid Nigerian phone number") {
    return {
      field: "phone",
      step: 1,
      message: "Enter a valid Nigerian phone number (e.g. 08012345678).",
    };
  }

  if (message === "Storefront name must be 2 to 80 characters") {
    return {
      field: "storefrontName",
      step: 2,
      message: "Storefront name must be 2 to 80 characters.",
    };
  }

  if (message === "Storefront address must be 3 to 48 characters") {
    return {
      field: "slug",
      step: 2,
      message: "Storefront address must be 3 to 48 characters.",
    };
  }

  if (message === "Use lowercase letters, numbers, and hyphens only") {
    return {
      field: "slug",
      step: 2,
      message:
        "Use lowercase letters, numbers, and hyphens only (e.g. ada-store).",
    };
  }

  if (message === "This address is reserved") {
    return {
      field: "slug",
      step: 2,
      message: "This address is reserved. Please choose another.",
      slugUnavailable: true,
    };
  }

  if (message === "This address is already taken") {
    return {
      field: "slug",
      step: 2,
      message: "This address is already taken. Please choose another.",
      slugUnavailable: true,
    };
  }

  if (message === "Authentication required") {
    return {
      message: "Your session has expired. Please sign in again.",
    };
  }

  if (
    code === "42501" ||
    message === "You do not have permission to manage this storefront"
  ) {
    return {
      message: "You do not have permission to create this vendor account.",
    };
  }

  if (normalized.includes("network") || normalized.includes("fetch")) {
    return {
      message: "Network error. Check your connection and try again.",
    };
  }

  return {
    message: "We couldn't create your vendor account. Please try again.",
  };
}

function ReviewRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-start justify-between gap-4 py-3">
      <dt className="text-sm font-medium text-muted">{label}</dt>
      <dd className="break-words text-right text-sm font-semibold text-brand-950">
        {value}
      </dd>
    </div>
  );
}

export default function OnboardingForm() {
  const [ready, setReady] = useState(false);
  const [step, setStep] = useState<Step>(1);
  const [businessName, setBusinessName] = useState("");
  const [category, setCategory] = useState("");
  const [phone, setPhone] = useState("");
  const [storefrontName, setStorefrontName] = useState("");
  const [slug, setSlug] = useState("");
  const [slugEdited, setSlugEdited] = useState(false);
  const [slugAvailability, setSlugAvailability] =
    useState<SlugAvailability>("idle");
  const [loading, setLoading] = useState(false);
  const [formError, setFormError] = useState("");
  const [fieldErrors, setFieldErrors] = useState<FieldErrors>({});

  const headingRef = useRef<HTMLHeadingElement>(null);
  const businessNameRef = useRef<HTMLInputElement>(null);
  const categoryRef = useRef<HTMLSelectElement>(null);
  const phoneRef = useRef<HTMLInputElement>(null);
  const storefrontNameRef = useRef<HTMLInputElement>(null);
  const slugRef = useRef<HTMLInputElement>(null);
  const slugRequestRef = useRef(0);
  const submittingRef = useRef(false);

  useEffect(() => {
    let cancelled = false;

    try {
      window.localStorage.removeItem(LEGACY_DRAFT_KEY);
      window.localStorage.removeItem(LEGACY_TEMP_FLOW_KEY);
    } catch {}

    async function guard() {
      try {
        const supabase = createSupabaseBrowserClient();
        const { data, error } = await supabase.auth.getSession();

        if (cancelled) return;

        if (error || !data.session) {
          window.location.replace("/login");
          return;
        }

        const { data: accessibleVendors, error: vendorError } = await supabase
          .from("vendors")
          .select("id")
          .limit(1);

        if (cancelled) return;
        if (vendorError) {
          setFormError("We couldn't check your Vendor access. Please refresh and try again.");
          setReady(true);
          return;
        }
        if (accessibleVendors?.length) {
          window.location.replace("/dashboard");
          return;
        }

        setReady(true);
      } catch {
        if (!cancelled) {
          setFormError(
            "We couldn't verify your session. Please refresh or sign in again.",
          );
          setReady(true);
        }
      }
    }

    guard();

    return () => {
      cancelled = true;
    };
  }, []);

  async function requestSlugAvailability(
    candidate: string,
    requestId: number,
  ): Promise<boolean | null> {
    try {
      const supabase = createSupabaseBrowserClient();
      const { data, error } = await supabase.rpc("is_slug_available", {
        p_slug: candidate,
      });

      if (requestId !== slugRequestRef.current) return null;

      if (error) {
        setSlugAvailability("error");
        return null;
      }

      if (data === true) {
        setSlugAvailability("available");
        clearFieldError("slug");
        return true;
      }

      setSlugAvailability("unavailable");
      setFieldErrors((prev) => ({
        ...prev,
        slug: "This address is already taken. Please choose another.",
      }));
      return false;
    } catch {
      if (requestId !== slugRequestRef.current) return null;
      setSlugAvailability("error");
      return null;
    }
  }

  useEffect(() => {
    if (!ready || step !== 2) return;

    const candidate = slug.trim();
    const requestId = ++slugRequestRef.current;

    if (!isLocallyValidSlug(candidate)) {
      setSlugAvailability("idle");
      return;
    }

    setSlugAvailability("checking");
    const timer = window.setTimeout(() => {
      void requestSlugAvailability(candidate, requestId);
    }, 400);

    return () => {
      window.clearTimeout(timer);
      if (slugRequestRef.current === requestId) {
        slugRequestRef.current += 1;
      }
    };
  }, [ready, step, slug]);

  function clearFieldError(field: FieldName) {
    setFieldErrors((prev) => {
      if (!prev[field]) return prev;

      const next: FieldErrors = { ...prev };
      next[field] = undefined;
      return next;
    });
  }

  function validateStep(current: Step): FieldErrors {
    const errors: FieldErrors = {};

    if (current === 1) {
      const trimmedName = businessName.trim();

      if (!trimmedName) {
        errors.businessName = "Enter your business name.";
      } else if (trimmedName.length < 2) {
        errors.businessName = "Business name is too short.";
      }

      if (!category) {
        errors.category = "Choose a business category.";
      }

      if (!phone.trim()) {
        errors.phone = "Enter your phone number.";
      } else if (!normalizeNigerianPhone(phone)) {
        errors.phone =
          "Enter a valid Nigerian phone number (e.g. 08012345678).";
      }
    }

    if (current === 2) {
      const trimmedName = storefrontName.trim();
      const trimmedSlug = slug.trim();

      if (!trimmedName) {
        errors.storefrontName = "Enter a storefront name.";
      } else if (trimmedName.length < 2) {
        errors.storefrontName = "Storefront name is too short.";
      }

      if (!trimmedSlug) {
        errors.slug = "Enter a storefront address.";
      } else if (trimmedSlug.length < 3) {
        errors.slug = "Use at least 3 characters.";
      } else if (trimmedSlug.length > 48) {
        errors.slug = "Use 48 characters or fewer.";
      } else if (!SLUG_PATTERN.test(trimmedSlug)) {
        errors.slug =
          "Use lowercase letters, numbers, and hyphens only (e.g. ada-store).";
      } else if (RESERVED_SLUGS.has(trimmedSlug)) {
        errors.slug = "This address is reserved. Please choose another.";
      } else if (slugAvailability === "unavailable") {
        errors.slug = "This address is already taken. Please choose another.";
      }
    }

    return errors;
  }

  function focusFirstInvalid(errors: FieldErrors) {
    if (errors.businessName) {
      businessNameRef.current?.focus();
    } else if (errors.category) {
      categoryRef.current?.focus();
    } else if (errors.phone) {
      phoneRef.current?.focus();
    } else if (errors.storefrontName) {
      storefrontNameRef.current?.focus();
    } else if (errors.slug) {
      slugRef.current?.focus();
    }
  }

  function applyCreateError(mapped: MappedCreateError) {
    if (!mapped.field) {
      setFormError(mapped.message);
      return;
    }

    setFieldErrors({ [mapped.field]: mapped.message });
    setFormError("");

    if (mapped.field === "slug") {
      setSlugAvailability(mapped.slugUnavailable ? "unavailable" : "idle");
    }

    if (mapped.step) {
      setStep(mapped.step);
      headingRef.current?.focus();
    }
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();

    if (loading || submittingRef.current) return;

    const errors = validateStep(step);
    setFieldErrors(errors);
    setFormError("");

    if (Object.values(errors).some(Boolean)) {
      focusFirstInvalid(errors);
      return;
    }

    if (step === 2 && slugAvailability !== "available") {
      const candidate = slug.trim();
      const requestId = ++slugRequestRef.current;
      setSlugAvailability("checking");
      const available = await requestSlugAvailability(candidate, requestId);

      if (available === false) {
        slugRef.current?.focus();
        return;
      }

      if (available !== true) {
        setFormError(
          "We couldn't check whether this address is available. Please try again.",
        );
        return;
      }
    }

    if (step < 3) {
      setStep((step + 1) as Step);
      headingRef.current?.focus();
      return;
    }

    submittingRef.current = true;
    setLoading(true);
    let redirecting = false;

    try {
      const supabase = createSupabaseBrowserClient();
      const { data: sessionData, error: sessionError } =
        await supabase.auth.getSession();

      if (sessionError || !sessionData.session) {
        setFormError("You need to sign in to create your vendor account.");
        redirecting = true;
        window.location.replace("/login");
        return;
      }

      const normalizedPhone = normalizeNigerianPhone(phone);

      if (!normalizedPhone) {
        setFieldErrors({
          phone: "Enter a valid Nigerian phone number (e.g. 08012345678).",
        });
        setStep(1);
        return;
      }

      const { data, error } = await supabase.rpc("create_vendor_account", {
        p_business_name: businessName.trim(),
        p_category: category,
        p_phone: normalizedPhone,
        p_display_name: storefrontName.trim(),
        p_slug: slug.trim(),
      });

      if (error) {
        if (error.message.toLowerCase().includes("already owns a vendor")) {
          redirecting = true;
          window.location.replace("/dashboard");
          return;
        }
        applyCreateError(mapCreateVendorError(error.message, error.code));
        return;
      }

      const created = data as Partial<CreatedVendorAccount> | null;

      if (
        !created ||
        typeof created.vendor_id !== "string" ||
        typeof created.storefront_id !== "string" ||
        typeof created.slug !== "string"
      ) {
        setFormError(
          "Your account was created, but we couldn't read the response. Please sign in and check your dashboard.",
        );
        return;
      }

      try {
        window.localStorage.setItem(
          ACTIVE_VENDOR_KEY,
          JSON.stringify({
            vendor_id: created.vendor_id,
            storefront_id: created.storefront_id,
            slug: created.slug,
            status:
              typeof created.status === "string" ? created.status : "active",
          }),
        );
        window.localStorage.removeItem(LEGACY_DRAFT_KEY);
        window.localStorage.removeItem(LEGACY_TEMP_FLOW_KEY);
      } catch {}

      redirecting = true;
      window.location.assign("/dashboard");
    } catch {
      setFormError(
        "We couldn't connect to the server. Check your connection and try again.",
      );
    } finally {
      if (!redirecting) {
        submittingRef.current = false;
        setLoading(false);
      }
    }
  }

  function goBack() {
    if (step === 1 || loading) return;

    setFieldErrors({});
    setFormError("");
    setStep((step - 1) as Step);
    headingRef.current?.focus();
  }

  if (!ready) {
    return (
      <Card padding="lg">
        <div className="flex items-center justify-center gap-2 py-8 text-sm text-muted">
          <Loader2
            className="h-4 w-4 animate-spin"
            aria-hidden="true"
          />
          Loading...
        </div>
      </Card>
    );
  }

  const current = STEPS[step - 1];
  const slugStatusMessage =
    slugAvailability === "checking"
      ? "Checking availability..."
      : slugAvailability === "available"
        ? "This address is available."
        : slugAvailability === "error"
          ? "We couldn't check availability right now. Try again when you continue."
          : "";
  const slugChecking = step === 2 && slugAvailability === "checking";

  return (
    <Card padding="lg">
      <form onSubmit={handleSubmit} noValidate className="space-y-5">
        <div className="space-y-2">
          <div className="flex items-center justify-between text-xs font-semibold text-muted">
            <span>
              Step {step} of {STEPS.length}
            </span>
            <span>{current.label}</span>
          </div>

          <div
            role="progressbar"
            aria-valuemin={1}
            aria-valuemax={STEPS.length}
            aria-valuenow={step}
            aria-label="Onboarding progress"
            className="flex gap-2"
          >
            {STEPS.map((entry) => (
              <span
                key={entry.step}
                className={`h-1.5 flex-1 rounded-full ${
                  entry.step < step
                    ? "bg-brand-950"
                    : entry.step === step
                      ? "bg-accent-500"
                      : "bg-border"
                }`}
              />
            ))}
          </div>
        </div>

        <div className="space-y-1">
          <h2
            ref={headingRef}
            tabIndex={-1}
            className="text-lg font-bold text-brand-950 outline-none"
          >
            {current.heading}
          </h2>
          <p className="text-sm text-muted">{current.subtext}</p>
        </div>

        {formError && (
          <div
            role="alert"
            className="rounded-lg border border-danger/30 bg-danger/10 px-4 py-3 text-sm font-medium text-danger"
          >
            {formError}
          </div>
        )}

        {step === 1 && (
          <>
            <Input
              ref={businessNameRef}
              label="Business name"
              name="businessName"
              type="text"
              autoComplete="organization"
              maxLength={100}
              placeholder="e.g. Adaeze Fabrics"
              value={businessName}
              onChange={(event) => {
                setBusinessName(event.target.value);
                clearFieldError("businessName");
              }}
              error={fieldErrors.businessName}
              disabled={loading}
            />

            <Select
              ref={categoryRef}
              label="Business category"
              name="category"
              placeholder="Choose a category"
              value={category}
              onChange={(event) => {
                setCategory(event.target.value);
                clearFieldError("category");
              }}
              error={fieldErrors.category}
              disabled={loading}
            >
              {CATEGORIES.map((option) => (
                <option key={option} value={option}>
                  {option}
                </option>
              ))}
            </Select>

            <Input
              ref={phoneRef}
              label="Phone number"
              name="phone"
              type="tel"
              autoComplete="tel"
              inputMode="tel"
              maxLength={16}
              placeholder="08012345678"
              value={phone}
              onChange={(event) => {
                setPhone(event.target.value);
                clearFieldError("phone");
              }}
              error={fieldErrors.phone}
              disabled={loading}
            />
          </>
        )}

        {step === 2 && (
          <>
            <Input
              ref={storefrontNameRef}
              label="Storefront name"
              name="storefrontName"
              type="text"
              maxLength={80}
              placeholder="e.g. Adaeze Fabrics Store"
              value={storefrontName}
              onChange={(event) => {
                const value = event.target.value;
                setStorefrontName(value);
                clearFieldError("storefrontName");

                if (!slugEdited) {
                  setSlug(slugify(value));
                  clearFieldError("slug");
                }
              }}
              error={fieldErrors.storefrontName}
              disabled={loading}
            />

            <div className="space-y-2">
              <Input
                ref={slugRef}
                label="Storefront address"
                name="slug"
                type="text"
                maxLength={48}
                placeholder="adaeze-fabrics-store"
                value={slug}
                onChange={(event) => {
                  const value = event.target.value.toLowerCase();
                  slugRequestRef.current += 1;
                  setSlug(value);
                  setSlugEdited(value.trim() !== "");
                  setSlugAvailability("idle");
                  clearFieldError("slug");
                }}
                error={fieldErrors.slug}
                hint="Lowercase letters, numbers, and hyphens."
                disabled={loading}
              />

              {!fieldErrors.slug && slugStatusMessage && (
                <p
                  role="status"
                  aria-live="polite"
                  className={`flex items-center gap-1.5 text-xs font-medium ${
                    slugAvailability === "available"
                      ? "text-success"
                      : slugAvailability === "error"
                        ? "text-warning"
                        : "text-muted"
                  }`}
                >
                  {slugChecking && (
                    <Loader2
                      className="h-3.5 w-3.5 animate-spin"
                      aria-hidden="true"
                    />
                  )}
                  {slugStatusMessage}
                </p>
              )}
            </div>
          </>
        )}

        {step === 3 && (
          <div className="space-y-4">
            <dl className="divide-y divide-border rounded-lg border border-border bg-background px-4">
              <ReviewRow label="Business name" value={businessName} />
              <ReviewRow label="Category" value={category} />
              <ReviewRow label="Phone number" value={phone} />
              <ReviewRow label="Storefront name" value={storefrontName} />
              <ReviewRow label="Storefront address" value={slug} />
            </dl>

            <div className="rounded-lg border border-border bg-background px-4 py-3 text-sm leading-6 text-muted">
              We'll create your vendor account and a private draft storefront.
              You can publish your storefront later.
            </div>
          </div>
        )}

        <div className="flex items-center gap-3">
          {step > 1 && (
            <Button
              type="button"
              variant="outline"
              onClick={goBack}
              disabled={loading}
            >
              Back
            </Button>
          )}

          <Button type="submit" fullWidth disabled={loading || slugChecking}>
            {loading ? (
              <>
                <Loader2 className="h-4 w-4 animate-spin" />
                Creating account...
              </>
            ) : slugChecking ? (
              <>
                <Loader2 className="h-4 w-4 animate-spin" />
                Checking address...
              </>
            ) : step < 3 ? (
              "Continue"
            ) : (
              "Create my account"
            )}
          </Button>
        </div>
      </form>
    </Card>
  );
}
