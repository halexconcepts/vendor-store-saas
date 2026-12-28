# Zụta Architecture Decisions

This file records approved product and architecture decisions verified in project instructions, database architecture, migrations, and implemented code. It separates those decisions from unresolved work. New decisions must not reverse an approved item silently.

## Approved decisions

### Product and delivery

- **Official name:** Zụta, including the diacritic in public-facing product text. The V1 target is January 1, 2027.
- **Product:** A multi-tenant commerce SaaS for Nigerian Vendors, with business management, mobile-first Storefronts, and WhatsApp-based selling. Use Nigerian naira (₦) by default.
- **Stack:** Astro, React, TypeScript, Tailwind CSS 4, Lucide React, Manrope, Cloudflare Workers, Supabase/PostgreSQL, Cloudflare R2, Paystack, and Turnstile. Do not replace the established stack without an approved reason.

### Identity and tenant topology

- **Account and Vendor:** One login account owns at most one Vendor. A user may be a member of other Vendors. The database enforces single ownership; Vendor membership remains Vendor-wide.
- **Storefronts:** One Vendor can own multiple Storefronts. One Vendor subscription covers all of that Vendor's Storefronts. Storefront access uses assignments and existing permissions.
- **Current rollout gate:** The database permits at most one active Storefront per Vendor. Catalogue, inventory, Orders/checkout, payment-method, public projection, Storefront settings, analytics-source RLS, dashboard switching, and API/UI request-race acceptance are verified through Migration 0030 and rollback-only tests. Configurable subscription entitlements are implemented in Migrations 0031–0032. Keep the one-active-Storefront restriction until an offering with a higher Storefront entitlement is approved and final rollout review passes; do not enable simultaneous active Storefronts before that.
- **Catalogue:** Every product and all its categories/tags/attributes/options/variants/images belong to exactly one Storefront. Products are not shared or automatically copied.
- **Inventory:** Inventory belongs to one Storefront and its product variation. Inventory movements preserve Storefront and historical Order relationships.
- **Orders and finance:** Each Order belongs to one active Storefront and one Vendor. `orders`, `order_items`, `order_status_history`, `order_payments`, `order_payment_events`, `invoices`, `receipts`, and `vendor_payment_methods` require a non-null Storefront with same-Vendor composite ownership. Invoices, receipts, payments, and audit records retain their historical Storefront/Order references. Customers are Vendor-wide.
- **Order lifecycle:** The approved Order statuses are the five states `pending`, `processing`, `on_hold`, `completed`, and `cancelled` (`fulfillment_status` is retired). Transition rules, timestamps, reasons, and the completion payment gate are enforced together by `transition_order_status` and the database trigger.
- **Order and payment independence:** `order_status` and `payment_status` (`unpaid`, `pending_confirmation`, `paid`) are independent. Payment confirmation never changes `order_status`; starting/resuming processing and completing never change payment state. An Order can remain `pending` after payment until the Vendor starts processing.
- **Unpaid fulfillment policy:** COD Orders may start processing and complete while unpaid when the authoritative Order snapshot has `allow_unpaid_fulfillment = true`; the flag is enforced as COD-only on both `vendor_payment_methods` and `orders`. Bank Transfer, custom instructions, and future gateway Orders require confirmed payment to start/resume processing or complete, unless an authorized user with `orders:fulfill_unpaid` explicitly uses the audited `p_unpaid_override` path with a reason; completion never accepts the unpaid override.
- **Order payment attempts:** One current payment attempt (`order_payments.is_current = true`) is authoritative for submission, confirmation, and replacement. Attempts/snapshots may be replaced only while the Order is `pending`, unpaid or `pending_confirmation`, and has no confirmed payment; they freeze once the Order leaves `pending`, becomes paid, or is cancelled.
- **Payment confirmation and expiry:** Offline methods only are confirmed manually; at most one confirmed payment per Order is enforced by a unique partial index, and confirming the same current attempt is idempotent. Reservation expiry applies only to `pending`, non-paid Orders with expired reservations; expiry/cancellation reset `pending_confirmation` to `unpaid` and cancel pending attempts.
- **Public checkout and payment proof:** Public Storefront checkout runs through the service-role-only `create_public_storefront_order` via `/api/orders/checkout`; browser clients never call `create_vendor_order`. Bank Transfer proof submission uses `POST /api/orders/payment-proofs` with DB-hashed Order tokens, service-only reserve/finalize/cancel RPCs, and private R2 storage; custom-instruction detail submission remains on `/api/orders/payment-details`. Both flows reach at most `pending_confirmation` and never mark an Order paid automatically. Vendors retrieve proof metadata through RLS and the private object through an authenticated bearer-session route; rejection requires an audited Vendor reason and allows the customer to upload a replacement.
- **Payment-proof model:** Each proof belongs to one Storefront, Order, and payment attempt through same-tenant composite FKs. The database generates private object keys, enforces allowed MIME types, 5 MB maximum, cleaned filename, state/audit consistency, and one currently uploaded proof per attempt. Superseded/rejected/failed proof metadata and audit events are retained; an uploaded proof never changes `order_status`, and Vendor rejection resets payment state to `unpaid` without changing `order_status`.
- **Business settings:** Vendor-wide business defaults remain on Vendor settings. Customer-facing operational configuration that differs by Storefront (including payment/delivery configuration) belongs to Storefront settings or Storefront-owned configuration.
- **WhatsApp:** Vendor WhatsApp is the default contact. A Storefront may set an override; blank uses the Vendor default.

