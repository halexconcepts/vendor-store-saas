# Zụta V1 Master Execution Plan

This is the complete V1 scope and dependency-aware execution plan. Statuses are based on the current repository, migrations, tests, and local environment verified on 2026-12-28. Historical notes in `PROGRESS.md` are evidence, not substitutes for current inspection. Do not remove or downgrade a requirement without an explicit product decision.

**V1 target:** January 1, 2027.  
**Status meanings:** **Completed**, **Partially completed**, **Pending**, **Blocked**.  
**Post-launch:** Affiliate/referral programme only; it is not a V1 launch blocker.

## Current milestone handoff

- **Last completed implementation milestone:** Customer order journey (Migration 0038 and application integration) plus bank-transfer payment proofs, Vendor payment review, and safe orphan payment-proof cleanup outbox/Worker code (Migrations 0036–0037 and 0039) — implemented and verified locally. This includes public checkout token/idempotency integration, the Thank You page, order-token-derived invoice/receipt routes with print/save controls, a prefilled WhatsApp order handoff, customer proof upload, private R2 proof retrieval, Vendor confirm/reject with audit history, proof status/reason on public Orders, and dry-run-first cleanup RPCs/endpoint. Production R2 bucket provisioning/credentials, the server-only cleanup token, deployed end-to-end verification, and deployed cleanup execution remain outstanding.
- **Current/next implementation milestone:** Milestone 6 — enable multiple simultaneously active Storefronts — remains gated. Same-Vendor isolation, API/UI request-race acceptance, and the Super Admin subscription control centre are complete. Migrations 0031–0039 provide configurable entitlements, guarded one-time first-admin bootstrap, immediate role revocation, private payment-proof metadata/RPCs, customer order-journey token/idempotency RPCs, and private cleanup outbox/RPCs. No plans or prices were seeded. No approved higher-Storefront offering exists; the one-active-Storefront index remains installed. After the completed customer order journey, the next V1 implementation work is Milestone 7 (WhatsApp ordering/communication and customer management); first-admin bootstrap has not been run for a real user, deployed Worker secrets have not been verified, Vendor billing UI remains pending, and production R2 bucket/credential/cleanup-secret provisioning and deployed proof/cleanup verification remain outstanding.
- **Rollout invariant:** The partial unique index still permits only one non-deleted Storefront per Vendor. Do not enable simultaneous active Storefronts or remove the index until product approves an offering with a higher Storefront limit and the final rollout review passes.
- **Verified Order result:** Local audit found 4 orders, 4 order items, 16 status-history rows, 4 payment attempts, 1 payment event, 4 invoices, 1 receipt, and 1 vendor payment method, with zero null Storefront IDs in all eight tables. `orders.order_status` is `NOT NULL` with CHECK values `pending`, `processing`, `on_hold`, `completed`, `cancelled`; `orders.payment_status` is `NOT NULL` with CHECK values `unpaid`, `pending_confirmation`, `paid`. Observing local data: order statuses `pending`/`cancelled`/`completed`; payment statuses `unpaid`/`paid`. Migration 0024 removed the legacy `fulfillment_status` after validated migration; 0025–0027 fixed the access/financial guards and public Order projection.
- **Latest verification (2026-12-28):** All **23 rollback-only SQL suites passed with 0 failures** (939 PASS assertions observed), including the state-aware `0033` bootstrap suite (**11 PASS**, existing local bootstrap state preserved) and focused suites `0039` (**30 PASS**), `0036` (**51 PASS**), `0038` (**20 PASS**), `0024` (**104 PASS**), and `0031` (**27 PASS**). All **13 application test scripts passed (77 tests, 0 failed)**, including `test:order-journey` (**10 tests**) and `test:payment-proof-cleanup` (**5 tests**). `npm run build` passed (**10 prerendered routes**); `git diff --check` passed with LF/CRLF warnings only. Migrations 0036–0039 are applied locally only; no remote change, database reset, R2 deletion, or production cleanup occurred. No standalone TypeScript check is available (`typescript` and `@astrojs/check` are not installed).

### Approved Order/checkout status and remaining deferred requirements

These items remain part of the agreed V1 scope:

- The simplified five-state Order lifecycle (`pending`, `processing`, `on_hold`, `completed`, `cancelled`), payment/Order independence, audited history rows, and Storefront-scoped Order/payment/document RPCs are implemented and verified by Migration 0024 and application updates. The Orders UI now provides status/payment filters, search, one lifecycle status dropdown per Order, and audited history/reason prompts.
- Mandatory bank-transfer proof upload with private R2 storage, server-side type/size/ownership validation, authorized Vendor view/download, rejection with customer-visible reason, resubmission, and independent manual confirmation is implemented in Migrations 0036–0037 and the Order UI. Migration 0039 adds safe orphan-cleanup outbox/RPCs and a dry-run-default Worker endpoint with conservative retention. Migration 0038 and application integration add refresh-safe checkout idempotency, Thank You/order tracking, order-token-derived invoice/receipt pages with print/save controls, and prefilled WhatsApp order handoff. Production R2 bucket provisioning/credentials/cleanup secret, deployed end-to-end verification, and deployed cleanup execution remain outstanding; an uploaded proof never marks an Order paid automatically.
- Customer Thank You page content/download/WhatsApp submission flow with refresh-safe idempotency is implemented locally (Migration 0038, `/order/[token]/thank-you`, order-token invoice/receipt routes, pending checkout storage, and WhatsApp handoff). Broader WhatsApp ordering/communication workflows and customer management remain next Milestone 7 work.

