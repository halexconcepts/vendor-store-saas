export const PAYMENT_PROOF_MAX_BYTES = 5 * 1024 * 1024;
export const PAYMENT_PROOF_MAX_REQUEST_BYTES = PAYMENT_PROOF_MAX_BYTES + 64 * 1024;
export const PAYMENT_PROOF_ACCEPT = "image/jpeg,image/png,image/webp,application/pdf";

export type PaymentProofMimeType = "image/jpeg" | "image/png" | "image/webp" | "application/pdf";
export type PaymentProofStatus = "pending" | "uploaded" | "superseded" | "rejected" | "failed";

const MIME_LABELS: Record<PaymentProofMimeType, string> = {
  "image/jpeg": "JPG image",
  "image/png": "PNG image",
  "image/webp": "WebP image",
  "application/pdf": "PDF document",
};

const STATUS_LABELS: Record<PaymentProofStatus, string> = {
  pending: "Uploading",
  uploaded: "Awaiting confirmation",
  superseded: "Replaced",
  rejected: "Needs attention",
  failed: "Upload failed",
};

function startsWith(bytes: Uint8Array, signature: number[], offset = 0): boolean {
  if (bytes.length < offset + signature.length) return false;
  return signature.every((value, index) => bytes[offset + index] === value);
}

function ascii(bytes: Uint8Array, start: number, length: number): string {
  if (bytes.length < start + length) return "";
  let result = "";
  for (let index = 0; index < length; index += 1) {
    result += String.fromCharCode(bytes[start + index]);
  }
  return result;
}

export function detectPaymentProofMime(bytes: Uint8Array): PaymentProofMimeType | null {
  if (startsWith(bytes, [0xff, 0xd8, 0xff])) return "image/jpeg";
  if (startsWith(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) return "image/png";
  if (ascii(bytes, 0, 4) === "RIFF" && ascii(bytes, 8, 4) === "WEBP") return "image/webp";
  if (ascii(bytes, 0, 5) === "%PDF-") return "application/pdf";
  return null;
}

export function sanitizePaymentProofFilename(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const normalized = value.trim().normalize("NFC");
  if (!normalized || normalized.length > 180) return null;
  if (/[/\\]/.test(normalized) || /[\u0000-\u001f\u007f]/.test(normalized)) return null;
  return normalized;
}

export function formatProofBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return "0 KB";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${Math.max(1, Math.round(bytes / 1024))} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

export function paymentProofStatusLabel(status: unknown): string {
  return typeof status === "string" && status in STATUS_LABELS
    ? STATUS_LABELS[status as PaymentProofStatus]
    : "No proof";
}

export function paymentProofTypeLabel(mimeType: unknown): string {
  return typeof mimeType === "string" && mimeType in MIME_LABELS
    ? MIME_LABELS[mimeType as PaymentProofMimeType]
    : "Payment proof";
}

export type PaymentProofValidationResult =
  | { ok: true; fileName: string; mimeType: PaymentProofMimeType; sizeBytes: number }
  | { ok: false; error: string };

export function validatePaymentProofFile(input: {
  bytes: Uint8Array;
  fileName: unknown;
  declaredType?: unknown;
}): PaymentProofValidationResult {
  const fileName = sanitizePaymentProofFilename(input.fileName);
  if (!fileName) return { ok: false, error: "Choose a file with a valid name under 180 characters." };
  if (input.bytes.byteLength < 1) return { ok: false, error: "The selected file is empty." };
  if (input.bytes.byteLength > PAYMENT_PROOF_MAX_BYTES) {
    return { ok: false, error: "Choose a file no larger than 5 MB." };
  }
  const detected = detectPaymentProofMime(input.bytes);
  if (!detected) return { ok: false, error: "Upload a JPG, PNG, WebP, or PDF file." };
  const declared = typeof input.declaredType === "string"
    ? input.declaredType.toLowerCase().split(";")[0].trim()
    : "";
  const normalizedDeclared = declared === "image/jpg" ? "image/jpeg" : declared;
  if (normalizedDeclared && normalizedDeclared !== detected) {
    return { ok: false, error: "The file contents do not match its file type." };
  }
  return { ok: true, fileName, mimeType: detected, sizeBytes: input.bytes.byteLength };
}

export function paymentProofContentDisposition(fileName: string): string {
  const safeName = sanitizePaymentProofFilename(fileName) ?? "payment-proof";
  const asciiFallback = safeName.replace(/[^\x20-\x7e]/g, "_").replace(/["\\]/g, "_");
  return `attachment; filename="${asciiFallback}"; filename*=UTF-8''${encodeURIComponent(safeName)}`;
}
