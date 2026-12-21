
import type { InputHTMLAttributes } from "react";

type InputProps = InputHTMLAttributes<HTMLInputElement> & {
  label?: string;
  error?: string;
  hint?: string;
};

export default function Input({
  label,
  error,
  hint,
  id,
  className = "",
  ...props
}: InputProps) {
  const inputId = id ?? props.name;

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

      <input
        id={inputId}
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
        <p className="text-xs font-medium text-danger">{error}</p>
      )}

      {!error && hint && (
        <p className="text-xs text-muted">{hint}</p>
      )}
    </div>
  );
}