## A. Business management

| Requirement | Status | Evidence or remaining work |
|---|---|---|
| Vendor registration and authentication | **Completed** | Astro/React auth forms, Supabase auth, onboarding RPC, and integration tests exist. |
| One owned Vendor per account | **Completed** | Migration 0016 enforces unique ownership and owner-row locking. Users may still join other Vendors. |
| Vendor team membership and permissions | **Partially completed** | Vendor memberships, Storefront assignments, permission checks, and SQL tests exist. Invitations, full member administration, and polished management workflow remain. |
| Business settings | **Partially completed** | Vendor profile/settings and Storefront settings exist. Complete the user-facing business settings and separate any per-Storefront operational configuration before enabling multiple active Storefronts. |
| Vendor-wide customer records and management | **Partially completed** | Customer records are integrated with Orders. A dedicated customer management experience, search/segments/insights, and complete customer workflows remain. |
| Products, categories, tags, and attributes | **Completed** | Catalogue CRUD and Storefront-level ownership/isolation are implemented through Migration 0020; regression suite exists. |
| Product variations/options and availability | **Completed** | Variants/options, secure product queries, and public availability are implemented. |
| Product images and metadata | **Blocked** | Storefront-owned metadata exists; product-image upload/storage still requires production Cloudflare R2 configuration, signed uploads, validation, and safe lifecycle handling. Private payment-proof R2 storage is implemented separately by Migrations 0036–0037 but is not a product-image upload path. |
| Inventory, settings, alerts, and movement history | **Completed** | Storefront-isolated inventory reads, settings, transactional RPCs, movement history, alerts, and order-linked stock effects are implemented and SQL/application tested. The one-active-Storefront rollout gate remains for other domains. |
| Orders and Order lifecycle | **Partially completed** | Manual/WhatsApp-assisted Orders, Storefront-scoped Order/payment RPCs, five-state lifecycle, snapshots, historical relationships, proof review, audited payment rejection, refresh-safe customer checkout, Thank You, order-token invoice/receipt pages, and WhatsApp order handoff exist and pass local SQL/app tests. Remaining V1 work includes production R2 provisioning/deployed proof verification, broader customer Order tracking/WhatsApp communication, and multiple-Storefront rollout gates. |
| Invoices and receipts | **Completed** | Secure token-hash access, snapshot records, issuance, and SQL lifecycle coverage exist. Preserve them through archive/delete and future Storefront isolation. |

## B. Multi-Storefront architecture

| Requirement | Status | Evidence or remaining work |
|---|---|---|
| Multiple Storefronts under one Vendor | **Partially completed** | Replacement lifecycle and entitlement creation exist, but the partial unique index intentionally allows only one active Storefront. Do not remove it yet. |
| Storefront-specific catalogue | **Completed** | Migration 0020 and public/dashboard query updates isolate all 11 catalogue tables. |
| Storefront-specific inventory | **Completed** | Migrations 0013/0014/0022 established required Storefront ownership, composite FKs, RLS/access guards, explicit-Storefront RPCs, Storefront-scoped app reads/actions, and Order stock effects; 0023 corrected the forward access trigger. |
| Storefront-specific Orders and checkout | **Completed** | Migration 0024 makes Storefront ownership mandatory for Orders, items, status history, payment attempts/events, payment methods, invoices, and receipts; all Order/checkout/payment RPCs and app paths require exact Storefront identity, and public checkout uses service-role-only `/api/orders/checkout`. Simultaneous multi-Storefront activation remains gated on milestone 5 (settings/switching). |
| Storefront-specific payment and delivery settings | **Completed** | Payment methods are Storefront-owned and scoped; Migration 0030 adds exact-Storefront delivery/pickup/fee updates. Curated public projection and Stage 3 cross-scope SQL coverage pass. Simultaneous activation remains gated. |
| Storefront-specific branding and public URLs | **Partially completed** | Storefront theme/colours/social/SEO metadata, unique public slugs, WhatsApp override, content/policies, and public `/s/[slug]` are configured and projected. Logo/product-image upload and safe asset lifecycle remain blocked on production R2 configuration; private payment-proof R2 code does not make those image uploads available. |
| Draft, Published, Disabled, Deleted lifecycle | **Partially completed** | Draft/Published/Disabled, platform Vendor suspension, hybrid permanent deletion/archive, replacement creation, and slug rules exist. R2 cleanup remains absent; verify all multiple-Storefront selectors and lifecycle interactions. |
| Dashboard Storefront switching | **Partially completed** | Dashboard state now retains all authorized Storefronts per Vendor, filters staff to active assignments, persists the exact selection, and passes it to downstream managers. Unit tests cover same-Vendor options and analytics scoping. Runtime verification with two simultaneously active Storefronts remains gated by the database constraint and milestone 6 acceptance. |
| Subscription-based Storefront limits | **Partially completed** | Migration 0021 provides the platform default of one and preserves explicit plan/Vendor overrides including zero. Paid plans, higher limits, and admin configuration are not configured. |
| Independent Storefront analytics | **Partially completed** | Queries bind product and Order results to exact Vendor/Storefront IDs; new tests cover the selected ID and assigned staff. Complete controlled same-Vendor multi-active validation, date/sales/inventory boundary cases, and privacy review before activation. |