### Database and authorization

- **RLS:** Tenant-owned data is protected by RLS, with server-side checks in secure RPCs. Client filters never replace database authorization.
- **Inventory scope:** Inventory items and movements require explicit non-null Storefront ownership. Inventory reads, settings, adjustments, bulk operations, and Order stock effects bind to the exact authorized Storefront and never infer one from Vendor ID. Legacy Vendor-only inventory RPC overloads are removed; application calls derive Storefront from the selected active context and validate returned identity.
- **Composite ownership:** Composite Vendor/Storefront keys and foreign keys prevent parent/child links across tenants or Storefronts.
- **Functions:** `SECURITY DEFINER` functions use fixed search paths, derive the actor from trusted auth context, validate ownership/permission, and expose only necessary grants.
- **Statuses:** Use text with `CHECK` constraints, not PostgreSQL enums.
- **History:** Preserve financial, inventory, Order, audit, and required historical data. Archival must retain IDs and relationships. Safe deletion must be dependency-aware and transactional.
- **Public access tokens:** Store only secure token hashes; public document reads are narrow and revocable/expiring.
- **Storefront capacity:** The local applied Migration 0021 establishes a platform fallback of one active Storefront only when the effective `storefronts` entitlement is missing. Explicit plan/Vendor configuration, including zero, is retained. Vendor-row locking and the partial unique index continue to protect capacity.
- **Super Admin authorization:** Platform administration RPCs require an authenticated user whose current trusted Auth `raw_app_meta_data.platform_role` is `super_admin`; `user_metadata` and Vendor roles do not grant authority. First-admin bootstrap is a one-time trusted-operator operation with a database singleton reservation; ordinary users cannot call it, and the in-product role endpoint requires an existing Super Admin. Database authorization reads current Auth metadata so revocation applies immediately even for an older JWT. The Worker service-role key remains server-only.
- **Subscription configuration:** Plan names, prices, trials, feature flags, and limit values are database configuration managed through audited, permission-checked RPCs. Explicitly disabled catalogue/team/storage features and configured product/team/storage limits are checked server-side. No commercial plan or price is seeded. Plan deactivation/archive prevents new public selection while existing subscription and payment history stays intact. The exact launch offering and any limit above the existing Storefront fallback remain product decisions.

### Payments and subscriptions

