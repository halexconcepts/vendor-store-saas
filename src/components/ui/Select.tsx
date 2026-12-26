
import { useId } from "react";
import type { ComponentPropsWithRef, ReactNode } from "react";
import { ChevronDown } from "lucide-react";

type SelectProps = ComponentPropsWithRef<HTMLSelectElement> & {
  label?: string;
  error?: string;
  hint?: string;
  placeholder?: string;
  children: ReactNode;
};

export default function Select({
  label,
  error,
  hint,
  id,
  className = "",
  placeholder,
  children,
  "aria-describedby": callerDescribedBy,
  "aria-invalid": callerInvalid,
  ...props
}: SelectProps) {
  const generatedId = useId();
  const selectId = id ?? props.name ?? generatedId;
  const errorId = `${selectId}-error`;
  const hintId = `${selectId}-hint`;

  const describedBy =
    [
      callerDescribedBy,
      error ? errorId : "",
      !error && hint ? hintId : "",
    ]
      .filter(Boolean)
      .join(" ") || undefined;

  return (
    <div className="w-full space-y-2">
      {label && (
        <label
          htmlFor={selectId}
          className="block text-sm font-semibold text-brand-950"
        >
          {label}
        </label>
      )}

      <div className="relative">
        <select
          id={selectId}
          aria-invalid={error ? true : callerInvalid}
          aria-describedby={describedBy}
          className={`
            w-full appearance-none rounded-lg border bg-white px-4 py-3 pr-10
            text-sm text-brand-950 outline-none
            transition-colors
            focus:border-accent-500 focus:ring-2 focus:ring-accent-500/10
            disabled:cursor-not-allowed disabled:bg-gray-100
            ${error ? "border-danger" : "border-border"}
            ${className}
          `}
          {...props}
        >
          {placeholder && <option value="">{placeholder}</option>}
          {children}
        </select>

        <ChevronDown
          aria-hidden="true"
          className="pointer-events-none absolute right-3.5 top-1/2 h-4 w-4 -translate-y-1/2 text-muted"
        />
      </div>

      {error && (
        <p
          id={errorId}
          role="alert"
          className="text-xs font-medium text-danger"
        >
          {error}
        </p>
      )}

      {!error && hint && (
        <p id={hintId} className="text-xs text-muted">
          {hint}
        </p>
      )}
    </div>
  );
}