## C. Public Storefront and shopping

| Requirement | Status | Evidence or remaining work |
|---|---|---|
| Mobile-first public Storefront | **Partially completed** | `/s/[slug]` and responsive UI exist; finish accessibility/responsive acceptance across shopping flows. |
| Product catalogue and detail pages | **Partially completed** | Public published-catalogue projection now excludes digital products server-side and includes boolean availability through Migration 0029; complete detail/SEO and the full shopping UX. |
| Search, filtering, and sorting | **Partially completed** | Basic browsing/search/filter support exists; verify full sort options, Storefront scope, empty/error states, and mobile UX. |
| Variations and stock availability | **Partially completed** | Variant choices, Storefront-scoped boolean availability, and catalogue `in_stock`/`purchasable` projection are implemented and SQL-tested; continue public multi-Storefront shopping/checkout boundary verification. |
| Shopping cart | **Partially completed** | Cart and secure checkout preparation exist; verify persistence/expiry, cart validation, and Storefront identity isolation. |
| Checkout, customer details, and delivery information | **Partially completed** | Secure Order creation, Vendor/Storefront settings, delivery/pickup, and fee snapshots exist, with exact Storefront isolation verified in Migration 0024. Public UI honors Storefront delivery/pickup flags and displays configured fee behavior through Migration 0029; Bank Transfer checkout requires proof upload plus reference; refresh-safe checkout idempotency, Thank You, order-token invoice/receipt pages, and WhatsApp handoff are implemented locally. Remaining work is full multi-Storefront rollout and deployed acceptance. |
| Cash on Delivery | **Completed** | COD label/default instructions and COD Order lifecycle are implemented and tested. Continue to preserve COD-specific behavior through isolation changes. |
| Bank transfer | **Completed** | Structured bank configuration, customer-facing checkout display, mandatory proof upload, authorized proof view/download, Vendor rejection/resubmission, and manual confirmation are implemented and locally tested. Production R2 bucket provisioning and deployed end-to-end verification remain deployment prerequisites. |
| Vendor-configured customer payment instructions | **Completed** | Method labels/instructions and public safe projection exist; preserve private configuration boundaries. |
| Order confirmation and customer tracking | **Partially completed** | Thank You confirmation, secure order status/payment details, invoice/receipt links, and order-token document pages exist locally; full delivery tracking and status notifications remain to be verified/finished. |
| WhatsApp contact and ordering | **Partially completed** | Vendor/Storefront WhatsApp contact, manual WhatsApp-assisted Orders, and prefilled checkout Order handoff exist; complete customer-facing ordering/communication workflow remains pending. |
| SEO and social sharing metadata | **Pending** | Add Storefront/product metadata and previews with safe user-content handling. |

## D. AI Shopping Assistant

**Overall status: Pending.** No AI assistant/provider integration is present in the current app.

| Requirement | Status | Acceptance direction |
|---|---|---|
| Conversational assistant embedded in each Storefront | **Pending** | Mobile-first, context-aware chat with accessible fallback and clear handoff. |
| Understand needs, preferences, and budgets | **Pending** | Ask relevant questions; do not infer unsupported facts. |
| Recommend and compare actual products | **Pending** | Use only products in the currently selected Storefront catalogue and explain comparisons from stored fields. |
| Check real price, stock, and variations | **Pending** | Query authoritative server/database functions at response/action time; never invent availability or price. |
| Recommend complementary products and bundles | **Pending** | Restrict recommendations to real Storefront products and configured bundle rules. |
| Add to cart and guide checkout | **Pending** | Invoke secure application logic that revalidates Storefront, product, variant, price, stock, and cart state. |
| WhatsApp Vendor handoff | **Pending** | Use Storefront WhatsApp override or Vendor default and preserve conversation context safely. |
| Provider, credentials, usage, and cost controls | **Pending** | Prefer economical Cloudflare Workers AI initially where practical; server-side requests only; provider replaceable; measure usage/cost and enforce limits. |

## E. Sales growth and marketing

**Overall status: Pending.** No campaigns/discount-code/abandoned-cart marketing feature set is present in the repository.

| Requirement | Status | Acceptance direction |
|---|---|---|
| Shareable product collections | **Pending** | Storefront-owned, public-safe collections and share links. |
| Promotional campaigns and discount codes | **Pending** | Server-validated eligibility, limits, dates, and Order snapshots; no client-trusted discounts. |
| Bundles and upselling | **Pending** | Use real products, current availability, and explicit pricing rules. |
| Lost-sales and abandoned-cart follow-up | **Pending** | Consent-aware, rate-limited, auditable messaging with privacy and opt-out handling. |
| Purchase insights, repeat customers, bestseller reports | **Pending** | Vendor-wide customers with Storefront-attributed Orders and clearly defined metrics. |
| Marketing performance reports | **Pending** | Define attribution and privacy before implementation. |

