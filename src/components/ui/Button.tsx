
import type { ButtonHTMLAttributes } from "react";

type ButtonVariant = "primary" | "secondary" | "outline" | "danger";

type ButtonProps = ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: ButtonVariant;
  fullWidth?: boolean;
};

const variants: Record<ButtonVariant, string> = {
  primary:
    "bg-brand-950 text-white hover:bg-brand-800",
  secondary:
    "bg-accent-500 text-white hover:bg-accent-600",
  outline:
    "border border-border bg-white text-brand-950 hover:bg-gray-50",
  danger:
    "bg-danger text-white hover:bg-red-700",
};

export default function Button({
  variant = "primary",
  fullWidth = false,
  className = "",
  children,
  ...props
}: ButtonProps) {
  return (
    <button
      className={`
        inline-flex items-center justify-center
        gap-2 rounded-lg px-5 py-3
        text-sm font-semibold
        transition-colors duration-200
        disabled:cursor-not-allowed disabled:opacity-50
        ${variants[variant]}
        ${fullWidth ? "w-full" : ""}
        ${className}
      `}
      {...props}
    >
      {children}
    </button>
  );
}
