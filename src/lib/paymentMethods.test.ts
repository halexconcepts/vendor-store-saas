import test from "node:test";
import assert from "node:assert/strict";
import {
  bankTransferDetails,
  defaultPaymentMethodLabel,
  nextPaymentMethodLabel,
  paymentMethodInstructions,
  validateBankTransferDetails,
} from "./paymentMethods.ts";

test("each payment method receives a customer-facing default label", () => {
  assert.equal(defaultPaymentMethodLabel("bank_transfer"), "Bank transfer");
  assert.equal(defaultPaymentMethodLabel("cash_on_delivery"), "Cash on delivery");
  assert.equal(defaultPaymentMethodLabel("custom_instructions"), "Other payment method");
});

test("method switching updates defaults and preserves vendor custom labels", () => {
  assert.equal(nextPaymentMethodLabel("Bank transfer", "bank_transfer", "cash_on_delivery"), "Cash on delivery");
  assert.equal(nextPaymentMethodLabel("Pay on arrival", "bank_transfer", "cash_on_delivery"), "Pay on arrival");
});

test("bank transfer details are complete and validated as a 10-digit account", () => {
  const details = bankTransferDetails({ bank_name: " Access Bank ", account_name: "Zuta Shop", account_number: "1234567890" });
  assert.deepEqual(details, { bank_name: "Access Bank", account_name: "Zuta Shop", account_number: "1234567890" });
  assert.equal(validateBankTransferDetails(details!), null);
  assert.equal(bankTransferDetails({ bank_name: "Access Bank", account_name: "Zuta Shop" }), null);
  assert.match(validateBankTransferDetails({ ...details!, account_number: "1234" })!, /10-digit/);
});

test("checkout has appropriate fallback instructions for COD and custom methods", () => {
  assert.equal(paymentMethodInstructions("cash_on_delivery", null), "Pay in cash when your order is delivered.");
  assert.equal(paymentMethodInstructions("custom_instructions", "  "), "Follow the payment instructions provided by the Vendor.");
  assert.equal(paymentMethodInstructions("bank_transfer", "Transfer before dispatch."), "Transfer before dispatch.");
});