## F. Marketing integrations

**Overall status: Pending.** No Pixel, Conversions API, GA4/GTM, TikTok, Google Ads, or UTM integration is present in the current source.

| Requirement | Status | Acceptance direction |
|---|---|---|
| Meta Pixel and Conversions API | **Pending** | Consent-aware browser/server events with deduplication and no secrets in browser code. |
| GA4 and Google Tag Manager | **Pending** | Storefront-scoped event schema and Vendor configuration. |
| TikTok Pixel and Events API | **Pending** | Consent-aware event delivery and idempotency. |
| Google Ads conversion tracking | **Pending** | Validate conversions from trusted server Order/payment state. |
| UTM attribution | **Pending** | Store attribution snapshots safely with Orders and preserve provenance. |
| Ecommerce and WhatsApp conversion events | **Pending** | Define event names, source of truth, consent, and dedupe. |
| SEO/social sharing and privacy/consent | **Pending** | Storefront-specific metadata and configurable consent before third-party tracking. |

## G. Dashboard and analytics

**Overall status: Partially completed.** Dashboard and date-range Storefront analytics exist; broad V1 metrics and team activity are incomplete.

| Requirement | Status | Remaining work |
|---|---|---|
| Business overview | **Partially completed** | Replace remaining placeholders and complete real business metrics. |
| Sales/revenue and Order reports | **Partially completed** | Existing Order analytics; define refunds/reversals and attribution before revenue reports. |
| Product performance | **Partially completed** | Existing Order-derived product totals; complete ranges/comparison/export. |
| Inventory reports and low-stock alerts | **Partially completed** | Storefront-scoped overview and low-stock alerts are wired into the dashboard; broader reporting and alert workflows remain. |
| Customer insights | **Pending** | Needs customer management and privacy-safe segment definitions. |
| Storefront-specific analytics | **Partially completed** | Existing selected-Storefront analytics; validate across multiple active Storefronts after isolation. |
| Date filters | **Partially completed** | Existing ranges/custom dates; verify timezone and boundary semantics. |
| Team activity | **Pending** | Requires auditable activity feed and permission-safe display. |

## H. Subscriptions and billing

**Overall status: Partially completed backend; Vendor billing product and operational policy pending.** Migration 0015 supplies configurable tables and secure payment processing; Migration 0021 supplies the default Storefront entitlement. No commercial plan/price is seeded.

| Requirement | Status | Remaining work |
|---|---|---|
| Configurable plans and monthly/annual billing | **Partially completed** | Migration 0031 adds audited Super Admin create/edit/activate/deactivate/archive RPCs and monthly/annual price configuration. No prices or plan tiers are seeded; existing quarterly rows remain preserved. Super Admin UI and approved commercial offerings remain pending. |
| Storefront, product, team, and storage limits | **Partially completed** | Configured Storefront, product, team-member, and storage-byte limits resolve server-side; explicitly disabled catalogue/team/storage features are blocked at write boundaries (Migration 0032). Product/team triggers lock the Vendor row; payment-proof storage uses service-only reservation accounting through Migration 0036. Production R2 provisioning/deployed verification and image/product-upload integration remain outstanding. The one-active-Storefront constraint remains installed. |
| Feature entitlements | **Partially completed** | Migration 0031 adds audited plan/global/Vendor configuration paths and preserves plan → global → Vendor override precedence. Feature-specific UI and remaining feature enforcement/integration remain pending. |
| Vendor-specific overrides and complimentary access | **Partially completed** | Super Admin RPCs grant/revoke time-bounded Vendor overrides and grant complimentary subscriptions; each writes actor-attributed audit/history. Super Admin UI and claim provisioning remain pending. |
| Discounts and extensions | **Pending** | Requires approved policy and audit semantics. |
| Upgrades, downgrades, and renewals | **Partially completed** | Payment/webhook backend exists; product flows, proration, renewals, and policy need completion. |
| Failed-payment handling and grace periods | **Pending** | Define approved grace/suspension rules before implementing. |
| Subscription history | **Partially completed** | History table/RPC events exist; complete Vendor/admin UI and operational auditing. |
| Preserve Vendor data on expiry | **Partially completed** | No data deletion should occur; define access/read-only/suspension behavior and verify all paths. |

## I. Paystack integration

**Overall status: Partially completed subscription-payment backend; admin configuration and operational secrets pending.** Paystack is not for customer Orders.

| Requirement | Status | Remaining work |
|---|---|---|
| Subscription payment initialization | **Partially completed** | Server route exists and requires configured secret. |
| Webhook signature and transaction verification | **Partially completed** | Verification/replay-protected backend exists; complete operational setup and broader failure tests. |
| Idempotency and subscription renewals | **Partially completed** | Payment idempotency and event dedupe exist; complete automated renewal/failed renewal policies. |
| Secure server-side secret storage | **Partially completed** | Code reads server-only Worker bindings; real production configuration is absent. Never expose or request secret values. |
| Super Admin gateway settings | **Pending** | Build permissioned, audited, masked configuration and rotation workflows. |
| Public key and test/live mode configuration | **Pending** | Separate public configuration from secret key; enforce environment boundaries. |
| Webhook configuration and connection verification | **Pending** | Implement safe setup/status checks without revealing secrets. |
| Masked credentials and secure rotation | **Pending** | Add server-only validation, rotation, and audit events. |

