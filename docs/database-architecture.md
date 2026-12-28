# Zụta — Database Architecture

> Architecture reference and approved database decisions
> Status: Approved design, implemented incrementally by the immutable migrations recorded in `PROGRESS.md`; local history verified through Migration 0037
> Database: Supabase PostgreSQL  
> Runtime: Cloudflare Workers / Astro  
> Currency default: Nigerian Naira (NGN)

## 1. Purpose and Scope

This document defines the approved database architecture for Zụta, a multi-tenant WhatsApp commerce SaaS for Nigerian Vendors. Its original design sections remain useful, but the actual schema at any point is established by the ordered migrations and must be inspected before implementation. Migration/test/application status is tracked in `PROGRESS.md` and `docs/v1-master-execution-plan.md`.

It covers:

- Vendor accounts, ownership, Storefronts, Vendor team membership, and Storefront assignments.
- A complete ecommerce catalog: simple, variable, and future-compatible digital products.
- Tenant-isolated inventory with a transaction-safe stock ledger.
- Customers, orders, delivery information, and order snapshots.
- Customer order payments for online storefronts, WhatsApp ordering, and offline/manual payments.
- Invoices and receipts with hashed public access tokens.
- Platform subscription billing through Paystack, kept separate from customer order payments.
- Supabase Row Level Security (RLS), secure database functions, indexing, and implementation sequencing.

Do not treat this file as evidence that a feature or migration has or has not been implemented. Verify repository files and the target database. This document contains no credentials; never add secrets here.

### Approved Product Decisions

1. Simple and digital products use one hidden default variation internally so every purchasable item has consistent pricing, SKU, inventory, and order-line handling.
2. Stock is reserved when an Order is created. It is deducted only when payment is confirmed. Reservations for `pending` unpaid Orders are released on cancellation or reservation expiry. Once an Order moves into `processing`, `on_hold`, or `completed`, its reservation is protected until payment is confirmed or the Order is cancelled.
3. Authorized vendors may manually confirm offline payments through a secure, audited function that records the actor, timestamp, previous state, new state, and payment method. Payment confirmation updates payment, stock-deduction, invoice, and receipt records; it never advances or resets `order_status`.
4. Platform subscription payments and customer order payments are separate domains:
   - Paystack initially handles only vendor subscription payments to Zụta.
   - Customer orders support bank transfer, cash on delivery, and vendor-configured payment instructions.
   - Customer payments are not assumed to pass through Zụta's Paystack account.
   - Future online payment gateways for customer orders can be added behind the same order-payment abstraction.
5. One canonical owner per vendor. Future staff are represented through `vendor_members`.
6. Previously used storefront slugs are permanently reserved.
7. Delivery starts with configurable flat delivery fees.
8. Order fulfillment and payment are independent lifecycles. The approved five-state Order lifecycle is `pending`, `processing`, `on_hold`, `completed`, and `cancelled`. Cash-on-delivery Orders can be started, paused/resumed, and completed while payment remains unpaid when the authoritative Order snapshot has `allow_unpaid_fulfillment = true`. Bank-transfer and custom-instruction Orders require confirmed payment before starting/resuming processing or completion unless an authorized user explicitly overrides this with an audited reason and the required permission.
9. Orders, Order items, Order status history, payment attempts/events, invoices, receipts, and Vendor payment methods belong to exactly one Storefront and carry a required `storefront_id`. Cross-Storefront order access and references are rejected by same-Vendor/same-Storefront composite foreign keys, triggers, RLS, and Storefront-scoped RPC signatures. Customers remain Vendor-wide.

---

## 2. Database Conventions

### 2.1 Schema and Naming

- Application tables live in the `public` schema.
- Table names are plural snake_case (`product_variants`, `order_payments`).
- Column names are singular snake_case.
- Primary keys are `id uuid` with `gen_random_uuid()`.
- Timestamps are `timestamptz` and use `now()` defaults.
- Money is stored in kobo as `bigint` (`price_kobo`, `total_kobo`, etc.). No floating-point values are used for money.
- Default currency is `text` with `NGN` as the initial allowed value. Currency checks can be relaxed later for expansion.
- Finite statuses use checked `text` columns rather than PostgreSQL enum types. This keeps early-stage status changes simpler while preserving database validation.
- Every tenant-owned table has `vendor_id uuid NOT NULL` and an RLS policy derived from it.
- Child tables use composite foreign keys such as `(vendor_id, product_id)` referencing `(vendor_id, id)` on the parent where practical. This prevents cross-tenant relationships at the database level.
- Normalized values such as slugs and phone numbers are stored in canonical form:
  - Slugs are lowercase, trimmed, and restricted to `^[a-z0-9]+(?:-[a-z0-9]+)*$`.
  - Phone numbers are stored as supplied and as normalized E.164 values where relevant.
- Mutable tables include `created_at` and `updated_at`; immutable event/ledger tables include `created_at` only.
- Soft deletion is used where records may be referenced historically. Financial records and order snapshots are never hard-deleted during normal operation.

### 2.2 Ownership and Actor Conventions

- `vendors.owner_user_id` is the single canonical owner of a vendor account.
- A user may own more than one vendor account.
- `vendor_members` stores non-owner staff accounts and future permission grants. The owner has implicit full access and is not duplicated in `vendor_members`.
- If ownership transfer is needed, a secure function atomically updates `vendors.owner_user_id`, adjusts memberships, and writes audit information.
- Auth users are represented by `auth.users`; application data references `auth.users(id)` and never copies credentials or authentication secrets.

### 2.3 Data Integrity Rules

- A simple or digital product must have exactly one active default variation.
- A variable product must have no default variation and must be purchased through a specific active variation.
- Duplicate variation combinations for a product are prevented by a canonical `variant_key` with a unique constraint on `(product_id, variant_key)`.
- A published/purchasable variation must have its own SKU. Draft products may temporarily have incomplete SKUs.
- SKUs are unique per vendor, case-insensitively, among non-deleted variations.
- Order items store immutable snapshots of names, variation options, SKU, pricing, image key, weight, dimensions, and product type at the time of purchase.
- Client-submitted prices, totals, shipping fees, stock quantities, and vendor ownership are never trusted. Secure functions derive them from the database.
- Inventory quantities and low-stock thresholds are never exposed to public storefront clients.
- `orders.order_status` and `orders.payment_status` are independent columns. `order_status` uses the approved five-state lifecycle (`pending`, `processing`, `on_hold`, `completed`, `cancelled`); `payment_status` uses `unpaid`, `pending_confirmation`, or `paid`. No database constraint requires payment before fulfillment; method-specific processing/completion gate rules are enforced by secure order functions.
- A processing COD order retains its stock reservation throughout fulfillment. The reservation-expiry job only processes `pending` orders whose `payment_status <> 'paid'`.
- The payment-method snapshot on `orders` (including `payment_public_config_snapshot`) is authoritative for unpaid-fulfillment gating. `allow_unpaid_fulfillment = true` is valid only when the method type is `cash_on_delivery`, enforced by database checks on `vendor_payment_methods` and `orders` (`payment_method_type_snapshot = 'cash_on_delivery'`); `order_payments` has no such flag and its `method_type` must match the Order snapshot.
- `order_payments.is_current` identifies each order's current payment attempt. At most one attempt per order is current, the current attempt's method snapshot must match the order snapshot, and replacement/method switching is allowed only while the order is `pending`, unpaid, and has no confirmed payment. Snapshots are frozen after processing starts, payment confirmation, or cancellation.
- At most one order payment can be `confirmed` per order in the initial full-payment scope; only the current attempt is eligible for confirmation.
- Every Order, order item, order status-history row, payment attempt/event, payment method, invoice, and receipt requires an active Storefront owned by the same Vendor; `customers` remains Vendor-wide.
- Every tenant-owned parent table referenced by a composite foreign key has a matching unique target on `(vendor_id, id)`, plus any specialized target described in its section (for example `(vendor_id, product_id, id)` for product variants).
- Transactions that lock multiple existing rows acquire locks in the global order defined in Section 5.5: `webhook_events` (when applicable) → `orders` → `order_payments` → `inventory_items` in ascending `variant_id` order → `invoices` → `receipts`. Platform subscription billing uses its own chain: `webhook_events` → `subscription_payments` → `vendor_subscriptions`.
- Manual offline payment confirmation, including COD cash collection, is an authorized vendor attestation recorded with actor, timestamp, snapshot method, and note/reference. The database cannot independently verify physical cash or off-band bank settlement.

---

## 3. Complete Table Inventory

The initial architecture contains **34 tables**, grouped into seven domains. Later migrations add operational tables defined in their domain sections, including `platform_admin_bootstrap` and `order_payment_proofs`; the ordered migrations remain authoritative for the full current schema.

### 3.1 Identity, Tenancy, and Storefront (7 tables)

#### 1. `profiles`

User-level profile linked one-to-one with Supabase Auth.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | References `auth.users(id)` on delete cascade |
| `full_name` | `text` | Nullable |
| `avatar_storage_key` | `text` | Cloudflare R2 object key |
| `phone` | `text` | Optional contact number |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- A user can select and update only their own profile.
- Created by an auth trigger when a new Supabase Auth user is created.

#### 2. `vendors`

Tenant/business account and ownership root.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Tenant ID |
| `owner_user_id` | `uuid` | References `auth.users(id)` on delete restrict |
| `business_name` | `text` | Internal/legal business name |
| `status` | `text` | `pending`, `active`, `suspended`, `closed` |
| `country_code` | `text` | Default `NG` |
| `default_currency` | `text` | Default `NGN` |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |
| `closed_at` | `timestamptz` | Nullable |

- One canonical owner per vendor; one user can own multiple vendors.
- Ownership, status, and billing-sensitive fields are not directly updatable by authenticated clients.
- Vendor creation and ownership transfer occur through secure functions.

#### 3. `vendor_profiles`

One-to-one private business profile.

| Column | Type | Notes |
|---|---|---|
| `vendor_id` | `uuid` PK | References `vendors(id)` on delete cascade |
| `description` | `text` | Business description |
| `contact_email` | `text` | Private/internal contact |
| `contact_phone` | `text` | Private/internal contact |
| `whatsapp_number` | `text` | Normalized business WhatsApp number |
| `address_line1`, `address_line2` | `text` | Business address |
| `city`, `state` | `text` | Nigerian state/city |
| `country_code` | `text` | Default `NG` |
| `logo_storage_key` | `text` | R2 object key |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

#### 4. `vendor_settings`

One-to-one operational settings.

| Column | Type | Notes |
|---|---|---|
| `vendor_id` | `uuid` PK | References `vendors(id)` on delete cascade |
| `timezone` | `text` | Default `Africa/Lagos` |
| `order_number_prefix` | `text` | Default `ZN` |
| `invoice_number_prefix` | `text` | Default `INV` |
| `receipt_number_prefix` | `text` | Default `RCP` |
| `reservation_expiry_minutes` | `integer` | Default reservation window |
| `default_low_stock_threshold` | `integer` | Vendor default for new tracked items |
| `flat_delivery_fee_kobo` | `bigint` | Default flat delivery fee |
| `free_delivery_threshold_kobo` | `bigint` | Nullable |
| `delivery_enabled` / `pickup_enabled` | `boolean` | Checkout options |
| `invoice_due_days` | `integer` | Default invoice due period |
| `invoice_terms` | `text` | Default invoice terms/footer |
| `notification_preferences` | `jsonb` | Validated server-side |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Flat delivery fee is the approved initial delivery model. Delivery-zone tables are deferred.

#### 5. `vendor_members`

Future staff accounts and permissions.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Membership record |
| `vendor_id` | `uuid` | References `vendors(id)` on delete cascade |
| `user_id` | `uuid` | References `auth.users(id)` on delete cascade |
| `role` | `text` | `admin`, `manager`, `staff` |
| `status` | `text` | `invited`, `active`, `suspended`, `removed` |
| `permissions` | `jsonb` | Future granular permission overrides |
| `invited_by_user_id` | `uuid` | References `auth.users(id)` on delete set null |
| `invited_at`, `joined_at` | `timestamptz` | Nullable |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(vendor_id, user_id)`.
- Owner membership is implicit through `vendors.owner_user_id`; the owner cannot be removed through this table.
- Initial UI may not expose invitations, but the table and RLS helpers support future staff access.

#### 6. `storefronts`

One-to-one public storefront configuration and unique slug.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Storefront record |
| `vendor_id` | `uuid` | Unique; references `vendors(id)` on delete cascade |
| `slug` | `text` | Globally unique, normalized, permanent history protection |
| `status` | `text` | `draft`, `published`, `suspended`, `disabled` |
| `display_name`, `tagline`, `about` | `text` | Public-facing content |
| `logo_storage_key`, `banner_storage_key` | `text` | R2 object keys |
| `brand_primary_color`, `brand_accent_color` | `text` | Validated hex colors |
| `theme_key` | `text` | Future storefront theme identifier |
| `whatsapp_number`, `contact_email`, `contact_phone` | `text` | Public contact details |
| `social_links` | `jsonb` | Validated links |
| `announcement` | `text` | Optional storefront banner |
| `shipping_policy`, `return_policy` | `text` | Public policy text |
| `seo_title`, `seo_description` | `text` | SEO metadata |
| `published_at` | `timestamptz` | Nullable |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- A vendor can exist and take WhatsApp/manual orders without publishing a storefront.
- Slug changes are performed only through a secure function. The previous slug is inserted into `reserved_slugs` permanently in the same transaction.
- A trigger rejects any slug already present in `reserved_slugs`.

#### 7. `reserved_slugs`

System and permanently retained slug protection.

| Column | Type | Notes |
|---|---|---|
| `slug` | `text` PK | Normalized reserved slug |
| `reason` | `text` | `system`, `previous_storefront`, `manual` |
| `previous_vendor_id` | `uuid` | Nullable; references `vendors(id)` on delete set null |
| `note` | `text` | Optional internal explanation |
| `created_at` | `timestamptz` | Reservation timestamp |

- Seeded reserved values include routes such as `admin`, `api`, `app`, `dashboard`, `login`, `signup`, `store`, `products`, `orders`, `checkout`, `support`, `docs`, `terms`, `privacy`, `www`, `assets`, and similar system identifiers.
- No public or authenticated direct table access is required; availability checks use a secure function.
- Rows are never deleted through application code.

---

### 3.2 Catalog (11 tables)

#### 8. `categories`

Tenant-scoped product categories with optional hierarchy.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Category ID |
| `vendor_id` | `uuid` | References `vendors(id)` on delete cascade |
| `parent_id` | `uuid` | Nullable self-reference, same tenant enforced |
| `name` | `text` | Required |
| `slug` | `text` | Unique per Storefront among active records |
| `description` | `text` | Optional |
| `image_storage_key` | `text` | Optional R2 key |
| `position` | `integer` | Display order |
| `is_active` | `boolean` | Active flag |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |
| `deleted_at` | `timestamptz` | Soft deletion |

- UNIQUE `(vendor_id, id)` supplies the composite target for same-tenant category references.
- Composite self-reference `(vendor_id, parent_id)` references `categories(vendor_id, id)` and prevents cross-tenant parents.
- A trigger prevents cyclic parent relationships.

#### 9. `tags`

Free-form tenant-scoped product tags.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Tag ID |
| `vendor_id` | `uuid` | References `vendors(id)` |
| `name` | `text` | Display name |
| `slug` | `text` | Unique per Storefront among non-deleted tags |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |
| `deleted_at` | `timestamptz` | Soft deletion |

- UNIQUE `(vendor_id, id)` supplies the composite target for `product_tags` references.

#### 10. `product_tags`

Many-to-many product/tag join.

| Column | Type | Notes |
|---|---|---|
| `vendor_id` | `uuid` | Tenant scope |
| `product_id` | `uuid` | Composite FK with vendor |
| `tag_id` | `uuid` | Composite FK with vendor |
| `created_at` | `timestamptz` | Timestamp |

- Primary key or unique constraint on `(product_id, tag_id)`.
- Composite tenant FKs `(vendor_id, product_id)` → `products(vendor_id, id)` and `(vendor_id, tag_id)` → `tags(vendor_id, id)` prevent connecting another vendor's product or tag.

#### 11. `products`

Core product record for simple, variable, and future digital products.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Product ID |
| `vendor_id` | `uuid` | References `vendors(id)` on delete cascade |
| `category_id` | `uuid` | Nullable; same-tenant composite FK |
| `name` | `text` | Required |
| `slug` | `text` | Unique per Storefront |
| `product_type` | `text` | `simple`, `variable`, `digital` |
| `status` | `text` | `draft`, `published`, `archived` |
| `visibility` | `text` | `public`, `hidden` |
| `is_featured` | `boolean` | Featured flag |
| `short_description`, `description` | `text` | Sanitized at render; plain text/Markdown |
| `min_price_kobo`, `max_price_kobo` | `bigint` | Cached effective price range maintained by trigger |
| `currency` | `text` | Default `NGN` |
| `search_vector` | `tsvector` | Maintained search index |
| `published_at` | `timestamptz` | Nullable |
| `archived_at` | `timestamptz` | Nullable |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` supplies the composite target for child tables and order snapshots.
- Composite FK `(vendor_id, category_id)` → `categories(vendor_id, id)` keeps category references tenant-consistent.
- Archive (`status = 'archived'`) is the normal soft-delete mechanism for products. Products referenced by order items cannot be hard-deleted.
- Public visibility requires an active vendor, a published storefront, `status = 'published'`, and `visibility = 'public'`.
- Product type transitions are restricted by function/trigger rules. A variable product cannot become simple while active variations exist, and a product with order history cannot change type in a way that invalidates snapshots.
- The price range is a denormalized cache only; checkout always reads variation prices directly.

#### 12. `product_attributes`

Vendor-defined attribute definitions such as Size, Colour, Material, or Storage.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Attribute ID |
| `vendor_id` | `uuid` | References `vendors(id)` |
| `name` | `text` | Display name, e.g. `Colour` |
| `slug` | `text` | Unique per Storefront |
| `input_type` | `text` | `select`, `color` (future types possible) |
| `unit` | `text` | Optional, e.g. `GB` |
| `position` | `integer` | Display order |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` supplies the composite target for attribute-value and product-option references.

#### 13. `product_attribute_values`

Reusable vendor-defined values for an attribute.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Value ID |
| `vendor_id` | `uuid` | Tenant scope |
| `attribute_id` | `uuid` | Composite FK to same-tenant attribute |
| `value` | `text` | Display value, e.g. `Red`, `Medium` |
| `slug` | `text` | Tenant/attribute normalized value key |
| `color_hex` | `text` | Optional for color swatches |
| `position` | `integer` | Display order |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(attribute_id, slug)`.
- UNIQUE `(vendor_id, id)` supplies the composite target for product option-value and variant combination references.
- Composite FK `(vendor_id, attribute_id)` → `product_attributes(vendor_id, id)` keeps attribute references tenant-consistent.
- Values can be reused across products belonging to the same Storefront.

#### 14. `product_options`

Attributes enabled on a specific product.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Product option ID |
| `vendor_id` | `uuid` | Tenant scope |
| `product_id` | `uuid` | Composite FK to product |
| `attribute_id` | `uuid` | Composite FK to attribute |
| `position` | `integer` | Display order |
| `created_at` | `timestamptz` | Timestamp |

- Unique `(product_id, attribute_id)` and UNIQUE `(vendor_id, id)`.
- Composite FKs `(vendor_id, product_id)` → `products(vendor_id, id)` and `(vendor_id, attribute_id)` → `product_attributes(vendor_id, id)` keep both references tenant-consistent.
- A variable product can offer multiple attributes (for example Size, Colour, Material, Storage).
- Trigger checks that the attribute value selected for an option belongs to the same attribute as the product option.

#### 15. `product_option_values`

Values allowed for each product option.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Product option value ID |
| `vendor_id` | `uuid` | Tenant scope |
| `product_option_id` | `uuid` | Composite FK to product option |
| `attribute_value_id` | `uuid` | Composite FK to attribute value |
| `position` | `integer` | Display order |
| `created_at` | `timestamptz` | Timestamp |

- Unique `(product_option_id, attribute_value_id)`, UNIQUE `(vendor_id, id)`, and UNIQUE `(vendor_id, product_option_id, attribute_value_id)`.
- Composite FKs `(vendor_id, product_option_id)` → `product_options(vendor_id, id)` and `(vendor_id, attribute_value_id)` → `product_attribute_values(vendor_id, id)` keep references tenant-consistent; the composite unique key also lets variant option values prove that a value is enabled for the product option.
- Trigger ensures the attribute value belongs to the same vendor and to the attribute referenced by the product option.

#### 16. `product_variants`

Every purchasable product unit. Simple and digital products have one hidden default variation; variable products have one variation per combination.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Variation ID |
| `vendor_id` | `uuid` | Tenant scope |
| `product_id` | `uuid` | Composite FK to product |
| `name` | `text` | Generated/display variation name |
| `sku` | `text` | Independent SKU; required before publication |
| `price_kobo` | `bigint` | Regular price, non-negative |
| `sale_price_kobo` | `bigint` | Nullable; non-negative and below regular price |
| `weight_grams` | `integer` | Nullable; used for delivery calculations |
| `length_cm`, `width_cm`, `height_cm` | `numeric(8,2)` | Nullable dimensions |
| `is_default` | `boolean` | True only for the single hidden variation of simple/digital products |
| `is_active` | `boolean` | Active for checkout/display |
| `position` | `integer` | Display order |
| `variant_key` | `text` | Canonical combination key; `__default__` for default variation |
| `deleted_at` | `timestamptz` | Soft deletion |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

Rules enforced by constraints/triggers/functions:

- UNIQUE `(vendor_id, id)` and UNIQUE `(vendor_id, product_id, id)` supply composite targets for inventory, order-item, variant-option, and image references.
- Composite FK `(vendor_id, product_id)` → `products(vendor_id, id)` keeps product ownership tenant-consistent.
- Unique `(product_id, variant_key)` prevents duplicate variation combinations.
- Unique case-insensitive SKU per Storefront among non-deleted variations.
- Partial unique index allows at most one active default variation per product.
- Simple and digital products must have exactly one default variation with no option values.
- Variable products have no default variation; each variation must include one value for every product option.
- `sale_price_kobo` must be lower than `price_kobo` when present.
- Effective selling price is calculated server-side as `COALESCE(sale_price_kobo, price_kobo)`.
- Variation images are linked through `product_images.variant_id`.
- Stock lives in `inventory_items`, not on this table, so public product queries cannot expose private inventory quantities.

#### 17. `product_variant_option_values`

Normalized attribute combination for each variation.

| Column | Type | Notes |
|---|---|---|
| `vendor_id` | `uuid` | Tenant scope |
| `variant_id` | `uuid` | Composite FK to variant |
| `product_option_id` | `uuid` | Composite FK to product option |
| `attribute_value_id` | `uuid` | Composite FK to attribute value |
| `created_at` | `timestamptz` | Timestamp |

