# Zụta Ngwa — Database Architecture

> Milestone 4 design document  
> Status: Approved design — C1–C18 remediation complete and re-audited; ready for future migration implementation  
> Database: Supabase PostgreSQL  
> Runtime: Cloudflare Workers / Astro  
> Currency default: Nigerian Naira (NGN)

## 1. Purpose and Scope

This document defines the database architecture for Zụta Ngwa, a multi-tenant WhatsApp commerce SaaS for Nigerian vendors.

It covers:

- Vendor accounts, ownership, storefronts, and future staff access.
- A complete ecommerce catalog: simple, variable, and future-compatible digital products.
- Tenant-isolated inventory with a transaction-safe stock ledger.
- Customers, orders, delivery information, and order snapshots.
- Customer order payments for online storefronts, WhatsApp ordering, and offline/manual payments.
- Invoices and receipts with hashed public access tokens.
- Platform subscription billing through Paystack, kept separate from customer order payments.
- Supabase Row Level Security (RLS), secure database functions, indexing, and implementation sequencing.

This is a design document only. No SQL migrations, Supabase project configuration, credentials, or application code are included.

### Approved Product Decisions

1. Simple and digital products use one hidden default variation internally so every purchasable item has consistent pricing, SKU, inventory, and order-line handling.
2. Stock is reserved when an order is created. It is deducted only after payment is confirmed. Reservations for unaccepted pending orders that are not paid are released on cancellation or expiry. Accepted orders keep their reservation protected until payment is confirmed or the order is cancelled.
3. Authorized vendors may manually confirm offline payments through a secure, audited function that records the actor, timestamp, previous state, new state, and payment method. Payment confirmation updates payment, stock-deduction, invoice, and receipt records; it never advances or resets order fulfillment state.
4. Platform subscription payments and customer order payments are separate domains:
   - Paystack initially handles only vendor subscription payments to Zụta Ngwa.
   - Customer orders support bank transfer, cash on delivery, and vendor-configured payment instructions.
   - Customer payments are not assumed to pass through Zụta Ngwa's Paystack account.
   - Future online payment gateways for customer orders can be added behind the same order-payment abstraction.
5. One canonical owner per vendor. Future staff are represented through `vendor_members`.
6. Previously used storefront slugs are permanently reserved.
7. Delivery starts with configurable flat delivery fees.
8. Order fulfillment and payment are independent lifecycles. Cash-on-delivery orders can be confirmed, processed, shipped, delivered, and completed while payment remains unpaid. Bank-transfer orders require confirmed payment before acceptance unless an authorized user explicitly overrides this with an audited reason.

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
- `orders.fulfillment_status` and `orders.payment_status` are independent columns. No database constraint requires payment before fulfillment; method-specific acceptance rules are enforced by secure order functions.
- A confirmed COD order reserves stock throughout accepted fulfillment. The normal reservation-expiry job only processes unaccepted `pending` orders whose `payment_status <> 'paid'`.
- The payment-method snapshot on `orders` is authoritative for unpaid-fulfillment gating. `allow_unpaid_fulfillment = true` is valid only when the method type is `cash_on_delivery`, enforced by database checks on `vendor_payment_methods`, `orders`, and `order_payments`.
- `order_payments.is_current` identifies each order's current payment attempt. At most one attempt per order is current, the current attempt's method snapshot must match the order snapshot, and replacement/method switching is allowed only while the order is `pending`, unpaid, and has no confirmed payment. Snapshots are frozen after acceptance, payment confirmation, or cancellation.
- At most one order payment can be `confirmed` per order in the initial full-payment scope; only the current attempt is eligible for confirmation.
- Every tenant-owned parent table referenced by a composite foreign key has a matching unique target on `(vendor_id, id)`, plus any specialized target described in its section (for example `(vendor_id, product_id, id)` for product variants).
- Transactions that lock multiple existing rows acquire locks in the global order defined in Section 5.5: `webhook_events` (when applicable) → `orders` → `order_payments` → `inventory_items` in ascending `variant_id` order → `invoices` → `receipts`. Platform subscription billing uses its own chain: `webhook_events` → `subscription_payments` → `vendor_subscriptions`.
- Manual offline payment confirmation, including COD cash collection, is an authorized vendor attestation recorded with actor, timestamp, snapshot method, and note/reference. The database cannot independently verify physical cash or off-band bank settlement.

---

## 3. Complete Table Inventory

The initial architecture contains **34 tables**, grouped into seven domains.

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
| `slug` | `text` | Unique per vendor among active records |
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
| `slug` | `text` | Unique per vendor among non-deleted tags |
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
| `slug` | `text` | Unique per vendor |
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
| `slug` | `text` | Unique per vendor |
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
- Values can be reused across products belonging to the same vendor.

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
- Unique case-insensitive SKU per vendor among non-deleted variations.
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

### 3.3 Inventory (2 tables)

#### 19. `inventory_items`

Current stock position for each variation.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Inventory record |
| `vendor_id` | `uuid` | Tenant scope |
| `variant_id` | `uuid` | Unique per variation; composite FK to `product_variants` |
| `track_inventory` | `boolean` | Default true; false for non-tracked/digital items |
| `quantity_on_hand` | `integer` | Non-negative |
| `quantity_reserved` | `integer` | Non-negative and not greater than on-hand |
| `low_stock_threshold` | `integer` | Nullable, non-negative |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)`, UNIQUE `(variant_id)`, and UNIQUE `(vendor_id, variant_id)`.
- Composite FK `(vendor_id, variant_id)` → `product_variants(vendor_id, id)` keeps the stock record tenant-consistent.
- Created automatically when a variation is created.
- Available quantity is calculated as `quantity_on_hand - quantity_reserved`.
- Low-stock condition for tracked items: available quantity is greater than zero and less than or equal to `low_stock_threshold` (or the vendor default if null). Out-of-stock: available quantity is zero or less.
- When `track_inventory = false`, checkout ignores stock and never creates reservation/deduction movements.
- Quantities and thresholds are accessible only to vendor members and service-side functions.

#### 20. `inventory_movements`

Immutable ledger of every stock change.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Movement ID |
| `vendor_id` | `uuid` | Tenant scope |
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
| `customer_id` | `uuid` | Nullable; composite FK to same-tenant customer |
| `order_number` | `text` | Unique per vendor; generated server-side |
| `channel` | `text` | `storefront`, `whatsapp`, `manual` |
| `fulfillment_status` | `text` | Order/fulfillment lifecycle status (see Section 5.3) |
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
| `selected_payment_method_id` | `uuid` | Nullable; composite FK to same-tenant `vendor_payment_methods`; selected method source |
| `payment_method_type_snapshot` | `text` | Not null; `bank_transfer`, `cash_on_delivery`, `custom_instructions`, `online_gateway` |
| `payment_method_label_snapshot` | `text` | Not null; method label shown when selected |
| `payment_instructions_snapshot` | `text` | Payment instructions shown when selected |
| `payment_provider_snapshot` | `text` | Nullable; provider identifier snapshot |
| `allow_unpaid_fulfillment` | `boolean` | Not null default false; authoritative acceptance gate; true only for `cash_on_delivery` |
| `reservation_expires_at` | `timestamptz` | Nullable; expiry for unaccepted pending orders that are not paid; cleared when the vendor confirms the order or payment is confirmed |
| `placed_at` | `timestamptz` | Default now |
| `paid_at` | `timestamptz` | Nullable; set only when payment becomes confirmed |
| `confirmed_at` | `timestamptz` | Nullable; set when vendor accepts the order |
| `shipped_at`, `delivered_at`, `completed_at` | `timestamptz` | Nullable lifecycle timestamps |
| `cancelled_at`, `cancelled_reason` | `timestamptz`, `text` | Nullable |
| `created_by_user_id` | `uuid` | Nullable; vendor actor for manual orders |
| `idempotency_key` | `text` | Nullable; unique per vendor to prevent duplicate submissions |
| `order_access_token_hash` | `text` | Nullable; SHA-256 hex hash of high-entropy order access token; raw token never stored |
| `order_access_token_expires_at` | `timestamptz` | Nullable; token expiry for customer payment-proof links |
| `order_access_token_revoked_at` | `timestamptz` | Nullable; token revocation timestamp |
| `order_access_token_rotated_at` | `timestamptz` | Nullable; last rotation timestamp |
| `metadata` | `jsonb` | Server metadata |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` supplies the target for all same-tenant composite order references; unique `(vendor_id, order_number)`, partial unique `(vendor_id, idempotency_key)`, and partial unique `(order_access_token_hash)` where present are also enforced.
- Composite FK `(vendor_id, customer_id)` → `customers(vendor_id, id)` and composite FK `(vendor_id, selected_payment_method_id)` → `vendor_payment_methods(vendor_id, id)` prevent cross-tenant customer or payment-method references.
- CHECK `payment_method_type_snapshot IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions', 'online_gateway')` and CHECK `(allow_unpaid_fulfillment = false OR payment_method_type_snapshot = 'cash_on_delivery')`.
- The order payment-method snapshot is authoritative for `confirm_order` gating. It must equal the current `order_payments` attempt snapshot while the order exists and is updated atomically only by the payment-attempt replacement function before acceptance. The snapshot fields are immutable once the order is accepted (`fulfillment_status <> 'pending'`), paid, or cancelled.
- `order_access_token_hash` stores only a 64-character SHA-256 hex hash of a high-entropy token. The raw token is returned once and never stored or logged; validation happens in the Cloudflare Worker before a service-role-only function call. Orders remain unreadable directly by `anon` and `authenticated`.
- `fulfillment_status` values: `pending`, `confirmed`, `processing`, `shipped`, `delivered`, `completed`, `cancelled`.
- `payment_status` values: `unpaid`, `pending_confirmation`, `paid`, `partially_refunded`, `refunded`.
- Fulfillment and payment status are independent. In particular, a COD order may be `confirmed`, `processing`, `shipped`, `delivered`, or `completed` while `payment_status = 'unpaid'`.
- Payment confirmation updates only payment-related fields and inventory/receipt effects; it never changes `fulfillment_status`. Order acceptance/fulfillment transitions never change `payment_status`.
- Orders are never inserted or updated directly by authenticated clients; secure functions validate and write them.
- Delivery fields are required only for `delivery_method = 'delivery'`; pickup/WhatsApp orders may omit address details.
- Manual/WhatsApp orders can be created without a published storefront.
- The order stores only server-validated totals. Client-provided amounts are ignored or rejected.

#### 23. `order_items`

Immutable order-line snapshots and per-item stock state.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Order item ID |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, id)` |
| `product_id` | `uuid` | Composite FK to `products(vendor_id, id)` (restrict delete) |
| `variant_id` | `uuid` | Composite FK to the variation belonging to the same vendor and product (restrict delete) |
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
- UNIQUE `(vendor_id, id)`, UNIQUE `(vendor_id, order_id, id)`, and UNIQUE `(vendor_id, id, variant_id)` supply the composite targets needed by inventory movements and order-item references.
- Composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` keeps order references tenant-consistent.
- Composite FK `(vendor_id, product_id)` → `products(vendor_id, id)` keeps product references tenant-consistent.
- Composite FK `(vendor_id, product_id, variant_id)` → `product_variants(vendor_id, product_id, id)` makes it impossible to snapshot a variation that belongs to a different product or tenant.
- Order item business fields are immutable after order creation. Only secure inventory functions update `inventory_state`.
- A tracked item may remain `reserved` during confirmed/processing/shipped/delivered/completed fulfillment for an unpaid COD order.
- Paid-before-fulfillment orders move to `deducted` when payment is confirmed; cancelling after payment but before dispatch moves `deducted` to `restored`.
- Complete snapshots preserve history if the product or variation is later edited or archived.
- `product_type_snapshot = 'variable'` items must reference a non-default variation; the checkout function enforces this against the parent product and variation.