## J. Super Admin control centre

**Overall status: Partially completed.** Migrations 0031–0034 provide audited plan/entitlement RPCs, protected subscription reads, guarded bootstrap reservation, and current-Auth role checks. `/admin/subscriptions` manages plans/prices/entitlements, subscription grants, overrides, and protected visibility. The documented one-time bootstrap tool and server role endpoint are implemented; the first role has not been provisioned in a real Auth project and deployed Worker secret configuration remains unverified. See `docs/super-admin-bootstrap.md` for the trusted operator procedure and secret handling.

| Requirement | Status | Acceptance direction |
|---|---|---|
| Vendor and Storefront management | **Pending** | Platform role, tenant-safe search, suspend/restore controls, and auditable actions. |
| Subscription, plan, pricing, and entitlement management | **Partially completed** | Audited database RPCs and Super Admin UI exist; Vendor billing UI and product-approved plans/prices remain. |
| Global feature controls and Vendor overrides | **Partially completed** | Audited RPCs and Super Admin UI exist; final product rules remain. |
| Payment management and MRR/revenue analytics | **Pending** | Platform subscription records only; define metrics and keep customer Order payments separate. |
| Announcements and support | **Pending** | Permissioned delivery and auditable support access. |
| Audit logs and global settings | **Pending** | Immutable/append-only where appropriate, actor/time/reason. |
| Payment gateway configuration | **Pending** | Masked secrets, test/live boundaries, secure rotation, connection checks. |

## K. Security, infrastructure, and launch

| Requirement | Status | Evidence or remaining work |
|---|---|---|
| Supabase authentication | **Completed** | Auth forms, server/browser clients, and auth-aware routes exist. |
| PostgreSQL tenant isolation, RLS, composite FKs | **Partially completed** | Broad RLS/FK coverage and SQL regression suites exist. Continue per-table audit for every remaining V1 domain and Storefront milestone. |
| Server-side permissions | **Partially completed** | Secure RPCs cover core paths; verify each future endpoint/RPC and avoid legacy Vendor-only scope inference before multi-Storefront rollout. |
| Cloudflare Workers production deployment | **Pending** | Adapter/build exists; production configuration/deployment not completed. |
| Cloudflare R2 image storage and safe cleanup | **Blocked** | Product-image upload configuration and safe cleanup remain absent; private `PAYMENT_PROOFS` binding is declared for payment proofs only. Payment-proof cleanup outbox/RPCs and a dry-run-default server-only Worker endpoint (Migration 0039) are implemented locally; production bucket/secrets/deployed cleanup execution remain outstanding. Preserve keys; no object deletion occurred. Require signed validation and a cleanup outbox/worker for image uploads. |
| Cloudflare Turnstile | **Pending** | No integration/configuration present. |
| Secure APIs and webhook verification | **Partially completed** | Subscription and Order APIs exist; continue endpoint, rate-limit, auth, replay, and tenant tests. |
| Mobile responsiveness and error handling | **Partially completed** | Foundation and feature UI states exist; run full device/accessibility acceptance. |
| Monitoring and production backups | **Pending** | Configure monitoring, alerting, backup/restore and incident procedures. |
| Full integration/security testing | **Partially completed** | SQL suites through 0024 plus forward-fix coverage and focused app tests exist. Remaining V1/multi-Storefront/security scenarios are tracked in milestones. |
| Brand identity and favicon | **Blocked** | Official brand mark approval is pending; this is a launch dependency, not a feature dependency. |
| Production configuration and launch verification | **Pending** | Require explicit production authorization and real operator-provided configuration. |

## Dependency-aware implementation milestones