- Primary key `(variant_id, product_option_id)` enforces exactly one value per attribute on a variation; UNIQUE `(vendor_id, variant_id, product_option_id)` supports tenant-consistent composite references.
- Composite FKs `(vendor_id, variant_id)` → `product_variants(vendor_id, id)`, `(vendor_id, product_option_id)` → `product_options(vendor_id, id)`, `(vendor_id, attribute_value_id)` → `product_attribute_values(vendor_id, id)`, and `(vendor_id, product_option_id, attribute_value_id)` → `product_option_values(vendor_id, product_option_id, attribute_value_id)` prevent cross-tenant, cross-product, or disabled option values at the database level.
- Trigger validation ensures the option belongs to the variant's product and the attribute value belongs to the same attribute referenced by that product option.
- Triggers recompute the parent `variant_key` from all values in a deterministic order.
- Deferred constraint checks ensure a variable variation is complete before publication.

#### 18. `product_images`

Ordered product gallery images and optional variation-specific images.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Image record |
| `vendor_id` | `uuid` | Tenant scope |
| `product_id` | `uuid` | Composite FK to product |
| `variant_id` | `uuid` | Nullable; composite FK to variation on same product |
| `r2_key` | `text` | Cloudflare R2 object key |
| `alt_text` | `text` | Accessibility/sanitized text |
| `mime_type` | `text` | Validated image MIME type |
| `width_px`, `height_px` | `integer` | Optional metadata |
| `size_bytes` | `integer` | Validated upload size |
| `position` | `integer` | Ordering within gallery/variation |
| `is_primary` | `boolean` | Primary image flag |
| `deleted_at` | `timestamptz` | Soft deletion |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Composite FK `(vendor_id, product_id)` → `products(vendor_id, id)` and composite FK `(vendor_id, product_id, variant_id)` → `product_variants(vendor_id, product_id, id)` ensure a variation image belongs to the same vendor and product.
- Gallery images have `variant_id = NULL`; variation-specific images reference a variation belonging to the same product and tenant.
- Partial unique indexes limit one primary gallery image per product and one primary image per variation.
- Upload validation happens server-side before creating records; records store keys, not raw files.

---

### 3.2.1 Storefront catalogue ownership (Migration 0020)

Migration 0020 makes catalogue ownership explicit and required on all 11 catalogue tables: `categories`, `tags`, `product_tags`, `product_attributes`, `product_attribute_values`, `products`, `product_options`, `product_option_values`, `product_variants`, `product_variant_option_values`, and `product_images`.

- Every row has a non-null `storefront_id` and a composite `(vendor_id, storefront_id)` reference to the owning Storefront. Existing Migration 0013 mappings are retained; Migration 0020 validates root and child relationships before applying the not-null boundary. Existing IDs, links, and image keys are preserved.
- Composite foreign keys bind categories, tags, attributes, products, options, option values, variants, variant-option links, and image metadata to parents from the same Vendor and Storefront. Products are never copied or shared between Storefronts.
- Category and product slugs, tag and attribute slugs, and case-insensitive variant SKUs are unique within a Storefront. The existing global primary IDs and Order snapshots remain unchanged.
- Authenticated reads require assigned Storefront access. Writes require the existing `catalog:manage` permission and an active, non-archived Storefront; an additional ownership guard prevents reassignment after creation. Existing Order read policies remain available for historical Order references.
- Anonymous callers cannot read raw catalogue tables. `get_public_storefront_catalog(slug)` returns only a safe product and variant projection for the exact published, non-archived Storefront of an active Vendor. Migration 0029 excludes digital products server-side (`product_type in ('simple', 'variable')`) and adds only `in_stock` and `purchasable` booleans to each projected variant through the existing Storefront availability helper. It omits private fields, inventory quantities, image keys, and internal variation data. The safe payment-method view is also scoped to that Storefront.
- Migration 0028 adds `get_public_storefront(slug)` for the safe Storefront identity projection used by public pages. It is a fixed-search-path `SECURITY DEFINER` function executable by `anon` and `authenticated`, returning only `id`, `vendor_id`, `display_name`, `tagline`, `about`, and `status` for a published, non-deleted Storefront of an active Vendor. It does not widen raw `storefronts` table access.
- Migration 0029 adds `get_public_storefront_settings(slug)` for a curated public settings projection with the same predicate and fixed-search-path `SECURITY DEFINER` restrictions. It returns only approved Storefront content/contact/branding/SEO fields plus delivery/pickup flags, flat fee, and optional free-delivery threshold; effective WhatsApp uses the Storefront override with Vendor-profile fallback. Private Storefront and Storefront-settings fields and storage keys are omitted, and raw anonymous access to `storefront_settings` and `vendor_profiles` remains absent.
- Dashboard product operations and Order product selectors explicitly filter by the selected Storefront. Public catalogue display uses the curated RPC. RLS and composite constraints remain the final enforcement layer.
- Product-image metadata and relationships are Storefront-scoped. Existing Cloudflare R2 object keys were left untouched; image upload and safe object cleanup remain unimplemented pending R2 configuration and an authorized cleanup worker/outbox.
- Migration 0020 does not relax the one-active-Storefront-per-Vendor index. Orders/checkout and settings isolation remain required before simultaneous active Storefronts can be enabled; inventory isolation is documented below.

### 3.3 Inventory (2 tables)

#### 19. `inventory_items`

Current stock position for each variation.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Inventory record |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required Storefront owner; composite FK with `vendor_id` |
| `variant_id` | `uuid` | Unique per variation; composite FK to `product_variants` |
| `track_inventory` | `boolean` | Default true; false for non-tracked/digital items |
| `quantity_on_hand` | `integer` | Non-negative |
| `quantity_reserved` | `integer` | Non-negative and not greater than on-hand |
| `low_stock_threshold` | `integer` | Nullable, non-negative |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)`, UNIQUE `(variant_id)`, and UNIQUE `(vendor_id, variant_id)`.
- Composite FK `(vendor_id, variant_id)` → `product_variants(vendor_id, id)` and Migration 0013's Storefront composite FK keep stock ownership tenant- and Storefront-consistent.
- Created automatically when a variation is created; Migration 0022 inserts the exact product/variant Storefront and never infers one from Vendor ID.
- Available quantity is calculated as `quantity_on_hand - quantity_reserved`.
- Low-stock condition for tracked items: available quantity is greater than zero and less than or equal to `low_stock_threshold` (or the Storefront default/Vendor fallback if null). Out-of-stock: available quantity is zero or less.
- When `track_inventory = false`, checkout ignores stock and never creates reservation/deduction movements.
- Quantities and thresholds are accessible only through assigned Storefront access; direct client writes are unavailable.

#### 20. `inventory_movements`

Immutable ledger of every stock change.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Movement ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required Storefront owner; preserved for archived history |
| `variant_id` | `uuid` | Composite FK to `inventory_items(vendor_id, variant_id)` |
| `order_id` | `uuid` | Nullable; composite FK to same-tenant order |
| `order_item_id` | `uuid` | Nullable; same-order composite FK to `order_items` and must match `variant_id` |
| `movement_type` | `text` | `opening_stock`, `restock`, `manual_adjustment`, `reservation`, `reservation_release`, `sale_deduction`, `cancellation_restore`, `return_restore` |
| `on_hand_delta` | `integer` | Signed change to on-hand quantity |
| `reserved_delta` | `integer` | Signed change to reserved quantity |
| `on_hand_after` | `integer` | Non-negative snapshot after movement |
| `reserved_after` | `integer` | Non-negative snapshot after movement; not above on-hand |
| `idempotency_key` | `text` | Unique when present; prevents duplicate order stock effects |
| `reason` | `text` | Optional short reason/code |
| `note` | `text` | Optional detail |
| `actor_type` | `text` | `vendor`, `system`, `gateway` |
| `actor_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `metadata` | `jsonb` | Optional structured context |
| `created_at` | `timestamptz` | Timestamp |

- At least one delta must be non-zero.
- CHECK `(order_item_id IS NULL OR order_id IS NOT NULL)`; an item-level movement must name its order.
- Composite FK `(vendor_id, variant_id)` → `inventory_items(vendor_id, variant_id)` keeps stock records tenant-consistent.
- Composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` keeps order-level movements tenant-consistent when `order_id` is present.
- Composite FK `(vendor_id, order_id, order_item_id)` → `order_items(vendor_id, order_id, id)` ensures an item movement references an item in the same order and tenant.
- Composite FK `(vendor_id, order_item_id, variant_id)` → `order_items(vendor_id, id, variant_id)` ensures an item movement uses that order item's variation.
- Movements are insert-only; authenticated clients have no update/delete privileges.
- Only secure inventory functions insert movements.
- Unique idempotency keys such as `order_item:{id}:reservation`, `order_item:{id}:sale`, `order_item:{id}:release`, and `order_item:{id}:restore` prevent duplicate stock effects.

##### Storefront inventory ownership (Migrations 0022 and 0023)

- Migration 0022 rechecked existing ownership and made both `inventory_items.storefront_id` and `inventory_movements.storefront_id` `NOT NULL`, reusing the existing Migration 0013 Storefront columns/composite foreign keys. It added `inventory_movements_storefront_created_idx` for Storefront history reads. Existing IDs, quantities, reservations, thresholds, deltas, reasons, idempotency keys, and Order/item links were preserved.
- Inventory identity guards prevent changing Vendor, Storefront, or variation after creation. New inventory inherits the exact product/variation Storefront; no Vendor-only fallback exists for inventory records.
- The access helper rejects null Storefronts. Migration 0023 corrected the general Storefront write trigger so its inventory-specific `new.storefront_id` check runs only for inventory tables; tables without that column, including `storefronts`, remain safe.
- Public RPCs require explicit Storefront scope and `inventory:manage`: `adjust_inventory(p_storefront_id, p_variant_id, ...)`, `update_inventory_settings(p_storefront_id, p_variant_id, ...)`, and `bulk_adjust_inventory(p_storefront_id, p_items)`. The Storefront must be active/non-archived. Items are locked by exact Vendor/Storefront/variant; bulk operations reject malformed, empty, duplicate, over-limit, or foreign/mixed items and apply atomically with deterministic row-lock order. Legacy Vendor-only overloads were dropped, and direct client writes remain unavailable.
- `get_storefront_variant_availability` resolves the variant's exact Storefront and matching inventory row and exposes only `in_stock`/`purchasable` booleans, never quantities or thresholds.
- Order creation and order-stock functions derive the exact Storefront from the Order/item/variant chain. Reservation, payment deduction, cancellation release/restoration, and return restoration remain transactional and idempotent with Storefront-matched movements.
- The dashboard inventory overview, history, adjustment/settings modals, and low-stock alerts require the selected active Storefront. Threshold reads use `storefront_settings.default_low_stock_threshold`, fall back to `vendor_settings`, then `5`; response Vendor/Storefront/variant identities are validated. See `PROGRESS.md` for the full verification record.

---

### 3.4 Customers and Orders (4 tables)

#### 21. `customers`

Vendor-scoped customer records, including WhatsApp and offline customers.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Customer ID |
| `vendor_id` | `uuid` | References `vendors(id)` |
| `full_name` | `text` | Nullable |
| `phone` | `text` | As supplied |
| `phone_normalized` | `text` | E.164/normalized for matching |
| `email` | `text` | Optional |
| `notes` | `text` | Vendor-internal notes |
| `preferred_delivery_address` | `jsonb` | Optional structured address |
| `marketing_opt_in` | `boolean` | Default false |
| `is_blocked` | `boolean` | Default false |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |
| `deleted_at` | `timestamptz` | Soft deletion/anonymization marker |

- Check requires at least one of `phone_normalized` or `email`.
- UNIQUE `(vendor_id, id)` supplies the composite target for same-tenant order references.
- Partial unique index on `(vendor_id, phone_normalized)` where phone is present and not deleted.
- The same buyer can exist as separate customer records for different vendors; customer records are never shared across tenants.
- Delete/anonymize flows should preserve order snapshots.

#### 22. `orders`

Order header containing server-calculated totals, fulfillment/payment statuses, and delivery snapshots.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Order ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; composite FK to same-Vendor `storefronts(vendor_id, id)` |
| `customer_id` | `uuid` | Nullable; composite FK to same-tenant customer |
| `order_number` | `text` | Unique per vendor; generated server-side |
| `channel` | `text` | `storefront`, `whatsapp`, `manual` |
| `order_status` | `text` | Five-state Order lifecycle status (see Section 5.3) |
| `payment_status` | `text` | Independent payment lifecycle status (see Section 5.4) |
| `currency` | `text` | `NGN` |
| `subtotal_kobo` | `bigint` | Sum of line totals, non-negative |
| `shipping_fee_kobo` | `bigint` | Non-negative; flat/configurable |
| `discount_kobo` | `bigint` | Non-negative; not greater than subtotal |
| `tax_kobo` | `bigint` | Non-negative; reserved for future tax rules |
| `total_kobo` | `bigint` | Must equal subtotal + shipping + tax - discount and be non-negative |
| `amount_paid_kobo` | `bigint` | Non-negative; updated only by finalization functions |
| `customer_name_snapshot` | `text` | Customer name at purchase |
| `customer_phone_snapshot` | `text` | Customer phone at purchase |
| `customer_email_snapshot` | `text` | Customer email at purchase |
| `delivery_method` | `text` | `delivery`, `pickup`, `digital` |
| `recipient_name`, `recipient_phone` | `text` | Delivery recipient snapshot |
| `delivery_address_line1`, `delivery_address_line2` | `text` | Address snapshot |
| `delivery_city`, `delivery_state`, `delivery_country_code`, `delivery_landmark` | `text` | Address snapshot |
| `delivery_notes` | `text` | Optional |
| `customer_note` | `text` | Customer-facing note |
| `vendor_note` | `text` | Internal note |
| `selected_payment_method_id` | `uuid` | Required; composite FK to same-Vendor/Storefront `vendor_payment_methods(vendor_id, storefront_id, id)`; selected method source |
| `payment_method_type_snapshot` | `text` | Not null; `bank_transfer`, `cash_on_delivery`, `custom_instructions` |
| `payment_method_label_snapshot` | `text` | Not null; method label shown when selected |
| `payment_instructions_snapshot` | `text` | Payment instructions shown when selected |
| `payment_public_config_snapshot` | `jsonb` | Not null default `{}`; authoritative customer-facing public payment config snapshot (bank name/account name/account number for bank transfer; `{}` for other methods) |
| `allow_unpaid_fulfillment` | `boolean` | Not null default false; authoritative processing/completion gate; true only for `cash_on_delivery` |
| `reservation_expires_at` | `timestamptz` | Nullable; expiry for `pending` Orders that are not paid; cleared when the Order moves to `processing`, `on_hold`, or `completed`, when payment is confirmed, or when the Order is cancelled |
| `placed_at` | `timestamptz` | Default now |
| `paid_at` | `timestamptz` | Nullable; set only when payment becomes confirmed |
| `confirmed_at` | `timestamptz` | Nullable; set when the Order first enters `processing` (including resume from `on_hold`) |
| `shipped_at`, `delivered_at` | `timestamptz` | Nullable legacy dispatch timestamps; no `shipped`/`delivered` status exists in the five-state lifecycle |
| `completed_at` | `timestamptz` | Nullable; set when the Order reaches `completed` |
| `cancelled_at`, `cancelled_reason` | `timestamptz`, `text` | Nullable; required together when the Order reaches `cancelled` |
| `created_by_user_id` | `uuid` | Nullable; vendor actor for manual orders |
| `idempotency_key` | `text` | Nullable; unique per vendor to prevent duplicate submissions |
| `order_access_token_hash` | `text` | Nullable; SHA-256 hex hash of high-entropy order access token; raw token never stored |
| `order_access_token_expires_at` | `timestamptz` | Nullable; token expiry for customer payment-proof links |
| `order_access_token_revoked_at` | `timestamptz` | Nullable; token revocation timestamp |
| `order_access_token_rotated_at` | `timestamptz` | Nullable; last rotation timestamp |
| `metadata` | `jsonb` | Server metadata |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)`, `(vendor_id, storefront_id, id)`, `(vendor_id, order_number)`, partial unique `(vendor_id, idempotency_key)`, and partial unique `(order_access_token_hash)` where present are enforced.
- Composite FK `(vendor_id, storefront_id)` → `storefronts(vendor_id, id)`, `(vendor_id, customer_id)` → `customers(vendor_id, id)`, and `(vendor_id, storefront_id, selected_payment_method_id)` → `vendor_payment_methods(vendor_id, storefront_id, id)` keep Storefront, customer, and payment-method references tenant- and Storefront-consistent.
- CHECK `payment_method_type_snapshot IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions')` and CHECK `(allow_unpaid_fulfillment = false OR payment_method_type_snapshot = 'cash_on_delivery')`.
- The order payment-method snapshot is authoritative for the processing/completion payment gate. It must equal the current `order_payments` attempt snapshot (`method_type`, label, instructions) while the Order is `pending` and is updated atomically only by the payment-attempt replacement function. The snapshot fields are immutable once `order_status <> 'pending'`, the Order is paid, or cancelled. `allow_unpaid_fulfillment` and `payment_public_config_snapshot` live only on `orders` and `vendor_payment_methods`; COD-only enforcement is guaranteed by CHECK constraints on those two tables, and the current attempt's method type must match the Order snapshot.
- `order_access_token_hash` stores only a 64-character SHA-256 hex hash of a high-entropy token. The raw token is returned once and never stored or logged; validation happens in the Cloudflare Worker before a service-role-only function call. Orders remain unreadable directly by `anon` and `authenticated`.
- `order_status` values: `pending`, `processing`, `on_hold`, `completed`, `cancelled`.
- `payment_status` values: `unpaid`, `pending_confirmation`, `paid`.
- Order status and payment status are independent. In particular, a COD order may be `processing` or `completed` while `payment_status = 'unpaid'`.
- Payment confirmation updates only payment-related fields and inventory/receipt effects; it never changes `order_status`. Order status transitions never change `payment_status`, `amount_paid_kobo`, or `paid_at`.
- Orders are never inserted or updated directly by authenticated clients; secure functions validate and write them.
- Delivery fields are required only for `delivery_method = 'delivery'`; pickup/WhatsApp orders may omit address details.
- Manual/WhatsApp orders still require an active Vendor Storefront identity even when that Storefront is not published.
- The order stores only server-validated totals. Client-provided amounts are ignored or rejected.

#### 23. `order_items`

Immutable order-line snapshots and per-item stock state.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Order item ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)` |
| `product_id` | `uuid` | Composite FK to `products(vendor_id, id)` (restrict delete) |
| `variant_id` | `uuid` | Composite FK to the Storefront-scoped variation belonging to the same Vendor and Storefront (restrict delete) |
| `product_type_snapshot` | `text` | `simple`, `variable`, `digital` |
| `product_name_snapshot` | `text` | Product name at purchase |
| `product_slug_snapshot` | `text` | Optional product slug snapshot |
| `variant_name_snapshot` | `text` | Variation display name |
| `sku_snapshot` | `text` | SKU at purchase |
| `option_values_snapshot` | `jsonb` | Complete attribute/value/color snapshot |
| `image_object_key_snapshot` | `text` | Primary product/variation image key at purchase |
| `regular_price_kobo` | `bigint` | Regular variation price snapshot |
| `sale_price_kobo` | `bigint` | Nullable sale price snapshot |
| `unit_price_kobo` | `bigint` | Effective price actually charged |
| `quantity` | `integer` | Positive |
| `line_total_kobo` | `bigint` | Generated stored value: `unit_price_kobo * quantity` |
| `weight_grams_snapshot` | `integer` | Nullable |
| `length_cm_snapshot`, `width_cm_snapshot`, `height_cm_snapshot` | `numeric(8,2)` | Nullable |
| `track_inventory_snapshot` | `boolean` | Whether stock tracking applied at purchase |
| `inventory_state` | `text` | `none`, `reserved`, `deducted`, `released`, `restored` |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(order_id, variant_id)` keeps duplicate variant lines out of a single order.
- UNIQUE `(vendor_id, id)`, `(vendor_id, order_id, id)`, `(vendor_id, storefront_id, order_id, id)`, `(vendor_id, id, variant_id)`, and `(vendor_id, storefront_id, id, variant_id)` supply the composite targets needed by inventory movements and order-item references.
- Composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` keeps Order/Storefront references consistent.
- Composite FK `(vendor_id, storefront_id, product_id, variant_id)` → `product_variants(vendor_id, storefront_id, product_id, id)` makes it impossible to snapshot a variation from another product, Storefront, or tenant.
- Order item business fields are immutable after order creation. Only secure inventory functions update `inventory_state`.
- A tracked item may remain `reserved` through processing/completion of an unpaid COD order.
- Orders paid before processing starts move to `deducted` when payment is confirmed; cancelling after payment but before completion moves `deducted` to `restored`.
- Complete snapshots preserve history if the product or variation is later edited or archived.
- `product_type_snapshot = 'variable'` items must reference a non-default variation; the checkout function enforces this against the parent product and variation.

#### 24. `order_status_history`

Audit trail for order and payment-status changes.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | History entry |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)` |
| `status_kind` | `text` | `order`, `fulfillment`, or `payment` |
| `previous_status` | `text` | Nullable for initial insert |
| `new_status` | `text` | Required |
| `actor_type` | `text` | `vendor`, `system`, `customer`, `gateway` |
| `actor_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `reason` | `text` | Optional |
| `created_at` | `timestamptz` | Timestamp |

- Composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` keeps history Storefront- and tenant-consistent.
- Insert-only; readable by Vendor members with Storefront `orders:manage` permission; written only by secure functions.
- `order_status_history.status_kind` allows `order`, `fulfillment`, and `payment`; the five-state lifecycle writes `status_kind = 'order'` for Order status changes (including create, processing/hold/resume/complete, cancel) and `status_kind = 'payment'` for payment-status changes. `fulfillment` is retained only for historical rows.

---

### 3.5 Customer Order Payments (4 tables)

> This domain records customers paying vendors. It is completely separate from platform subscription billing in Section 3.7. Paystack is not assumed to process these payments initially.

#### 25. `vendor_payment_methods`