#### 24. `order_status_history`

Audit trail for order and payment-status changes.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | History entry |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to order |
| `status_kind` | `text` | `fulfillment` or `payment` |
| `previous_status` | `text` | Nullable for initial insert |
| `new_status` | `text` | Required |
| `actor_type` | `text` | `vendor`, `system`, `customer`, `gateway` |
| `actor_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `reason` | `text` | Optional |
| `metadata` | `jsonb` | Optional |
| `created_at` | `timestamptz` | Timestamp |

- Composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` keeps history tenant-consistent.
- Insert-only; readable by vendor members; written only by secure functions.
- Fulfillment transitions log `status_kind = 'fulfillment'`; payment confirmations/refunds log `status_kind = 'payment'`.

---

### 3.5 Customer Order Payments (3 tables)

> This domain records customers paying vendors. It is completely separate from platform subscription billing in Section 3.7. Paystack is not assumed to process these payments initially.

#### 25. `vendor_payment_methods`

Vendor-configured payment options displayed to customers.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Payment method ID |
| `vendor_id` | `uuid` | Tenant scope |
| `method_type` | `text` | `bank_transfer`, `cash_on_delivery`, `custom_instructions`, `online_gateway` |
| `label` | `text` | Customer-facing label, e.g. `Bank transfer` |
| `instructions` | `text` | Customer-facing payment instructions |
| `public_config` | `jsonb` | Validated customer-facing configuration (e.g. bank name/account name/account number) |
| `internal_config` | `jsonb` | Validated non-secret internal routing/settings; never exposed publicly |
| `provider` | `text` | Nullable future gateway identifier, e.g. `paystack`, `flutterwave` |
| `is_active` | `boolean` | Default true |
| `requires_confirmation` | `boolean` | Default true for offline methods |
| `allow_unpaid_fulfillment` | `boolean` | Default false; true only for `cash_on_delivery` |
| `reservation_hold_minutes` | `integer` | Nullable override for order reservation window |
| `position` | `integer` | Display order |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` supplies the composite target for order and payment-attempt payment-method references.
- CHECK `method_type IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions', 'online_gateway')` and CHECK `(allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery')`.
- `online_gateway` is a reserved method type; no online order gateway is implemented in initial scope.
- `allow_unpaid_fulfillment` controls whether an order can be accepted and fulfilled before payment. Initial scope permits it for `cash_on_delivery` only; paying-before-fulfillment methods require an explicit authorized override. The database check prevents direct or RPC attempts to enable it for another method type.
- All writes to `vendor_payment_methods` occur through vendor-authorized RPCs; direct insert/update/delete privileges and RLS write policies are omitted. Vendor members may select their own vendor's rows; public storefront reads use the dedicated `storefront_payment_methods_public` view.
- The public view exposes only active customer-facing columns (`id`, `vendor_id`, `method_type`, `label`, `instructions`, `public_config`, `position`) for active vendors with published storefronts. It never exposes `internal_config`, `allow_unpaid_fulfillment`, `requires_confirmation`, `reservation_hold_minutes`, or future gateway credentials.
- **Never store secret API keys, webhook secrets, or private credentials in `public_config` or `internal_config`.** Future gateway credentials must live in server-side secret storage or an encrypted server-only connection record, never in a database table.
- Bank-transfer account details and instructions are intended customer-facing data and belong in `public_config`/`instructions`.
- Methods are deactivated rather than hard-deleted; referenced methods remain available for snapshot history.
- Vendors operating entirely via WhatsApp may use only `cash_on_delivery` and/or `custom_instructions` and never publish a storefront.

#### 26. `order_payments`

A customer-to-vendor payment attempt/record for a specific order.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Order payment record |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, id)` |
| `payment_method_id` | `uuid` | Nullable; composite FK to `vendor_payment_methods(vendor_id, id)` (methods are deactivated, not hard-deleted) |
| `method_type` | `text` | Snapshot of method type: `bank_transfer`, `cash_on_delivery`, `custom_instructions`, `online_gateway` |
| `method_label_snapshot` | `text` | Snapshot of method label |
| `allow_unpaid_fulfillment` | `boolean` | Snapshot; true only when `method_type = 'cash_on_delivery'` |
| `instructions_snapshot` | `text` | Payment instructions shown at order time |
| `provider` | `text` | Nullable; offline/manual is null; future gateway provider otherwise |
| `provider_reference` | `text` | Nullable; unique per provider when present |
| `is_current` | `boolean` | Not null default true; identifies the order's current attempt |
| `status` | `text` | `pending`, `awaiting_confirmation`, `confirmed`, `failed`, `cancelled` |
| `amount_kobo` | `bigint` | Server-set, non-negative |
| `currency` | `text` | `NGN` |
| `customer_reference` | `text` | Optional bank-transfer/transaction reference supplied by customer |
| `proof_storage_key` | `text` | Optional R2 key for validated payment proof image |
| `confirmation_source` | `text` | Nullable; `vendor_manual`, `gateway`, `system` |
| `confirmed_by_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `confirmed_at` | `timestamptz` | Nullable |
| `confirmation_note` | `text` | Optional vendor note/reference |
| `failed_reason` | `text` | Nullable |
| `cancelled_at` | `timestamptz` | Nullable |
| `metadata` | `jsonb` | Provider metadata; no card data |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- CHECK `method_type IN ('bank_transfer', 'cash_on_delivery', 'custom_instructions', 'online_gateway')` and CHECK `(allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery')`.
- CHECK constraints ensure a `confirmed` record has `confirmed_at` and `confirmation_source`.
- UNIQUE `(vendor_id, id)` and UNIQUE `(vendor_id, order_id, id)` supply composite targets for payment events and receipts.
- Composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` and composite FK `(vendor_id, payment_method_id)` → `vendor_payment_methods(vendor_id, id)` keep order and method references tenant-consistent.
- Unique partial index on `(provider, provider_reference)` when `provider_reference` is not null prevents duplicate gateway references.
- Partial unique index on `(order_id) WHERE is_current` ensures at most one current payment attempt per order.
- Partial unique index on `(order_id) WHERE status = 'confirmed'` ensures at most one confirmed full payment per order in the initial scope; only the current attempt is eligible to become confirmed.
- The current attempt is the only attempt that may receive customer payment details, be manually confirmed, or be replaced. Its `method_type`, `method_label_snapshot`, `instructions_snapshot`, `provider`, and `allow_unpaid_fulfillment` must match the authoritative `orders` snapshot while it is current; a deferred constraint check/trigger rejects mismatches. `orders` snapshot updates and current-attempt replacement happen atomically in one transaction.
- Multiple attempts may exist for an order, but only the current one is active; superseded attempts remain as immutable historical rows with `is_current = false` and terminal status (`cancelled` or `failed`). Replacement/method switching is allowed only while the order is `pending`, unpaid (`payment_status IN ('unpaid', 'pending_confirmation')`), and has no confirmed payment. Once the order is accepted, paid, or cancelled, its payment snapshot and current attempt are frozen.
- Any `pending_confirmation` status on the order is reset to `unpaid` when the current attempt is cancelled or replaced before payment; the old attempt is preserved and logged as cancelled.
- Confirming an order payment updates payment/order-payment state, stock deduction, invoice payment status, and receipt creation only. It never changes `orders.fulfillment_status`. Manual confirmation derives `method_type` from the locked attempt and permits only offline methods (`bank_transfer`, `cash_on_delivery`, `custom_instructions`), never manually confirming `online_gateway`.
- A COD payment record can remain `pending` while the order moves through confirmed/processing/shipped/delivered/completed, then move to `confirmed` when cash is collected. COD confirmation is vendor attestation of cash receipt, not independent verification.
- No card numbers, CVV, or gateway secrets are stored in this table.

#### 27. `order_payment_events`

Immutable audit log for customer order payment actions.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Event ID |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, id)` |
| `order_payment_id` | `uuid` | Same-order composite FK to `order_payments(vendor_id, order_id, id)` |
| `event_type` | `text` | `created`, `submitted`, `confirmation_requested`, `confirmed`, `failed`, `cancelled`, `refunded` |
| `previous_status` | `text` | Nullable |
| `new_status` | `text` | Required |
| `method_type` | `text` | Payment method type snapshot |
| `method_label_snapshot` | `text` | Payment method label snapshot |
| `actor_type` | `text` | `vendor`, `system`, `gateway`, `customer` |
| `actor_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `note` | `text` | Manual confirmation note/reference |
| `metadata` | `jsonb` | Optional structured context |
| `created_at` | `timestamptz` | Timestamp |

- Composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` keeps event ownership tenant-consistent.
- Composite FK `(vendor_id, order_id, order_payment_id)` → `order_payments(vendor_id, order_id, id)` prevents attaching an event to a payment attempt from a different order or tenant.
- This table satisfies the requirement to record actor, timestamp, previous state, new state, and payment method for manual confirmations.
- Insert-only; no direct authenticated writes.
- Manual confirmation also writes a matching payment-status entry in `order_status_history`.

---

### 3.6 Invoices and Receipts (2 tables)

#### 28. `invoices`

Tenant-scoped customer order invoices with hashed public access token.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Invoice ID |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, id)`; unique per vendor order (one current invoice per order) |
| `invoice_number` | `text` | Unique per vendor |
| `status` | `text` | `draft`, `issued`, `paid`, `void` |
| `currency` | `text` | `NGN` |
| `subtotal_kobo`, `shipping_fee_kobo`, `discount_kobo`, `tax_kobo`, `total_kobo` | `bigint` | Snapshot/validated totals |
| `amount_paid_kobo` | `bigint` | Non-negative |
| `customer_name_snapshot`, `customer_phone_snapshot`, `customer_email_snapshot` | `text` | Billing/customer snapshot |
| `delivery_address_snapshot` | `jsonb` | Optional address snapshot |
| `notes`, `terms` | `text` | Invoice content |
| `issued_at`, `due_at`, `paid_at`, `voided_at` | `timestamptz` | Nullable lifecycle timestamps |
| `access_token_hash` | `text` | Unique SHA-256 hex hash; raw token never stored |
| `token_expires_at` | `timestamptz` | Optional expiry |
| `token_revoked_at` | `timestamptz` | Optional revocation |
| `token_rotated_at` | `timestamptz` | Nullable |
| `created_by_user_id` | `uuid` | Nullable; references `auth.users(id)` on delete set null |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- UNIQUE `(vendor_id, id)` and UNIQUE `(vendor_id, order_id)`; composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` keeps invoice ownership tenant-consistent and enforces one current invoice per order.
- `access_token_hash` is a 64-character SHA-256 hash of a random high-entropy token.
- The raw token is returned once by the server when issued/rotated and is never stored or logged.
- Draft invoices may have a nullable token hash; issued invoices require one.
- Public access never queries this table directly. A secure lookup function hashes a supplied token and returns a limited public invoice view only when valid, unrevoked, unexpired, and issued.
- Invoices are customer-order documents only. Platform subscription billing records are kept separately.

#### 29. `receipts`

Immutable customer order receipts issued after confirmed payment.