| Order | Milestone | Current status | Depends on / completion gate |
|---:|---|---|---|
| 1 | Storefront catalogue isolation — Migration 0020 | **Completed** | Existing catalogue mapping, RLS, composite ownership, public projection, and tests verified. |
| 2 | Platform default Storefront entitlement — Migration 0021 | **Completed** | Local resolver fallback, onboarding/replacement capacity checks, explicit-zero behavior, and regression tests verified. |
| 3 | Storefront inventory isolation — Migrations 0022 and 0023 | **Completed** | Explicit Storefront owners/RPCs, app scoping, order-stock integration, SQL suite (37 assertions), app tests, build, and forward guard fix verified. |
| 4 | Storefront-specific Order/checkout isolation and five-state Order lifecycle — Migrations 0024–0027 | **Completed** | Storefront ownership required on all Order/payment/document tables; Storefront-scoped RPCs/checkout; five-state lifecycle; public Order projection fixes; SQL suite (90 assertions), app tests, build, and diff check verified. Simultaneous activation still gated by milestone 5. |
| 5 | Storefront settings, payment/delivery, branding, and switching isolation | **Completed (Migration 0030)** | Exact-Storefront settings RPC, delivery/pickup/fees, branding/theme/social/SEO editing and public presentation, Storefront-scoped payment methods, dashboard context selection, and 41 Stage 3 SQL assertions are verified. The one-active-Storefront-per-Vendor limit remains in force. |
| 6 | Enable multiple simultaneously active Storefronts | **Pending, gated** | Same-Vendor RLS and broader API/UI switching/concurrency acceptance are verified. The Orders UI stale-response race was fixed and regression-tested. Vendor-wide settings/customers remain accessible where designed. The production partial unique index remains installed. The approved higher-Storefront entitlement policy and final rollout review are still required; do not remove the current one-active constraint or enable multiple active Storefronts yet. |
| 7 | Customer management, WhatsApp workflows, and public-shopping completion | **Partially completed** | Customer order journey (refresh-safe checkout, Thank You, order-token invoices/receipts, WhatsApp handoff) and Vendor-wide customer model are implemented locally; dedicated customer management, broader WhatsApp communication, and remaining public-shopping acceptance remain. |
| 8 | AI Shopping Assistant | **Pending** | Storefront selection, secure cart/checkout, catalogue/availability source-of-truth APIs, provider/cost policy. |
| 9 | Sales growth, marketing, and integrations | **Pending** | Customer/Order flows, consent/privacy policy, attribution event schema, server-verified conversions. |
| 10 | Subscription Vendor UI, plans, and approved operational billing policy | **Partially completed** | Billing backend exists; commercial approval and safe UI/configuration needed. |
| 11 | Super Admin and gateway administration | **Partially completed** | Migrations 0031–0034, `/admin/subscriptions`, and the guarded first-admin bootstrap tool cover plan administration and trusted role lifecycle. Real Auth bootstrap and Worker secret readiness remain environment operations. Vendor management, gateway secret-management design, and remaining Super Admin workflows remain. |
| 12 | Production security, operations, and launch | **Pending** | R2/Turnstile/configuration, monitoring, backups, full verification, brand mark, and explicit production authorization. |

Milestones 7–11 may be developed in parallel only when their data/authorization dependencies are met. Preserve the order of isolation milestones 3–6.

## Implemented milestone technical specification: Storefront inventory isolation (Migrations 0022 and 0023)

> **Implementation status:** Implemented locally by Migration 0022 and forward Migration 0023. Retained as the scope and acceptance record; live schema now has required Storefront columns, explicit Storefront RPCs, and the corrected access trigger.

**Objective:** Make inventory reads, settings, movements, write RPCs, product-variant triggers, and dashboard/UI selection explicitly scoped to an authorized Storefront. Preserve current inventory balances and ledger history. Do not enable multiple active Storefronts.

### Verified current schema and data

- `public.inventory_items` currently stores `id`, `vendor_id`, nullable `storefront_id`, `variant_id`, tracking flag, on-hand/reserved quantities, low-stock threshold, and timestamps. Existing constraints include global variant identity/uniqueness plus Vendor/Storefront/variant relationships.
- `public.inventory_movements` stores `vendor_id`, nullable `storefront_id`, `variant_id`, optional `order_id`/`order_item_id`, movement type, quantity deltas and after-values, idempotency key, reason/note, actor, metadata, and timestamp. Movement types include opening stock, restock, manual adjustment, reservation/release, sale deduction, cancellation restore, and return restore.
- Migration 0013 added both Storefront columns, inherited mapping from variant → product for inventory roots and preserved movement links. It validates mappings and adds composite Storefront FKs. Migration 0014 added Storefront-access SELECT RLS and a trigger/helper that still resolves omitted Storefront IDs through a Vendor's Storefront; this legacy inference is unsafe once multiple active Storefronts exist.
- Current local data: 53 inventory items, 29 movements, 0 null Storefront IDs, 0 item/variant Storefront mismatches, and 0 movement/item/variant Storefront mismatches. M0022 must recheck these values immediately before migration and abort if unexpected rows appear; do not guess or rewrite ownership.
- `src/lib/inventoryOperations.ts` accepts an optional Storefront ID for inventory overview but `InventoryManager.tsx` currently calls it with Vendor ID only. Movement history queries by Vendor and optional variant, not Storefront. Stock/settings/bulk RPC client inputs contain variant IDs but no selected Storefront ID.
- M0007 RPCs are `adjust_inventory`, `update_inventory_settings`, and `bulk_adjust_inventory`; they lock/update inventory by variant and check Vendor `inventory:manage`. M0007 also has `create_inventory_item_for_variant`, an identity-change trigger, and `get_storefront_variant_availability`. M0014's general Storefront trigger checks Storefront assignment on writes, while read policies use `has_storefront_access`.
- `InventoryManager`, `StockAdjustmentModal`, `InventorySettingsModal`, and `InventoryHistoryModal` are the principal UI paths. `DashboardAnalytics` receives a Storefront ID; verify its inventory data originates from the currently selected Storefront rather than relying on RLS alone.

### Database migration requirements