Vendor-configured payment options displayed to customers.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Payment method ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `method_type` | `text` | `bank_transfer`, `cash_on_delivery`, `custom_instructions` |
| `label` | `text` | Customer-facing label, e.g. `Bank transfer` |
| `instructions` | `text` | Customer-facing payment instructions |
| `public_config` | `jsonb` | Validated customer-facing configuration (e.g. bank name/account name/account number) |
| `is_active` | `boolean` | Default true |
| `requires_confirmation` | `boolean` | Default true for offline methods |
| `allow_unpaid_fulfillment` | `boolean` | Default false; true only for `cash_on_delivery` |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` and `(vendor_id, storefront_id, id)` supply the composite targets for Order and payment-attempt payment-method references; composite FK `(vendor_id, storefront_id)` → `storefronts(vendor_id, id)`.
- CHECK `method_type IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions')` and CHECK `(allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery')`.
- No customer Order online gateway is implemented; Paystack is used only for Vendor subscriptions.
- `allow_unpaid_fulfillment` controls whether an Order can start processing and complete before payment. Initial scope permits it for `cash_on_delivery` only, enforced by CHECK constraints on `vendor_payment_methods` and `orders`; paying-before-fulfillment methods require an explicit authorized unpaid override (permission `orders:fulfill_unpaid` plus a recorded reason) to start/resume processing while unpaid. The database check prevents direct or RPC attempts to enable unpaid fulfillment for another method type.
- All writes to `vendor_payment_methods` occur through Vendor-authorized Storefront-scoped RPCs; direct insert/update/delete privileges and RLS write policies are omitted. Vendor members may select their own Vendor's rows with Storefront access; public storefront reads use the dedicated `storefront_payment_methods_public` view.
- The public view exposes only active customer-facing columns (`id`, `vendor_id`, `storefront_id`, `method_type`, `label`, `instructions`, `public_config`) for active Vendors with published Storefronts. It never exposes `allow_unpaid_fulfillment` or `requires_confirmation`.
- **Never store secret API keys, webhook secrets, or private credentials in `public_config`.** Bank-transfer account details and instructions are customer-facing data and belong in `public_config`/`instructions`.
- Methods are deactivated rather than hard-deleted; referenced methods remain available for snapshot history.
- Vendors operating entirely via WhatsApp may use only `cash_on_delivery` and/or `custom_instructions` without publishing a Storefront, but the payment method still belongs to an active Storefront record.

#### 26. `order_payments`

A customer-to-vendor payment attempt/record for a specific order.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Order payment record |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)` |
| `method_type` | `text` | Snapshot of method type: `bank_transfer`, `cash_on_delivery`, `custom_instructions` |
| `method_label_snapshot` | `text` | Snapshot of method label |
| `instructions_snapshot` | `text` | Payment instructions shown at order time |
| `is_current` | `boolean` | Not null default true; identifies the order's current attempt |
| `status` | `text` | `pending`, `awaiting_confirmation`, `confirmed`, `failed`, `cancelled` |
| `amount_kobo` | `bigint` | Server-set, non-negative |
| `reference` | `text` | Optional customer/payment reference |
| `confirmed_by_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `confirmed_at` | `timestamptz` | Nullable |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- CHECK `method_type IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions')`.
- CHECK `status IN ('pending', 'awaiting_confirmation', 'confirmed', 'failed', 'cancelled')`.
- UNIQUE `(vendor_id, id)` and `(vendor_id, storefront_id, order_id, id)` supply composite targets for payment events and receipts.
- Composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` and composite FK `(vendor_id, storefront_id)` → `storefronts(vendor_id, id)` keep Order and Storefront references consistent.
- Unique partial index on `(order_id) WHERE is_current` ensures at most one current payment attempt per order.
- Unique partial index on `(order_id) WHERE status = 'confirmed'` ensures at most one confirmed full payment per order in the initial scope; only the current attempt is eligible to become confirmed.
- The current attempt is the only attempt that may receive customer payment details, be manually confirmed, or be replaced. Its `method_type`, `method_label_snapshot`, and `instructions_snapshot` are created/replaced atomically with the authoritative `orders` snapshot; direct writes are not granted, so clients cannot create a mismatched attempt.
- Multiple attempts may exist for an order, but only the current one is active; superseded attempts remain as immutable historical rows with `is_current = false` and terminal status (`cancelled` or `failed`). Replacement/method switching is allowed only while the Order is `pending`, unpaid (`payment_status IN ('unpaid', 'pending_confirmation')`), and has no confirmed payment. Once processing has started, the Order is paid, or cancelled, its payment snapshot and current attempt are frozen.
- Any `pending_confirmation` status on the order is reset to `unpaid` when the current attempt is cancelled or replaced before payment; the old attempt is preserved and logged as cancelled.
- Confirming an order payment updates payment/order-payment state, stock deduction, invoice payment status, and receipt creation only. It never changes `orders.order_status`. Manual confirmation permits only offline methods (`bank_transfer`, `cash_on_delivery`, `custom_instructions`) and derives the method from the locked current attempt.
- A COD payment record can remain `pending` while the order moves through processing/completion, then move to `confirmed` when cash is collected. COD confirmation is Vendor attestation of cash receipt, not independent verification.
- No card numbers, CVV, or gateway secrets are stored in this table.

#### 27. `order_payment_events`

Immutable audit log for customer order payment actions.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Event ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)` |
| `order_payment_id` | `uuid` | Same-order/Storefront composite FK to `order_payments(vendor_id, storefront_id, order_id, id)` |
| `previous_status` | `text` | Nullable |
| `new_status` | `text` | Required payment-attempt status |
| `actor_type` | `text` | `vendor`, `system`, `customer` |
| `actor_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `reference` | `text` | Optional payment reference |
| `note` | `text` | Manual confirmation note/reference or proof rejection reason |
| `order_payment_proof_id` | `uuid` | Nullable; same-Storefront/Order/payment proof reference added by Migration 0036 |
| `created_at` | `timestamptz` | Timestamp |

- Composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` keeps event ownership Storefront- and tenant-consistent.
- Composite FK `(vendor_id, storefront_id, order_id, order_payment_id)` → `order_payments(vendor_id, storefront_id, order_id, id)` prevents attaching an event to a payment attempt from a different order, Storefront, or tenant.
- Composite FK `(vendor_id, storefront_id, order_id, order_payment_id, order_payment_proof_id)` → `order_payment_proofs` links proof submission/rejection events without allowing a cross-Order, cross-payment, or cross-tenant proof association.
- This table satisfies the requirement to record actor, timestamp, previous state, new state, and payment method for manual confirmations.
- Insert-only; no direct authenticated writes.
- Manual confirmation also writes a matching payment-status entry in `order_status_history`.

##### Payment proofs (Migration 0036)

`order_payment_proofs` stores metadata for Bank Transfer proofs uploaded to private Cloudflare R2 storage.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Proof ID; also used to generate the private object key |
| `vendor_id` / `storefront_id` / `order_id` / `order_payment_id` | `uuid` | Required tenant, Storefront, Order, and payment-attempt ownership |
| `object_key` | `text` generated stored | `payment-proofs/<vendor>/<storefront>/<order>/<payment>/<proof>`; unique |
| `original_filename` | `text` | Trimmed basename, 1–180 chars, no path separators or control characters |
| `content_type` | `text` | One of `image/jpeg`, `image/png`, `image/webp`, `application/pdf` |
| `size_bytes` | `integer` | 1 byte–5 MB (5,242,880 bytes) |
| `storage_reservation_id` | `uuid` | Unique same-Vendor reservation in `vendor_storage_upload_reservations` |
| `status` | `text` | `pending`, `uploaded`, `superseded`, `rejected`, or `failed` |
| `uploaded_at` / `superseded_at` / `rejected_at` | `timestamptz` | State timestamps constrained by the status check |
| `rejected_by_user_id` | `uuid` | Auth user who rejected the proof; set null if user unavailable |
| `rejection_reason` | `text` | Present only for `rejected`; 1–500 trimmed chars |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Same-Storefront composite FKs bind each proof to `storefronts`, `orders`, and `order_payments`; the proof identity is unique on `(vendor_id, storefront_id, order_id, order_payment_id, id)`. A partial unique index permits at most one `uploaded` proof per payment attempt; older uploads become `superseded` during finalization.
- A proof starts `pending`, becomes `uploaded` only after storage finalization, and can become `superseded` by a newer upload, `rejected` with audit data, or `failed` if upload/finalization is cancelled. Lifecycle timestamps/actor/reason are enforced by `order_payment_proofs_state_check`.
- RLS is enabled. Authenticated users may `SELECT` only rows for a Storefront where they have `orders:manage`; browser roles have no direct insert/update/delete grants. `service_role` has table privileges, and proof state changes occur through the service-only RPCs below. Ownership/access/financial-scope trigger guards reject cross-Storefront or reassigned Order/payment ownership.
- `reserve_order_payment_proof(p_access_token, p_client_ip, p_file_name, p_content_type, p_size_bytes)` (service-role only) hashes the token, applies the shared token/client/window submission limit, locks the active token's unpaid, non-cancelled Order and current Bank Transfer attempt, reserves Vendor storage, and inserts a `pending` proof with the database-generated key. It returns only proof ID, object key, and maximum bytes.
- `finalize_order_payment_proof(p_proof_id, p_access_token, p_reference, p_note)` (service-role only) locks the token's Order/payment, idempotently returns for an already `uploaded` proof, supersedes any prior uploaded proof, marks the new proof `uploaded`, completes the Vendor storage reservation, updates the current attempt to `awaiting_confirmation` with the required reference, sets Order `payment_status` from `unpaid` to `pending_confirmation`, and writes audited payment events/history. It never changes `order_status`.
- `cancel_order_payment_proof(p_proof_id, p_access_token)` (service-role only) marks a `pending` proof `failed` and cancels its storage reservation; it is idempotent for an already `failed` proof. Orphan R2 objects left after upload/finalization failure are handled by Migration 0039's cleanup outbox rather than deleted inside proof RPCs.
- Migration 0039 adds the private `payment_proof_cleanup_outbox` table (RLS enabled, no browser policies, service-role `SELECT` only) with unique valid `payment-proofs/...` object keys, optional `proof_id` restricted to stale pending/failed proofs, reason/status/attempt/lease state constraints, `eligible_after`, backoff `available_at`, error text bounded to 500 characters, and a ready index. `process_stale_payment_proof_cleanup(p_retention_hours, p_limit, p_dry_run)` and `process_unreferenced_payment_proof_cleanup(p_object_keys, p_object_uploaded_at, p_retention_hours, p_dry_run)` are service-role-only and dry-run by default; retention must be 24-2160 hours (7 days default), input keys must match server-generated key shape and be old enough, and referenced proof/reservation/storage keys are skipped. `claim_payment_proof_cleanup` leases queued/failed/expired-claimed rows with a claim token up to 20 attempts; `recheck_payment_proof_cleanup` re-verifies references under lock, marks missing/now-protected work `skipped`, and transitions an eligible stale `pending` proof to `failed` plus cancels its reservation before returning eligible so concurrent finalization cannot activate it; `complete_payment_proof_cleanup` marks `deleted` idempotently; `fail_payment_proof_cleanup` records a bounded error and retries with backoff. No proof or Order metadata is deleted by cleanup.
- `reject_order_payment(p_storefront_id, p_order_id, p_reason)` (authenticated, requires `payments:confirm`) rejects a pending confirmation, marks the current uploaded proof `rejected` with the actor/timestamp/reason, resets the current attempt to `pending` and Order `payment_status` to `unpaid`, and writes payment event/payment-status history. It leaves `order_status` unchanged and allows a later replacement proof upload. The reason is required and limited to 500 characters.
- `submit_order_payment_details(...)` (service-role only) is limited to `custom_instructions`; Bank Transfer submissions must use the proof reserve/finalize flow. It records reference/note and moves an eligible target to `pending_confirmation` without confirming payment.
- `get_public_order(p_token)` includes `payment_proof_status` for the latest proof of the current attempt and the latest `payment_rejection_reason` for a rejected proof. It exposes no object key, filename, user ID, or private storage metadata. The worker's authenticated proof route reads metadata through RLS and streams the private R2 object; no public R2 URL is created.
- Migration 0037 fixed `app_private.guard_order_financial_scope()` so only event/proof tables access `NEW.order_payment_id`; Orders, items, invoices, receipts, and methods without that column continue through the same guard without triggering a missing-record-field error.

---

### 3.6 Invoices and Receipts (2 tables)

#### 28. `invoices`

Tenant-scoped customer order invoices with hashed public access token.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Invoice ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)`; unique per vendor order (one current invoice per order) |
| `invoice_number` | `text` | Unique per vendor |
| `status` | `text` | `unpaid`, `paid`, `cancelled` |
| `access_token_hash` | `text` | Unique SHA-256 hex hash; raw token never stored |
| `token_expires_at` | `timestamptz` | Optional expiry |
| `token_revoked_at` | `timestamptz` | Optional revocation |
| `token_rotated_at` | `timestamptz` | Nullable |
| `due_at` | `timestamptz` | Nullable |
| `terms_snapshot` | `text` | Invoice terms/footer snapshot |
| `vendor_name_snapshot`, `vendor_phone_snapshot` | `text` | Vendor contact snapshots |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` and UNIQUE `(vendor_id, order_id)`; composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` keeps invoice ownership Storefront- and tenant-consistent and enforces one current invoice per order.
- `access_token_hash` is a 64-character SHA-256 hash of a random high-entropy token.
- The raw token is returned once by the server when issued/rotated and is never stored or logged.
- Public access never queries this table directly. A secure lookup function hashes a supplied token and returns a limited public invoice view only when valid, unrevoked, unexpired, and issued.
- Invoices are customer-order documents only. Platform subscription billing records are kept separately.

#### 29. `receipts`

Immutable customer order receipts issued after confirmed payment.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Receipt ID |
| `vendor_id` | `uuid` | Tenant scope |
| `storefront_id` | `uuid` | Required; same-Vendor Storefront ownership |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, storefront_id, id)` |
| `receipt_number` | `text` | Unique per vendor |
| `amount_paid_kobo` | `bigint` | Non-negative amount snapshot |
| `access_token_hash` | `text` | Unique SHA-256 hash |
| `token_expires_at` | `timestamptz` | Optional expiry |
| `token_revoked_at` | `timestamptz` | Optional revocation |
| `token_rotated_at` | `timestamptz` | Nullable |
| `created_at` | `timestamptz` | Standard timestamp |

- Unique `(vendor_id, order_id)` ensures one receipt per order and makes receipt generation idempotent; unique `(vendor_id, id)`.
- Composite FK `(vendor_id, storefront_id, order_id)` → `orders(vendor_id, storefront_id, id)` keeps receipt ownership Storefront- and tenant-consistent.
- Only a confirmed current payment attempt generates a receipt; `confirm_order_payment` enforces this precondition.
- Receipt content is immutable after issuance; only token rotation/revocation may be applied through a secure function.
- Public access uses the same hashed-token lookup pattern as invoices.
- Server subscription payments (vendor paying Zụta) do not create rows here; they are tracked in `subscription_payments`.

---

### 3.7 Platform Subscription Billing (5 tables)

> This domain records vendors paying Zụta for subscriptions. Paystack is used here initially. It is intentionally separate from customer order payments.

#### 30. `paystack_customers`

Mapping between a vendor and its platform Paystack billing customer.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Record ID |
| `vendor_id` | `uuid` | Unique; references `vendors(id)` on delete cascade |
| `paystack_customer_code` | `text` | Unique Paystack customer code |
| `email` | `text` | Billing email |
| `metadata` | `jsonb` | Optional non-secret metadata |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Represents the vendor as a payer of Zụta subscriptions only. It is not used for storefront customer order payments.

#### 31. `subscription_plans`

Platform-level subscription plan catalog.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Plan ID |
| `code` | `text` | Unique stable code |
| `name` | `text` | Display name |
| `description` | `text` | Plan description |
| `price_kobo` | `bigint` | Local authoritative price |
| `currency` | `text` | `NGN` |
| `billing_interval` | `text` | `monthly`, `quarterly`, `yearly` |
| `interval_count` | `integer` | Default 1 |
| `paystack_plan_code` | `text` | Unique nullable provider plan mapping |
| `features` | `jsonb` | Feature flags/description |
| `is_active` | `boolean` | Default true |
| `position` | `integer` | Display order |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Platform-owned, not tenant-owned. Public/authenticated users may read active plans; only service-side functions may write.

#### 32. `vendor_subscriptions`

Vendor subscription state and history.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Subscription record |
| `vendor_id` | `uuid` | References `vendors(id)` on delete cascade |
| `plan_id` | `uuid` | References `subscription_plans(id)` |
| `status` | `text` | `pending`, `trialing`, `active`, `past_due`, `cancelled`, `expired` |
| `paystack_subscription_code` | `text` | Unique nullable Paystack subscription code |
| `current_period_start`, `current_period_end` | `timestamptz` | Nullable |
| `trial_start`, `trial_end` | `timestamptz` | Nullable |
| `cancel_at_period_end` | `boolean` | Default false |
| `cancelled_at`, `ended_at` | `timestamptz` | Nullable |
| `provider_metadata` | `jsonb` | Non-secret provider metadata |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` supplies the composite target for same-tenant subscription payment references.
- Partial unique index allows at most one current (`pending`, `trialing`, `active`, `past_due`) subscription per vendor.
- Vendors can read their own subscription records but cannot write status, plan, or period fields directly.
- Paystack email/access tokens and secrets are not stored in this table.

#### 33. `subscription_payments`

Platform subscription payment records paid by vendors through Paystack.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Payment record |
| `vendor_id` | `uuid` | Paying vendor/tenant |
| `subscription_id` | `uuid` | Nullable; composite FK to same-tenant `vendor_subscriptions(vendor_id, id)` |
| `plan_id` | `uuid` | References `subscription_plans(id)` |
| `provider` | `text` | Initially `paystack` |
| `provider_reference` | `text` | Unique per provider |
| `provider_transaction_id` | `text` | Nullable; unique per provider |
| `provider_customer_code` | `text` | Nullable Paystack customer code snapshot |
| `amount_kobo` | `bigint` | Non-negative; validated against plan/local expectation |
| `currency` | `text` | `NGN` |
| `status` | `text` | `pending`, `success`, `failed`, `reversed` |
| `fees_kobo` | `bigint` | Nullable provider fee |
| `channel` | `text` | Provider channel/card/bank metadata |
| `paid_at` | `timestamptz` | Nullable; set only when the platform subscription payment becomes confirmed/`success` |
| `failure_reason` | `text` | Nullable |
| `metadata` | `jsonb` | Non-secret provider metadata |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(provider, provider_reference)` and partial unique `(provider, provider_transaction_id)` where present.
- Composite FK `(vendor_id, subscription_id)` → `vendor_subscriptions(vendor_id, id)` prevents linking a payment to another vendor's subscription; `plan_id` references the platform-wide plan catalog.
- This table never references `orders`, `order_payments`, or customer order IDs.
- RLS allows vendor members to read their own billing history; only service-side/webhook functions insert or update.

#### 34. `webhook_events`

