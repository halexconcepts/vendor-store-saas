
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Eye, EyeOff, Loader2, Mail } from "lucide-react";
import Button from "./ui/Button";
import Input from "./ui/Input";
import Card from "./ui/Card";
import { createSupabaseBrowserClient } from "../lib/supabase/client";
import { normalizeNigerianPhone } from "../lib/phone";

type FieldName =
  | "fullName"
  | "email"
  | "phone"
  | "password"
  | "confirmPassword";

type FieldErrors = Partial<Record<FieldName, string>>;

function friendlySignUpError(message: string): string {
  const normalized = message.toLowerCase();

  if (
    normalized.includes("already registered") ||
    normalized.includes("already been registered") ||
    normalized.includes("user already exists")
  ) {
    return "An account with this email already exists. Try signing in instead.";
  }

  if (
    normalized.includes("password") &&
    (normalized.includes("least") ||
      normalized.includes("weak") ||
      normalized.includes("short"))
  ) {
    return "Password is too weak. Use at least 8 characters.";
  }

  if (
    normalized.includes("rate limit") ||
    normalized.includes("too many") ||
    normalized.includes("overload")
  ) {
    return "Too many attempts. Please wait a moment and try again.";
  }

  if (normalized.includes("network") || normalized.includes("fetch")) {
    return "Network error. Check your connection and try again.";
  }

  if (normalized.includes("email") && normalized.includes("invalid")) {
    return "Enter a valid email address.";
  }

  return "We couldn't create your account. Please try again.";
}