1. Begin a transaction. Check Migration 0022 is the next unused number in both files and local history.
2. Recheck total/null/mismatched inventory rows and inspect archived Storefront relationships. Existing rows must retain IDs, quantities, reserved quantities, tracking settings, thresholds, movement IDs, deltas, reasons, idempotency keys, and Order/item references.
3. Reuse the existing `storefront_id`, composite unique targets, and M0013 FKs. Do not add duplicate ownership columns/FKs. If safe mapping remains valid, make `inventory_items.storefront_id` and `inventory_movements.storefront_id` `NOT NULL`; fail before this if any null or ambiguous data is found.
4. Ensure inventory identity guards include Storefront identity and cannot reassign an inventory item across Storefronts. Preserve valid historical movements for archived Storefronts; archive must not delete or remap ledger history.
5. Replace `create_inventory_item_for_variant` so new inventory inherits the exact `storefront_id` from `NEW` variant/product and inserts that explicit value. It must not infer an arbitrary Storefront from Vendor ID. Check same Vendor/Storefront ownership before insertion.
6. Update `adjust_inventory`, `update_inventory_settings`, and `bulk_adjust_inventory` (or use a compatible overload after examining clients) to bind every item to an authorized selected Storefront and require `has_storefront_permission(vendor_id, storefront_id, 'inventory:manage')`. Derive/validate Vendor and Storefront from trusted database rows; reject cross-Storefront variant IDs and malformed/mixed bulk payloads. Keep SECURITY DEFINER fixed search paths and minimum grants.
7. Keep direct client inventory writes unavailable. Preserve SELECT RLS through Storefront assignment. Add/update write triggers as needed so SECURITY DEFINER paths cannot bypass access. Do not broaden Vendor membership into implicit access to every Storefront.
8. Keep public availability as booleans only. Resolve the variant's exact Storefront and matching inventory row; never expose on-hand, reserved, threshold, or movement details publicly.
9. Preserve Order stock procedures and lock order. Order creation/reservation/deduction/release/restore must derive inventory Storefront from the Order/Order item/variant chain, retain idempotency, and remain transactional. Do not alter Order/financial history in this migration except a proven required function correction.
10. Consider Vendor defaults versus per-Storefront settings: `storefront_settings.default_low_stock_threshold` is already Storefront-specific and seeded from Vendor settings. Inventory UI reads `vendor_settings.default_low_stock_threshold`; switch to the selected Storefront setting where appropriate while preserving Vendor defaults for onboarding/new Storefront initialization. Do not silently overwrite existing thresholds.
11. Add indexes only when justified by scoped query plans; retain appropriate idempotency uniqueness. Do not alter subscription or Storefront-capacity policy.

### Application files and operations to inspect/update

- `src/lib/inventoryOperations.ts`: require Storefront-scoped overview and movements; pass selected Storefront ID to stock adjustment, settings, and bulk RPCs; validate response scope.
- `src/components/inventory/InventoryManager.tsx`: derive selected Storefront from the authenticated dashboard context, pass it through every load/action, reset state on selection changes, and prevent stale cross-Storefront modal data.
- `src/components/inventory/StockAdjustmentModal.tsx`, `InventorySettingsModal.tsx`, `InventoryHistoryModal.tsx`: propagate selected Storefront identity, retain permissions and error handling, and display only that Storefront's records.
- `src/components/dashboard/DashboardOverview.tsx` and `DashboardAnalytics.tsx`: verify selected Storefront stock/alerts and date analytics are scoped consistently.
- `src/components/products/ProductForm.tsx`/`ProductsManager.tsx`: verify variant creation trigger and inventory defaults after Storefront ownership; do not duplicate inventory rows or data.
- `src/components/orders/OrdersManager.tsx` and relevant Order creation/stock RPC migrations: verify selected Storefront Order stock flows and history selectors.
- Add/adjust generated database types if available, focused unit/API tests, and SQL regression suite. Do not modify existing applied migrations.

### Regression and acceptance criteria

- Existing inventory item/movement IDs, counts, balances, settings, and valid Order links remain unchanged by the migration.
- Product-variant creation inserts inventory in the exact owning Storefront; no ambiguous Vendor-only fallback remains.
- Authorized Storefront member with `inventory:manage` can read inventory/history, update settings, adjust stock, and bulk-adjust only that Storefront.
- An assigned member without `inventory:manage` cannot write. A Vendor member without assignment to the selected Storefront cannot read/write its inventory. Owner/admin behavior matches existing Storefront access helpers.
- Cross-Storefront and cross-Vendor variant/item/movement/Order references are rejected by RPC and composite FK/trigger; forged client Vendor/Storefront IDs do not bypass permission checks.
- Vendor A cannot inspect Vendor B inventory. Storefront A cannot see Storefront B stock or movement history even when both belong to the same Vendor and the user has access only to A.
- Bulk requests reject foreign/mixed Storefront items atomically, enforce size/duplicate rules, and use stable lock ordering to avoid deadlocks.
- Order reservation, sale deduction, cancellation release/restore, return restore, and duplicate/retry paths remain atomic and idempotent with Storefront-matched ledger entries.
- Public availability reports only `in_stock`/`purchasable` for an exact published Storefront product variant and never exposes numeric inventory values.
- Archived/deleted Storefront history remains preserved; no protected rows or Auth users are deleted. Capacity and the one-active-Storefront index remain unchanged.
- Run all relevant existing SQL suites through 0022, the new M0022 SQL suite and any forward fix coverage, inventory application tests, TypeScript check if available, production build, and `git diff --check`. Report exact counts.

