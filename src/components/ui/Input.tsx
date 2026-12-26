
import { useId } from "react";
import type { ComponentPropsWithRef, ReactNode } from "react";

type InputProps = ComponentPropsWithRef<"input"> & {
  label?: string;
  error?: string;
  hint?: string;
  leadingIcon?: ReactNode;
  trailingAction?: ReactNode;
};

export default function Input({
  label,
  error,
  hint,
  id,
  className = "",
  leadingIcon,
  trailingAction,
  "aria-describedby": callerDescribedBy,
  "aria-invalid": callerInvalid,
  ...props
}: InputProps) {
  const generatedId = useId();
  const inputId = id ?? props.name ?? generatedId;
  const errorId = `${inputId}-error`;
  const hintId = `${inputId}-hint`;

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
          htmlFor={inputId}
          className="block text-sm font-semibold text-brand-950"
        >
          {label}
        </label>
      )}

      <div className="relative">
        {leadingIcon && (
          <span
            aria-hidden="true"
            className="pointer-events-none absolute inset-y-0 left-3.5 flex items-center text-muted"
          >
            {leadingIcon}
          </span>
        )}

        <input
          id={inputId}
          aria-invalid={error ? true : callerInvalid}
          aria-describedby={describedBy}
          className={`
            w-full rounded-lg border bg-white px-4 py-3
            text-sm text-brand-950 outline-none
            placeholder:text-gray-400
            transition-colors
            focus:border-accent-500 focus:ring-2 focus:ring-accent-500/10
            disabled:cursor-not-allowed disabled:bg-gray-100
            ${error ? "border-danger" : "border-border"}
            ${leadingIcon ? "pl-11" : ""}
            ${trailingAction ? "pr-14" : ""}
            ${className}
          `}
          {...props}
        />

        {trailingAction && (
          <span className="absolute inset-y-0 right-1 flex items-center">
            {trailingAction}
          </span>
        )}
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