| Column | Type | Notes |
|---|---|---|
| `id` | `uuid` PK | Receipt ID |
| `vendor_id` | `uuid` | Tenant scope |
| `order_id` | `uuid` | Composite FK to `orders(vendor_id, id)` |
| `order_payment_id` | `uuid` | Unique; same-order composite FK to `order_payments(vendor_id, order_id, id)` |
| `receipt_number` | `text` | Unique per vendor |
| `status` | `text` | `issued`, `void` |
| `currency` | `text` | `NGN` |
| `subtotal_kobo`, `shipping_fee_kobo`, `discount_kobo`, `tax_kobo`, `total_kobo`, `amount_paid_kobo` | `bigint` | Snapshot totals |
| `method_type`, `method_label_snapshot`, `provider`, `provider_reference` | `text` | Payment method snapshot |
| `customer_name_snapshot`, `customer_phone_snapshot`, `customer_email_snapshot` | `text` | Customer snapshot |
| `items_snapshot` | `jsonb` | Optional render snapshot; authoritative lines remain in `order_items` |
| `issued_at`, `voided_at` | `timestamptz` | Nullable/required lifecycle times |
| `access_token_hash` | `text` | Unique SHA-256 hash |
| `token_revoked_at` | `timestamptz` | Optional revocation |
| `created_at` / `updated_at` | `timestamptz` | Standard timestamps |

- Unique `(order_payment_id)` ensures one receipt per confirmed payment and makes receipt generation idempotent.
- UNIQUE `(vendor_id, id)`; composite FK `(vendor_id, order_id)` → `orders(vendor_id, id)` and composite FK `(vendor_id, order_id, order_payment_id)` → `order_payments(vendor_id, order_id, id)` keep receipt ownership tenant-consistent and ensure the payment belongs to the receipt's order.
- Only a confirmed current payment attempt may generate a receipt; the receipt function enforces this precondition.
- Receipt content is immutable after issuance; only `void`/token revocation may be applied through a secure function.
- Public access uses the same hashed-token lookup pattern as invoices.
- Server subscription payments (vendor paying Zụta Ngwa) do not create rows here; they are tracked in `subscription_payments`.

---

### 3.7 Platform Subscription Billing (5 tables)

> This domain records vendors paying Zụta Ngwa for subscriptions. Paystack is used here initially. It is intentionally separate from customer order payments.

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

- Represents the vendor as a payer of Zụta Ngwa subscriptions only. It is not used for storefront customer order payments.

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

## 4. Relationship Diagram

```mermaid
erDiagram
  AUTH_USERS ||--|| PROFILES : "has profile"
  AUTH_USERS ||--o{ VENDORS : "owns"
  AUTH_USERS ||--o{ VENDOR_MEMBERS : "is staff"
  VENDORS ||--|| VENDOR_PROFILES : "has profile"
  VENDORS ||--|| VENDOR_SETTINGS : "has settings"
  VENDORS ||--o{ VENDOR_MEMBERS : "has staff"
  VENDORS ||--|| STOREFRONTS : "has storefront"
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

- A vendor has one storefront, one profile, one settings row, one canonical owner, and zero or more staff members.
- A product has one or more variations; simple/digital products have exactly one default variation.
- Each variation has exactly one inventory row and zero or more inventory movements.
- An order has one or more order items, optionally one invoice, optional immutable payment-method snapshot (source link to the vendor method), and zero or more payment attempts; an order has at most one current attempt and at most one confirmed payment.
- A confirmed current order payment produces at most one receipt; superseded/failed/cancelled attempts remain as audit history with `is_current = false` or terminal status.
- Subscription billing tables have no foreign-key relationship to customer `orders` or `order_payments`.

---

## 5. Business Logic and Lifecycles

### 5.1 Order Creation

#### Storefront Checkout

1. Cloudflare Worker/Astro server receives cart data, customer details, delivery details, selected vendor payment method, and an idempotency key.
2. Server validates vendor active status and published storefront.
3. Server validates each item:
   - Product is published, not archived, and publicly visible.
   - Product belongs to the storefront vendor.
   - If simple/digital, server resolves the hidden default variation and ignores any client-supplied variation.
   - If variable, the client must supply a specific active non-default variation belonging to that product. Parent-only variable-product checkout is rejected.
   - Variation is active and not deleted.
4. Server reads current variation prices, sale prices, weight, dimensions, and product type directly from the database.
5. Server computes line totals, subtotal, flat delivery fee/free threshold, and total. Client prices are never accepted.
6. In one database transaction, a secure function:
   - Creates or matches a tenant-scoped customer by normalized phone/email.
   - Generates a unique vendor order number.
   - Inserts `orders` with `fulfillment_status = 'pending'`, `payment_status = 'unpaid'`, the authoritative selected payment-method snapshot (`selected_payment_method_id`, type, label, instructions, provider, `allow_unpaid_fulfillment`), and immutable `order_items` snapshots.
   - Inserts a pending `order_payments` row with `is_current = true` and the same method snapshot and `allow_unpaid_fulfillment` flag.
   - Generates a high-entropy order-access token for customer payment-proof submission, stores only its SHA-256 hash plus expiry, and returns the raw token once to the Worker/customer link.
   - Reserves inventory for tracked items using locked inventory rows and inserts reservation movements.
   - Sets `reservation_expires_at` based on vendor settings or method override.
   - Creates the draft/issued invoice record as configured.
   - Writes initial fulfillment and payment status history.
7. If any item has insufficient available stock, the entire transaction rolls back; no partial order is created.
8. Duplicate submission with the same vendor/idempotency key returns the existing order rather than creating another.
9. Payment confirmation and order acceptance are separate subsequent operations. Payment confirmation never automatically confirms the order; the vendor must confirm/accept it through the appropriate function. COD orders may be accepted while still unpaid.
10. The order snapshot and current payment attempt are validated against each other at creation; any later replacement before acceptance updates both atomically as described in Section 5.4.

#### WhatsApp / Manual / Offline Order

- A vendor member can create an order without a published storefront through a vendor-authenticated function.
- The order uses `channel = 'whatsapp'` or `'manual'`.
- Product/variation validation and server-side price calculation still apply; staff cannot submit arbitrary totals.
- Customer may be matched by phone or created from name/phone.
- Delivery can be pickup, delivery, or omitted for WhatsApp arrangement.
- The vendor selects a configured offline payment method or records an explicit method snapshot; the order and current payment attempt receive matching immutable snapshots.
- Normal manual creation starts at `fulfillment_status = 'pending'` and `payment_status = 'unpaid'` with stock reserved.
- If cash or transfer payment is already received at order creation, the atomic `create_manual_order_with_payment` wrapper creates the order, reserves stock, creates the current payment record, confirms payment (reserved -> deducted), generates the receipt, and moves the order to `confirmed` in one transaction. Any failure rolls back every step, leaving no partial order or stock effect.

### 5.2 Stock Reservation, Deduction, Release, and Restoration

Per-item `inventory_state` drives all stock transitions. For untracked items it remains `none`.

| Operation | Allowed from state | New state | On-hand delta | Reserved delta | Movement type |
|---|---|---|---|---|---|
| Order created | `none` | `reserved` | `0` | `+quantity` | `reservation` |
| Payment confirmed while order is still reserved | `reserved` | `deducted` | `-quantity` | `-quantity` | `sale_deduction` |
| Unpaid order cancelled before dispatch (including accepted/processing unpaid COD) or unaccepted pending order expired | `reserved` | `released` | `0` | `-quantity` | `reservation_release` |
| Paid order cancelled before dispatch (pending, confirmed, or processing) | `deducted` | `restored` | `+quantity` | `0` | `cancellation_restore` |
| Manual stock restock/adjustment | unchanged | unchanged | signed delta | `0` | `restock` / `manual_adjustment` |
| Future return of fulfilled item | `deducted` | `restored` | `+quantity` | `0` | `return_restore` |

Rules:

- Lock inventory rows in deterministic ascending `variant_id` order before changes, after acquiring the higher-level order/payment locks in the global lock order defined in Section 5.5.
- Check `quantity_on_hand - quantity_reserved >= quantity` before reserving. Deduction for a reserved item simply converts the existing reservation into an on-hand decrement.
- Never allow `quantity_reserved > quantity_on_hand` or negative quantities.
- Every change writes an `inventory_movements` row with before/after snapshots and an idempotency key.
- Transition updates use conditional state checks (`WHERE inventory_state = expected_state`) so retries cannot double-apply.
- An item in `reserved` remains reserved throughout an accepted COD order's confirmed, processing, shipped, delivered, and completed fulfillment stages, even after its original reservation timestamp. Payment confirmation eventually moves it to `deducted` exactly once.
- Accepting/confirming an order clears `reservation_expires_at`; expiry processing only targets unaccepted `pending` orders with `payment_status <> 'paid'`. Accepted COD orders are therefore never released by the normal expiry job while being fulfilled.
- Cancellation before payment releases reserved stock (`reserved -> released`), including an accepted/processing unpaid COD order cancelled before dispatch. Cancellation after payment but before dispatch restores deducted stock (`deducted -> restored`) exactly once. `released` and `restored` are terminal stock states for normal order operations.
- Payment confirmation for a tracked item requires it to still be `reserved` (or already `deducted` as an idempotent retry of the same confirmed payment). If the order was cancelled or expired and stock was released, payment confirmation is rejected rather than silently re-deducting; the vendor must create a new order or handle a refund outside the system.
- If a different payment attempt is confirmed after the order is already paid, it is rejected to prevent duplicate deduction, receipts, or accounting. Only the current attempt can be confirmed.
- Vendors can extend `reservation_expires_at` for a pending order that is not paid before expiry through a secure function.
- For `track_inventory = false`, stock operations are skipped and `track_inventory_snapshot = false` is recorded on the order item.

### 5.3 Order Fulfillment Lifecycle (Independent of Payment)

`orders.fulfillment_status` describes how the vendor is fulfilling the order. It never encodes payment state.

| Status | Meaning |
|---|---|
| `pending` | Order created, inventory reserved, awaiting vendor acceptance and/or payment-dependent gate |
| `confirmed` | Vendor accepted the order; `confirmed_at` set; reservation expiry cleared and stock protected from the normal expiry job |
| `processing` | Vendor is preparing the order |
| `shipped` | Delivery order dispatched |
| `delivered` | Delivery completed |
| `completed` | Order closed (delivered, picked up, or future digital completion) |
| `cancelled` | Order cancelled before dispatch; stock released or restored according to payment state |

Acceptance and transition rules:

- `confirm_order(order_id, ...)` accepts a `pending` order into `confirmed`. It locks the order and current payment attempt and verifies that the attempt's method snapshot matches the authoritative `orders` snapshot.
- Acceptance is allowed when:
  - `payment_status = 'paid'`; or
  - the authoritative `orders` snapshot has `allow_unpaid_fulfillment = true` (only `cash_on_delivery` is permitted by database check); or
  - an authorized user explicitly invokes `confirm_order_with_unpaid_override(order_id, reason)`.
- Bank transfer, custom-instruction, and future online-gateway orders must be paid before `confirm_order` unless the explicit override function is used. The override requires `fulfillment_status = 'pending'` and `payment_status <> 'paid'`, elevated permission, a non-empty reason, actor recording, and fulfillment history metadata; it sets `confirmed_at`, clears `reservation_expires_at`, and never changes `payment_status`.
- Confirming an order sets `confirmed_at`, clears `reservation_expires_at`, freezes the order's payment-method snapshot and current attempt against replacement, and records `status_kind = 'fulfillment'` history. It does not change `payment_status`.
- COD orders accepted while unpaid may proceed through `processing -> shipped -> delivered -> completed` with `payment_status` remaining `unpaid`. The normal expiry job never releases their reserved stock.
- `processing -> completed` supports pickup or future digital completion; delivery orders go through `shipped -> delivered -> completed`.
- Payment confirmation never changes `fulfillment_status`. A `delivered` COD order remains `delivered` when cash is confirmed; a paid bank-transfer `pending` order remains `pending` until the vendor accepts it.

```mermaid
stateDiagram-v2
  [*] --> pending: order created; stock reserved
  pending --> confirmed: paid, COD accepted, or authorized unpaid override
  pending --> cancelled: cancel or reservation expiry (release reserved stock)
  confirmed --> processing: vendor starts fulfilment
  confirmed --> cancelled: cancel before dispatch (release or restore stock)
  processing --> shipped: delivery dispatched
  processing --> completed: pickup or digital completion
  processing --> cancelled: cancel before dispatch (release or restore stock)
  shipped --> delivered: delivery completed
  delivered --> completed: order closed
  completed --> [*]
  cancelled --> [*]
