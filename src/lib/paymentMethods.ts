export type PaymentMethodType = "bank_transfer" | "cash_on_delivery" | "custom_instructions";

export type BankTransferDetails = {
  bank_name: string;
  account_name: string;
  account_number: string;
};

const DEFAULT_LABELS: Record<PaymentMethodType, string> = {
  bank_transfer: "Bank transfer",
  cash_on_delivery: "Cash on delivery",
  custom_instructions: "Other payment method",
};

export function defaultPaymentMethodLabel(type: PaymentMethodType): string {
  return DEFAULT_LABELS[type];
}

export function nextPaymentMethodLabel(
  currentLabel: string,
  previousType: PaymentMethodType,
  nextType: PaymentMethodType,
): string {
  return currentLabel.trim() === DEFAULT_LABELS[previousType]
    ? DEFAULT_LABELS[nextType]
    : currentLabel;
}

export function bankTransferDetails(value: unknown): BankTransferDetails | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const config = value as Record<string, unknown>;
  const bank_name = typeof config.bank_name === "string" ? config.bank_name.trim() : "";
  const account_name = typeof config.account_name === "string" ? config.account_name.trim() : "";
  const account_number = typeof config.account_number === "string" ? config.account_number.trim() : "";
  return bank_name && account_name && account_number
    ? { bank_name, account_name, account_number }
    : null;
}

export function validateBankTransferDetails(details: BankTransferDetails): string | null {
  if (details.bank_name.trim().length < 2 || details.bank_name.trim().length > 100) return "Enter a bank name between 2 and 100 characters.";
  if (details.account_name.trim().length < 2 || details.account_name.trim().length > 100) return "Enter an account name between 2 and 100 characters.";
  if (!/^[0-9]{10}$/.test(details.account_number.replace(/[ -]/g, ""))) return "Enter a valid 10-digit account number.";
  return null;
}

export function paymentMethodInstructions(type: string, instructions: string | null): string | null {
  const trimmed = instructions?.trim();
  if (trimmed) return trimmed;
  if (type === "cash_on_delivery") return "Pay in cash when your order is delivered.";
  if (type === "custom_instructions") return "Follow the payment instructions provided by the Vendor.";
  return null;
}