Provider-agnostic webhook audit and deduplication table, initially used for Paystack subscription billing.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Event record |
| `provider` | `text` | `paystack` initially; future gateway providers possible |
| `scope` | `text` | `platform_subscription` initially; future `order_payment` |
| `vendor_id` | `uuid` | Nullable; references `vendors(id)` for vendor-specific future order webhooks |
| `dedupe_key` | `text` | Unique per provider/scope; replay protection |
| `provider_event_id` | `text` | Nullable when provider supplies one |
| `event_type` | `text` | Provider event name |
| `provider_reference` | `text` | Nullable transaction/subscription reference |
| `payload` | `jsonb` | Verified event payload |
| `payload_hash` | `text` | SHA-256 hex hash |
| `status` | `text` | `received`, `processing`, `processed`, `failed`, `ignored` |
| `attempts` | `integer` | Claim/attempt count; default 0 |
| `claim_token` | `uuid` | Nullable; fencing token for the active processing lease |
| `claimed_at` | `timestamptz` | Nullable; when the current processing claim was acquired |
| `lease_expires_at` | `timestamptz` | Nullable; lease expiry for stale-claim recovery |
| `last_error` | `text` | Nullable |
| `received_at` | `timestamptz` | Default now |
| `processed_at` | `timestamptz` | Nullable |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(provider, scope, dedupe_key)` ensures duplicate webhook deliveries cannot be processed twice.
- Initially, Paystack events use `scope = 'platform_subscription'` and `vendor_id = NULL`.
- Future customer order gateway webhooks use `scope = 'order_payment'` with the relevant vendor and provider-specific verification handled server-side.
- `webhook_events` has RLS enabled with no policies for `anon` or `authenticated`; only `service_role`/internal functions can access it.
- `attempts`, `claim_token`, `claimed_at`, and `lease_expires_at` support atomic claim/fencing/retry semantics defined in Sections 5.8 and 7.7. A worker may mark an event processed/failed only while its `claim_token` matches and the event is still `processing`.

---

#### Effective Storefront entitlement

`public.get_effective_vendor_entitlements(vendor_id)` is the server-side source used by Storefront capacity checks. It resolves configured subscription plan limits and existing global controls, then active Vendor-specific overrides. When the resulting `limits` object has no `storefronts` key, the resolver adds the platform default of **1 active Storefront per Vendor**. The default is a missing-key fallback: an explicitly configured value, including `0`, is preserved. No higher Storefront limit or subscription price is seeded by this default.

The fallback is applied in the resolver instead of inserting a default row into `subscription_global_entitlement_controls`, because those controls currently merge after plan limits and would otherwise replace a configured plan's Storefront limit.

Both replacement creation (`public.create_storefront`) and initial account onboarding (`public.create_vendor_account`) call `app_private.assert_vendor_storefront_capacity`. The guard validates the actor, locks the Vendor row before counting active Storefronts, and excludes rows with `deleted_at` set. The existing partial unique index remains a second database invariant for one active Storefront per Vendor. Archived Storefronts retain their IDs and history but do not consume capacity.

#### Current configured subscription implementation (Migrations 0031–0034)

Migrations 0031–0034 are the current physical schema and authorization reference for this domain. The earlier conceptual table summaries above are superseded where their column names or payment/provider shape differ from the implemented schema.

- `subscription_plans` keeps the stable `plan_key`, display name/description, `is_active`, timestamps, and adds integer `trial_days` (default zero) and nullable `archived_at`. `subscription_plan_prices` remains the price source, with NGN `amount_kobo` and its existing `monthly`, `quarterly`, and `annual` text interval values. The Super Admin plan RPC configures monthly and annual values; it does not seed a plan or price. Existing quarterly rows, if any, are preserved.
- `subscription_plan_entitlements` stores one row per `(plan_id, feature_key)`, with a boolean and a JSON object of non-negative integer limits. Feature keys and limit keys are data, not compiled plan tiers. Limits configured by separate features cannot duplicate the same key within one plan configuration.
- `public.admin_save_subscription_plan` is the authenticated Super Admin entry point for create, edit, activate, deactivate, and archive. Archive is a soft state (`archived_at` plus inactive) and never deletes a plan, price, subscription, or payment. Deactivating/archiving hides plan selection and prevents new payment attempts; an existing valid active, trial, or unexpired complimentary subscription continues to resolve its assigned plan entitlements.
- Platform administration uses `app_private.is_platform_super_admin()`, which checks the current `auth.users.raw_app_meta_data.platform_role = 'super_admin'` row for the authenticated `auth.uid()`. Migration 0034 changed the check from JWT metadata so revoked roles stop authorizing requests immediately, including with an older JWT. Browser-writable `user_metadata`, Vendor ownership, and Vendor membership do not confer platform access. `/admin/subscriptions` provisions/revokes later claims through a Worker endpoint that validates the actor with Supabase Auth and uses the server-only service-role key. Direct plan writes remain revoked. Super Admin-only read policies cover inactive/archived plans, Vendor subscription/billing records, entitlement controls, overrides, and `subscription_admin_audit`.
- `public.admin_grant_vendor_subscription` uses configured `trial_days` for a Super Admin-granted trial and supports complimentary access with an optional expiry. It changes the existing Vendor subscription row, preserves payment rows, marks open subscription payment attempts abandoned with a reason, and writes `subscription_history` and before/after admin audit records. Expired trial/complimentary access resolves as `expired` and no longer contributes its plan features or limits; no default duration is seeded.
- `public.admin_set_vendor_entitlement_override` grants or revokes time-bounded Vendor overrides; `public.admin_set_global_entitlement` changes global controls. Both are authenticated Super Admin RPCs and are actor-audited. Effective precedence remains plan → active global controls → active Vendor overrides. A missing Storefront limit still resolves to exactly one; an explicit configured zero remains zero.
- Product limits are checked by a `products` trigger while holding the Vendor row lock. It counts non-archived Vendor products across Storefronts, and blocks inserts or restoring archived products over a configured `products` limit. Team limits are checked by a `vendor_members` trigger under the Vendor lock; active and invited non-owner seats count toward `team_members`. Lowering a configured limit preserves existing rows and blocks additional seats/products until usage fits. A missing optional limit is not inferred or seeded.
- Migration 0032 adds `app_private.assert_vendor_feature_enabled`. Product creation/archive restoration, new or reactivated team seats, and service-only storage reservations reject an explicitly disabled `catalogue`, `team`, or `storage` feature. A missing feature key remains unconfigured and does not disable legacy Vendors. Existing rows and in-flight storage reservations are not removed when a feature is disabled.
- Storage limits use `limits.storage_bytes`. Service-role-only `reserve_vendor_storage_upload`, `complete_vendor_storage_upload`, and `cancel_vendor_storage_upload` maintain a private reservation/object-size ledger and check quota under a Vendor lock. Browser roles cannot read or write this ledger. Migration 0036's payment-proof reserve/finalize/cancel RPCs integrate with these functions; product image uploads do not yet, and production R2 bucket/credentials are not provisioned. Migration 0039 adds dry-run-first, conservative-retention cleanup outbox/RPCs and a server-only Worker endpoint for orphan payment-proof objects; it never deletes proof/Order metadata or completed/uploaded/superseded/rejected proofs, and no production cleanup has been run. Storage quota accounting becomes operational for payment proofs only after the verified deployed R2 upload workflow.
- Migration 0031 preserves all existing subscription rows and has no data-seeding statements. The rollback-only regression suite exercises plan lifecycle, trusted role checks, trial/complimentary expiry, global and Vendor overrides, product/team/storage capacity, audit, and the one-active-Storefront invariant. The Super Admin UI and secure claim-provisioning Worker endpoint are application-layer integrations over these existing database policies and RPCs; no database schema change was needed for the control centre.
- Migration 0033 adds `platform_admin_bootstrap`, a singleton RLS-protected reservation row accessible only to `service_role`. `reserve_platform_admin_bootstrap` refuses if any trusted Super Admin exists and atomically reserves the first target; a pending reservation can be resumed only for that same Auth user. `complete_platform_admin_bootstrap` verifies the Auth user’s trusted `raw_app_meta_data` before recording completion. Both fixed-search-path RPCs are unavailable to browser roles. Migration 0034 updates the current-Auth role helper without changing subscription rows, plan data, or the one-active-Storefront constraint.
- `scripts/bootstrap-first-super-admin.mjs` is the one-time operator path: a pre-existing Auth user ID, Supabase URL, and service-role key are supplied through a trusted environment; values are not arguments or printed. It reserves, updates only `app_metadata.platform_role`, verifies the Auth response, and finalizes. Run only after migrations 0033–0034 are deployed to that target. A failed pending operation may be retried only for the same user. First-admin bootstrap has not been run against a real user.
- Worker endpoints read `SUPABASE_SERVICE_ROLE_KEY` only from the Cloudflare Worker binding. Missing and whitespace-only configuration returns a generic unavailable response. The Super Admin role tab’s authenticated readiness check returns only configured/missing status, never the secret. Configure this name as a Cloudflare Worker Secret for every target environment; do not put it in browser variables or source files. Actual deployed Worker secret configuration was not inspected or changed during local verification.
- The operator steps, Cloudflare secret setup, fail-closed behavior, recovery path, and authorization limits are documented in `docs/super-admin-bootstrap.md`.

## 4. Relationship Diagram

```mermaid
erDiagram
  AUTH_USERS ||--|| PROFILES : "has profile"
  AUTH_USERS ||--o{ VENDORS : "owns"
  AUTH_USERS ||--o{ VENDOR_MEMBERS : "is staff"
  VENDORS ||--|| VENDOR_PROFILES : "has profile"
  VENDORS ||--|| VENDOR_SETTINGS : "has settings"
  VENDORS ||--o{ VENDOR_MEMBERS : "has staff"
  VENDORS ||--o{ STOREFRONTS : "owns"
  VENDORS ||--o{ RESERVED_SLUGS : "previous slug owner"

  VENDORS ||--o{ CATEGORIES : "owns"
  CATEGORIES o|--o{ CATEGORIES : "parent of"
  VENDORS ||--o{ TAGS : "owns"
  VENDORS ||--o{ PRODUCTS : "owns"
  CATEGORIES o|--o{ PRODUCTS : "contains"
  PRODUCTS ||--o{ PRODUCT_TAGS : "tagged"
  TAGS ||--o{ PRODUCT_TAGS : "applies to"

  VENDORS ||--o{ PRODUCT_ATTRIBUTES : "defines"
  PRODUCT_ATTRIBUTES ||--o{ PRODUCT_ATTRIBUTE_VALUES : "has values"
  PRODUCTS ||--o{ PRODUCT_OPTIONS : "enables"
  PRODUCT_ATTRIBUTES ||--o{ PRODUCT_OPTIONS : "used by"
  PRODUCT_OPTIONS ||--o{ PRODUCT_OPTION_VALUES : "allows"
  PRODUCT_ATTRIBUTE_VALUES ||--o{ PRODUCT_OPTION_VALUES : "selected as"
  PRODUCTS ||--o{ PRODUCT_VARIANTS : "has"
  PRODUCT_VARIANTS ||--o{ PRODUCT_VARIANT_OPTION_VALUES : "combines"
  PRODUCT_OPTIONS ||--o{ PRODUCT_VARIANT_OPTION_VALUES : "defines option"
  PRODUCT_ATTRIBUTE_VALUES ||--o{ PRODUCT_VARIANT_OPTION_VALUES : "selected value"
  PRODUCTS ||--o{ PRODUCT_IMAGES : "has images"
  PRODUCT_VARIANTS o|--o{ PRODUCT_IMAGES : "variant image"

  PRODUCT_VARIANTS ||--|| INVENTORY_ITEMS : "has stock"
  INVENTORY_ITEMS ||--o{ INVENTORY_MOVEMENTS : "ledger entries"
  ORDERS o|--o{ INVENTORY_MOVEMENTS : "stock effect"
  ORDER_ITEMS o|--o{ INVENTORY_MOVEMENTS : "item stock effect"

  VENDORS ||--o{ CUSTOMERS : "has"
  VENDORS ||--o{ ORDERS : "receives"
  CUSTOMERS o|--o{ ORDERS : "places"
  ORDERS ||--|{ ORDER_ITEMS : "contains"
  PRODUCTS ||--o{ ORDER_ITEMS : "snapshotted in"
  PRODUCT_VARIANTS ||--o{ ORDER_ITEMS : "snapshotted in"
  ORDERS ||--o{ ORDER_STATUS_HISTORY : "audited by"

  VENDORS ||--o{ VENDOR_PAYMENT_METHODS : "configures"
  VENDOR_PAYMENT_METHODS o|--o{ ORDERS : "selected snapshot source"
  ORDERS ||--o{ ORDER_PAYMENTS : "paid through"
  VENDOR_PAYMENT_METHODS o|--o{ ORDER_PAYMENTS : "selected method"
  ORDER_PAYMENTS ||--o{ ORDER_PAYMENT_EVENTS : "audited by"
  ORDERS ||--|| INVOICES : "billed by"
  ORDERS ||--o{ RECEIPTS : "receipted by"
  ORDER_PAYMENTS ||--|| RECEIPTS : "generates"

  VENDORS ||--|| PAYSTACK_CUSTOMERS : "billed as"
  SUBSCRIPTION_PLANS ||--o{ VENDOR_SUBSCRIPTIONS : "defines"
  VENDORS ||--o{ VENDOR_SUBSCRIPTIONS : "subscribes"
  VENDOR_SUBSCRIPTIONS o|--o{ SUBSCRIPTION_PAYMENTS : "paid by"
  SUBSCRIPTION_PLANS ||--o{ SUBSCRIPTION_PAYMENTS : "priced by"
  VENDORS ||--o{ SUBSCRIPTION_PAYMENTS : "pays"
  VENDORS o|--o{ WEBHOOK_EVENTS : "future scoped events"
```

Key cardinalities:

- A Vendor has one profile and one settings row, one canonical owner, and zero or more staff members; it may own multiple Storefronts. The current rollout restricts each Vendor to one active Storefront until catalogue, inventory, Orders, checkout, and settings isolation are complete.
- A product has one or more variations; simple/digital products have exactly one default variation.
- Each variation has exactly one inventory row and zero or more inventory movements.
- An order has one or more order items, optionally one invoice, optional immutable payment-method snapshot (source link to the vendor method), and zero or more payment attempts; an order has at most one current attempt and at most one confirmed payment.
- A confirmed current order payment produces at most one receipt; superseded/failed/cancelled attempts remain as audit history with `is_current = false` or terminal status.
- Subscription billing tables have no foreign-key relationship to customer `orders` or `order_payments`.

---

## 5. Business Logic and Lifecycles

### 5.1 Order Creation

#### Storefront Checkout

1. Cloudflare Worker/Astro server receives the Storefront identity, cart data, customer details, delivery details, selected Storefront-scoped payment method, an idempotency key, and optional paired order/invoice access tokens generated by the checkout client (the database generates them when absent).
2. Server validates Vendor active status and the exact Storefront ID, that the Storefront belongs to that Vendor and is published for public checkout.
3. Server validates each item against the exact Vendor and Storefront:
   - Product is published, not archived, owned by the exact Storefront, and publicly visible.
   - If simple/digital, server resolves the hidden default variation and ignores any client-supplied variation.
   - If variable, the client must supply a specific active non-default variation belonging to that product, Storefront, and Vendor. Parent-only variable-product checkout is rejected.
   - Variation is active and not deleted.
4. Server reads current variation prices, sale prices, weight, dimensions, and product type directly from the database rows in that Storefront.
5. Server computes line totals, subtotal, Storefront flat delivery fee/free threshold, and total. Client prices are never accepted.
6. In one database transaction, a secure function (`create_public_storefront_order`, service-role-only for public checkout, which requires `p_storefront_id`) validates the published Storefront and calls `create_vendor_order` with the exact Storefront:
   - Creates or matches a Vendor-wide, tenant-scoped customer by normalized phone/email.
   - Generates a unique Vendor order number.
   - Inserts `orders` with required `storefront_id`, `order_status = 'pending'`, `payment_status = 'unpaid'`, the authoritative selected payment-method snapshot (`selected_payment_method_id`, type, label, instructions, `payment_public_config_snapshot`, `allow_unpaid_fulfillment`), and immutable `order_items` snapshots carrying `storefront_id`.
   - Inserts a pending `order_payments` row with `storefront_id`, `is_current = true`, the matching method snapshot, and the Order total amount.
   - Uses the client-supplied 64-hex order and invoice tokens or generates 256-bit tokens; validates that supplied pairs are well-formed together, stores only their SHA-256 hashes (order token with 7-day expiry), and returns the raw tokens once.
   - Reserves Storefront-owned inventory for tracked items using locked inventory rows and inserts Storefront-scoped reservation movements.
   - Sets `reservation_expires_at` from Storefront/Vendor settings.
   - Creates the Storefront-scoped invoice record with the hashed invoice token.
   - Writes initial `order_status_history` rows for Order (`pending`) and payment (`unpaid`).
7. If any item has insufficient available stock, the entire transaction rolls back; no partial order is created.
8. Duplicate submission with the same Vendor/Storefront/idempotency key returns the existing Order only when supplied order/invoice tokens hash-match the stored Order/invoice; a mismatched token pair is rejected, and reusing a key for another Storefront is rejected.
9. Payment confirmation and Order status progression are separate subsequent operations. Payment confirmation never advances `order_status`; the Vendor starts processing through `transition_order_status`.
10. The Order snapshot and current payment attempt are validated against each other at creation; any later replacement before processing updates both atomically as described in Section 5.4.

#### WhatsApp / Manual / Offline Order

- A Vendor member with Storefront `orders:manage` can create an Order for an active Vendor Storefront without that Storefront being published, through `create_vendor_order` (authenticated path) or `create_manual_order_with_payment`, always passing the exact `p_storefront_id`.
- The Order uses `channel = 'whatsapp'` or `'manual'`.
- Product/variation validation is scoped to the exact Vendor/Storefront and server-side price calculation still applies; staff cannot submit arbitrary totals.
- Customer may be matched by phone or created from name/phone; customers remain Vendor-wide.
- Delivery can be pickup, delivery, or omitted for WhatsApp arrangement.
- The Vendor selects a configured Storefront payment method; the Order and current payment attempt receive matching snapshots.
- Normal manual creation starts at `order_status = 'pending'` and `payment_status = 'unpaid'` with Storefront inventory reserved.
- If cash or transfer payment is already received at order creation, `create_manual_order_with_payment` creates the Order, reserves stock, creates the current payment attempt, confirms payment (reserved -> deducted), and generates the receipt in one transaction; the Order remains `pending`/`paid` until the Vendor starts processing. Any failure rolls back every step, leaving no partial order or stock effect.

### 5.2 Stock Reservation, Deduction, Release, and Restoration

Per-item `inventory_state` drives all stock transitions. For untracked items it remains `none`.

| Operation | Allowed from state | New state | On-hand delta | Reserved delta | Movement type |
|---|---|---|---|---|---|
| Order created | `none` | `reserved` | `0` | `+quantity` | `reservation` |
| Payment confirmed while order is still reserved | `reserved` | `deducted` | `-quantity` | `-quantity` | `sale_deduction` |
| Unpaid Order cancelled before dispatch (including processing/on-hold unpaid COD) or pending Order expired | `reserved` | `released` | `0` | `-quantity` | `reservation_release` |
| Paid Order cancelled before dispatch (`pending`, `processing`, or `on_hold`) | `deducted` | `restored` | `+quantity` | `0` | `cancellation_restore` |
| Manual stock restock/adjustment | unchanged | unchanged | signed delta | `0` | `restock` / `manual_adjustment` |
| Future return of fulfilled item | `deducted` | `restored` | `+quantity` | `0` | `return_restore` |

Rules:

- Lock inventory rows in deterministic ascending `variant_id` order before changes, after acquiring the higher-level order/payment locks in the global lock order defined in Section 5.5.
- Check `quantity_on_hand - quantity_reserved >= quantity` before reserving. Deduction for a reserved item simply converts the existing reservation into an on-hand decrement.
- Never allow `quantity_reserved > quantity_on_hand` or negative quantities.
- Every change writes an `inventory_movements` row with before/after snapshots and an idempotency key.
- Transition updates use conditional state checks (`WHERE inventory_state = expected_state`) so retries cannot double-apply.
- An item in `reserved` remains reserved throughout a COD Order's `processing`, `on_hold`, and `completed` stages, even after its original reservation timestamp. Payment confirmation eventually moves it to `deducted` exactly once.
- Starting processing, placing on hold, resuming processing, or completing an Order clears `reservation_expires_at`; expiry processing only targets `pending` Orders with `payment_status <> 'paid'`. Processing/on-hold/completed COD Orders are therefore never released by the expiry job while being fulfilled.
- Cancellation before payment releases reserved stock (`reserved -> released`), including a processing/on-hold unpaid COD Order cancelled before dispatch. Cancellation after payment but before completion restores deducted stock (`deducted -> restored`) exactly once. `released` and `restored` are terminal stock states for normal Order operations.
- Payment confirmation for a tracked item requires it to still be `reserved` (or already `deducted` as an idempotent retry of the same confirmed payment). If the Order was already cancelled by the expiry job and stock was released, payment confirmation is rejected rather than silently re-deducting; the vendor must create a new Order or handle a refund outside the system.
- If a different payment attempt is confirmed after the Order is already paid, it is rejected to prevent duplicate deduction, receipts, or accounting. Only the current attempt can be confirmed.
- Reservation expiry is configured per Storefront (`storefront_settings.reservation_expiry_minutes`). There is no dedicated reservation-extension RPC currently implemented; pending Orders move out of `pending` through the five-state lifecycle or are cancelled/expired through `expire_vendor_order_reservations` (or `cancel_order`).
- For `track_inventory = false`, stock operations are skipped and `track_inventory_snapshot = false` is recorded on the order item.

### 5.3 Order Status Lifecycle (Independent of Payment)

`orders.order_status` describes where the Vendor is in fulfilling the Order. It never encodes payment state. The approved five-state lifecycle is:

| Status | Meaning |
|---|---|
| `pending` | Order created with Storefront stock reserved; awaiting Vendor action (starting processing may be payment-gated) |
| `processing` | Vendor started processing/preparing the Order; `confirmed_at` set; reservation expiry cleared |
| `on_hold` | Order temporarily paused with a required reason; expiry cleared |
| `completed` | Order fulfilled/closed; `completed_at` set |
| `cancelled` | Order cancelled before completion; `cancelled_at` and `cancelled_reason` set; stock released or restored according to payment state |

Transitions and rules:

- `transition_order_status(p_storefront_id, p_order_id, p_action, p_reason, p_unpaid_override)` performs `start_processing`, `put_on_hold`, `resume_processing`, and `complete`. It requires an active Storefront and Storefront-scoped `orders:manage` permission (or service-role server access).
- `pending -> processing` (`start_processing`) sets `confirmed_at` when missing and clears `reservation_expires_at`. It requires the Order to be paid, or the authoritative snapshot `allow_unpaid_fulfillment = true` (COD-only), or an authorized `orders:fulfill_unpaid` override with `p_unpaid_override = true` and a non-empty reason.
- `pending -> on_hold` or `processing -> on_hold` (`put_on_hold`) requires a non-empty reason and clears `reservation_expires_at`.
- `on_hold -> processing` (`resume_processing`) sets `confirmed_at` when missing and clears expiry; if there is no prior `confirmed_at` and the Order is not payment-gated, it requires the same authorized unpaid override with a reason.
- `processing -> completed` (`complete`) requires the Order to be payment-eligible (paid or COD `allow_unpaid_fulfillment`); it sets `completed_at`.
- `cancel_order(p_storefront_id, p_order_id, p_reason)` is allowed only from `pending`, `processing`, or `on_hold` and before dispatch (`shipped_at` must be null), with a required non-empty reason. It releases or restores stock according to payment state and freezes payment snapshots.
- A database trigger enforces only the allowed status pairs, requires `confirmed_at` for `processing`, `completed_at` for `completed`, and `cancelled_at` plus a non-empty reason for `cancelled`. New Orders must start `pending`; `completed` and `cancelled` are terminal.
- Status updates may not change `payment_status`, `amount_paid_kobo`, or `paid_at`. Payment confirmation never changes `order_status`; a paid `pending` Order remains `pending` until the Vendor starts processing.
- All status changes are enforced by functions and logged in `order_status_history` with `status_kind = 'order'`.

```mermaid
stateDiagram-v2
  [*] --> pending: order created; stock reserved
  pending --> processing: start processing (paid, COD, or audited unpaid override)
  pending --> on_hold: hold with reason
  processing --> on_hold: hold with reason
  on_hold --> processing: resume (payment gate or override)
  processing --> completed: complete (payment gate)
  pending --> cancelled: cancel or reservation expiry
  processing --> cancelled: cancel before dispatch
  on_hold --> cancelled: cancel
  completed --> [*]
  cancelled --> [*]
```

Notes:

- `pending` includes COD Orders awaiting Vendor start, bank-transfer Orders awaiting payment, and paid Orders awaiting Vendor processing.
- Orders that reach `completed` or `cancelled` cannot transition to another status; returns/refunds are future workflows.
- Future refund states belong in payment records/`payment_status` policy rather than adding Order statuses.

### 5.4 Payment Status and Order Payment Lifecycle

#### Order `payment_status`

`payment_status` describes customer-to-Vendor payment for the Order and is independent of `order_status`.

| Status | Meaning |
|---|---|
| `unpaid` | No full payment has been confirmed; Order may be pending or in any Order status (especially COD) |
| `pending_confirmation` | An unpaid attempt has a submitted payment proof and reference (Bank Transfer) or submitted details (custom instructions) awaiting Vendor verification; not yet paid |
| `paid` | Full payment has been confirmed; stock deducted and receipt issued |

```mermaid
stateDiagram-v2
  [*] --> unpaid
  unpaid --> pending_confirmation: customer proof/reference or details submitted
  pending_confirmation --> unpaid: proof/details rejected, attempt replaced, Order cancelled, or reservation expired
  unpaid --> paid: Vendor manual confirmation or COD cash collected
  pending_confirmation --> paid: Vendor confirms payment
  paid --> [*]
```

Refund states are not enabled in the current schema; future refund handling will extend payment records/policy separately.

#### `order_payments.status`

Each `order_payments` row is a payment attempt/record. Multiple attempts may exist, but only the row with `is_current = true` is active and eligible for submission, replacement, or confirmation. Only one attempt can become `confirmed` per Order in the initial full-payment scope. Failed/cancelled/superseded attempts do not change `order_status`.

```mermaid
stateDiagram-v2
  [*] --> pending: order created with method (is_current = true)
  pending --> awaiting_confirmation: customer submits transfer reference/proof
  pending --> confirmed: COD cash collected or immediate manual confirmation
  awaiting_confirmation --> confirmed: vendor manual confirmation or verified gateway
  awaiting_confirmation --> pending: vendor rejects proof or submitted details
  awaiting_confirmation --> failed: abandoned or otherwise failed attempt
  pending --> failed: abandoned or failed attempt
  awaiting_confirmation --> cancelled: order cancelled, expired, or attempt replaced
  pending --> cancelled: order cancelled, expired, or attempt replaced
  confirmed --> [*]
  failed --> [*]
  cancelled --> [*]
```

Attempt replacement and snapshot rules:

- The `orders` payment-method snapshot is authoritative for the processing/completion payment gate. The current attempt's method fields are created/replaced atomically with the snapshot.
- `replace_order_payment_attempt(p_storefront_id, p_order_id, p_payment_method_id)` may be called only while `order_status = 'pending'`, `payment_status IN ('unpaid', 'pending_confirmation')`, and no confirmed payment exists. It locks the Order, current attempt, and target method, marks the old attempt `is_current = false` with status `cancelled`, inserts a new `pending` attempt with `is_current = true`, updates the `orders` snapshot (including `payment_public_config_snapshot` and `allow_unpaid_fulfillment`) atomically, resets `orders.payment_status` to `unpaid` when it was `pending_confirmation`, and writes audit events and payment history.
- Switching between Bank Transfer and COD is permitted only through that replacement path before processing starts. Once the Order is processing (`order_status <> 'pending'`), paid, or cancelled, both the Order snapshot and current attempt are frozen; no replacement is allowed.
- The current attempt remains current after confirmation (status `confirmed`) or cancellation (status `cancelled`), preserving the audit trail. Superseded attempts remain historical with `is_current = false`.

Offline, WhatsApp, and future gateway behavior:

- **Bank Transfer (pay-before-processing by default):** Order is created `pending`/`unpaid` with stock reserved and bank instructions/public-config snapshot. Customer pays externally and submits a proof of payment (JPG/PNG/WebP/PDF up to 5 MB) plus transfer reference through the public Order link: `POST /api/orders/payment-proofs` reserves a proof, uploads to private R2 after server-side validation, and finalizes it atomically with the proof/reference metadata. The customer may replace a proof while the Order is unpaid/pending confirmation and upload again after a Vendor rejection. Vendor reviews proof history, opens/downloads the proof through an authenticated Storefront-authorized route, and either confirms payment or rejects with a required reason; rejection resets only payment state to `unpaid` and leaves `order_status` unchanged. Vendor records/confirms payment using `confirm_order_payment`. The function records audit events, sets `payment_status = 'paid'`, deducts reserved stock, updates the invoice, and creates one receipt. `order_status` remains `pending`; the Vendor then calls `transition_order_status(..., 'start_processing', ...)` (now allowed because paid) to begin processing. If the Vendor wants to start before payment is confirmed, they must use `transition_order_status` with `p_unpaid_override = true`, the `orders:fulfill_unpaid` Vendor permission, and an audited reason. The processing Order's reservation is then protected from expiry until paid or cancelled. Once the expiry job has cancelled the Order and released stock, later payment confirmation is rejected; the Vendor must create a new Order or refund outside the system. Manually/WhatsApp-created offline Bank Transfer Orders can still be confirmed directly by an authorized Vendor; proof upload is mandatory for the public Bank Transfer checkout/proof flow.
- **Cash on Delivery:** Order is created `pending`/`unpaid` with stock reserved and `allow_unpaid_fulfillment = true` on the authoritative Order snapshot. Vendor starts processing through `transition_order_status` (`start_processing`) even though payment is unpaid. `reservation_expires_at` is cleared and the reservation remains protected while the Order moves through `processing -> on_hold -> processing -> completed`, still `unpaid`. When cash is collected (at delivery or whenever received), Vendor calls `confirm_order_payment`. The system derives the method from the locked current attempt, records the Vendor's cash-receipt attestation (actor, timestamp, new status, and optional note/reference), deducts the still-reserved stock exactly once, creates the receipt exactly once, and sets `payment_status = 'paid'`; `order_status` stays where it is (for example, `completed` remains `completed`).
- **Custom instructions:** Treated like Bank Transfer for processing gating. Payment is completed externally; customers submit reference/details through `/api/orders/payment-details` (`submit_order_payment_details`) without a proof file, and Vendor confirms manually. If the Vendor explicitly chooses to process before payment, only the authorized unpaid-override path is allowed.
- **Future online gateway:** The current `order_payments` row would become a provider-backed attempt. A server-verified webhook invokes shared finalization to mark payment confirmed and perform stock/receipt effects. The Order remains `pending` until the Vendor starts processing, and paid-before-processing gating applies. No customer Order is assumed to use Zụta's Paystack account.
- **Cash already collected on a WhatsApp/manual Order:** `create_manual_order_with_payment` performs Order creation, reservation, current payment creation/confirmation, stock deduction, and receipt creation in one atomic transaction; the Order remains `pending`/`paid` until the Vendor starts processing.

### 5.5 Payment Confirmation and Idempotency

Manual confirmation (`confirm_order_payment`) and any future gateway path follow these shared rules:

1. Acquire row locks in the global lock order: `orders` first, then the current `order_payments` row, then tracked `inventory_items` in ascending `variant_id` order. If the operation is invoked from a gateway webhook, the `webhook_events` lock is acquired before the Order.
2. Confirm the target `order_payment` belongs to the Order/Vendor/Storefront and is `is_current = true`. The current attempt's method fields are kept consistent with the authoritative `orders` snapshot by the creation and replacement functions. Reject a non-current attempt.
3. If this current `order_payment` is already `confirmed`, return idempotent success without creating new stock movements, receipts, events, or history entries. A second distinct confirmed payment for an order is rejected by the unique partial index on `order_payments(order_id) WHERE status = 'confirmed'`.
4. If the Order is `cancelled` (including after reservation expiry released stock), reject confirmation. A late payment after release must not reacquire stock; the vendor creates a new Order or handles a refund outside the system.
5. Verify the expected amount matches the Order total and that the payment belongs to the Order/Vendor/Storefront. Client-supplied amounts are never trusted.
6. For vendor manual confirmation, verify the caller is an active owner/member with Storefront `payments:confirm` permission. Derive the method from the locked `order_payments` row, never from a caller-supplied parameter; permit manual confirmation only for offline methods (`bank_transfer`, `cash_on_delivery`, `custom_instructions`) and never for future `online_gateway`.
7. Update `order_payments`: `status = 'confirmed'`, `reference`, `confirmed_by_user_id`, `confirmed_at`. Keep the confirmed attempt as the Order's current attempt.
8. Insert an immutable `order_payment_events` row with actor, timestamp, previous status, new status, reference, and note. For COD, this records the vendor's attestation that cash was received; the database cannot independently verify physical cash.
9. Update only payment-related Order fields: `payment_status = 'paid'`, `amount_paid_kobo = total_kobo`, `paid_at = now()`, and clear `reservation_expires_at`; log `order_status_history` with `status_kind = 'payment'`. **Do not change `order_status`.** The Order and current-attempt payment-method snapshots are now frozen.
10. For each tracked order item:
    - If `inventory_state = 'reserved'`, transition to `deducted` with `on_hand_delta = -quantity`, `reserved_delta = -quantity`, movement `sale_deduction`, and idempotency key `order_item:{id}:sale`.
    - If already `deducted` for this idempotent retry, skip.
    - If `released`, `restored`, or otherwise not reserved, fail and roll back; do not deduct twice or silently reacquire stock.
    - Untracked items remain `none`.
11. Mark the Order's invoice `status = 'paid'` and create the receipt exactly once using the unique constraints on `order_payments(order_id) WHERE status = 'confirmed'`, `order_payments(order_id) WHERE is_current`, `receipts(order_id)`, and the stock idempotency key. Only a confirmed current payment generates a receipt; the raw receipt token is returned once and only its SHA-256 hash is stored.
12. Commit the entire transaction. Any failure rolls all changes back, including payment, stock, invoice, and receipt effects.

Manual confirmation records the database-derived method snapshot (`bank_transfer`, `cash_on_delivery`, or `custom_instructions`), any reference/note, and actor identity. COD cash confirmation is explicitly an authorized vendor attestation, not independent verification of physical cash. Duplicate confirmation of the same current attempt is an idempotent no-op; confirmation of a distinct second attempt after the order is already paid is rejected.

**Global lock order:** Every function or webhook that locks multiple existing rows uses the same order: `webhook_events` (when applicable) → `orders` → `order_payments` → `inventory_items` in ascending `variant_id` order → `invoices` → `receipts`. Platform subscription billing is a separate lock chain: `webhook_events` → `subscription_payments` → `vendor_subscriptions`. Order creation inserts a new order and payment before locking inventory; no existing order can be concurrently mutated before it is visible.

### 5.6 Cancellation and Stock Restoration

- Normal cancellation (`cancel_order(p_storefront_id, p_order_id, p_reason)`) is allowed only while `order_status` is `pending`, `processing`, or `on_hold` (before dispatch; `shipped_at` must be null) and requires a non-empty reason. `completed` Orders require a future return/refund workflow.
- **Cancellation before payment:** Tracked items still `reserved` move to `released` with `reservation_release` movements and reserved quantity decrement. This includes a processing/on-hold COD Order that is still unpaid. Current `pending`/`awaiting_confirmation` payment attempts become `is_current = false` with status `cancelled` (the row and audit trail are preserved); if the Order was `pending_confirmation`, `payment_status` is explicitly reset to `unpaid` (its history/events are preserved). `order_status` becomes `cancelled`, and the Order/current-attempt payment snapshots are frozen.
- **Cancellation after payment but before completion:** Tracked items that are `deducted` move to `restored` with `cancellation_restore` movements and on-hand increment. This applies to paid Bank Transfer Orders still pending/processing/on-hold and early-paid COD Orders before completion. The confirmed payment record remains confirmed; refund handling is a future workflow. `payment_status` remains `paid`; `order_status` becomes `cancelled`.
- Confirmed payments are not changed to `cancelled`; only pending/awaiting attempts are cancelled.
- Repeated or concurrent cancel calls are idempotent: conditional inventory state updates, lock ordering, and unique ledger idempotency keys ensure stock is never released or restored twice.
- Order cancellation writes `status_kind = 'order'` history and payment-attempt audit events where applicable; it resets `pending_confirmation -> unpaid` in the payment history when no payment was confirmed.

### 5.7 Expiry of Reservations

- A scheduled job (or on-demand function called by server processes, `expire_vendor_order_reservations(p_vendor_id, p_storefront_id, p_limit)`) finds only Orders where:
  - `order_status = 'pending'`,
  - `payment_status <> 'paid'`, and
  - `reservation_expires_at IS NOT NULL AND reservation_expires_at <= now()`.
- For each eligible Order, it locks rows in the global lock order, releases reserved stock for items still `reserved` (moving them to `released` with `reservation_release` movements), cancels pending/awaiting payment attempts by setting the current attempt to `is_current = false` and `cancelled`, explicitly resets `orders.payment_status` from `pending_confirmation` to `unpaid` because no confirmed payment existed, sets `order_status = 'cancelled'` with reason `reservation_expired`, and logs payment/Order history. The Order snapshot is frozen.
- **Processing/on-hold/completed COD Orders are excluded** because starting processing, holding, resuming, or completing clears `reservation_expires_at` and moves `order_status` out of `pending`. The expiry job never releases stock for a COD Order in `processing`, `on_hold`, or `completed`.
- Expiry never touches `deducted` stock; it only applies to reserved pending Orders with `payment_status <> 'paid'`. If an Order is concurrently paid, row locking/state checks ensure only one path succeeds: payment first converts reserved to deducted and expiry becomes a no-op; expiry first cancels/releases and later payment confirmation for that cancelled Order is rejected.
- The job is safe to run repeatedly and concurrently; conditional updates and unique ledger keys prevent duplicate releases.
- Vendors configure reservation windows through Storefront settings (`storefront_settings.reservation_expiry_minutes`). There is no dedicated expiry-extension RPC currently; once processing starts or the Order is held, reservation expiry is cleared/protected, and cancellation is the explicit way to release it.

### 5.8 Paystack Subscription Webhook Flow

```mermaid
stateDiagram-v2
  [*] --> pending
  pending --> trialing: trial starts
  pending --> active: subscription activated
  trialing --> active: trial converts
  active --> past_due: payment failed
  past_due --> active: payment recovered
  active --> cancelled: cancelled at period end / immediate
  past_due --> cancelled: cancellation after failure
  active --> expired: period ended without renewal
  trialing --> expired: trial ended without activation
  cancelled --> [*]
  expired --> [*]
```

Paystack webhook handling applies only to platform subscription billing initially:

1. Worker receives the raw request body and verifies the Paystack `x-paystack-signature` HMAC SHA-512 before any database state change. Invalid signatures are rejected without storing an event.
2. Derive a deterministic `dedupe_key` from the event type, provider transaction/reference identifier, and relevant status/payload hash. Replays and duplicate deliveries must produce the same key.
3. Insert the event into `webhook_events` with scope `platform_subscription` and status `received`, using `ON CONFLICT (provider, scope, dedupe_key) DO NOTHING`. The unique constraint prevents duplicate rows; the existing row is then locked for claim.
4. **Claim transaction (committed separately):** lock the event row with `FOR UPDATE`. If status is `processed` or `ignored`, acknowledge with HTTP 200 and make no changes. If status is `processing` and `lease_expires_at > now()`, another worker owns an active lease; acknowledge without changing state (HTTP 200/202) and do not steal the lease. If status is `failed` and `attempts >= max_attempts`, return HTTP 200 and leave the event for explicit operator requeue. Otherwise claim the event by setting `status = 'processing'`, `attempts = attempts + 1`, `claim_token = gen_random_uuid()`, `claimed_at = now()`, `lease_expires_at = now() + lease_interval`, and `last_error = null`, then commit the claim. The worker retains the returned `claim_token` as its fencing token.
5. **Processing transaction:** validate references against known `subscription_payments`, `vendor_subscriptions`, local `subscription_plans`, expected amount, and currency; do not trust plan price or entitlement from the payload alone. In the same transaction, update `subscription_payments` (`success`/`failed`/`reversed`), update subscription status/periods, and mark the event `processed` (with `processed_at = now()`, lease fields cleared) only with `WHERE id = event_id AND status = 'processing' AND claim_token = current_claim_token`. If an event is intentionally ignored, mark it `ignored` under the same fence and acknowledge with HTTP 200.
6. **Rollback/failure handling:** if processing fails, the processing transaction rolls back all business changes and does not mark the event processed. In a separate transaction, record failure only under the same claim fence: set status `failed`, `last_error`, `processed_at = null`, clear `claim_token`/`claimed_at`/`lease_expires_at`, and return a 5xx response so Paystack retries safely. A stale worker whose claim was replaced cannot mark processed or failed because its `claim_token` no longer matches.
7. **Stale-lease recovery:** a scheduled service-role operation reclaims events stuck in `processing` with `lease_expires_at <= now()` by transitioning them to `failed`/claimable and incrementing attempts only through the same atomic claim rules. At most one worker can win a lease. Reaching `max_attempts` leaves the event `failed` with a recorded error and stops automatic claims until an operator requeues it.
8. Duplicate or replayed deliveries cannot change already-finalized payment/subscription state because processed/ignored events are terminal no-ops and every downstream update is idempotent. Return appropriate 2xx responses for duplicates/terminal events and 5xx for retryable failures.
9. All webhook transactions that touch multiple existing rows follow the global lock order; platform subscription billing uses `webhook_events` → `subscription_payments` → `vendor_subscriptions`.

Future customer order gateway webhooks use the same deduplication table with scope `order_payment`, vendor-scoped credentials, and the shared finalization operation. They lock `webhook_events` first, then `orders` → `order_payments` → `inventory_items` (ascending `variant_id`) → `invoices` → `receipts`. Paystack's platform secret is not used to assume control of customer order funds.

---

## 6. Row Level Security Strategy

### 6.1 Helper Functions and Roles

RLS helpers should be `SECURITY DEFINER`, `STABLE` where possible, with `search_path` fixed to safe schemas and execution granted only to intended roles:

- `is_vendor_owner(vendor_id uuid) boolean` — true when `auth.uid()` equals `vendors.owner_user_id`.
- `has_vendor_access(vendor_id uuid) boolean` — true for active owner or active `vendor_members` user.
- `has_vendor_permission(vendor_id uuid, permission text) boolean` — owner/admin implicit access plus role/permission checks for staff.
- `has_storefront_access(vendor_id uuid, storefront_id uuid) boolean` — Storefront assignment/access check for a Vendor member or owner.
- `has_storefront_permission(vendor_id uuid, storefront_id uuid, permission text) boolean` — Storefront-scoped permission check used by RLS policies, triggers, and order/payment RPCs.
- `is_storefront_public(vendor_id uuid)` / `is_storefront_public(vendor_id uuid, storefront_id uuid)` — Vendor active and Storefront `published` / matching active Vendor's Storefront.
- `is_public_product(product_id uuid) boolean` — product published/public under a publicly visible Storefront.
- `is_public_variant(variant_id uuid) boolean` — active, non-deleted variation under a public product in the same Storefront.
- `app_private.guard_order_status_transition()` / `guard_storefront_order_ownership()` / `guard_order_financial_scope()` / `enforce_storefront_access()` — trigger-level status/payment independence, ownership, Storefront-consistency, and required-`storefront_id` guards.

Authoritative roles:

- `anon`: public unauthenticated storefront reads only.
- `authenticated`: Supabase Auth users; access determined by RLS and staff permissions.
- `service_role`: server-only Cloudflare Worker operations; never exposed in client code; bypasses RLS but must still use validated functions and least-privilege data access.
- Internal helper functions are not executable by `anon`/`authenticated` unless they are safe RPC entry points.

### 6.2 Policy Matrix

| Table | `anon` / public | `authenticated` vendor user | Notes |
|---|---|---|---|
| `profiles` | None | Select/update own row only | Auth trigger creates row |
| `vendors` | None | Select own owner/member vendors | No direct insert/update/delete; secure RPC only |
| `vendor_profiles` | None | Select own vendor | Updates via restricted RPC |
| `vendor_settings` | None | Select own vendor | Updates via restricted RPC |
| `vendor_members` | None | Select own row; owner/admin select tenant members | Writes via owner RPC only |
| `storefronts` | Select published storefronts of active vendors | Select own vendor; writes via storefront RPC | Slug changes via dedicated function |
| `reserved_slugs` | None | None directly | Availability via secure function |
| `categories` | Select active categories under public storefront | Select all own vendor; catalog writers insert/update own | Tenant check on every write |
| `tags` | Select tags for public storefront catalog | Select all own; catalog writers modify own | Soft delete |
| `product_tags` | Select for public products/tags | Select/modify own vendor products | Composite tenant FKs |
| `products` | Select `published` + `public` + storefront public + vendor active | Select all own vendor incl. draft/archived; catalog writers insert/update own | Protected fields via trigger/functions |
| `product_attributes` | Select for publicly visible vendor catalog | Select/modify own vendor | Tenant check |
| `product_attribute_values` | Select for publicly visible vendor catalog | Select/modify own vendor | Tenant check |
| `product_options` | Select where parent product is public | Select/modify own vendor catalog | `is_public_product` helper |
| `product_option_values` | Select where parent product is public | Select/modify own vendor catalog | Tenant/attribute validation |
| `product_variants` | Select active non-deleted under public products | Select all own; catalog writers modify own | No inventory data stored here |
| `product_variant_option_values` | Select for public product variants | Select/modify own vendor catalog | Trigger validates combinations |
| `product_images` | Select non-deleted images for public products | Select/modify own vendor catalog | R2 key only |
| `inventory_items` | **None** | Select own vendor | No direct writes; inventory RPC only |
| `inventory_movements` | **None** | Select own vendor | Insert-only via functions; no direct writes |
| `customers` | None | Select/insert/update own vendor (read policy requires Vendor `orders:manage`) | Soft delete; no cross-tenant access; customers remain Vendor-wide |
| `orders` | None | Select rows only where `has_storefront_permission(vendor_id, storefront_id, 'orders:manage')` | No direct insert/update/delete; Storefront-scoped order RPC only; order-access token validated by Worker, not a public table read |
| `order_items` | None | Select via Storefront `orders:manage` policy | Functions write |
| `order_status_history` | None | Select via Storefront `orders:manage` policy | Functions write |
| `vendor_payment_methods` | **None** on the base table; safe `storefront_payment_methods_public` view only | Select via Storefront `orders:manage` or `payment_methods:manage`; **no direct writes** (RPC only) | Public view exposes explicit customer-facing columns only; `requires_confirmation` and unpaid-fulfilment flags never public; DB check limits `allow_unpaid_fulfillment` to COD |
| `order_payments` | **None** | Select via Storefront `orders:manage` policy | No direct writes; payment functions only |
| `order_payment_events` | **None** | Select via Storefront `orders:manage` policy | Insert-only via functions |
| `order_payment_proofs` | **None** | Select only via Storefront `orders:manage` policy | No direct browser writes; metadata/state via service-only proof RPCs and authenticated `reject_order_payment`; R2 objects are private |
| `invoices` | **None** (hashed-token RPC only) | Select via Storefront `orders:manage` policy | No direct writes; function manages tokens |
| `receipts` | **None** (hashed-token RPC only) | Select via Storefront `orders:manage` policy | No direct writes |
| `paystack_customers` | None | Select own vendor billing mapping | Service writes only |
| `subscription_plans` | Select active plans | Select active plans | Service writes only |
| `vendor_subscriptions` | None | Select own vendor subscriptions | Service/webhook writes only |
| `subscription_payments` | None | Select own vendor billing history | Service/webhook writes only |
| `webhook_events` | **None** | **None** | Service role/internal functions only; RLS enabled with no public policies |

### 6.3 Public Storefront Safety

- Public queries never access `inventory_items`, `inventory_movements`, orders, customers, payments, or billing tables.
- Public storefront product responses expose product/variation display data, pricing, and availability as booleans through `get_public_storefront_catalog`, which excludes digital products and variants. They never expose exact on-hand quantity, reserved quantity, or low-stock threshold. `get_storefront_variant_availability` also excludes non-public and digital variants.
- `get_storefront_variant_availability(variant_id)` is a restricted `SECURITY DEFINER` function (fixed `search_path`, `STABLE`, explicit public predicates) that validates active vendor, published storefront, public product, active non-deleted variation, and computes only `in_stock` and `purchasable` booleans from private inventory. It returns no row for non-public variants. Execute is granted only to `anon` and `authenticated`; the underlying inventory tables remain inaccessible to both.
- `get_public_storefront_settings(slug)` is the restricted public settings projection. It returns only approved Storefront public fields, effective WhatsApp, and delivery/pickup configuration; it omits private settings, storage keys, low-stock thresholds, reservation settings, invoice terms, and notification preferences. Anonymous and authenticated callers cannot read raw `storefront_settings` or `vendor_profiles` rows.
- Storefront delivery/pickup flags, flat fee, and optional free-delivery threshold are writable only through authenticated `update_storefront_settings(vendor_id, storefront_id, patch)`. The fixed-search-path security-definer RPC validates patch keys and values, locks and authorizes the exact Storefront, and rejects archived Storefronts. Anonymous callers cannot select raw `storefronts`; public identity, settings, and catalogue use only the curated RPCs.
- Migration 0035 ensures every Storefront has its required `storefront_settings` row: it backfills only absent rows with database defaults without overwriting existing settings, and `create_vendor_account` now inserts the initial Storefront's settings row in the same onboarding transaction. Owner reads remain through the existing authenticated, Storefront-scoped RLS SELECT path; no schema usage or helper permission is granted to browser roles.
- Hidden/archived products, draft products, unpublished storefronts, and suspended vendors are excluded by RLS, view/function predicates, and server validation.
- A dedicated `storefront_payment_methods_public` view exposes only active customer-facing columns (`id`, `vendor_id`, `storefront_id`, `method_type`, `label`, `instructions`, `public_config`) for active Vendors with published Storefronts. `public_config` is projected to bank name/account name/account number for bank transfer and `{}` for other methods. The view is defined with a privileged owner and `security_invoker`/barrier protections as migrated; direct `anon` access to `vendor_payment_methods` is revoked. It never exposes `is_active`, `requires_confirmation`, `allow_unpaid_fulfillment`, or other internal controls.
- Public availability and payment-method views/functions do not accept tenant or quantity filters from clients and are subject to edge rate limiting.
- Public Order-token reads never expose payment-proof object keys, filenames, actors, or files. `get_public_order` returns only `payment_proof_status` and the latest rejected proof's `payment_rejection_reason` for the current attempt; proof files require an authenticated Vendor session through the RLS-scoped Worker route.

### 6.4 Protected Writes and Column Rules

- Authenticated clients never directly write orders, order items, order payments, payment events, payment proofs, `vendor_payment_methods`, invoice/receipt token fields, inventory quantities, inventory movements, subscription records, or webhook events.
- `vendor_payment_methods` inserts/updates/deactivations go through vendor-authorized RPCs; direct write privileges and write policies are omitted. The database checks `allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery'` on `vendor_payment_methods` and `orders` (`payment_method_type_snapshot = 'cash_on_delivery'`), so direct or RPC attempts cannot enable unpaid fulfillment for bank transfer, custom instructions, or future gateways. `order_payments` has no `allow_unpaid_fulfillment` column; the current attempt's `method_type` must match the Order snapshot.
- Order and current-attempt payment-method snapshots are written only by checkout/manual-order creation and the restricted `replace_order_payment_attempt` function. Replacement is rejected once the Order leaves `pending`, is paid, or is cancelled. Storefront ownership triggers reject reassigning `vendor_id`/`storefront_id`, and child rows must reference an existing same-Vendor/same-Storefront Order (and payment attempt for events).
- Every order-domain table (`orders`, `order_items`, `order_status_history`, `order_payments`, `order_payment_events`, `order_payment_proofs`, `invoices`, `receipts`, `vendor_payment_methods`) must have a non-null `storefront_id` belonging to the same Vendor. `app_private.enforce_storefront_access()` and `app_private.guard_order_financial_scope()` reject missing, deleted, or cross-Storefront references on insert/update; clients with a single Storefront assignment cannot read or mutate another Storefront's Orders. Migration 0037 limits the financial-scope trigger's `order_payment_id` checks to event/proof tables and prevents reassigning that payment reference on update.
- Vendor ownership, vendor status, and billing fields are not directly updatable. RPCs whitelist allowed fields and verify roles.
- `vendor_id` on tenant rows is immutable after creation; triggers reject attempts to change tenant ownership.
- `change_storefront_slug` validates format and reserved slugs, locks the storefront row, inserts the previous slug into `reserved_slugs` permanently, updates the slug, and writes audit metadata.
- Client-supplied `vendor_id` is never trusted as authorization. The server/functions derive or verify vendor membership from auth context and resource IDs.
- Product option/gallery/variation writes are validated through triggers/functions to preserve variation combination uniqueness and tenant consistency.

### 6.5 Public Token Security

- Invoice/receipt tokens are generated with at least 256 bits of cryptographic randomness; legacy/rotation tokens use base64url, while checkout-created order and invoice tokens use 64 lowercase hex characters (256 bits).
- Only the SHA-256 hex hash is stored. Raw tokens are returned once at creation/rotation and never logged.
- Order-access tokens for customer payment-proof submission and order-token document access use the same high-entropy/hash-only pattern (`orders.order_access_token_hash`, expiry, revocation, rotation fields). The raw token is generated as 64 hex characters (256 bits), returned once, and never stored or logged.
- Checkout generates paired order/invoice tokens, submits them with an idempotency key, and stores pending checkout state browser-side keyed by Storefront with a 24-hour TTL; retries reuse tokens only for an unchanged normalized draft, and success clears pending state. `create_public_storefront_order` validates token pairs, rejects mismatched replay tokens, and returns existing raw tokens only after matching both hashes.
- `get_public_order_invoice(p_order_token)` and `get_public_order_receipt(p_order_token)` use only the order-token hash plus unexpired/unrevoked state and same-Vendor/same-Storefront joins; they return limited invoice/receipt snapshots. Order-token document links and public route responses stay `no-store` and `no-referrer`; raw tokens are not logged.
- The Cloudflare custom-instruction endpoint (`/api/orders/payment-details`) validates token format, request size/length, and passes the raw token only over the server-side `service_role` connection to `submit_order_payment_details(p_access_token, p_reference, p_note, p_client_ip)`. That service-role-only function is now restricted to `custom_instructions`; it hashes the token internally, stores only hashes, validates expiry/revocation, Order state, current payment attempt, and rate limits by token/client hash. There is no `anon` or `authenticated` execute grant for that function.
- The Bank Transfer proof endpoint (`POST /api/orders/payment-proofs`) accepts multipart token, file, required reference, optional note, and client IP; enforces a capped request-body read, MIME/content validation and 5 MB file limit, then uses `service_role` RPCs `reserve_order_payment_proof`, `finalize_order_payment_proof`, and `cancel_order_payment_proof` around private R2 upload. The raw token is hashed inside PostgreSQL and is never stored or logged. Proof submissions share the token/client/10-minute rate limit (eight attempts) and fail closed when R2 binding/service-role/URL configuration is missing.
- Authenticated proof retrieval (`GET /api/orders/payment-proofs/[id]`) requires a bearer session; it loads proof metadata through user-scoped RLS (Storefront `orders:manage`), fetches the private R2 object, and serves only `uploaded`, `rejected`, or `superseded` proofs with `private, no-store`, no-referrer, nosniff, same-origin resource policy, sandbox CSP, and safe attachment disposition. There is no public proof URL or anonymous base-table read.
- Public Order/invoice/receipt reads use the separate `get_public_order`/`get_public_invoice`/`get_public_receipt` RPCs plus the Migration 0038 order-token `get_public_order_invoice`/`get_public_order_receipt` RPCs, which hash the supplied token internally and are granted to `anon`/`authenticated`. `get_public_order` adds proof status, last rejection reason, invoice/receipt numbers and status, amount paid, paid/placed timestamps, and limited line snapshots, never proof keys/files or rejection actor IDs.
- Tokens should be sent in URLs with `Referrer-Policy: no-referrer` and `Cache-Control: no-store` on public document responses.
- Public lookup functions return only the limited invoice/receipt/Order snapshot, not internal notes, vendor private data, token hashes, or other tenant records.
- Rate limiting can be applied at the Worker/edge layer for public token endpoints in addition to the database token/client/window limit for payment submissions.

---

## 7. Transactional Database Functions

All sensitive functions should:

- Execute each business mutation in a single PostgreSQL transaction per call (the webhook claim/processing/failure phases are separate fenced transactions as defined in Section 5.8).
- Use `SECURITY DEFINER` only where needed, with fixed `search_path`, fully qualified object names, and minimal grants. Revoke default execute from `PUBLIC`, `anon`, and `authenticated`, then grant only the intended roles.
- Validate caller membership/role through `auth.uid()` for vendor-initiated calls; use service-role-only execution for system checkout/webhook functions.
- Lock affected rows in the global deterministic order defined in Section 5.5, enforce state transitions, write audit/history rows, and be idempotent through unique keys and status checks.

Explicit function-execute grant model:

| Function class | Execute roles |
|---|---|
| Safe public storefront functions (`get_public_storefront`, `get_public_storefront_settings`, `get_public_storefront_catalog`, `get_storefront_variant_availability`, public `get_public_order`/`get_public_invoice`/`get_public_receipt`/`get_public_order_invoice`/`get_public_order_receipt` token lookups) | `anon`, `authenticated` |
| Vendor-authenticated RPCs (`create_vendor_order`, `create_manual_order_with_payment`, `transition_order_status`, `confirm_order_payment`, `cancel_order`, `replace_order_payment_attempt`, `reject_order_payment`, `restore_returned_order_stock`, `save_vendor_payment_method`, `expire_vendor_order_reservations`, `manage_order_access_token`, `manage_document_token`, etc.) | `authenticated` (function must still verify `auth.uid()` membership/Storefront permission); `service_role` only where explicitly granted. `reject_order_payment` requires Storefront `payments:confirm`. |
| Storefront checkout and payment submission (`create_public_storefront_order`, `submit_order_payment_details`, `reserve_order_payment_proof`, `finalize_order_payment_proof`, `cancel_order_payment_proof`) | `service_role` only; never `anon`/`authenticated` |
| `expire_vendor_order_reservations` | `authenticated` (requires active Storefront + `orders:manage` when `auth.uid()` is present) and `service_role`; with no auth context the function acts as system identity |
| `cancel_order` | `authenticated` (requires Storefront `orders:manage`) and `service_role`; with no auth context it is the system/expiry path |
| `storefront_payment_methods_public` | `SELECT` granted to `anon`/`authenticated`/`service_role`; base table `vendor_payment_methods` has no `anon` grant |

### 7.1 Auth and Onboarding

- `handle_new_user()` — auth trigger inserts `profiles`.
- `create_vendor_account(...)` — creates `vendors`, `vendor_profiles`, `vendor_settings`, a draft `storefronts` row, and its default `storefront_settings` row atomically; caller becomes `owner_user_id`. Migration 0035 closes an onboarding gap where a newly registered Vendor's first Storefront lacked this required settings row. Owner access remains implicit through the existing Storefront authorization helper; no RLS or membership bypass is added.
- `update_vendor_profile(...)` / `update_vendor_settings(...)` — owner/admin permitted whitelisted field updates.
- `transfer_vendor_ownership(vendor_id, new_owner_user_id, ...)` — authorized owner-only transaction; records audit; protects against unauthorized ownership changes.
- `set_vendor_member_role(...)` / `remove_vendor_member(...)` — owner/admin staff management with role hierarchy and protections.

### 7.2 Storefront and Slug

- `is_slug_available(slug)` — checks normalization, reserved slugs, existing storefronts, and format.
- `change_storefront_slug(vendor_id, new_slug)` — locks storefront, validates format/availability, permanently inserts previous slug into `reserved_slugs`, updates slug, writes audit metadata.
- `publish_storefront(vendor_id)` / `unpublish_storefront(vendor_id)` — validates required storefront/Vendor state and updates publication fields.

### 7.3 Catalog and Variations

- `set_product_variants(product_id, variations[])` — transactionally creates/updates variations and option-value joins, computes canonical `variant_key`, validates default-variation rules, checks duplicate combinations/SKUs, and maintains inventory rows.
- `bulk_upsert_products(...)` / `bulk_update_variants(...)` — transaction-safe bulk create/update with server validation; fail or report per-row errors according to chosen import contract.
- `recalculate_product_price_range(product_id)` — trigger/helper maintaining cached min/max effective price.
- `get_storefront_variant_availability(variant_id)` — `SECURITY DEFINER`, `STABLE`, fixed-`search_path` public function granted to `anon`/`authenticated`. It returns only `in_stock` and `purchasable` booleans for an active non-deleted variation under a public published product/storefront of an active vendor, derives availability from private inventory, and returns no row for non-public variants. It never returns quantities, thresholds, or inventory row IDs.
- `adjust_inventory(variant_id, on_hand_delta, reason_code, note, actor)` — vendor-authorized manual stock adjustment/restock; locks inventory row, validates resulting non-negative quantities, writes ledger entry.
- `bulk_adjust_inventory(...)` — batch manual adjustment with per-row validation.

### 7.4 Orders, Checkout, and Inventory

- `create_vendor_order(p_storefront_id, p_channel, p_customer, p_delivery, p_payment_method_id, p_lines, p_idempotency_key, p_vendor_id, p_order_access_token, p_invoice_access_token)` — authenticated Vendor order-creation path requiring an active Vendor Storefront and Storefront `orders:manage` (or `service_role` with `p_vendor_id` resolved; `p_channel` must be `whatsapp`, `manual`, or `storefront`). It validates customer contact, line count (1–50), delivery method/config, exact-Vendor/exact-Storefront published products and variations, and server-computes prices/totals. It creates or matches a Vendor-wide customer, inserts an Order with `storefront_id`, `order_status = 'pending'`, `payment_status = 'unpaid'`, the authoritative payment-method snapshot and `storefront_id`-scoped items, inserts the initial `is_current = true` `pending` payment attempt and initial history rows, reserves tracked Storefront inventory with ledger movements, sets `reservation_expires_at` from `storefront_settings`, and creates the Storefront-scoped invoice record. Both optional token parameters must be present as a valid 64-hex pair or both null; supplied tokens are used or new 256-bit tokens are generated, only SHA-256 hashes are stored, and raw tokens are returned once. Vendor/Storefront idempotency keys are honored only when supplied tokens match the stored hashes; mismatched replay tokens and keys reused for another Storefront are rejected (Migration 0038).
- `create_public_storefront_order(p_storefront_id, p_customer, p_delivery, p_payment_method_id, p_lines, p_idempotency_key, p_order_access_token, p_invoice_access_token)` — **service-role-only** public checkout entry point; rejects calls with a present `auth.uid()`, resolves the Vendor only from a published, non-deleted Storefront of an active Vendor, and delegates to `create_vendor_order` with `p_channel = 'storefront'`, the exact Storefront ID, and the token pair. Browser clients must not call `create_vendor_order`.
- `get_public_order_invoice(p_order_token)` / `get_public_order_receipt(p_order_token)` — safe public `SECURITY DEFINER`, `STABLE`, fixed-`search_path` functions granted to `anon`/`authenticated`/`service_role`; they hash the order token internally, enforce unrevoked/unexpired order-token access, and return limited same-Vendor/same-Storefront invoice or receipt snapshots. They do not expose token hashes or internal proof data.
- `create_manual_order_with_payment(p_vendor_id, p_storefront_id, p_customer, p_delivery, p_payment_method_id, p_lines, p_reference, p_idempotency_key)` — authenticated Vendor function requiring Storefront `payments:confirm`; atomically creates a `manual`-channel Order through `create_vendor_order` and immediately confirms its current payment through `confirm_order_payment`. The Order stays `pending` with `payment_status = 'paid'` (stock reserved then deducted, invoice paid, one receipt created); it does not enter `processing`/`completed` until `transition_order_status`. Any failure rolls back every effect; payment is recorded as Vendor attestation with the reference/note.
- `confirm_order_payment(p_storefront_id, p_order_id, p_reference, p_note)` — Vendor manual confirmation requiring active Storefront `payments:confirm` permission. Locks the Order and its current payment attempt; returns an idempotent success if that attempt is already `confirmed`; rejects a missing current attempt, a non-`pending`/non-`awaiting_confirmation` attempt, `payment_status = 'paid'`, or a `cancelled` Order. It derives the method from the locked attempt (offline methods only), deducts tracked reserved stock, marks the attempt `confirmed` with actor/timestamp/reference, sets the Order `payment_status = 'paid'`, `amount_paid_kobo = total_kobo`, `paid_at = now()`, clears `reservation_expires_at`, marks the invoice `paid`, writes payment history/events, and creates the receipt exactly once returning its raw token. It never changes `order_status`.
- `transition_order_status(p_storefront_id, p_order_id, p_action, p_reason, p_unpaid_override)` — Vendor Order-lifecycle RPC requiring Storefront `orders:manage`. Supported actions are `start_processing` (`pending -> processing`, sets `confirmed_at`, clears expiry), `put_on_hold` (`pending`/`processing -> on_hold`, requires a reason, clears expiry), `resume_processing` (`on_hold -> processing`, sets `confirmed_at` when missing, clears expiry), and `complete` (`processing -> completed`, sets `completed_at`). Starting/resuming/completing requires `payment_status = 'paid'` or `orders.allow_unpaid_fulfillment = true` (COD-only); otherwise start/resume requires `p_unpaid_override = true`, the Vendor `orders:fulfill_unpaid` permission, and a non-empty reason (recorded as an audited override). It logs `status_kind = 'order'` history and never changes payment state.
- `cancel_order(p_storefront_id, p_order_id, p_reason)` — Vendor-authenticated cancellation requiring Storefront `orders:manage`, and also the system/service cancellation path used by reservation expiry when called without `auth.uid()`. Allowed only from `pending`, `processing`, or `on_hold` and before dispatch (`shipped_at IS NULL`); a non-empty reason is required. Locks the Order, releases `reserved` stock (`reservation_release`) before payment or restores `deducted` stock (`cancellation_restore`) after payment, marks current `pending`/`awaiting_confirmation` attempts `is_current = false` and `cancelled`, explicitly resets `pending_confirmation -> unpaid` when no payment was confirmed, sets `order_status = 'cancelled'`, `cancelled_at`, `cancelled_reason`, clears `reservation_expires_at`, and writes Order/payment history. Confirmed payments remain confirmed for future refund handling.
- `replace_order_payment_attempt(p_storefront_id, p_order_id, p_payment_method_id)` — Vendor RPC requiring Storefront `orders:manage`, allowed only while `order_status = 'pending'`, `payment_status IN ('unpaid', 'pending_confirmation')`, and the current attempt is not `confirmed`. The target method must be active and owned by the same Vendor/Storefront. It marks the old attempt `is_current = false`/`cancelled`, inserts a new current `pending` attempt, atomically updates the Order snapshot (selected method, type/label/instructions, public bank config, COD-only `allow_unpaid_fulfillment`), resets `payment_status` to `unpaid` when it was `pending_confirmation`, and logs payment events/history.
- `restore_returned_order_stock(p_storefront_id, p_order_id, p_order_item_id, p_reason)` — Vendor RPC requiring Storefront `orders:manage`, allowed only for `completed` Orders with `payment_status = 'paid'`. Requires a reason and an Order item currently in `deducted` state; idempotently returns success if already `restored`; otherwise applies `return_restore` inventory movement (increment on-hand), marks the item `restored`, and writes ledger rows. It does not mutate the confirmed payment or receipt.
- `expire_vendor_order_reservations(p_vendor_id, p_storefront_id, p_limit)` — reservation-expiry batch with `p_limit` 1–500 (default 100). When called by an authenticated user it requires an active Storefront and Storefront `orders:manage`; `service_role`/system calls with no `auth.uid()` run as system. It selects at most `p_limit` Orders for that Vendor/Storefront with `order_status = 'pending'`, `payment_status <> 'paid'`, and `reservation_expires_at <= now()`, ordered by expiry/id `FOR UPDATE SKIP LOCKED`, calls `cancel_order(..., 'reservation_expired')` for each, and returns the processed count. Pending `pending_confirmation` Orders are reset to `unpaid` and cancelled; paid or already processing/on-hold/completed Orders are never targeted.
- `manage_order_access_token(p_storefront_id, p_order_id, p_action)` — Vendor RPC requiring Storefront `documents:manage`, accepting `rotate` or `revoke`. Rotation generates a new 256-bit (64-hex) token, stores only its SHA-256 hash with a new 7-day expiry and `order_access_token_rotated_at`, clears revocation, and returns the raw token once. Revocation sets `order_access_token_revoked_at` and clears the return token.
- `save_vendor_payment_method(p_vendor_id, p_storefront_id, p_method_id, p_method_type, p_label, p_instructions, p_public_config, p_is_active, p_allow_unpaid)` — Vendor RPC requiring Storefront `payment_methods:manage`; inserts when `p_method_id` is null or updates the same-Vendor/Storefront method. Validates type (`bank_transfer`, `cash_on_delivery`, `custom_instructions`), labels/instructions lengths, structured bank config (bank name, account name, 10-digit account number), and COD-only `allow_unpaid_fulfillment`. Methods are deactivated via `p_is_active = false`; there is no delete RPC and direct table writes are not granted.
- `app_private.apply_order_stock(...)` / `apply_order_item_stock(...)` — internal stock helpers invoked inside Order RPCs; never client-executable. They lock Order/items, order rows by `variant_id`, enforce conditional `inventory_state` transitions, update Storefront-owned inventory by the exact `storefront_id`, and write idempotent `inventory_movements`. `app_private.guard_order_status_transition()`, `guard_storefront_order_ownership()`, `guard_order_financial_scope()`, `enforce_storefront_access()`, and `serialize_vendor_order_creation()` are internal trigger/guard helpers enforcing allowed status pairs/timestamps, immutable ownership, Storefront existence/order-child consistency, and per-Vendor/Storefront creation serialization.

### 7.5 Customer Order Payment Methods

- `submit_order_payment_details(p_access_token, p_reference, p_note, p_client_ip)` — **service-role-only** function; no `anon` or `authenticated` execute grant. It validates input lengths/format (token must be a 64-hex raw order-access token), hashes the token and client IP with SHA-256, and applies an insert/update rate limit in `order_payment_submission_limits` (at most 8 recorded attempts per token/client within a 10-minute window; limited calls return an idempotent rate-limited result). It resolves the Order by hash only when the token is unrevoked and unexpired, rejects a `cancelled` Order, and locks its current payment attempt. The attempt must be `pending` or `awaiting_confirmation` and its method must be `bank_transfer` or `custom_instructions`; COD/future gateway attempts use other paths. For an already-`awaiting_confirmation` attempt it updates the reference and returns idempotently; for a `pending` attempt it moves `order_payments.status` `pending -> awaiting_confirmation`, sets `orders.payment_status` `unpaid -> pending_confirmation`, and writes customer payment history/events. It never confirms payment and never changes `order_status`. Raw tokens are not stored or logged.
- `replace_order_payment_attempt(p_storefront_id, p_order_id, p_payment_method_id)` — Vendor replacement function; see Section 7.4. Replacement is available only while the Order is `pending`, unpaid/`pending_confirmation`, and has no confirmed current attempt; the old attempt becomes non-current and cancelled, and the new attempt becomes current with a matching Order snapshot.
- Vendor payment-method management: `save_vendor_payment_method(...)` (Section 7.4) creates, updates, and activates/deactivates Storefront-scoped methods. Direct table writes are not granted. `allow_unpaid_fulfillment` is true only for COD; database CHECK constraints enforce this on `vendor_payment_methods` and `orders` (`orders.payment_method_type_snapshot = 'cash_on_delivery'`), and `order_payments` has no such flag.
- `manage_order_access_token(p_storefront_id, p_order_id, p_action)` — Vendor token rotation/revocation; stores only new SHA-256 hashes and returns the raw token once on rotation (Section 7.4).
- `storefront_payment_methods_public` — public read view (not a base-table grant) exposing only active methods for published Storefronts of active Vendors with columns `id`, `vendor_id`, `storefront_id`, `method_type`, `label`, `instructions`, and a structured `public_config` limited to bank-transfer bank/account fields (empty object for other methods). It never exposes `is_active`, `requires_confirmation`, `allow_unpaid_fulfillment`, or other internal controls.

### 7.6 Invoices and Receipts

- Invoices are created inside `create_vendor_order` with a Vendor-unique invoice number and a hashed invoice access token (client-supplied checkout token or generated 256-bit token from Migration 0038); there is no separate public "ensure invoice" RPC in the current implementation.
- `manage_document_token(p_kind, p_document_id, p_action)` — Vendor RPC requiring Vendor `documents:manage`, with `p_kind IN ('invoice', 'receipt')` and `p_action IN ('rotate', 'revoke')`; updates only the hash/rotation/revocation fields on the matching Vendor document and returns the raw token once on rotation.
- `get_public_invoice(p_token)` / `get_public_receipt(p_token)` — `SECURITY DEFINER`, `STABLE`, fixed-`search_path` functions granted to `anon`/`authenticated`/`service_role`; they hash the supplied token internally, join only the same-Vendor/same-Storefront Order and published Storefront, enforce unrevoked and unexpired tokens, and return limited invoice/receipt snapshots.
- `get_public_order_invoice(p_order_token)` / `get_public_order_receipt(p_order_token)` — Migration 0038 order-token-derived public reads granted to `anon`/`authenticated`/`service_role`; the order token is hashed internally and must be unrevoked and unexpired. The order page and Thank You confirmation use these routes to expose invoice/receipt views without learning separate document tokens.
- Receipts are created inside `confirm_order_payment` exactly once when payment is confirmed, using the unique confirmed-payment-per-Order constraint and unique `(vendor_id, order_id)` receipt constraint; there is no standalone receipt-creation RPC. Receipt creation is independent of `order_status` (for example COD completed-unpaid creates the receipt only when cash is later confirmed).
- Invoice `status` updates from `unpaid` to `paid` during payment confirmation; receipt content is immutable after issuance except token rotation/revocation through `manage_document_token`.

### 7.7 Platform Subscription Billing

- `create_or_update_paystack_customer(vendor_id, customer_code, email)` — server-only mapping function.
- `start_vendor_subscription(vendor_id, plan_id, ...)` — server-only; validates plan, creates pending/trialing subscription and local expected payment record; returns data needed for Paystack initialization from server environment. No secrets stored in DB.
- `cancel_vendor_subscription(vendor_id, reason, at_period_end)` — server-only/billing function; updates cancellation intent and status transitions.
- `process_paystack_subscription_event(event_key, payload...)` — service-role-only after signature verification; claims the event under the lease/fence rules, validates against local subscription/plan/payment, updates `subscription_payments` and `vendor_subscriptions` transactionally in the processing transaction, and marks the event processed only under the matching `claim_token`. It does not trust provider payload amounts without matching local plan expectations.
- `record_webhook_event(...)` / `claim_webhook_event(...)` / `mark_webhook_processed(...)` / `mark_webhook_failed(...)` — service-role/internal replay-protection helpers. Claiming locks the event row, honors active leases, increments `attempts`, sets `claim_token`/`claimed_at`/`lease_expires_at`; completion/failure updates are fenced by `status = 'processing' AND claim_token = current_claim_token`; terminal processed/ignored events are immutable no-ops.
- `recover_stale_webhook_events(now)` — service-role/scheduled helper that reclaims or fails events stuck in `processing` after `lease_expires_at`, using the same atomic claim/fencing rules and respecting `max_attempts`.
- `renew_subscription_period(...)`, `mark_subscription_past_due(...)`, `expire_expired_subscriptions(...)` — internal webhook/scheduled helpers with idempotent state checks; do not trust provider payload amounts without matching local plan expectations.

---

## 8. Indexing and Performance Recommendations

Every foreign key column should be indexed, with composite indexes beginning with `vendor_id` where tenant filtering is common.

### 8.1 Identity and Storefront

- `vendors(owner_user_id)`; `vendors(status)`.
- `vendor_members(user_id)` and unique `(vendor_id, user_id)`; partial index for active members.
- `storefronts(slug)` unique; lower/normalized slug unique; `storefronts(vendor_id)` unique.
- `reserved_slugs(slug)` primary key; `reserved_slugs(previous_vendor_id)`.
- `profiles` primary key only.

### 8.2 Catalog

- `categories(vendor_id, parent_id)`; unique partial `(vendor_id, slug)` where `deleted_at IS NULL` and active; `categories(vendor_id, position)`.
- `tags(vendor_id)`; unique partial `(vendor_id, slug)` where not deleted.
- `product_tags(product_id, tag_id)` PK; indexes on `(vendor_id, tag_id)` and `(vendor_id, product_id)`.
- `products`:
  - unique `(vendor_id, slug)`.
  - `(vendor_id, status, visibility)` partial where status published/not archived for public listings.
  - `(vendor_id, is_featured)` partial for featured public products.
  - `(vendor_id, category_id)`.
  - `(vendor_id, min_price_kobo, max_price_kobo)` for price filtering if range cache is used.
  - GIN index on `search_vector` for full-text search; optional trigram indexes on `name` and variation SKU for prefix/fuzzy search.
- `product_attributes(vendor_id)` unique `(vendor_id, slug)`; `(vendor_id, position)`.
- `product_attribute_values(vendor_id, attribute_id)` unique `(attribute_id, slug)`.
- `product_options(vendor_id, product_id)` unique `(product_id, attribute_id)`.
- `product_option_values(product_option_id)` unique `(product_option_id, attribute_value_id)`, unique `(vendor_id, product_option_id, attribute_value_id)`.
- `product_variants`:
  - unique `(product_id, variant_key)`, unique `(vendor_id, id)`, and unique `(vendor_id, product_id, id)`.
  - unique expression index on `(vendor_id, lower(sku))` where sku is not null and deleted_at is null.
  - partial unique `(product_id) WHERE is_default AND deleted_at IS NULL`.
  - `(product_id, is_active)` and `(vendor_id, product_id)`.
  - `(vendor_id, price_kobo)` / effective price if price filtering by variation is needed.
- `product_variant_option_values(variant_id, product_option_id)` PK; unique `(vendor_id, variant_id, product_option_id)`; `(product_option_id, attribute_value_id)` and `(vendor_id, variant_id)`.
- `product_images(vendor_id, product_id, position)`; `(product_id, variant_id, position)`; partial unique primary indexes.

### 8.3 Inventory

- `inventory_items` unique `(variant_id)`, unique `(vendor_id, id)`, and unique `(vendor_id, variant_id)`; `(vendor_id)`.
- Consider partial/expression index for low-stock reporting by vendor based on available quantity and threshold (or compute from a view for smaller vendors).
- `inventory_movements`:
  - `(vendor_id, created_at DESC)`
  - `(variant_id, created_at DESC)`
  - `(order_id)` and `(order_item_id)`
  - unique `idempotency_key` where not null
  - partial unique `(order_item_id, movement_type)` for order-driven stock effects if needed in addition to idempotency keys.

### 8.4 Customers and Orders

- `customers`:
  - partial unique `(vendor_id, phone_normalized)` where phone_normalized is not null and deleted_at is null.
  - `(vendor_id, email)` for search; `(vendor_id, full_name)` or trigram for lookup.
  - `(vendor_id, deleted_at)`.
- `orders` (as implemented):
  - unique `(vendor_id, id)`, `(vendor_id, storefront_id, id)`, and `(vendor_id, order_number)`.
  - partial unique `(vendor_id, idempotency_key)` where idempotency_key is not null.
  - partial unique `(order_access_token_hash)` where `order_access_token_hash` is not null for public order token lookup.
  - `(vendor_id, storefront_id, placed_at DESC, id DESC)` for Storefront-scoped dashboards.
  - `(vendor_id, placed_at DESC, id DESC)` for Vendor dashboards.
  - partial index `(reservation_expires_at)` where `order_status = 'pending' AND reservation_expires_at IS NOT NULL` for the expiry job.
  - Additional reporting indexes such as `(vendor_id, storefront_id, order_status, placed_at DESC)` or `(vendor_id, storefront_id, payment_status, placed_at DESC)` are recommendations to add only when query plans justify them.
- `order_items` (as implemented):
  - unique `(order_id, variant_id)`, `(vendor_id, id)`, `(vendor_id, order_id, id)`, `(vendor_id, id, variant_id)`, `(vendor_id, storefront_id, order_id, id)`, and `(vendor_id, storefront_id, id, variant_id)`.
  - `(vendor_id, order_id)` for Order item loading.
- `order_status_history`: `(vendor_id, order_id, created_at DESC)` and unique `(id)`.

### 8.5 Customer Order Payments

- `vendor_payment_methods`: unique `(vendor_id, id)` and `(vendor_id, storefront_id, id)`; no separate position column exists in the current schema. Public reads use the active-method view filtered to published Storefronts.
- `order_payments` (as implemented):
  - unique `(vendor_id, id)` and `(vendor_id, storefront_id, order_id, id)` for payment-event/receipt composite references.
  - partial unique `(order_id) WHERE is_current` enforces exactly one current attempt per Order.
  - partial unique `(order_id) WHERE status = 'confirmed'` enforces at most one confirmed full payment per Order and blocks duplicate payment confirmation.
  - Additional `(vendor_id, storefront_id, status)` and `(vendor_id, storefront_id, order_id, created_at DESC)` indexes are recommended if vendor payment dashboards need them.
- `order_payment_events`: unique `(id)`; optional `(vendor_id, storefront_id, order_id, created_at DESC)` index recommended for audit listing.

### 8.6 Invoices and Receipts

- `invoices`: unique `(vendor_id, invoice_number)`, unique `(vendor_id, order_id)`, unique `access_token_hash`, `(vendor_id, id)`.
- `receipts`: unique `(vendor_id, receipt_number)`, unique `(vendor_id, order_id)`, unique `access_token_hash`, `(vendor_id, id)`. `status` on invoices is indexed/recommended only if billing list filters require it.

### 8.7 Subscription Billing

- `paystack_customers`: unique `paystack_customer_code`, unique `vendor_id`.
- `subscription_plans`: unique `code`, unique `paystack_plan_code` where not null, `(is_active, position)`.
- `vendor_subscriptions`:
  - `(vendor_id, status)`.
  - partial unique `(vendor_id)` where status in (`pending`, `trialing`, `active`, `past_due`).
  - unique `paystack_subscription_code` where not null.
  - `(plan_id)`.
- `subscription_payments`:
  - unique `(provider, provider_reference)`.
  - unique `(provider, provider_transaction_id)` where not null.
  - `(vendor_id, created_at DESC)`, `(subscription_id, created_at DESC)`, `(vendor_id, status)`.
- `webhook_events`:
  - unique `(provider, scope, dedupe_key)`.
  - `(status, received_at)` for retry/processing jobs.
  - partial index `(lease_expires_at)` where `status = 'processing'` for stale-lease recovery.
  - `(provider, scope, provider_reference)`.
  - `(vendor_id)` where not null for future scoped events.

### 8.8 Search and Filtering Recommendations

- Storefront search uses a maintained `tsvector` for name/descriptions plus tags, with GIN indexing. SKU lookups can use exact/trigram indexes.
- Default product listings filter by `vendor_id`, `status = 'published'`, `visibility = 'public'`, storefront published, and `deleted_at is null` / archived excluded.
- Support filters for category, tag, featured, price range, and availability. Attribute-based filtering can use indexed join tables; performance should be measured before adding denormalized facets.
- Avoid exposing stock counts in search results; availability is a computed public boolean from `get_storefront_variant_availability(variant_id)`, never a direct inventory read.

---

## 9. Security Considerations

### 9.1 Multi-Tenancy and Authorization

- Every tenant table carries `vendor_id`; RLS is enabled on every table.
- Composite tenant foreign keys, unique composite parent targets, and trigger validation prevent cross-tenant references even if a client tampers with IDs. Parent tables expose `UNIQUE (vendor_id, id)` plus specialized targets (for example product-variant-product and order-payment-order targets).
- `auth.uid()` is the only trusted identity source for authenticated vendor actions. Client-submitted vendor IDs are validated against membership, never treated as proof of ownership.
- Ownership transfer, member changes, vendor status changes, and billing fields are protected from direct updates.
- Staff permissions are checked in functions and RLS helpers; owner/admin capabilities are intentionally distinct from staff defaults.
- Starting/completing processing is a separate authorization from confirming payment. An unpaid Order may enter `processing` automatically only when the authoritative `orders` snapshot has `allow_unpaid_fulfillment = true` (enforced as COD-only by DB checks). All other unpaid start/resume actions require `transition_order_status(..., p_unpaid_override => true)` plus the Vendor `orders:fulfill_unpaid` permission and a recorded reason; `complete` always requires payment-eligible state (paid or COD `allow_unpaid_fulfillment`).

### 9.2 Payment and Webhook Security

- Customer order payment methods never store provider secrets in database tables. `public_config` is intentionally customer-facing and limited to bank name/account name/account number for bank transfer; there is no `internal_config` column. Future gateway credentials belong in encrypted server-side secret storage accessible only to Cloudflare Workers.
- `vendor_payment_methods` writes are RPC-only; public storefront reads use the explicit safe-column `storefront_payment_methods_public` view. DB checks require `allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery'` on `vendor_payment_methods` and `orders` (`payment_method_type_snapshot = 'cash_on_delivery'`), preventing RLS/RPC bypass from enabling unpaid fulfillment for bank transfer, custom instructions, or future gateways.
- Subscription Paystack credentials/secrets live in Cloudflare Worker secrets/environment, never client code or public database columns.
- Paystack subscription webhooks require raw-body HMAC signature verification before inserting/processing events.
- Webhook replay protection combines signature verification, unique `(provider, scope, dedupe_key)`, atomic lease claims with `claim_token` fencing, status checks, bounded retry/stale-lease recovery, and idempotent state transitions. Business effects and `processed` marking share one fenced transaction; failures are recorded in a separate fenced transaction.
- Subscription payment amounts/plans are validated against local `subscription_plans` and `vendor_subscriptions`, not accepted solely from webhook payloads.
- Customer order payments accept no card data; future gateway integration must use provider-hosted/tokenized flows and server-side verification.
- Manual payment confirmations require vendor authorization, state guards, and immutable audit events. The method type is derived from the locked current attempt, not from caller input; only offline methods may be manually confirmed. Vendors cannot confirm payments for another tenant's orders.
- COD cash confirmation and other offline manual confirmations are authorized vendor attestations with actor, timestamp, method snapshot, and note/reference; the system cannot independently verify physical cash or off-band bank settlement.
- Payment confirmation never grants or changes `order_status`. An Order can be `paid` while still `pending` (awaiting Vendor start processing), and a COD Order can progress through `processing`/`on_hold`/`completed` while `unpaid`.
- COD unpaid-fulfillment eligibility is based on the authoritative `orders` snapshot (`allow_unpaid_fulfillment` and method fields) stored at creation/replacement time, not on later mutable payment-method settings. Snapshots are frozen once the Order leaves `pending`, is paid, or is cancelled.
- Payment-attempt replacement/method switching is allowed only while the Order is `pending`, not paid, and has no confirmed payment; the superseded attempt is made non-current (`is_current = false`) and `cancelled`.
- The first confirmed current payment for an Order is final under the partial unique constraints; duplicate confirmation of the same current attempt is an idempotent no-op, and a different second confirmed payment is rejected. Late confirmation after reservation expiry has cancelled/released the Order is rejected.
- The unpaid override is performed only through `transition_order_status` (`start_processing`/`resume_processing`) with `p_unpaid_override = true`, Vendor permission `orders:fulfill_unpaid`, and a recorded reason; it changes only `order_status`/`confirmed_at`/`reservation_expires_at` and never changes payment state.
- `submit_order_payment_details` is service-role-only. The Astro API endpoint validates token format/request size and the database function hashes the token internally, validates expiry/revocation, Order/attempt state, method eligibility, and rate limits; there is no anonymous or authenticated execute grant. Raw order tokens are never stored or logged.
- Order-access, invoice, and receipt tokens are stored only as SHA-256 hex hashes; rotation generates a new token and returns it once.
- `order_payment_submission_limits` records SHA-256 hashed token and client-IP values plus time windows for rate limiting; it stores no raw token or IP.

### 9.3 Pricing and Inventory Integrity

- Server-side checkout derives prices, sale prices, delivery fees, totals, and stock from database rows.
- Locks and conditional updates prevent negative stock and overselling under concurrent checkouts.
- Idempotency keys and ledger constraints make reservations, deductions, releases, restores, and payment confirmations safe under retries.
- The expiry job only releases stock for Orders that are still `order_status = 'pending'`, not paid (`payment_status <> 'paid'`), and past `reservation_expires_at`; Orders in `processing`/`on_hold`/`completed` (including unpaid COD) have expiry cleared and are protected from automatic release. Any submitted `pending_confirmation` without payment is reset to `unpaid` and cancelled on expiry.
- Cancellation before payment releases `reserved` quantities (including processing/on-hold unpaid COD before dispatch) and restores `deducted` quantities after payment but before completion; each transition is guarded by `inventory_state` so stock cannot be released and restored twice.
- Completing a COD Order while `unpaid` marks it `completed` without deducting stock or creating a receipt; later cash confirmation performs the single `reserved -> deducted` transition and receipt creation.
- Payment confirmation after the expiry job has cancelled/released the Order is rejected; the vendor must create a new Order or handle the refund outside the system. Confirmation always targets the current attempt.
- Returned-item stock restoration (`restore_returned_order_stock`) is allowed only for `completed`/`paid` Orders and `deducted` items, is idempotent after `restored`, and writes `return_restore` ledger movements without changing payment/receipt records.
- Inventory quantities, reserved quantities, and thresholds are not public. Public availability is exposed only through the restricted boolean-returning `get_storefront_variant_availability(variant_id)` function.
- Digital/untracked items bypass stock reservation without allowing negative or bogus quantities.

### 9.4 Content and File Uploads

- R2 uploads are validated server-side for allowed MIME types and file size. Payment proofs further validate file signatures for JPEG/PNG/WebP/PDF, enforce a 5 MB file and capped multipart request limit, and store only metadata/keys in PostgreSQL under the generated `payment-proofs/<vendor>/<storefront>/<order>/<payment>/<proof>` key.
- Payment proof objects belong in the private `PAYMENT_PROOFS` R2 binding (`zuta-payment-proofs` bucket resource); no public bucket URL is used. Upload reserves Vendor storage, uploads to R2, then finalizes metadata; a failed upload/finalization cancels the reservation and marks the proof failed. Migration 0039 adds the safe orphan-cleanup outbox/RPCs and `POST /api/internal/payment-proof-cleanup` (server-only `PAYMENT_PROOF_CLEANUP_TOKEN`, dry-run by default, 24-hour minimum retention, no client-supplied keys, recheck-before-delete, retry backoff). Proof metadata/history and proofs linked to valid Orders are never deleted; no production cleanup has run and deployed bucket/credentials/secret readiness is unverified.
- Product image uploads are not yet integrated with the storage reservation ledger; image dimensions and safe cleanup remain implementation prerequisites. Only keys and metadata are stored in the database.
- Product descriptions, storefront text, policies, and payment instructions are sanitized/escaped at render time; do not trust raw HTML.
- File uploads must not overwrite another tenant's object keys; object key paths include tenant/resource identifiers and authorization is checked before issuing upload/delete operations. Payment proof retrieval requires an authenticated Storefront `orders:manage` session and never accepts a caller-supplied object key.
- Alt text and notes have reasonable length checks.

### 9.5 Public Token and Privacy Controls

- Public invoice/receipt access uses high-entropy tokens stored only as SHA-256 hashes, with optional expiry/revocation and limited returned fields.
- Order-access tokens for payment-proof submission use the same SHA-256-hash-only storage, expiry/revocation/rotation, no-referrer/no-store headers, and are validated inside the service-role-only reserve/finalize/cancel proof RPCs after receipt from the server API endpoint. Proof bytes are served only through an authenticated, RLS-scoped endpoint, never by token alone.
- Public payment-method reads use explicit safe columns from `storefront_payment_methods_public`; `is_active`, `requires_confirmation`, `allow_unpaid_fulfillment`, and non-bank config values are never exposed.
- Rate-limit public token endpoints and avoid logging raw tokens in URLs or application logs.
- Customer data is tenant-scoped; vendors cannot query another vendor's customers or orders.
- Soft-deleted customers may be anonymized while preserving order snapshots for financial history.
- No Supabase `service_role` key or private API secret is exposed in browser code.

### 9.6 Database Function Hardening

- Revoke default execute on internal functions from `PUBLIC`, `anon`, and `authenticated`; grant only intended RPCs to the correct roles per the Section 7 grant matrix. `create_public_storefront_order`, `submit_order_payment_details`, and `reserve_order_payment_proof`/`finalize_order_payment_proof`/`cancel_order_payment_proof` are `service_role`-only; internal stock/stock-helper and trigger-guard functions are not directly executable by `anon`/`authenticated`. `reject_order_payment` is authenticated-only and must validate `payments:confirm` and Storefront scope.
- Fix `search_path` and qualify objects inside `SECURITY DEFINER` functions. Public availability and payment-method access must use explicit predicates/column lists and never expose private inventory quantities or non-public configuration.
- Validate all IDs, lengths, enum-like values, current-attempt status, snapshot matching, and tenant ownership inside functions; do not rely only on UI validation.
- Keep audit/ledger tables append-only through revoking update/delete privileges and using functions for writes.
- Test RLS with at least two separate tenants/users for every table, test direct RLS bypass attempts (including `allow_unpaid_fulfillment`), test cross-tenant composite FKs, and test function execution across tenants.

---

## 10. Implementation Sequence

Implementation will occur in future milestones; this document defines the order to reduce rework.

### Phase 1: Foundations and Tenancy

1. Extensions/helpers (`pgcrypto`/UUID generation as needed, search support later).
2. `profiles` + auth trigger.
3. `vendors`, `vendor_profiles`, `vendor_settings`, `vendor_members`.
4. `storefronts`, `reserved_slugs`, slug validation/reservation functions.
5. RLS helper functions and base policies.
6. Vendor onboarding/ownership tests.

### Phase 2: Catalog

1. `categories`, `tags`, `product_tags`.
2. `product_attributes`, `product_attribute_values`, `product_options`, `product_option_values`.
3. `products`, `product_variants`, `product_variant_option_values`, `product_images`.
4. Constraints/triggers for default variations, unique combinations, SKU uniqueness, price ranges, search vector, and public views.
5. Catalog RLS and bulk catalog functions.
6. Public storefront read policies/views; verify no private inventory exposure.

### Phase 3: Inventory

1. `inventory_items`, `inventory_movements`.
2. Auto-creation of inventory rows for variations.
3. Internal reserve/deduct/release/restore helpers and `adjust_inventory`.
4. Ledger/idempotency tests and concurrency tests.

### Phase 4: Customers, Orders, and Checkout

1. `customers`, Storefront-scoped `orders` (`order_status`, `payment_status`, `confirmed_at`, `completed_at`, `cancelled_at`/`cancelled_reason`, `reservation_expires_at`, authoritative payment-method snapshot fields, and order-access-token hash/expiry/revocation/rotation fields), `order_items`, `order_status_history` (`status_kind` order/payment).
2. Order number/idempotency/price/stock functions, access-token management, Storefront composite tenant/same-Order constraints, and Storefront ownership/access triggers.
3. `create_public_storefront_order` (service-role-only public checkout) delegating to `create_vendor_order` (authenticated Vendor/manual/WhatsApp path), creating Orders as `pending`/`unpaid` with reserved stock, immutable Storefront-owned snapshots, a Storefront-scoped invoice, and one `is_current` pending payment attempt.
4. Separate five-state Order lifecycle: `transition_order_status` (`start_processing`, `put_on_hold`, `resume_processing`, `complete`) with COD/unpaid eligibility, audited `orders:fulfill_unpaid` override for bank transfer/custom instructions, and snapshot freezing once the Order leaves `pending`.
5. Reservation expiry via `expire_vendor_order_reservations` and cancellation via `cancel_order` with the `pending`/not-paid guard, `pending_confirmation -> unpaid` reset, and inventory-state-based release/restore.
6. Snapshot completeness/immutability, Storefront composite-FK/same-tenant, and token-isolation tests across two Storefronts owned by one Vendor.

### Phase 5: Customer Order Payments and Offline Confirmation

1. `vendor_payment_methods` (Storefront-scoped `public_config` only, RPC-only `save_vendor_payment_method`, safe public view, COD-only `allow_unpaid_fulfillment`), `order_payments` (`is_current`, one current attempt per Order, unique confirmed payment per Order), `order_payment_events` (Storefront/Order/payment composite ownership).
2. Manual payment confirmation `confirm_order_payment` (derives method from the locked current attempt) with audit events and idempotent stock deduction/receipt creation; it never changes `order_status`.
3. Bank transfer (pay-before-processing; explicit audited unpaid override), COD (start/process/complete while unpaid; confirm cash later with Vendor attestation), custom instructions, and immediate-paid manual Order atomic wrapper `create_manual_order_with_payment` (Order remains `pending`/`paid` until processing starts).
4. Payment-attempt replacement `replace_order_payment_attempt` only while `pending`, unpaid/pending_confirmation, and no confirmed payment; superseded attempts become non-current/cancelled and snapshots freeze after leaving `pending`, payment, or cancellation.
5. Service-role-only `submit_order_payment_details` with hashed-token lookup, expiry/revocation, method eligibility, and database rate limiting in `order_payment_submission_limits`; no anonymous/authenticated execute grant.
6. Payment idempotency, duplicate-confirmation rejection, delayed-payment, expired/cancelled-reservation, replacement, snapshot, and COD-attestation edge-case tests.
7. Future `online_gateway` seam documented/tested without enabling provider credentials.

### Phase 6: Invoices and Receipts

1. `invoices`, `receipts`.
2. Hash-token generation/lookup/rotation/revocation functions.
3. Automatic invoice/receipt hooks: invoice on order creation, receipt on payment confirmation (never tied to fulfillment completion).
4. Public token endpoint security tests.

### Phase 7: Platform Subscription Billing

1. `subscription_plans`, `paystack_customers`, `vendor_subscriptions`, `subscription_payments`, `webhook_events` (with `claim_token`/lease fields and stale-lease recovery function).
2. RLS read policies for vendor billing and plan catalog.
3. Server-only subscription start/cancel functions.
4. Signature-verified subscription webhook processing with two-phase fenced claim/process/failure, duplicate/replay/concurrent-delivery, and lease-recovery tests.
5. Confirm no foreign keys or payload assumptions mix subscription payments with order payments.

### Phase 8: Hardening and Verification

1. Add/verify all indexes and search indexes with representative queries, including fulfilment/payment order indexes, partial unique current/payment-attempt indexes, composite tenant targets, order-access-token hash lookup, and stale-webhook lease indexes.
2. Test RLS across two tenants and multiple staff roles, including direct-RLS bypass attempts on `allow_unpaid_fulfillment`, composite cross-tenant/Storefront FK attempts, COD start-processing eligibility, and unpaid-override permission.
3. Test concurrent checkout, expiry, start-processing/override, manual confirmation, attempt replacement, duplicate webhook delivery, and COD delayed payment; assert the documented global lock order.
4. Execute all lifecycle test scenarios in Section 11, including direct-RLS/cross-tenant, attempt/snapshot, and webhook concurrency scenarios.
5. Review function grants/`search_path`/audit immutability, including service-role-only `submit_order_payment_details` and safe public function/view outputs.
6. Verify `.env`/secrets are server-only and no credentials are committed.
7. `npm run build` after later application integration; update `PROGRESS.md` after milestone completion.
8. Do not commit or push without explicit permission.

---

## 11. Lifecycle Test Scenarios and Acceptance Criteria

These scenarios must pass before the Order/inventory/payment backend is considered complete. All test timestamps and stock assertions should use a frozen test clock and concurrent-safe database tests.

### Scenario 1: Bank transfer awaited before processing
1. Create a Storefront bank-transfer Order for a tracked product. Assert Order `pending`/`unpaid`, stock `reserved`, reservation expiry set, invoice issued, no receipt, and a current `pending` payment attempt.
2. Attempt `transition_order_status(..., 'start_processing')` while unpaid without override. Assert rejection and no state change.
3. Submit payment details through `submit_order_payment_details` (service-role path). Assert attempt `awaiting_confirmation`, Order `payment_status = 'pending_confirmation'`, `order_status` still `pending`, stock still `reserved`.
4. Vendor calls `confirm_order_payment`. Assert `payment_status = 'paid'`, `paid_at` set, stock `reserved -> deducted` once, one `sale_deduction` ledger row, invoice `paid`, one receipt, and `order_status` remains `pending`; expiry clears.
5. Vendor calls `transition_order_status(..., 'start_processing')` (now payment-eligible). Assert `processing`, `confirmed_at` set, payment unchanged, and Order history contains the Order status entry.
6. Attempt duplicate `confirm_order_payment` on the same current attempt. Assert idempotent success with no extra deduction, receipt, or invoice change; a distinct second confirmed attempt is blocked by the unique partial confirmed-payment index.

### Scenario 2: Bank transfer started before payment via audited override
1. Create a bank-transfer Order. Attempt `start_processing` unpaid without override; assert rejection.
2. Call `transition_order_status(p_storefront_id, p_order_id, 'start_processing', p_reason, true)` as a user without `orders:fulfill_unpaid` or without a reason; assert rejection.
3. Repeat with `orders:fulfill_unpaid` permission and a non-empty reason. Assert `processing`, `confirmed_at` set, `payment_status` still `unpaid`, reservation expiry cleared, and reason recorded in Order history.
4. Advance time past the original expiry and run `expire_vendor_order_reservations`. Assert the processing Order remains unchanged and stock remains `reserved`.
5. Confirm payment. Assert stock `reserved -> deducted` once, one receipt, `payment_status = 'paid'`, and `order_status` remains `processing`/the current state.
6. Confirm `complete` is rejected while unpaid for a bank-transfer Order unless payment becomes paid; after payment, completion succeeds.

### Scenario 3: COD fulfilled while unpaid, cash confirmed after completion
1. Create a COD Order for a tracked product. Assert `pending`/`unpaid`, stock `reserved`, `allow_unpaid_fulfillment = true` on the Order snapshot.
2. Vendor calls `transition_order_status(..., 'start_processing')` without override. Assert `processing`, `confirmed_at` set, expiry cleared, `payment_status` still `unpaid`, no receipt, stock still `reserved`.
3. Exercise `put_on_hold` (reason required) and `resume_processing`, then `complete`. Assert every transition succeeds while payment stays `unpaid`; stock remains `reserved`; no receipt exists.
4. Run the expiry job past the original expiry. Assert the COD Order is untouched.
5. Confirm cash payment via `confirm_order_payment`. Assert `payment_status = 'paid'`, `paid_at` set, stock `reserved -> deducted` once, one receipt, invoice `paid`, and `order_status` remains `completed`.
6. Attempt duplicate confirmation: assert idempotent no-op. `completed` Orders cannot be cancelled; later returned-item handling must use `restore_returned_order_stock` on paid/completed `deducted` items, which restores stock once (`return_restore`) and is idempotent.

### Scenario 4: COD started, then cancelled before completion while still unpaid
1. Create a COD Order, start processing, and keep payment `unpaid`.
2. Cancel the Order with a reason (`cancel_order`). Assert `order_status = 'cancelled'`, stock `reserved -> released` once, current attempt `is_current = false`/`cancelled`, no receipt, and `payment_status` remains `unpaid`.
3. Attempt payment confirmation and reservation expiry after cancellation. Assert confirmation is rejected, expiry ignores the Order, and stock is unchanged.

### Scenario 5: COD started and prepaid, then cancelled before completion
1. Create a COD Order, start processing, then confirm cash payment early. Assert stock `reserved -> deducted`, one receipt, `payment_status = 'paid'`, and `order_status` remains `processing`.
2. Cancel before completion. Assert `order_status = 'cancelled'`, stock `deducted -> restored` once with `cancellation_restore`, confirmed payment record remains intact, and `payment_status` remains `paid` (refund handling is future work).
3. Attempt duplicate cancel or expiry. Assert no second restore and no status change.

### Scenario 6: Unpaid reservation expiry
1. Create an unpaid bank-transfer Order, submit customer proof so payment is `pending_confirmation` and the Order is still `pending`, and let the reservation expire. Run `expire_vendor_order_reservations`. Assert `order_status = 'cancelled'` with reason `reservation_expired`, stock `reserved -> released` once, current attempt `is_current = false`/`cancelled`, `payment_status` explicitly reset from `pending_confirmation` to `unpaid`, and history/events logged.
2. Run the expiry job before expiry on another Order: no changes.
3. Pay an Order before expiry but do not start processing; run the job past expiry: assert paid `pending` Order is untouched (not cancelled/released) and remains `paid`.
4. Run the expiry job twice for the same expired Order: assert the second run is an idempotent no-op.
5. Attempt to confirm payment on a cancelled/expired Order: assert rejection and stock remains released; the Vendor must create a new Order or handle a refund outside the system.

### Scenario 7: Paid Order awaiting processing is never expired
1. Create a bank-transfer Order and confirm payment while still `pending`. Assert `paid`, stock deducted, one receipt, `order_status = 'pending'`, and reservation expiry cleared.
2. Run expiry past the original timestamp. Assert `order_status` stays `pending`/`paid` and no stock change or cancellation occurs.
3. Start processing. Assert transition to `processing` succeeds with payment unchanged.

### Scenario 8: Manual/WhatsApp atomic paid Order
1. Call `create_manual_order_with_payment` with valid tracked item, method, reference, and actor (with `payments:confirm`). Assert Order `order_status = 'pending'`/`payment_status = 'paid'`, stock reserved then deducted in the same transaction, one confirmed current payment attempt, one receipt, invoice paid, `paid_at` set, expiry cleared, and complete Order/payment history.
2. Force a failure after partial steps (for example receipt generation) inside the test harness. Assert full transaction rollback: no Order, no payment, no reservation/deduction ledger rows, no receipt.
3. Repeat with a digital/untracked item. Assert no inventory rows/ledger stock movements and the Order is still `pending`/`paid` with receipt.
4. Attempt `start_processing` and `complete`; assert the paid Order progresses through the normal five-state lifecycle.

### Scenario 9: Payment confirmed on a pending Order does not advance `order_status`
1. Create an Order and confirm payment while `order_status = 'pending'`.
2. Assert `order_status` remains `pending`, `payment_status = 'paid'`, stock deducted, receipt created once, expiry cleared.
3. Attempt forbidden transitions directly (for example `pending -> completed` or `pending -> cancelled` without using delete triggers) and assert trigger rejection of invalid status pairs; valid `start_processing` then `complete` succeeds and payment state is unchanged throughout.

### Scenario 10: Payment confirmation race and expiry/status races
1. Concurrently confirm the same current payment attempt from two sessions. Assert exactly one deduction, one receipt, one paid history/event; the second call returns an idempotent no-op or safe duplicate success.
2. Concurrently confirm two different attempts for one Order. Assert the unique confirmed-payment constraint and row locking allow at most one to confirm; stock deducts once.
3. Concurrently run `expire_vendor_order_reservations` and start processing (or confirm payment) for a pending COD Order. Assert one consistent outcome: either processing/payment wins (expiry no-op, reservation protected/deducted) or expiry wins first (Order cancelled/released, later processing/payment fails); no mixed `released`/`deducted` corruption.
4. Concurrently confirm payment and cancel an unpaid Order. Assert one terminal stock effect sequence only (payment then cancel restores, or cancel then confirm rejects), never double release/restore/deduct.

### Scenario 11: Five-state lifecycle guards independent of payment
1. Verify allowed transitions: `pending -> processing`, `pending -> on_hold`, `processing -> on_hold`, `processing -> completed`, `on_hold -> processing`, and `pending/processing/on_hold -> cancelled` (before dispatch with reason). All other status pairs are rejected by the trigger.
2. Assert `processing` requires `confirmed_at`, `completed` requires `completed_at`, and `cancelled` requires `cancelled_at` plus a non-empty reason; new Orders must start `pending`; `completed` and `cancelled` are terminal.
3. Assert status-update paths never change `payment_status`, `amount_paid_kobo`, or `paid_at`; payment confirmation never changes `order_status`. A paid COD Order started while unpaid can complete while still unpaid; a bank-transfer Order requires payment or an audited override to start processing.
4. Assert a direct manual stock restoration (`restore_returned_order_stock`) is restricted to paid+completed Orders with `deducted` items and is idempotent after `restored`.

### Scenario 12: Tenant, Storefront, and permission isolation
1. With two Vendors and two Storefronts under one Vendor, assert a user with access to Storefront A cannot read or mutate Storefront B's Orders, items, history, payments, events, invoices, receipts, or payment methods through RLS or Storefront-scoped RPCs.
2. Assert staff without the required Storefront permissions (`orders:manage`, `orders:fulfill_unpaid`, `payments:confirm`, `payment_methods:manage`, `documents:manage`) cannot invoke the corresponding RPCs or read restricted rows.
3. Assert customers/storefront callers cannot directly insert confirmed payments, alter totals/payment/Order status, read private inventory values, or call `create_vendor_order`/`create_manual_order_with_payment` without auth/membership; browser clients cannot execute `create_public_storefront_order` (service role only, and it rejects present `auth.uid()`).
4. Assert all Order-domain rows require a non-null `storefront_id` belonging to the same active Vendor; reassigning `vendor_id`/`storefront_id` or linking an Order item/payment event/invoice/receipt to another Storefront is rejected by ownership triggers and composite FKs.

### Scenario 13: Invoice/receipt timing and token access
1. Bank transfer Order: invoice created at Order creation; no receipt until payment confirmation; receipt generated exactly once even if payment is confirmed after the Order started processing or completed.
2. COD Order delivered and completed while unpaid: no receipt before cash confirmation; receipt generated once on confirmation.
3. Paid Order cancelled before completion: invoice and receipt remain immutable historical documents; refund/reversal is deferred and must not mutate receipt totals.
4. `get_public_order`/`get_public_invoice`/`get_public_receipt` and the Migration 0038 order-token `get_public_order_invoice`/`get_public_order_receipt` return only limited snapshot fields, hash the supplied token internally, and reject expired/revoked/invalid tokens. `manage_order_access_token` rotation returns a new raw token once and invalidates the old hash/link; revocation blocks public Order lookup, order-token document reads, and `submit_order_payment_details`. `manage_document_token` rotation/revocation follows the same pattern for invoices and receipts, independent of an order token's status.

### Scenario 14: Direct RLS, parent-key, and cross-tenant bypass resistance
1. As an untrusted/authenticated caller, attempt direct insert/update of `vendor_payment_methods.allow_unpaid_fulfillment = true` for bank transfer/custom instructions; assert rejection by missing write privileges/RLS and the CHECK constraint even through RPC or misconfiguration. Verify the same checkout-time guarantee on `orders` (`allow_unpaid_fulfillment = true` only with `payment_method_type_snapshot = 'cash_on_delivery'`).
2. Attempt to mutate `orders` payment-method snapshot/`allow_unpaid_fulfillment`, totals, `paid_at`, or `order_status` directly; assert RLS/privileges reject the write and triggers enforce status/timestamp/independence rules.
3. Attempt to insert `order_payments` or `order_payment_events` with a mismatched Order, non-current/cross-Order attempt, or inconsistent method type; assert composite FK/trigger rejection.
4. Attempt cross-tenant/cross-Storefront parent references (category/product/variant/payment-method from Storefront B on Storefront A rows); assert same-Vendor/same-Storefront composite FKs and ownership triggers reject every case.
5. Read `storefront_payment_methods_public` as `anon`; assert only active customer-facing columns are returned with bank config limited to bank name/account name/account number and no `allow_unpaid_fulfillment`, `requires_confirmation`, `is_active`, or other internal controls; direct base-table reads are denied.

### Scenario 15: Payment attempt replacement and snapshot freeze
1. Create a pending/unpaid bank-transfer Order with one current attempt. Call `replace_order_payment_attempt` with an active COD method. Assert the old attempt is `is_current = false`/`cancelled`, a new COD attempt is current and `pending`, the authoritative Order snapshot is updated atomically (method type/label/instructions, `payment_public_config_snapshot = '{}'`, `allow_unpaid_fulfillment = true`), `payment_status` resets/stays `unpaid`, and events/history are logged.
2. When the Order is `pending_confirmation`, replacement resets `orders.payment_status` to `unpaid` and logs `pending_confirmation -> unpaid` history.
3. Start processing (or confirm payment, or cancel), then attempt replacement: assert rejection because `order_status <> 'pending'` or payment/attempt state is frozen. Attempt replacement with a method from another Storefront/Vendor: assert rejection.
4. Concurrently replace the same Order's attempt from two sessions; assert the Order lock plus partial unique `(order_id) WHERE is_current` leaves exactly one current attempt, one consistent snapshot, and no orphaned current rows.

### Scenario 16: Webhook lease, fencing, and concurrent delivery
1. Deliver the same verified subscription webhook concurrently twice. Assert the unique dedupe key allows one insert; one claim obtains the lease/`claim_token`, while the other sees an active lease and safely retries/no-ops without duplicating business effects.
2. Simulate a stale processor attempting to mark processed/failed after another processor reclaimed the event. Assert updates are fenced by `claim_token` and the stale write is rejected/no-op.
3. Simulate a crash before the processing transaction commits. Assert business effects and `processed` status roll back together; after lease recovery, retry completes idempotently with exactly one payment/renewal effect.
4. Concurrently process a subscription payment event and a renewal/past-due event for the same subscription. Assert serialization under the billing lock order and consistent subscription period/payment state.
5. Exhaust `max_attempts`; assert the event becomes `failed` with audit metadata, remains non-terminal-replayable per policy, and does not alter local subscription state outside its transaction.
6. Future customer Order gateway webhooks (when implemented) must use the same claim/fencing ledger with `scope = 'order_payment'` and lock order `webhook_events` → `orders` → `order_payments` → inventory by `variant_id` → `invoices` → `receipts`.

---

## 12. Deferred / Future Extensions

These are intentionally not implemented in this milestone but are supported by the architecture:

- Online payment gateway integrations for customer orders (provider-agnostic `order_payments`, `scope = 'order_payment'` webhooks, and shared payment-finalization rules currently implemented by `confirm_order_payment`).
- Partial payments, split payments, refunds, and returns workflows.
- Delivery zones and weight/dimension-based shipping calculators (flat fee initially).
- Digital product asset storage, delivery, and entitlement tables (`products.product_type = 'digital'` already supported; hidden default variation/pricing supported).
- Platform subscription billing receipts/documents separate from customer receipts.
- Vendor staff invitations UI and granular permission management.
- Advanced catalog filtering/facets, bulk import UX, and multi-warehouse inventory.
- Payouts, commissions, and vendor-connected payment accounts.

---

## 13. Summary of Invariants

- Simple/digital product: one hidden default variation.
- Variable product: explicit active variation required; no parent-only checkout.
- Variation combination uniqueness: `(product_id, variant_key)` unique.
- Variation-specific SKU, price, sale price, inventory, weight, dimensions, and optional image.
- Order item snapshots are immutable and complete.
- Public storefront never exposes inventory quantities, reserved counts, or low-stock thresholds.
- Every tenant-owned table is RLS-protected and tenant-consistent; every Order-domain table (`orders`, `order_items`, `order_status_history`, `order_payments`, `order_payment_events`, `invoices`, `receipts`, `vendor_payment_methods`) requires a non-null Storefront of the same active Vendor, and clients can only read/mutate Storefronts they are assigned to with the required permission.
- Order status lifecycle is the approved five states: `pending`, `processing`, `on_hold`, `completed`, `cancelled`; invalid transitions, missing required timestamps/reasons, and changes to `payment_status`/`amount_paid_kobo`/`paid_at` during status transitions are rejected by the database trigger.
- Order status and payment state are independent: payment confirmation (`confirm_order_payment`) never changes `order_status`, and `transition_order_status`/`cancel_order` only change `order_status` (and payment only for cancellation's `pending_confirmation -> unpaid` reset). A paid Order can remain `pending` until the Vendor starts processing; a COD Order can start processing and complete while `unpaid`.
- COD Orders can start processing and complete while unpaid when the authoritative Order snapshot has `allow_unpaid_fulfillment = true` (CHECK-enforced COD-only on `vendor_payment_methods` and `orders`); their reservations are protected from expiry and converted `reserved -> deducted` exactly once when cash payment is confirmed.
- Unpaid non-COD Orders cannot start processing or resume from hold without the restricted, audited override: `transition_order_status` with `p_unpaid_override = true`, Vendor permission `orders:fulfill_unpaid`, and a recorded reason. Completion requires payment-eligible state (paid or COD `allow_unpaid_fulfillment = true`).
- The Order payment-method snapshot is authoritative, and the single `order_payments` row with `is_current = true` is the current attempt whose method fields are created/replaced atomically with the snapshot. Replacement/switching is allowed only while the Order is `pending`, unpaid/`pending_confirmation`, and has no confirmed payment; snapshots freeze once the Order leaves `pending`, is paid, or is cancelled.
- Bank transfer, custom instructions, and future gateway Orders must be paid before processing starts or completes unless the audited unpaid-start override is used (completion still requires payment eligibility).
- At most one confirmed full payment exists per Order; duplicate confirmation of the same current attempt is an idempotent no-op and a second distinct confirmed payment is rejected by the unique confirmed-payment index. Confirmation after reservation expiry has cancelled/released the Order is rejected.
- Reservation expiry applies only to `pending` Orders with `payment_status <> 'paid'` and `reservation_expires_at <= now()`; `processing`, `on_hold`, `completed`, and paid Orders are never auto-released. Expiry and cancellation make pending/awaiting attempts non-current/`cancelled`, reset unconfirmed `pending_confirmation` to `unpaid`, and cancel the Order with the applicable reason.
- Cancellation before payment releases a `reserved` reservation (`reservation_release`), including processing/on-hold unpaid COD before completion; cancellation after payment but before completion restores `deducted` stock (`cancellation_restore`); both are guarded by `inventory_state` and idempotency keys so they cannot run twice. Confirmed payments stay confirmed for future refund handling.
- Stock reservations, deductions, releases, restores, and payment confirmations are transactional and idempotent; concurrent operations follow the documented global lock order (orders → current order payment → inventory by `variant_id` → invoice → receipt; webhook ledger first; billing chain separate).
- Manual/WhatsApp immediate-paid Orders (`create_manual_order_with_payment`) atomically create, reserve, deduct, confirm payment, and create one receipt; the Order is `pending`/`paid` until the Vendor starts processing. `restore_returned_order_stock` can restore `deducted` items on paid+completed Orders idempotently via `return_restore`.
- Order-access, invoice, and receipt tokens are unguessable (256-bit), stored only as SHA-256 hex hashes, with rotation/revocation. `submit_order_payment_details` and `create_public_storefront_order` are service-role-only and never granted to `anon`/`authenticated`.
- Customer order payments and platform subscription payments are separate tables and workflows.
- Vendors can operate through WhatsApp and offline payments without publishing a Storefront or using online gateways, but each Order/payment method still belongs to an active Storefront record.
- Public storefront access exposes only curated identity/settings/catalogue projections, safe payment-method columns, and boolean availability through restricted functions/views; no private inventory quantities, thresholds, internal payment flags, non-bank config, private settings, or storage keys are public.
- Paystack subscription webhooks are signature-verified, deduplicated, replay-protected with atomic lease claims and `claim_token` fencing, stale-lease recoverable, and validated against local records.