```

Notes:

- `pending` includes COD orders awaiting acceptance, bank-transfer orders awaiting payment, and future online-gateway orders.
- `shipped`, `delivered`, and `completed` orders cannot use the normal cancellation function; returns/refunds are future workflows.
- Payment refunds are represented in `payment_status` (`partially_refunded`/`refunded`) in the future; they do not require a separate fulfillment status.
- All fulfillment transitions are enforced by functions and logged in `order_status_history`.

### 5.4 Payment Status and Order Payment Lifecycle

#### Order `payment_status`

`payment_status` describes customer-to-vendor payment for the order and is independent of `fulfillment_status`.

| Status | Meaning |
|---|---|
| `unpaid` | No full payment has been confirmed; order may be pending or in any fulfillment stage (especially COD) |
| `pending_confirmation` | An unpaid attempt has a submitted reference/proof awaiting vendor verification; not yet paid |
| `paid` | Full payment has been confirmed; stock deducted and receipt issued |
| `partially_refunded` | Future partial refund state |
| `refunded` | Future full refund state |

```mermaid
stateDiagram-v2
  [*] --> unpaid
  unpaid --> pending_confirmation: proof/reference submitted for verification
  pending_confirmation --> unpaid: proof rejected, attempt replaced, order cancelled, or reservation expired
  unpaid --> paid: vendor manual confirmation, COD cash collected, or verified gateway event
  pending_confirmation --> paid: vendor or verified gateway confirms
  paid --> partially_refunded: future partial refund
  paid --> refunded: future full refund
  partially_refunded --> refunded: future remaining refund
  refunded --> [*]
```

#### `order_payments.status`

Each `order_payments` row is a payment attempt/record. Multiple attempts may exist, but only the row with `is_current = true` is active and eligible for submission, replacement, or confirmation. Only one attempt can become `confirmed` per order in the initial full-payment scope. Failed/cancelled/superseded attempts do not change order fulfillment.

```mermaid
stateDiagram-v2
  [*] --> pending: order created with method (is_current = true)
  pending --> awaiting_confirmation: customer submits transfer reference/proof
  pending --> confirmed: COD cash collected or immediate manual confirmation
  awaiting_confirmation --> confirmed: vendor manual confirmation or verified gateway
  awaiting_confirmation --> failed: invalid or rejected payment
  pending --> failed: abandoned or failed attempt
  awaiting_confirmation --> cancelled: order cancelled, expired, or attempt replaced
  pending --> cancelled: order cancelled, expired, or attempt replaced
  confirmed --> [*]
  failed --> [*]
  cancelled --> [*]
```

Attempt replacement and snapshot rules:

- The `orders` payment-method snapshot is authoritative for acceptance and is the source for the acceptance gate. The current attempt's method fields must match it.
- `replace_order_payment_attempt(order_id, new_payment_method_id, ...)` may be called only while `fulfillment_status = 'pending'`, `payment_status IN ('unpaid', 'pending_confirmation')`, and no confirmed payment exists. It locks the order, current attempt, and target method, marks the old attempt `is_current = false` with status `cancelled`, inserts a new `pending` attempt with `is_current = true`, updates the `orders` snapshot atomically, resets `orders.payment_status` to `unpaid` when it was `pending_confirmation`, and writes audit events.
- Switching between bank transfer and COD is permitted only through that replacement path before acceptance. Once the order is accepted, paid, or cancelled, both the order snapshot and current attempt are frozen; no replacement is allowed.
- The current attempt remains current after confirmation (status `confirmed`) or cancellation (status `cancelled`), preserving the audit trail. Superseded attempts remain historical with `is_current = false`.

Offline, WhatsApp, and future gateway behavior:

- **Bank transfer (pay-before-fulfillment by default):** Order is created `pending`/`unpaid` with stock reserved and bank instructions snapshot. Customer pays externally (often sending proof via WhatsApp). Vendor records/confirms payment using the manual confirmation function. System records audit events, sets `payment_status = 'paid'`, deducts reserved stock, updates the invoice, and creates one receipt. `fulfillment_status` remains `pending`; the vendor then calls `confirm_order` (now allowed because paid) to begin fulfillment. If the vendor wants to accept/ship before payment is confirmed, they must use `confirm_order_with_unpaid_override` with permission and an audited reason. The accepted order's reservation is then protected from expiry until paid or cancelled. If the reservation has already expired and stock has been released, later payment confirmation is rejected; the vendor must create a new order or refund outside the system.
- **Cash on delivery:** Order is created `pending`/`unpaid` with stock reserved and `allow_unpaid_fulfillment = true` on the authoritative order snapshot. Vendor accepts the order with `confirm_order` even though payment is unpaid. `reservation_expires_at` is cleared and the reservation remains protected while the order moves through `processing -> shipped -> delivered -> completed`, still `unpaid`. When cash is collected (at delivery or whenever received), vendor calls manual payment confirmation. The system derives the method from the locked current attempt, records the vendor's cash-receipt attestation (actor, timestamp, method snapshot, and optional note/reference), deducts the still-reserved stock exactly once, creates the receipt exactly once, and sets `payment_status = 'paid'`; `fulfillment_status` stays where it is (for example, `delivered` remains `delivered`).
- **Custom instructions:** Treated like bank transfer for fulfillment gating. Payment is completed externally and confirmed manually. If the vendor explicitly chooses to fulfill before payment, only the authorized `confirm_order_with_unpaid_override` path is allowed.
- **Future online gateway:** The current `order_payments` row becomes a provider-backed attempt. A server-verified webhook invokes the shared finalization function to mark payment confirmed and perform stock/receipt effects. The order remains `pending` until the vendor accepts it, and paid-before-fulfillment gating applies. No customer order is assumed to use Zụta Ngwa's Paystack account.
- **Cash already collected on a WhatsApp/manual order:** `create_manual_order_with_payment` performs order creation, reservation, current payment creation/confirmation, stock deduction, receipt creation, and acceptance to `confirmed` in one atomic transaction.

### 5.5 Payment Confirmation and Idempotency

All successful order payment paths converge on an internal `finalize_order_payment` operation with shared rules:

1. Acquire row locks in the global lock order: `orders` first, then the target/current `order_payments` row, then tracked `inventory_items` in ascending `variant_id` order. If the operation is invoked from a gateway webhook, the `webhook_events` lock is acquired before the order.
2. Verify the target `order_payment` belongs to the order/vendor, is `is_current = true`, and its method snapshot fields (`method_type`, label, instructions, provider, `allow_unpaid_fulfillment`) match the authoritative `orders` snapshot. Reject a non-current attempt or snapshot mismatch.
3. If this `order_payment` is already `confirmed`, return idempotent success without creating new stock movements, receipts, events, or history entries. If the order already has a different confirmed payment, reject as a duplicate payment attempt.
4. If the order is `cancelled`, or its reservation has expired and stock has been released, reject confirmation. A late payment after the reservation was released must not reacquire stock; the vendor creates a new order or handles a refund outside the system.
5. Verify the expected amount matches the order total/remaining amount and that the payment belongs to the order/vendor. Client-supplied amounts are never trusted.
6. For vendor manual confirmation, verify the caller is an active owner/member with payment permission. Derive the method type from the locked `order_payments` row, never from a caller-supplied parameter; permit manual confirmation only for offline methods (`bank_transfer`, `cash_on_delivery`, `custom_instructions`) and never for `online_gateway`.
7. Update `order_payments`: `status = 'confirmed'`, `confirmation_source`, `confirmed_by_user_id` (for vendor), `confirmed_at`, `confirmation_note`. Keep the confirmed attempt as the order's current attempt.
8. Insert an immutable `order_payment_events` row with actor, timestamp, previous status, new status, method snapshot, and note. For COD, this records the vendor's attestation that cash was received; the database cannot independently verify physical cash.
9. Update only payment-related order fields: `payment_status = 'paid'`, `amount_paid_kobo`, `paid_at`, and clear `reservation_expires_at`; log `order_status_history` with `status_kind = 'payment'`. **Do not change `fulfillment_status`.** The order and current attempt payment-method snapshots are now frozen.
10. For each tracked order item:
    - If `inventory_state = 'reserved'`, transition to `deducted` with `on_hand_delta = -quantity`, `reserved_delta = -quantity`, movement `sale_deduction`, and idempotency key `order_item:{id}:sale`.
    - If already `deducted` for this idempotent retry, skip (already handled earlier).
    - If `released`, `restored`, or otherwise not reserved, fail and roll back; do not deduct twice or silently reacquire stock.
    - Untracked items remain `none`.
11. Update invoice `paid_at`/`paid` status and create the receipt exactly once using the unique constraints on `order_payments(order_id) WHERE status = 'confirmed'`, `order_payments(order_id) WHERE is_current`, `receipts(order_payment_id)`, and the stock idempotency key. Only a confirmed current payment may generate a receipt.
12. Commit the entire transaction. Any failure rolls all changes back, including payment, stock, invoice, and receipt effects.

Manual confirmation records the database-derived method snapshot (`bank_transfer`, `cash_on_delivery`, or `custom_instructions`), any reference/note, and actor identity. COD cash confirmation is explicitly an authorized vendor attestation, not independent verification of physical cash. Duplicate confirmation of the same current attempt is an idempotent no-op; confirmation of a distinct second attempt after the order is already paid is rejected.

**Global lock order:** Every function or webhook that locks multiple existing rows uses the same order: `webhook_events` (when applicable) → `orders` → `order_payments` → `inventory_items` in ascending `variant_id` order → `invoices` → `receipts`. Platform subscription billing is a separate lock chain: `webhook_events` → `subscription_payments` → `vendor_subscriptions`. Order creation inserts a new order and payment before locking inventory; no existing order can be concurrently mutated before it is visible.

### 5.6 Cancellation and Stock Restoration

- Normal cancellation is allowed only while `fulfillment_status` is `pending`, `confirmed`, or `processing` (before dispatch). `shipped`, `delivered`, and `completed` orders require a future return/refund workflow.
- **Cancellation before payment:** Tracked items still `reserved` move to `released` with `reservation_release` movements and reserved quantity decrement. This includes an accepted/processing COD order that is still unpaid. Pending/awaiting payment attempts become `cancelled` (the current attempt remains current but terminal); if the order was `pending_confirmation`, `payment_status` is explicitly reset to `unpaid` (its history/events are preserved). `fulfillment_status` becomes `cancelled`, and the order/current-attempt payment snapshots are frozen.
- **Cancellation after payment but before dispatch:** Tracked items that are `deducted` move to `restored` with `cancellation_restore` movements and on-hand increment. This applies to paid bank-transfer orders still pending/confirmed/processing and early-paid COD orders before dispatch. The confirmed payment record remains confirmed; refund handling is a future workflow. `payment_status` remains `paid` (or future refund status); `fulfillment_status` becomes `cancelled`.
- Confirmed payments are not changed to `cancelled`; only pending/awaiting attempts are cancelled.
- Repeated or concurrent cancel calls are idempotent: conditional inventory state updates, lock ordering, and unique ledger idempotency keys ensure stock is never released or restored twice.
- Order cancellation writes `status_kind = 'fulfillment'` history and payment-attempt audit events where applicable; it resets `pending_confirmation -> unpaid` in the payment history when no payment was confirmed.

### 5.7 Expiry of Reservations

- A scheduled job (or on-demand function called by server processes) finds only orders where:
  - `fulfillment_status = 'pending'`,
  - `payment_status <> 'paid'`, and
  - `reservation_expires_at IS NOT NULL AND reservation_expires_at <= now()`.
- For each eligible order, it locks rows in the global lock order, releases reserved stock for items still `reserved` (moving them to `released` with `reservation_release` movements), cancels pending/awaiting payment attempts (the current attempt becomes terminal `cancelled`), explicitly resets `orders.payment_status` from `pending_confirmation` or `unpaid` to `unpaid` because no confirmed payment existed, sets `fulfillment_status = 'cancelled'` with reason `reservation_expired`, and logs fulfillment/payment history. The order snapshot is frozen.
- **Accepted COD orders are excluded** because confirming them clears `reservation_expires_at` and moves `fulfillment_status` out of `pending`. The expiry job never releases stock for a COD order in `confirmed`, `processing`, `shipped`, `delivered`, or `completed`.
- Expiry never touches `deducted` stock; it only applies to reserved pending orders with `payment_status <> 'paid'`. If an order is concurrently paid, row locking/state checks ensure only one path succeeds: payment first converts reserved to deducted and expiry becomes a no-op; expiry first cancels/releases and later payment confirmation for that cancelled order is rejected.
- The job is safe to run repeatedly and concurrently; conditional updates and unique ledger keys prevent duplicate releases.
- Vendors can configure longer reservation windows (globally or per method) and can extend a pending order's expiry before acceptance while it is not paid. Once accepted, reservation expiry is cleared/protected; cancellation is the explicit way to release it.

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
- `is_storefront_public(vendor_id uuid) boolean` — vendor active and storefront `published`.
- `is_public_product(product_id uuid) boolean` — product published/public under a publicly visible storefront.
- `is_public_variant(variant_id uuid) boolean` — active, non-deleted variation under a public product.
- `owns_order(vendor_id uuid, order_id uuid) boolean` — secure ownership check where needed.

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
| `customers` | None | Select/insert/update own vendor | Soft delete; no cross-tenant access |
| `orders` | None | Select own vendor only | No direct insert/update/delete; order RPC only; order-access token validated by Worker, not a public table read |
| `order_items` | None | Select own vendor only | Functions write |
| `order_status_history` | None | Select own vendor only | Functions write |
| `vendor_payment_methods` | **None** on the base table; safe `storefront_payment_methods_public` view only | Select own vendor; **no direct writes** (RPC only) | Public view exposes explicit customer-facing columns only; `internal_config` and flags never public; DB check limits `allow_unpaid_fulfillment` to COD |
| `order_payments` | **None** | Select own vendor only | No direct writes; payment functions only |
| `order_payment_events` | **None** | Select own vendor only | Insert-only via functions |
| `invoices` | **None** (hashed-token RPC only) | Select own vendor only | No direct writes; function manages tokens |
| `receipts` | **None** (hashed-token RPC only) | Select own vendor only | No direct writes |
| `paystack_customers` | None | Select own vendor billing mapping | Service writes only |
| `subscription_plans` | Select active plans | Select active plans | Service writes only |
| `vendor_subscriptions` | None | Select own vendor subscriptions | Service/webhook writes only |
| `subscription_payments` | None | Select own vendor billing history | Service/webhook writes only |
| `webhook_events` | **None** | **None** | Service role/internal functions only; RLS enabled with no public policies |

### 6.3 Public Storefront Safety

- Public queries never access `inventory_items`, `inventory_movements`, orders, customers, payments, or billing tables.
- Public storefront product responses expose product/variation display data, pricing, and availability as booleans. They never expose exact on-hand quantity, reserved quantity, or low-stock threshold.
- `get_storefront_variant_availability(variant_id)` is a restricted `SECURITY DEFINER` function (fixed `search_path`, `STABLE`, explicit public predicates) that validates active vendor, published storefront, public product, active non-deleted variation, and computes only `in_stock` and `purchasable` booleans from private inventory. It returns no row for non-public variants. Execute is granted only to `anon` and `authenticated`; the underlying inventory tables remain inaccessible to both.
- Hidden/archived products, draft products, unpublished storefronts, and suspended vendors are excluded by RLS, view/function predicates, and server validation.
- A dedicated `storefront_payment_methods_public` view exposes only active customer-facing columns (`id`, `vendor_id`, `method_type`, `label`, `instructions`, `public_config`, `position`) for active vendors with published storefronts. It is owned by a privileged definer role with `security_barrier = true`; direct `anon` access to `vendor_payment_methods` is revoked. It never exposes `internal_config`, `allow_unpaid_fulfillment`, `requires_confirmation`, `reservation_hold_minutes`, or future gateway credentials.
- Public availability and payment-method views/functions do not accept tenant or quantity filters from clients and are subject to edge rate limiting.

### 6.4 Protected Writes and Column Rules

- Authenticated clients never directly write orders, order items, order payments, payment events, `vendor_payment_methods`, invoice/receipt token fields, inventory quantities, inventory movements, subscription records, or webhook events.
- `vendor_payment_methods` inserts/updates/deactivations go through vendor-authorized RPCs; direct write privileges and write policies are omitted. The database checks `allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery'` on vendor methods, orders, and order payments, so direct or RPC attempts cannot enable unpaid fulfillment for bank transfer, custom instructions, or gateways.
- Order and current-attempt payment-method snapshots are written only by checkout/manual-order creation and the restricted `replace_order_payment_attempt` function. Replacement is rejected once the order is accepted, paid, or cancelled; a deferred constraint check/trigger rejects a current attempt whose snapshot differs from the order snapshot.
- Vendor ownership, vendor status, and billing fields are not directly updatable. RPCs whitelist allowed fields and verify roles.
- `vendor_id` on tenant rows is immutable after creation; triggers reject attempts to change tenant ownership.
- `change_storefront_slug` validates format and reserved slugs, locks the storefront row, inserts the previous slug into `reserved_slugs` permanently, updates the slug, and writes audit metadata.
- Client-supplied `vendor_id` is never trusted as authorization. The server/functions derive or verify vendor membership from auth context and resource IDs.
- Product option/gallery/variation writes are validated through triggers/functions to preserve variation combination uniqueness and tenant consistency.

