import { useId } from "react";
import type { ComponentPropsWithRef } from "react";

type TextareaProps = ComponentPropsWithRef<"textarea"> & {
  label?: string;
  error?: string;
  hint?: string;
};

export default function Textarea({
  label,
  error,
  hint,
  id,
  className = "",
  "aria-describedby": callerDescribedBy,
  "aria-invalid": callerInvalid,
  ...props
}: TextareaProps) {
  const generatedId = useId();
  const textareaId = id ?? props.name ?? generatedId;
  const errorId = `${textareaId}-error`;
  const hintId = `${textareaId}-hint`;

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
          htmlFor={textareaId}
          className="block text-sm font-semibold text-brand-950"
        >
          {label}
        </label>
      )}

      <textarea
        id={textareaId}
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
          ${className}
        `}
        {...props}
      />

      {error && (
        <p id={errorId} role="alert" className="text-xs font-medium text-danger">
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