export default function RegisterForm() {
  const [fullName, setFullName] = useState("");
  const [email, setEmail] = useState("");
  const [phone, setPhone] = useState("");
  const [password, setPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [showConfirmPassword, setShowConfirmPassword] = useState(false);
  const [loading, setLoading] = useState(false);
  const [formError, setFormError] = useState("");
  const [fieldErrors, setFieldErrors] = useState<FieldErrors>({});
  const [createdEmail, setCreatedEmail] = useState<string | null>(null);

  const fullNameRef = useRef<HTMLInputElement>(null);
  const emailRef = useRef<HTMLInputElement>(null);
  const phoneRef = useRef<HTMLInputElement>(null);
  const passwordRef = useRef<HTMLInputElement>(null);
  const confirmPasswordRef = useRef<HTMLInputElement>(null);

  function clearFieldError(field: FieldName) {
    setFieldErrors((prev) => {
      if (!prev[field]) return prev;

      const next: FieldErrors = { ...prev };
      next[field] = undefined;
      return next;
    });
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();

    if (loading) return;

    const nextErrors: FieldErrors = {};
    const trimmedName = fullName.trim();
    const trimmedEmail = email.trim();
    const normalizedPhone = normalizeNigerianPhone(phone);

    if (!trimmedName) {
      nextErrors.fullName = "Enter your full name.";
    } else if (trimmedName.length < 2) {
      nextErrors.fullName = "Full name is too short.";
    }

    if (!trimmedEmail) {
      nextErrors.email = "Enter your email address.";
    } else if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(trimmedEmail)) {
      nextErrors.email = "Enter a valid email address.";
    }

    if (!phone.trim()) {
      nextErrors.phone = "Enter your phone number.";
    } else if (!normalizedPhone) {
      nextErrors.phone =
        "Enter a valid Nigerian phone number (e.g. 08012345678).";
    }

    if (!password) {
      nextErrors.password = "Enter a password.";
    } else if (password.length < 8) {
      nextErrors.password = "Use at least 8 characters.";
    }

    if (!confirmPassword) {
      nextErrors.confirmPassword = "Confirm your password.";
    } else if (confirmPassword !== password) {
      nextErrors.confirmPassword = "Passwords do not match.";
    }

    setFieldErrors(nextErrors);
    setFormError("");

    if (Object.values(nextErrors).some(Boolean)) {
      if (nextErrors.fullName) {
        fullNameRef.current?.focus();
      } else if (nextErrors.email) {
        emailRef.current?.focus();
      } else if (nextErrors.phone) {
        phoneRef.current?.focus();
      } else if (nextErrors.password) {
        passwordRef.current?.focus();
      } else if (nextErrors.confirmPassword) {
        confirmPasswordRef.current?.focus();
      }

      return;
    }

    setLoading(true);

    try {
      const supabase = createSupabaseBrowserClient();
      const { data, error } = await supabase.auth.signUp({
        email: trimmedEmail,
        password,
        options: {
          data: {
            full_name: trimmedName,
            phone: normalizedPhone,
          },
          emailRedirectTo: `${window.location.origin}/login`,
        },
      });

      if (error) {
        setFormError(friendlySignUpError(error.message));
        return;
      }

      if (data.session) {
        try {
          await supabase
            .from("profiles")
            .update({ phone: normalizedPhone })
            .eq("id", data.user?.id ?? data.session.user.id);
        } catch {
          // Best effort: full_name is set by the signup trigger.
        }

        window.location.assign("/onboarding");
        return;
      }

      setCreatedEmail(trimmedEmail);
    } catch {
      setFormError("Something went wrong. Please try again.");
    } finally {
      setLoading(false);
    }
  }

  if (createdEmail) {
    return (
      <Card padding="lg">
        <div className="space-y-4 text-center">
          <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-full bg-success/10">
            <Mail className="h-6 w-6 text-success" aria-hidden="true" />
          </div>

          <div className="space-y-1">
            <h2 className="text-lg font-bold text-brand-950">
              Check your email
            </h2>
            <p className="text-sm leading-6 text-muted">
              We sent a confirmation link to{" "}
              <span className="font-semibold text-brand-950">
                {createdEmail}
              </span>
              . Confirm your address, then sign in to your account.
            </p>
          </div>

          <Button
            fullWidth
            onClick={() => window.location.assign("/login")}
          >
            Go to sign in
          </Button>
        </div>
      </Card>
    );
  }

  return (
    <Card padding="lg">
      <form onSubmit={handleSubmit} noValidate className="space-y-4">
        {formError && (
          <div
            role="alert"
            className="rounded-lg border border-danger/30 bg-danger/10 px-4 py-3 text-sm font-medium text-danger"
          >
            {formError}
          </div>
        )}

        <Input
          ref={fullNameRef}
          label="Full name"
          name="fullName"
          type="text"
          autoComplete="name"
          placeholder="e.g. Adaeze Okafor"
          value={fullName}
          onChange={(event) => {
            setFullName(event.target.value);
            clearFieldError("fullName");
          }}
          error={fieldErrors.fullName}
          disabled={loading}
        />

        <Input
          ref={emailRef}
          label="Email address"
          name="email"
          type="email"
          autoComplete="email"
          inputMode="email"
          placeholder="you@example.com"
          value={email}
          onChange={(event) => {
            setEmail(event.target.value);
            clearFieldError("email");
          }}
          error={fieldErrors.email}
          disabled={loading}
          leadingIcon={<Mail className="h-4 w-4" />}
        />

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

        <Input
          ref={passwordRef}
          label="Password"
          name="password"
          type={showPassword ? "text" : "password"}
          autoComplete="new-password"
          placeholder="At least 8 characters"
          value={password}
          onChange={(event) => {
            setPassword(event.target.value);
            clearFieldError("password");
          }}
          error={fieldErrors.password}
          disabled={loading}
          trailingAction={
            <button
              type="button"
              onClick={() => setShowPassword((visible) => !visible)}
              aria-label={showPassword ? "Hide password" : "Show password"}
              disabled={loading}
              className="flex h-11 w-11 items-center justify-center rounded-lg text-muted transition-colors hover:text-brand-950 focus:outline-none focus:ring-2 focus:ring-accent-500/30 disabled:cursor-not-allowed disabled:opacity-50"
            >
              {showPassword ? (
                <EyeOff className="h-4 w-4" />
              ) : (
                <Eye className="h-4 w-4" />
              )}
            </button>
          }
        />

        <Input
          ref={confirmPasswordRef}
          label="Confirm password"
          name="confirmPassword"
          type={showConfirmPassword ? "text" : "password"}
          autoComplete="new-password"
          placeholder="Re-enter your password"
          value={confirmPassword}
          onChange={(event) => {
            setConfirmPassword(event.target.value);
            clearFieldError("confirmPassword");
          }}
          error={fieldErrors.confirmPassword}
          disabled={loading}
          trailingAction={
            <button
              type="button"
              onClick={() => setShowConfirmPassword((visible) => !visible)}
              aria-label={
                showConfirmPassword ? "Hide password" : "Show password"
              }
              disabled={loading}
              className="flex h-11 w-11 items-center justify-center rounded-lg text-muted transition-colors hover:text-brand-950 focus:outline-none focus:ring-2 focus:ring-accent-500/30 disabled:cursor-not-allowed disabled:opacity-50"
            >
              {showConfirmPassword ? (
                <EyeOff className="h-4 w-4" />
              ) : (
                <Eye className="h-4 w-4" />
              )}
            </button>
          }
        />

        <Button type="submit" fullWidth disabled={loading}>
          {loading ? (
            <>
              <Loader2 className="h-4 w-4 animate-spin" />
              Creating account...
            </>
          ) : (
            "Create account"
          )}
        </Button>

        <p className="text-center text-sm text-muted">
          Already have an account?{" "}
          <a
            href="/login"
            className="font-semibold text-accent-600 transition-colors hover:text-accent-500"
          >
            Sign in
          </a>
        </p>
      </form>
    </Card>
  );
}