### 6.5 Public Token Security

- Invoice/receipt tokens are generated with at least 256 bits of cryptographic randomness, base64url encoded.
- Only the SHA-256 hex hash is stored. Raw tokens are returned once at creation/rotation and never logged.
- Order-access tokens for customer payment-proof submission use the same high-entropy/hash-only pattern (`orders.order_access_token_hash`, expiry, revocation, rotation fields). The raw token is never stored, logged, or embedded in database error messages.
- The Cloudflare Worker hashes the presented order token, resolves the order, and validates expiry/revocation plus rate limits before calling the service-role-only `submit_order_payment_details` function. That function rechecks the hash, tenant/order/current-attempt relationship, and state. There is no `anon` or `authenticated` execute grant for that function.
- Tokens should be sent in URLs with `Referrer-Policy: no-referrer` and `Cache-Control: no-store` on public document responses.
- Public lookup functions return only the limited invoice/receipt snapshot, not internal notes, vendor private data, token hashes, or other tenant records.
- Rate limiting can be applied at the Worker/edge layer for public token endpoints, including order payment-proof submission.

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
| Safe public storefront functions (`get_storefront_variant_availability`, `is_slug_available`, public invoice/receipt token lookups) | `anon`, `authenticated` |
| Vendor-authenticated RPCs (order acceptance/fulfillment, manual confirmation, payment-method management, invoice/receipt token rotation, etc.) | `authenticated` (function must still verify `auth.uid()` membership/permission) and `service_role` for server calls |
| Storefront `create_order`, `expire_order_reservations`, webhook helpers, internal finalization/application functions, and internal inventory helpers | `service_role` only or callable only by another privileged definer function; never `anon`/`authenticated` |
| `submit_order_payment_details` | `service_role` only; Worker validates the hashed order-access token before calling |
| `storefront_payment_methods_public` | `SELECT` granted to `anon`/`authenticated`; base table `vendor_payment_methods` has no `anon` grant |

### 7.1 Auth and Onboarding

- `handle_new_user()` — auth trigger inserts `profiles`.
- `create_vendor_account(...)` — creates `vendors`, `vendor_profiles`, `vendor_settings`, `storefronts` draft, and related defaults atomically; caller becomes `owner_user_id`.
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

