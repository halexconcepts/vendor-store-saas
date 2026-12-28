import test from "node:test";
import assert from "node:assert/strict";
import {
  PAYMENT_PROOF_MAX_BYTES,
  detectPaymentProofMime,
  formatProofBytes,
  paymentProofContentDisposition,
  paymentProofStatusLabel,
  paymentProofTypeLabel,
  sanitizePaymentProofFilename,
  validatePaymentProofFile,
} from "./orderPaymentProofs.ts";

const PNG_BYTES = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00]);
const JPEG_BYTES = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0x00]);
const WEBP_BYTES = new Uint8Array([0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56]);
const PDF_BYTES = new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d, 0x31, 0x2e, 0x37]);
const UNKNOWN_BYTES = new Uint8Array([0x3c, 0x73, 0x63, 0x72, 0x69, 0x70, 0x74, 0x3e]);

test("detects only allowed proof signatures", () => {
  assert.equal(detectPaymentProofMime(PNG_BYTES), "image/png");
  assert.equal(detectPaymentProofMime(JPEG_BYTES), "image/jpeg");
  assert.equal(detectPaymentProofMime(WEBP_BYTES), "image/webp");
  assert.equal(detectPaymentProofMime(PDF_BYTES), "application/pdf");
  assert.equal(detectPaymentProofMime(UNKNOWN_BYTES), null);
  assert.equal(detectPaymentProofMime(new Uint8Array()), null);
});

test("sanitizes display names but rejects traversal and control characters", () => {
  assert.equal(sanitizePaymentProofFilename("  bank receipt.pdf  "), "bank receipt.pdf");
  assert.equal(sanitizePaymentProofFilename("../receipt.png"), null);
  assert.equal(sanitizePaymentProofFilename("folder\\receipt.png"), null);
  assert.equal(sanitizePaymentProofFilename("receipt\u0000.png"), null);
  assert.equal(sanitizePaymentProofFilename("x".repeat(181)), null);
  assert.equal(sanitizePaymentProofFilename(""), null);
  assert.equal(sanitizePaymentProofFilename(42), null);
});

test("validates bytes, size, filename, and declared MIME together", () => {
  assert.deepEqual(validatePaymentProofFile({ bytes: PNG_BYTES, fileName: "receipt.png", declaredType: "image/png" }), {
    ok: true,
    fileName: "receipt.png",
    mimeType: "image/png",
    sizeBytes: PNG_BYTES.length,
  });
  assert.equal(validatePaymentProofFile({ bytes: JPEG_BYTES, fileName: "receipt.jpg", declaredType: "image/jpg" }).ok, true);
  assert.equal(validatePaymentProofFile({ bytes: PDF_BYTES, fileName: "receipt.pdf", declaredType: "application/pdf" }).ok, true);
  assert.equal(validatePaymentProofFile({ bytes: WEBP_BYTES, fileName: "receipt.webp", declaredType: "" }).ok, true);
  assert.equal(validatePaymentProofFile({ bytes: UNKNOWN_BYTES, fileName: "receipt.png", declaredType: "image/png" }).ok, false);
  assert.equal(validatePaymentProofFile({ bytes: PNG_BYTES, fileName: "receipt.png", declaredType: "image/jpeg" }).ok, false);
  assert.equal(validatePaymentProofFile({ bytes: new Uint8Array(), fileName: "receipt.png" }).ok, false);
  assert.equal(validatePaymentProofFile({
    bytes: new Uint8Array(PAYMENT_PROOF_MAX_BYTES + 1),
    fileName: "receipt.png",
  }).ok, false);
  assert.equal(validatePaymentProofFile({ bytes: PNG_BYTES, fileName: "../receipt.png" }).ok, false);
});

test("builds safe attachment headers and labels", () => {
  assert.equal(paymentProofContentDisposition('receipt "final".pdf'), 'attachment; filename="receipt _final_.pdf"; filename*=UTF-8\'\'receipt%20%22final%22.pdf');
  assert.match(paymentProofContentDisposition("receipt-é.png"), /^attachment; filename="receipt-_\.png"; filename\*=UTF-8''receipt-%C3%A9\.png$/);
  assert.equal(paymentProofStatusLabel("rejected"), "Needs attention");
  assert.equal(paymentProofStatusLabel("unknown"), "No proof");
  assert.equal(paymentProofTypeLabel("application/pdf"), "PDF document");
  assert.equal(paymentProofTypeLabel("text/html"), "Payment proof");
  assert.equal(formatProofBytes(512), "512 B");
  assert.equal(formatProofBytes(2048), "2 KB");
  assert.equal(formatProofBytes(5 * 1024 * 1024), "5.0 MB");
});