### Migration safety and rollback considerations

- Review complete SQL and test SQL before apply. Use local database only, transactional DDL/data checks, no reset, no remote target, and no deletion.
- Migration should be forward-only. Rollback planning is limited to transaction rollback before commit/application. After apply, correct forward with a new migration; never edit/reapply an applied migration or use database reset.
- Preflight null/mismatch/duplicate checks must stop with clear counts and preserve all records. If mapping is ambiguous, stop and report instead of defaulting to the first Storefront.
- Preserve RLS, grants, fixed search paths, subscription billing separation, historical Order/financial data, and active-Storefront uniqueness.

## Implemented milestone technical specification: Storefront Order/checkout isolation (Migrations 0024–0027)

> **Implementation status:** Implemented locally by Migration 0024 and immutable forward Migrations 0025–0027. The one-active-Storefront limit remains enforced.

**Objective:** Make every Order, checkout, payment attempt/event, payment method, invoice, and receipt require exact Storefront ownership; replace legacy fulfillment statuses with the approved five-state Order lifecycle; and keep payment state independent from Order status.

### Verified Order schema and data

- `orders.storefront_id`, `order_items.storefront_id`, `order_status_history.storefront_id`, `order_payments.storefront_id`, `order_payment_events.storefront_id`, `invoices.storefront_id`, `receipts.storefront_id`, and `vendor_payment_methods.storefront_id` are all `NOT NULL` with same-Vendor Storefront composite FKs. `customers` remains Vendor-wide.
- Local data audit after apply: orders 4, order_items 4, order_status_history 16, order_payments 4, order_payment_events 1, invoices 4, receipts 1, vendor_payment_methods 1; zero null Storefront IDs; `orders.order_status` values observed `pending`, `cancelled`, `completed`; `orders.payment_status` values observed `unpaid`, `paid`.
- `orders.order_status` constrains `pending`, `processing`, `on_hold`, `completed`, `cancelled`. `orders.payment_status` constrains `unpaid`, `pending_confirmation`, `paid`. `orders.payment_public_config_snapshot` stores the authoritative public payment configuration snapshot. Legacy `fulfillment_status` is removed.

### Implemented lifecycle and security rules

- New Orders must start `pending`; `complete` requires `processing`; `put_on_hold` requires a reason; `resume_processing` requires `on_hold`; cancellation is allowed only from `pending`, `processing`, or `on_hold` before dispatch and requires a reason. Terminal statuses are `completed` and `cancelled`.
- Starting/resuming processing requires paid, COD-capable `allow_unpaid_fulfillment`, or an authorized `orders:fulfill_unpaid` override with reason. Status changes never change `payment_status`, `amount_paid_kobo`, or `paid_at`; payment confirmation never changes `order_status`.
- Public checkout uses service-role-only `create_public_storefront_order` through `/api/orders/checkout`; browser clients must not call `create_vendor_order`. Public Order documents use the authoritative payment-method snapshot fields and constrain payment proof submission to unpaid orders, reaching at most `pending_confirmation` without marking paid.
- Storefront access and Order financial-scope guards enforce active Storefront ownership, same-Storefront Order/payment relationships, and immutable ownership columns. `get_public_order`, `get_public_invoice`, and `get_public_receipt` are narrowly granted; payment-proof submission remains service-role-only.
- Bank Transfer proof upload/download/rejection is implemented through Migrations 0036–0037 and authenticated Worker routes over private R2; Migration 0039 adds a private cleanup outbox and server-only dry-run-default Worker cleanup route with conservative retention and recheck-before-delete. Production bucket/credential/cleanup-secret provisioning and deployed end-to-end proof/cleanup verification remain outstanding, and no production cleanup occurred. The financial-scope forward guard was corrected in 0037 without editing applied 0036.

## Verification record

Phase 2 Stage 3 (Migration 0030), same-Vendor isolation, API/UI request-race acceptance, the Super Admin subscription control centre, customer order journey (Migration 0038 plus application integration), bank-transfer payment proofs/Vendor payment review (Migrations 0036–0037), and safe orphan payment-proof cleanup outbox/Worker code (Migration 0039) are complete locally. Final rollback-only verification passed **all 23 SQL suites with 0 failures (939 PASS assertions observed)**; `0033` is no longer state-blocked and verifies existing local bootstrap preservation with **11 PASS**, and focused suites `0039` (**30 PASS**), `0036` (**51 PASS**), `0038` (**20 PASS**), `0024` (**104 PASS**), and `0031` (**27 PASS**) all passed. All **13 application scripts passed (77 tests, 0 failed)**, `npm run build` passed (**10 prerendered routes**), and `git diff --check` passed with line-ending warnings. No standalone TypeScript check is configured. Migrations 0033–0039 are applied locally only; no remote change, database reset, production cleanup, or R2 object deletion occurred, plans/prices remain unseeded, the one-active-Storefront index remains installed, and production R2 bucket/credential/cleanup-secret provisioning and deployed proof/cleanup verification remain outstanding. Milestone 6 stays gated on an approved higher-Storefront offering and final activation review; Vendor billing UI and broader WhatsApp ordering/communication and customer management remain outstanding.