- `create_order(...)` (service-role-only storefront server path) — validates published storefront/product/variation rules, computes totals server-side, creates/matches customer, inserts order (`pending`/`unpaid`) with the authoritative payment-method snapshot + item snapshots + current pending payment attempt (`is_current = true`, matching snapshot) + invoice draft/issued record, generates and hashes the order-access token, reserves tracked stock, and returns order/payment initialization data plus the raw order token once.
- `create_manual_order(...)` — vendor-authorized WhatsApp/manual order creation; validates products belong to vendor, computes totals, creates snapshots, inserts `pending`/`unpaid` order, creates a matching current payment attempt, and reserves tracked stock.
- `create_manual_order_with_payment(...)` — atomic vendor-authorized wrapper for cash/transfer already collected on a WhatsApp/manual order: creates the order + matching snapshots, reserves stock, creates and confirms the current payment, deducts stock once, generates the receipt, and moves the order to `confirmed` in one transaction. Any failure rolls back all effects. Records actor, database-derived method, reference, and note; cash confirmation is vendor attestation.
- `confirm_order(order_id, ...)` — vendor-authorized acceptance function. Requires `fulfillment_status = 'pending'`; locks the order and current payment attempt and verifies the current attempt's snapshot matches the authoritative `orders` snapshot. Allowed when `payment_status = 'paid'` OR the order snapshot has `allow_unpaid_fulfillment = true` (which DB checks permit only for COD). Sets `confirmed`, `confirmed_at = now()`, clears `reservation_expires_at`, freezes the payment snapshot/current attempt against replacement, logs fulfillment history, and **does not change `payment_status`**. Rejects unpaid bank-transfer/custom-instruction/gateway orders unless overridden.
- `confirm_order_with_unpaid_override(order_id, reason)` — restricted vendor-authorized acceptance path for pending orders that are not paid and whose method normally requires payment first (for example bank transfer). Preconditions: `fulfillment_status = 'pending'`, `payment_status <> 'paid'`, no confirmed payment, elevated permission (owner/admin or explicit `orders:fulfill_unpaid` permission), and a non-empty reason. In one transaction it locks the order/current attempt, sets `fulfillment_status = 'confirmed'`, `confirmed_at = now()`, clears `reservation_expires_at` to protect the reservation, freezes payment snapshots, leaves `payment_status`/`paid_at` unchanged, and records actor, method snapshot, prior payment status, override flag, and reason in fulfillment history metadata. Calling it for an already-confirmed or cancelled order is rejected as invalid-state rather than silently duplicated.
- `confirm_order_payment(order_id, order_payment_id, reference, note)` — vendor-authorized manual confirmation wrapper. There is **no caller-supplied `method_type` parameter**: the method is derived from the locked current attempt, which must be `is_current = true`, belong to the order/vendor, have status `pending` or `awaiting_confirmation`, and match the authoritative order snapshot. Manual confirmation is permitted only for offline methods (`bank_transfer`, `cash_on_delivery`, `custom_instructions`), never `online_gateway`. Enforces permission; records actor, method snapshot, reference/note, and source `vendor_manual`; calls shared finalization. Allowed while the order is in any non-cancelled fulfillment stage, including delivered/completed COD, but rejects orders whose reservation has expired/released stock. COD confirmation is recorded as vendor attestation of cash receipt.
- `finalize_order_payment(order_payment_id, confirmation_source, actor_user_id, provider_reference, notes)` — internal shared operation for manual and future gateway confirmations. Locks in the global order (`orders` → current `order_payments` → inventory by `variant_id` → invoice → receipt); verifies the attempt is current, matches the order snapshot, and belongs to the order/vendor; verifies amount; treats confirmation of the same already-confirmed current attempt as an idempotent no-op; rejects a different attempt once a confirmed payment exists; rejects cancelled/expired/released orders so late payment cannot reacquire stock; updates payment status and `paid_at`, clears reservation expiry, logs payment events/history, transitions tracked items from `reserved` to `deducted` exactly once, updates invoice, and creates receipt idempotently. It never changes `fulfillment_status` and freezes payment snapshots.
- `mark_order_payment_submitted(...)` / `reject_order_payment_submission(...)` — server/vendor functions for the current attempt only. Submission moves the attempt `pending -> awaiting_confirmation` and order `payment_status` `unpaid -> pending_confirmation`; rejection moves the attempt `awaiting_confirmation -> failed` and resets the order `payment_status` from `pending_confirmation` to `unpaid`, preserving fulfillment status and allowing a new attempt while the order is still pending and not paid.
- `apply_gateway_order_payment_event(...)` — future internal service-role seam for verified online gateway events; performs provider validation server-side and invokes shared finalization under the webhook ledger claim/fence. Not enabled in initial scope.
- `start_order_processing(order_id, ...)`, `ship_order(...)`, `deliver_order(...)`, `complete_order(...)` — authorized fulfillment transitions with allowed-transition checks and history logging. They do not require `payment_status = 'paid'`, so accepted COD orders can progress while unpaid.
- `cancel_order(order_id, reason)` — vendor-authorized/user-initiated cancellation only from `pending`, `confirmed`, or `processing` (before dispatch). Locks in global order; releases `reserved` stock before payment or restores `deducted` stock after payment but before dispatch, exactly once each; cancels pending/awaiting attempts (the current attempt becomes terminal `cancelled`); resets order `payment_status` from `pending_confirmation` to `unpaid` when no payment was confirmed; leaves confirmed payments intact for future refund handling; freezes payment snapshots; logs fulfillment/payment history.
- `extend_order_reservation(order_id, new_expiry)` — vendor-authorized extension for a pending order that is not paid before acceptance, with audit.
- `expire_order_reservations(now)` — system-only batch operation. Only targets orders with `fulfillment_status = 'pending'`, `payment_status <> 'paid'`, and expired `reservation_expires_at`. Locks in global order; releases reserved stock, cancels pending/awaiting attempts (current attempt terminal `cancelled`), explicitly resets `pending_confirmation -> unpaid`, cancels the order with `reservation_expired`, and logs history. Late payment confirmation after this release is rejected. Must never release accepted/confirmed/processing COD orders.
- `internal_reserve_inventory(...)`, `internal_release_reservation(...)`, `internal_deduct_inventory(...)`, `internal_restore_inventory(...)` — private helpers used inside order functions; not directly callable by clients. Implement conditional state checks, lock inventory by ascending `variant_id`, and use idempotent ledger keys.

### 7.5 Customer Order Payment Methods

- `submit_order_payment_details(order_id, order_payment_id, token_hash, customer_reference, proof_key)` — **service-role-only** function; no `anon` or `authenticated` execute grant. The Cloudflare Worker receives the raw order-access token, hashes it, resolves the order, rate-limits the request, and passes the token hash plus order/payment IDs. The function locks the order/current attempt and rechecks that the hash matches `orders.order_access_token_hash`, the token is not revoked or expired, the attempt is current and belongs to the order/vendor, the attempt is `pending`, the method requires customer proof (initially `bank_transfer` or `custom_instructions`; COD and `online_gateway` do not use this path), and the order is unpaid/not cancelled. It transitions the attempt `pending -> awaiting_confirmation`, order `payment_status` `unpaid -> pending_confirmation` (leaving fulfillment unchanged), records the reference/proof key, and writes an audit event. It never marks payment confirmed.
- `replace_order_payment_attempt(order_id, new_payment_method_id, ...)` — vendor-authorized (or service-role server path) replacement function. Preconditions: order `fulfillment_status = 'pending'`, `payment_status IN ('unpaid', 'pending_confirmation')`, no confirmed payment, new method active and owned by the vendor. Locks order then current attempt, marks current attempt `is_current = false` and `cancelled` with audit event, inserts new current `pending` attempt, atomically updates the authoritative order snapshot (including `allow_unpaid_fulfillment`, which DB checks allow true only for COD), resets order `payment_status` to `unpaid` when needed, and logs events. Rejects after acceptance/payment/cancellation.
- `reject_order_payment_submission(order_id, order_payment_id, ...)` — vendor-authorized transition of the current `awaiting_confirmation` attempt to `failed` and order `payment_status` back to `unpaid`; allows a new attempt/current replacement while preserving fulfillment state and all audit history.
- Vendor payment-method management: `upsert_vendor_payment_method(...)` and `set_vendor_payment_method_active(...)` are vendor-authorized RPCs; direct table writes are not granted. They validate method type, `public_config` schema, non-secret `internal_config`, tenant ownership, and policy constraints. `allow_unpaid_fulfillment` may be true only for `cash_on_delivery`; the database check enforces this even if an RPC is misconfigured.
- `rotate_order_access_token(order_id)` / `revoke_order_access_token(order_id)` — vendor-authorized token management; stores only a new SHA-256 hash or revocation timestamp and returns the raw token once on rotation.
- `get_storefront_payment_methods_public(vendor_id)` or the `storefront_payment_methods_public` view — public read path only; base table `vendor_payment_methods` is not readable by `anon`.

### 7.6 Invoices and Receipts

- `ensure_order_invoice(order_id)` — creates invoice snapshot/number/hash token once; returns raw token only at creation/rotation.
- `rotate_invoice_token(invoice_id)` / `revoke_invoice_token(invoice_id)` — vendor-authorized token management; stores only new hash and timestamp.
- `get_public_invoice_by_token(raw_token)` — hashes token, returns limited public invoice snapshot when issued, unrevoked, and unexpired.
- `create_receipt_for_confirmed_payment(order_payment_id)` — internal idempotent receipt creation; unique constraint on `order_payment_id` and unique partial confirmed payment per order prevent duplicates. Receipt creation happens when payment is confirmed, regardless of fulfillment status.
- `rotate_receipt_token` / `revoke_receipt_token` / `get_public_receipt_by_token(raw_token)` — same secure pattern as invoices.
- `void_order`/invoice status functions update internal state with audit.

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
- `orders`:
  - unique `(vendor_id, id)` and unique `(vendor_id, order_number)`.
  - partial unique `(vendor_id, idempotency_key)` where idempotency_key is not null.
  - partial unique `(order_access_token_hash)` where `order_access_token_hash` is not null for Worker token lookup.
  - `(vendor_id, selected_payment_method_id)` where selected_payment_method_id is not null.
  - `(vendor_id, fulfillment_status, created_at DESC)`.
  - `(vendor_id, payment_status, created_at DESC)`.
  - `(vendor_id, fulfillment_status, payment_status)` for COD/unpaid fulfillment dashboards.
  - `(vendor_id, customer_id)`.
  - `(vendor_id, created_at DESC)`.
  - partial index `(reservation_expires_at)` where `fulfillment_status = 'pending'` and `reservation_expires_at IS NOT NULL` for the expiry job. The expiry query additionally filters `payment_status <> 'paid'` and never scans accepted/confirmed orders.
- `order_items`:
  - unique `(order_id, variant_id)`, unique `(vendor_id, id)`, unique `(vendor_id, order_id, id)`, and unique `(vendor_id, id, variant_id)`.
  - `(vendor_id, order_id)`, `(vendor_id, product_id)`, `(vendor_id, variant_id)`.
- `order_status_history`: `(order_id, created_at DESC)`, `(vendor_id, created_at DESC)`.

### 8.5 Customer Order Payments

- `vendor_payment_methods`: unique `(vendor_id, id)`; `(vendor_id, is_active, position)`; index on method type if reporting needed. The public view filters by active method and public storefront.
- `order_payments`:
  - unique `(vendor_id, id)` and unique `(vendor_id, order_id, id)` for payment-event/receipt composite references.
  - `(vendor_id, order_id)`.
  - `(vendor_id, status)`.
  - unique partial `(provider, provider_reference)` where provider_reference is not null.
  - partial unique `(order_id) WHERE is_current` enforces exactly one current attempt per order.
  - partial unique `(order_id) WHERE status = 'confirmed'` enforces at most one confirmed full payment per order and blocks duplicate payment confirmation.
  - `(order_id, created_at DESC)`.
  - partial index for pending/awaiting confirmations `(vendor_id, status)` where status in pending/awaiting_confirmation for vendor dashboards.
- `order_payment_events`: `(order_payment_id, created_at DESC)`, `(order_id, created_at DESC)`, `(vendor_id, created_at DESC)`.

### 8.6 Invoices and Receipts

- `invoices`: unique `(vendor_id, invoice_number)`, unique `(vendor_id, order_id)`, unique `access_token_hash`, `(vendor_id, status)`, `(vendor_id, created_at DESC)`.
- `receipts`: unique `(vendor_id, receipt_number)`, unique `(order_payment_id)`, unique `access_token_hash`, `(vendor_id, order_id, created_at DESC)`.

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
- Accepting an order is a separate authorization from confirming payment. Unpaid acceptance is allowed automatically only when the authoritative `orders` payment-method snapshot has `allow_unpaid_fulfillment = true` (enforced as COD-only by DB checks) and the current attempt matches it; all other unpaid acceptance requires the restricted, audited `confirm_order_with_unpaid_override` permission.

### 9.2 Payment and Webhook Security