- **Paystack separation:** Paystack is for Vendors paying Zụta subscriptions only. It is not a customer Order payment option.
- **Customer payment:** Customer Orders use Vendor-configured Bank Transfer, Cash on Delivery, and other supported offline/instruction methods. Customer-facing labels and instructions are stored as payment configuration/snapshots.
- **Server verification:** Subscription Paystack initialization, transaction verification, webhook signature checks, and replay/idempotency handling are server-side. Secrets never enter browser code.
- **Subscription policy:** Plans, prices, entitlements, and Vendor overrides are configurable database policy. Do not invent prices, grant higher limits, or configure production credentials. Migration 0021's fallback does not imply a paid plan.
- **Stock/payment lifecycle:** Stock reservation, deduction, release, restoration, and payment confirmation are transactional and idempotent. Pending unpaid Orders hold `reserved` stock; moving into `processing`, `on_hold`, or `completed` protects that reservation from expiry, and payment confirmation converts `reserved -> deducted`. Cancellation before completion releases reserved stock or restores deducted stock exactly once, while confirmed payment records remain for future refund handling.

### AI Shopping Assistant

- The assistant is a V1 customer-facing experience embedded in Storefronts.
- It can recommend/compare real catalogue products, check actual price/stock/variation, suggest complementary products, and guide cart/checkout actions.
- Zụta's database and server-side business logic remain the source of truth. AI must not invent stock, prices, or Order status; cart changes use secure application logic.
- AI requests and credentials stay server-side. Track use/costs and apply appropriate limits.
- Cloudflare Workers AI is the initial preferred economical provider where practical. Keep the provider replaceable.

### Storage and external services

- R2 image keys and metadata must remain associated with the correct Storefront. Do not delete R2 objects until an approved safe cleanup process can prove they are unreferenced and retry deletes safely.
- Payment proofs are private R2 objects in the Worker `PAYMENT_PROOFS` binding (bucket resource `zuta-payment-proofs`), with server-generated tenant/Storefront/Order/payment/proof keys. Only metadata and keys are stored in PostgreSQL. Proof objects are never exposed through a public URL; retrieval requires an authenticated Storefront-authorized session and returns safe private/no-store attachment headers. Proof buckets must not allow public access. R2 object deletion and orphan cleanup remain unimplemented pending an approved safe cleanup design; no deletion is claimed.
- Never request, expose, or invent secrets. Use actual user-provided service configuration and masked status only.
- No production or remote changes without explicit approval.

## Unresolved decisions and dependencies

- Commercial subscription plan names, prices, billing launch date, and higher Storefront/product/team/storage limits are not configured. Migrations 0031–0032 add audited Super Admin configuration paths and server-side configured-feature/limit enforcement; final public offerings remain a product decision. Existing rows may retain quarterly billing, while new plan administration configures monthly and annual prices.
- Renewal/grace-period rules, failed-payment behavior, suspension timing, discounts, and downgrade/upgrade semantics need approved operational policy before launch.
- `/admin/subscriptions` and trusted role grant/revoke workflows are implemented. The initial trusted operator bootstrap command is documented and guarded, but has not been run against a real Auth user. The Worker deployment secret and target environments still need an authorized configuration/readiness check. Vendor management, support workflows, and exact MRR/revenue definitions remain unapproved.
- AI model selection, prompt/version policy, token or request limits, retention/consent, safety controls, and per-Vendor cost presentation need implementation planning. Provider credentials are not configured.
- Marketing integration consent model, event schemas, attribution retention, and final dashboards need a privacy/product decision before sending events to third parties.
- Storefront settings, analytics, and API/UI request-race isolation are verified. Configurable database-driven subscription entitlements are implemented through Migrations `0031–0032`. Multiple active Storefronts remain disabled until an approved offering policy and final activation review; the existing one-active-Storefront-per-Vendor constraint stays in force.
- Bank Transfer proof metadata, private R2 upload/retrieval code, validation, and Vendor review are implemented locally. The production R2 bucket resource `zuta-payment-proofs`, credentials/binding readiness, and deployed end-to-end upload/download verification are still outstanding. Image/product upload flow and transactional cleanup outbox/worker remain unimplemented, and R2 object deletion requires an approved safe cleanup process.
- Turnstile, production deployment, monitoring, backup/restore runbooks, and launch verification remain pending.
- Official brand mark and favicon await approval.
- Affiliate/referral programme is post-launch and must not become a V1 launch blocker.