- Customer order payment methods never store provider secrets in database tables. `public_config` is intentionally customer-facing; `internal_config` is non-secret and never publicly exposed. Future gateway credentials belong in encrypted server-side secret storage accessible only to Cloudflare Workers.
- `vendor_payment_methods` writes are RPC-only; public storefront reads use the explicit safe-column `storefront_payment_methods_public` view. DB checks require `allow_unpaid_fulfillment = false OR method_type = 'cash_on_delivery'` on vendor methods, orders, and payment attempts, preventing RLS/RPC bypass from enabling unpaid fulfilment for bank transfer or gateways.
- Subscription Paystack credentials/secrets live in Cloudflare Worker secrets/environment, never client code or public database columns.
- Paystack subscription webhooks require raw-body HMAC signature verification before inserting/processing events.
- Webhook replay protection combines signature verification, unique `(provider, scope, dedupe_key)`, atomic lease claims with `claim_token` fencing, status checks, bounded retry/stale-lease recovery, and idempotent state transitions. Business effects and `processed` marking share one fenced transaction; failures are recorded in a separate fenced transaction.
- Subscription payment amounts/plans are validated against local `subscription_plans` and `vendor_subscriptions`, not accepted solely from webhook payloads.
- Customer order payments accept no card data; future gateway integration must use provider-hosted/tokenized flows and server-side verification.
- Manual payment confirmations require vendor authorization, state guards, and immutable audit events. The method type is derived from the locked current attempt, not from caller input; only offline methods may be manually confirmed. Vendors cannot confirm payments for another tenant's orders.
- COD cash confirmation and other offline manual confirmations are authorized vendor attestations with actor, timestamp, method snapshot, and note/reference; the system cannot independently verify physical cash or off-band bank settlement.
- Payment confirmation never grants or changes fulfillment state. An order can be paid while still `pending` (awaiting vendor acceptance), and an accepted COD order can progress through fulfillment while `unpaid`.
- COD acceptance is based on the authoritative `orders` snapshot and current attempt snapshot stored at creation/replacement time, not on later mutable payment-method settings. Snapshots are frozen after acceptance, payment, or cancellation.
- Payment-attempt replacement/method switching is allowed only while the order is `pending`, not paid, and has no confirmed payment; superseded attempts are cancelled and retained with `is_current = false`.
- The first confirmed current payment for an order is final under the partial unique constraints; duplicate confirmation of the same current attempt is an idempotent no-op, and a different second confirmed payment is rejected. Late confirmation after reservation expiry/release is rejected.
- `confirm_order_with_unpaid_override` requires `fulfillment_status = 'pending'`, `payment_status <> 'paid'`, elevated permission, and a recorded reason; it changes only fulfillment state, sets `confirmed_at`, clears expiry, and does not change payment state.
- `submit_order_payment_details` is service-role-only. The Worker validates the hashed order-access token, expiry/revocation, and rate limits; there is no anonymous or authenticated execute grant. Raw order tokens are never stored or logged.

### 9.3 Pricing and Inventory Integrity

- Server-side checkout derives prices, sale prices, delivery fees, totals, and stock from database rows.
- Locks and conditional updates prevent negative stock and overselling under concurrent checkouts.
- Idempotency keys and ledger constraints make reservations, deductions, releases, restores, and payment confirmations safe under retries.
- The expiry job only releases stock for orders that are still `pending` and not paid (`payment_status <> 'paid'`) with an expired reservation; accepted/confirmed orders (including not-paid COD) have their expiry cleared and are protected from automatic release. Any submitted `pending_confirmation` without payment resets to `unpaid` on expiry.
- Cancellation before payment releases `reserved` quantities (including accepted/processing unpaid COD before dispatch) and restores `deducted` quantities after payment but before dispatch; each transition is guarded by `inventory_state` so stock cannot be released and restored twice.
- Completing a COD order while `unpaid` marks the order completed without deducting stock or creating a receipt; the later cash confirmation performs the single `reserved -> deducted` transition and receipt creation.
- Payment confirmation after a reservation has expired/released stock is rejected; the vendor must create a new order or handle the refund outside the system. Confirmation of a non-current attempt is also rejected.
- Inventory quantities, reserved quantities, and thresholds are not public. Public availability is exposed only through the restricted boolean-returning `get_storefront_variant_availability(variant_id)` function.
- Digital/untracked items bypass stock reservation without allowing negative or bogus quantities.

### 9.4 Content and File Uploads

- R2 uploads are validated server-side for allowed MIME types, file size, and image dimensions. Only keys and metadata are stored in the database.
- Product descriptions, storefront text, policies, and payment instructions are sanitized/escaped at render time; do not trust raw HTML.
- File uploads must not overwrite another tenant's object keys; object key paths include tenant/resource identifiers and authorization is checked before issuing upload/delete operations.
- Alt text and notes have reasonable length checks.

### 9.5 Public Token and Privacy Controls

- Public invoice/receipt access uses high-entropy tokens stored only as SHA-256 hashes, with optional expiry/revocation and limited returned fields.
- Order-access tokens for payment-proof links use the same SHA-256-hash-only storage, expiry/revocation/rotation, no-referrer/no-store headers, and Worker-side validation before the service-role-only submission function.
- Public payment-method reads use explicit safe columns from `storefront_payment_methods_public`; `internal_config` and unpaid-fulfilment controls are never exposed.
- Rate-limit public token endpoints and avoid logging raw tokens in URLs or application logs.
- Customer data is tenant-scoped; vendors cannot query another vendor's customers or orders.
- Soft-deleted customers may be anonymized while preserving order snapshots for financial history.
- No Supabase `service_role` key or private API secret is exposed in browser code.

### 9.6 Database Function Hardening

- Revoke default execute on internal functions from `PUBLIC`, `anon`, and `authenticated`; grant only intended RPCs to the correct roles per the Section 7 grant matrix. `submit_order_payment_details`, storefront checkout, internal finalization, expiry, and webhook helpers are not executable by `anon`/`authenticated`.
- Fix `search_path` and qualify objects inside `SECURITY DEFINER` functions. Public availability and payment-method access must use explicit predicates/column lists and never expose private inventory quantities or `internal_config`.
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

1. `customers`, `orders` (including `fulfillment_status`, `payment_status`, `confirmed_at`, `reservation_expires_at`, authoritative payment-method snapshot fields, and order-access-token hash/expiry/revocation/rotation fields), `order_items`, `order_status_history` (`status_kind` fulfillment/payment).
2. Order number/idempotency/price/stock functions, access-token generation/rotation/revocation, and composite tenant/same-order constraints.
3. Storefront checkout function + manual/WhatsApp order functions, creating orders as `pending`/`unpaid` with reserved stock, immutable method snapshots, and one `is_current` pending payment attempt.
4. Separate payment and fulfilment transitions: `confirm_order`, `confirm_order_with_unpaid_override`, `start_order_processing`, `ship_order`, `deliver_order`, `complete_order`; acceptance validates current-attempt/snapshot match and freezes snapshots.
5. Reservation expiry, extension, and cancellation functions with the pending/not-paid (`payment_status <> 'paid'`) guard, `pending_confirmation -> unpaid` reset, and inventory-state-based release/restore.
6. Snapshot completeness, snapshot immutability, composite-FK/same-tenant, and token-isolation tests.

### Phase 5: Customer Order Payments and Offline Confirmation

1. `vendor_payment_methods` (with `public_config`/`internal_config`, RPC-only writes, safe public view, and COD-only `allow_unpaid_fulfillment`), `order_payments` (including `is_current`, immutable method/`allow_unpaid_fulfillment` snapshot, one current attempt per order, and unique confirmed payment per order), `order_payment_events`.
2. Manual payment confirmation (`confirm_order_payment`, deriving method from the locked current attempt) + shared `finalize_order_payment` + audit logging; finalization deducts reserved stock and creates a receipt without changing `fulfillment_status`, and rejects late confirmation after release/expiry.
3. Bank transfer (gate before acceptance; explicit audited unpaid override), COD (accept and fulfil while unpaid; confirm cash later with vendor attestation), custom instructions, and immediate-paid manual-order atomic wrapper (`create_manual_order_with_payment`).
4. Payment-attempt replacement (`replace_order_payment_attempt`) only while pending, unpaid, and no confirmed payment exists; supersede attempts and freeze snapshots afterward.
5. Service-role-only order payment submission via token-hash validation in the Worker; no anonymous/authenticated execute grant.
6. Payment idempotency, duplicate-confirmation rejection, delayed-payment, expired-reservation, replacement, snapshot-mismatch, and COD-attestation edge-case tests.
7. Future `online_gateway` seam documentation/tests without enabling provider credentials.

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
2. Test RLS across two tenants and multiple staff roles, including direct-RLS bypass attempts on `allow_unpaid_fulfillment`, composite cross-tenant FK attempts, COD acceptance, and unpaid-override permission.
3. Test concurrent checkout, expiry, acceptance/override, manual confirmation, attempt replacement, duplicate webhook delivery, and COD delayed payment; assert the documented global lock order.
4. Execute all lifecycle test scenarios in Section 11, including direct-RLS/cross-tenant, attempt/snapshot, and webhook concurrency scenarios.
5. Review function grants/`search_path`/audit immutability, including service-role-only `submit_order_payment_details` and safe public function/view outputs.
6. Verify `.env`/secrets are server-only and no credentials are committed.
7. `npm run build` after later application integration; update `PROGRESS.md` after milestone completion.
8. Do not commit or push without explicit permission.

---

## 11. Lifecycle Test Scenarios and Acceptance Criteria

These scenarios must pass before the order/inventory/payment backend is considered complete. All test timestamps and stock assertions should use a frozen test clock and concurrent-safe database tests.

### Scenario 1: Bank transfer awaited before acceptance
1. Create storefront bank-transfer order for tracked product. Assert order `pending`/`unpaid`, stock `reserved`, reservation expiry set, invoice issued, no receipt.
2. Attempt `confirm_order` while unpaid. Assert rejection and no state change.
3. Submit payment proof/details. Assert payment attempt awaiting confirmation and order `pending_confirmation`; fulfillment remains `pending` and stock remains `reserved`.
4. Vendor confirms payment. Assert `payment_status = 'paid'`, `paid_at` set, stock `reserved -> deducted` once, one ledger deduction, invoice paid, one receipt, and `fulfillment_status` remains `pending`; expiry cleared.
5. Vendor calls `confirm_order`. Assert `confirmed`, `confirmed_at` set, payment unchanged, history contains separate payment and fulfillment entries.
6. Attempt duplicate confirmation of the same payment and a second confirmed payment for the order. Assert idempotent no-op for the same attempt and rejection for a distinct second confirmed payment; stock and receipt counts unchanged.

### Scenario 2: Bank transfer accepted before payment via audited override
1. Create bank-transfer order. Attempt `confirm_order` unpaid; assert rejection.
2. Call `confirm_order_with_unpaid_override` with permission and reason. Assert `confirmed`, `confirmed_at` set, `payment_status` still `unpaid`, override metadata/reason recorded, reservation expiry cleared.
3. Advance order to `processing` and attempt expiry job after original expiry timestamp. Assert stock remains `reserved` and order not cancelled.
4. Confirm payment. Assert stock `reserved -> deducted` once, one receipt, `payment_status = 'paid'`, and fulfillment remains `processing`.
5. Call the override path without elevated permission or without a reason. Assert rejection.

### Scenario 3: COD fulfilled while unpaid, cash confirmed after completion
1. Create COD order for tracked product. Assert `pending`/`unpaid`, stock `reserved`, payment snapshot `allow_unpaid_fulfillment = true`.
2. Vendor calls `confirm_order` without override. Assert `confirmed`, `confirmed_at` set, expiry cleared, `payment_status` still `unpaid`, no receipt, stock still `reserved`.
3. Run expiry job past original expiry. Assert order and reservation untouched.
4. Advance through `processing -> shipped -> delivered -> completed`. Assert every fulfillment transition succeeds while payment stays `unpaid`; stock remains `reserved`; no receipt exists.
5. Confirm cash payment. Assert `payment_status = 'paid'`, `paid_at` set, stock `reserved -> deducted` once, one receipt, invoice paid, and `fulfillment_status` remains `completed`.
6. Attempt duplicate confirmation. Assert no second deduction/receipt. Verify `completed` COD order cannot be cancelled through pre-dispatch cancellation; future return/refund workflow handles reversal.

### Scenario 4: COD accepted, then cancelled before delivery while still unpaid
1. Create COD order and accept via normal `confirm_order`; advance to `processing`. Keep payment `unpaid`.
2. Cancel order. Assert fulfilment `cancelled`, stock `reserved -> released` once (not restored, since never deducted), pending payment attempts cancelled, no receipt, payment remains `unpaid`.
3. Attempt payment confirmation and expiry after cancellation. Assert confirmation is rejected/no-op and expiry job ignores it; stock unchanged.

### Scenario 5: COD accepted, prepaid, then cancelled before dispatch
1. Create and accept COD order; advance to `processing`. Confirm cash payment early. Assert stock `reserved -> deducted`, one receipt, fulfillment remains `processing`.
2. Cancel before dispatch. Assert fulfillment `cancelled`, stock `deducted -> restored` once, ledger has deduction then restore, confirmed payment record remains intact for future refund handling, and payment status is not silently rewritten to refunded.
3. Attempt duplicate cancel or expiry. Assert no second restore.

### Scenario 6: Unpaid reservation expiry
1. Create an unpaid bank-transfer order, submit customer proof so the order is `pending_confirmation`/`pending`, and set the reservation expiring in the past. Run expiry job. Assert fulfillment `cancelled` with reason `reservation_expired`, stock `reserved -> released` once, current payment attempt cancelled, `payment_status` explicitly reset `pending_confirmation -> unpaid`, history/events logged.
2. Create a second unpaid order and advance time before expiry; run job. Assert no changes.
3. Create a third unpaid order and pay it before expiry, but do not accept it. Run job past expiry. Assert order remains `pending`/`paid`, stock remains `deducted`, no release, no cancellation.
4. Run the expiry job twice for the same expired order. Assert the second run is an idempotent no-op.
5. Attempt to confirm the cancelled order's payment attempt after expiry. Assert late confirmation is rejected and stock remains released; vendor must create a new order or handle a refund outside the system.

### Scenario 7: Paid order awaiting acceptance is never expired
1. Create bank-transfer order, confirm payment while `pending`. Assert `paid`, stock deducted, one receipt, fulfillment `pending`.
2. Run expiry past reservation timestamp. Assert order remains `pending`/`paid`; no stock change; no cancellation.
3. Confirm order. Assert transition to `confirmed` with payment unchanged.

### Scenario 8: Manual/WhatsApp atomic paid order
1. Call `create_manual_order_with_payment` with valid tracked item, method, reference, and actor. Assert order `confirmed`/`paid`, stock initially reserved then deducted in the same transaction, one confirmed payment, one receipt, `confirmed_at` and `paid_at` set, expiry cleared, and fulfillment/payment history entries complete.
2. Force a failure after partial steps (for example receipt generation) inside test harness. Assert full transaction rollback: no order, no payment, no reserve/deduct ledger rows, no receipt.
3. Repeat with digital/untracked item. Assert no inventory rows/ledger stock movements, order still confirmed/paid with receipt.

### Scenario 9: Payment confirmed on an early-stage pending order does not advance fulfillment
1. Create online/future-gateway-like test order via allowed method; use server test seam to invoke `finalize_order_payment` while order is `pending` (or simulated payment before acceptance for bank transfer).
2. Assert order remains `pending`, `payment_status = 'paid'`, stock deducted, receipt created once, expiry cleared.
3. Attempt `ship_order` directly from `pending`; assert transition rejection until fulfillment status is advanced through allowed path.

### Scenario 10: Payment confirmation race and expiry race
1. Concurrently confirm the same payment attempt from two sessions. Assert exactly one deduction, one receipt, one paid event; both calls return idempotent success or one is a safe no-op.
2. Concurrently confirm two different payment attempts for one order. Assert only one becomes confirmed; second is rejected by unique partial index/transaction guard; stock deducted once.
3. Concurrently run expiry job and accept COD order before deadline. Assert one consistent outcome: either order is accepted (`confirmed`, reservation protected, stock reserved) or expired/cancelled before acceptance (`released`), never both; no `released` and `deducted`/`reserved` corruption.
4. Concurrently confirm payment and cancel the same unpaid/expired-eligible order. Assert serializable outcome with one terminal stock transition and no double release/restore/deduct.

### Scenario 11: Fulfillment transition guards independent of payment
1. For a paid `pending` order, assert direct `ship_order` is rejected; `confirm_order` then `start_order_processing` then `ship_order` succeeds, with payment unchanged after each.
2. For a `confirmed` order, assert `deliver_order` before `ship_order` is rejected; allowed transitions follow the defined state machine.
3. For an unpaid accepted COD order, assert all fulfillment transitions through completion succeed without requiring payment and without creating receipts.

### Scenario 12: Tenant and permission isolation
1. With two tenants, assert vendor A cannot read/confirm/cancel/override tenant B's orders, payment methods, invoices, receipts, or inventory through RPC or direct table access.
2. Assert staff without order/acceptance/payment permission cannot invoke confirmation, override, cancellation, or fulfillment functions.
3. Assert customers/storefront callers cannot directly insert confirmed payments, alter totals/payment/fulfillment statuses, or read private inventory values.

### Scenario 13: Invoice/receipt timing
1. Bank transfer order: invoice created at order creation; no receipt until payment confirmation; receipt generated exactly once even if payment confirmed after delivery.
2. COD order delivered and completed while unpaid: no receipt before cash confirmation; receipt generated once on confirmation.
3. Paid order cancelled before dispatch: invoice and receipt remain immutable historical documents; refund/reversal is deferred and must not mutate receipt totals.

### Scenario 14: Direct RLS, parent-key, and cross-tenant bypass resistance
1. As each untrusted/authenticated caller, attempt direct insert/update of `vendor_payment_methods.allow_unpaid_fulfillment = true` for bank transfer/custom instructions; assert rejection by privilege/RLS and the database check even through RPC or misconfiguration.
2. Attempt to mutate `orders` payment-method snapshot/`allow_unpaid_fulfillment`, totals, `paid_at`, or fulfillment status directly; assert RLS/immutability rejects or ignores the write.
3. Attempt to insert `order_payments` with a mismatched snapshot, a non-current/cross-order attempt, or `method_type` inconsistent with the order; assert composite FK/check rejection.
4. Attempt cross-tenant parent references (for example category/product/variant/payment-method from tenant B on tenant A rows); assert composite unique/FK constraints reject every case.
5. Read the public payment-method view as `anon`; assert only safe active customer-facing columns are returned, with no `internal_config` or unpaid-fulfilment controls, and that direct base-table reads are denied.

### Scenario 15: Payment attempt replacement and snapshot freeze
1. Create a pending/unpaid bank-transfer order with one current attempt. Call `replace_order_payment_attempt` with an active COD method. Assert the old attempt is `is_current = false`/`cancelled`, a new COD attempt is current and `pending`, the authoritative order snapshot is updated atomically, `payment_status` remains/reset to `unpaid`, and events are logged.
2. Accept the COD order via `confirm_order`. Assert `confirmed_at` set, expiry cleared, snapshot/current attempt frozen, and subsequent replacement is rejected even if payment is still `unpaid`.
3. On separate orders, confirm payment or cancel, then attempt replacement; assert both rejections. Attempt to replace a current attempt while `payment_status = 'paid'` or after acceptance; assert rejection.
4. Concurrently replace the same order's attempt from two sessions; assert the order lock plus partial unique `(order_id) WHERE is_current` leaves exactly one current attempt, one consistent snapshot, and no orphaned current rows.

### Scenario 16: Webhook lease, fencing, and concurrent delivery
1. Deliver the same verified subscription webhook concurrently twice. Assert the unique dedupe key allows one insert; one claim obtains the lease/`claim_token`, while the other sees an active lease and safely retries/no-ops without duplicating business effects.
2. Simulate a stale processor attempting to mark processed/failed after another processor reclaimed the event. Assert updates are fenced by `claim_token` and the stale write is rejected/no-op.
3. Simulate a crash before the processing transaction commits. Assert business effects and `processed` status roll back together; after lease recovery, retry completes idempotently with exactly one payment/renewal effect.
4. Concurrently process a subscription payment event and a renewal/past-due event for the same subscription. Assert serialization under the billing lock order and consistent subscription period/payment state.
5. Exhaust `max_attempts`; assert the event becomes `failed` with audit metadata, remains non-terminal-replayable per policy, and does not alter local subscription state outside its transaction.

---

## 12. Deferred / Future Extensions

These are intentionally not implemented in this milestone but are supported by the architecture:

- Online payment gateway integrations for customer orders (provider-agnostic `order_payments`, `scope = 'order_payment'` webhooks, shared `finalize_order_payment`).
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
- Every tenant-owned table is RLS-protected and tenant-consistent.
- Order fulfillment and payment statuses are independent: payment confirmation never changes fulfillment status, and fulfillment transitions through completion never change payment status.
- COD orders can be accepted and fulfilled through completion while unpaid when the authoritative order snapshot has `allow_unpaid_fulfillment = true` (DB-enforced COD-only) and the current attempt matches it; their reservations are protected from expiry and deducted exactly once when cash is confirmed.
- Unpaid orders whose method does not allow unpaid fulfillment cannot be accepted without the restricted, audited unpaid-fulfillment override; the override requires `fulfillment_status = 'pending'`, `payment_status <> 'paid'`, elevated permission, a recorded reason, and changes only fulfillment state.
- The order payment-method snapshot is authoritative; the single `order_payments` row with `is_current = true` must match it. Replacement/switching is allowed only while the order is `pending`, not paid, and has no confirmed payment; snapshots freeze after acceptance, payment, or cancellation.
- Bank transfer, custom instructions, and future gateway orders must be paid before acceptance unless the audited override is used.
- At most one confirmed full payment exists per order; duplicate confirmation of the same current attempt is an idempotent no-op and a second distinct confirmed payment or non-current attempt is rejected. Late confirmation after reservation release/expiry is rejected.
- Reservation expiry applies only to orders that are still `pending`, not paid (`payment_status <> 'paid'`), and past `reservation_expires_at`; accepted or paid orders are never auto-released. Expiry/cancellation resets any unconfirmed `pending_confirmation` to `unpaid` and cancels the current pending/awaiting attempt.
- Cancellation before payment releases a `reserved` reservation, including accepted/processing unpaid COD before dispatch; cancellation after payment but before dispatch restores `deducted` stock; neither operation can run twice.
- Stock reservations, deductions, releases, restores, and payment confirmations are transactional and idempotent; concurrent operations follow the documented global lock order (orders → current order payment → inventory by `variant_id` → invoice → receipt; webhook ledger first; billing chain separate).
- Manual/WhatsApp immediate-paid orders atomically create, reserve, deduct, confirm payment, and create one receipt; order acceptance is never blocked because COD payment is unpaid.
- Order-access, invoice, and receipt tokens are unguessable and stored only as SHA-256 hashes, with rotation/revocation; `submit_order_payment_details` is service-role-only and never granted to `anon`/`authenticated`.
- Customer order payments and platform subscription payments are separate tables and workflows.
- Vendors can operate through WhatsApp and offline payments without publishing a storefront or using online gateways.
- Public storefront access exposes only safe payment-method columns and boolean availability through restricted functions/views; no private inventory quantities, thresholds, or `internal_config` are public.
- Paystack subscription webhooks are signature-verified, deduplicated, replay-protected with atomic lease claims and `claim_token` fencing, stale-lease recoverable, and validated against local records.
