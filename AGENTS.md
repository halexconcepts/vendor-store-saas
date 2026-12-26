# Zụta — Universal Project Instructions

These instructions apply to every coding agent and contributor, including Codex, OpenCode, Claude Code, Cursor, Gemini CLI, and future tools. They do not require a particular provider, model, plugin, or agent-specific workflow.

## Authority and startup

- `AGENTS.md` is the universal process, security, and preservation authority.
- `PROGRESS.md` is the authority for verified current status, milestone order, blockers, and test evidence.
- `docs/v1-master-execution-plan.md` is the complete agreed V1 scope and milestone/acceptance plan. Never narrow or silently defer its requirements.
- `docs/architecture-decisions.md` records approved decisions separately from unresolved questions.
- `docs/database-architecture.md` is authoritative for the database design; migrations and live schema must also be inspected before changing them.
- Follow `docs/agent-workflow.md` for every implementation and handoff.
- At task start, read the six project documents above (this file, progress, workflow, master plan, decisions, and database architecture), inspect `git status --short`, then inspect only task-relevant code, migrations, tests, and environment state. Reuse verified evidence unless relevant inputs changed.

## Product identity, scope, and stack

Zụta (with the diacritic) is a multi-tenant commerce SaaS for Nigerian Vendors. It supports Vendor business management, mobile-first public Storefronts, and WhatsApp-based selling. Use ₦ by default. The V1 target is January 1, 2027.

The agreed V1 includes business management; multiple isolated Storefronts under a Vendor; public shopping and checkout; an AI Shopping Assistant; sales growth and marketing; marketing integrations; dashboard analytics; subscriptions and Paystack billing; a Super Admin control centre; and security, infrastructure, and launch work. The master plan enumerates every requirement and its verified status. Keep affiliate/referral features separate as post-launch work; they are not a V1 launch blocker.

Established stack: Astro routes, React UI, TypeScript, Tailwind CSS 4, Lucide React, Manrope, Cloudflare Workers, Supabase/PostgreSQL, Cloudflare R2, Paystack, and Cloudflare Turnstile. Cloudflare Workers AI is the initial preferred economical AI provider where practical; the provider must remain replaceable. Do not replace the stack or add a dependency without establishing a concrete need and recording it.

## Approved architecture invariants

- One login account owns one Vendor. A user may also be an active member of other Vendors.
- A Vendor can own multiple Storefronts, and one Vendor subscription covers those Storefronts. The current database and product workflow still restrict a Vendor to one active Storefront. Do not enable simultaneous active Storefronts until Storefront isolation for catalogue, inventory, Orders, checkout, and settings is implemented and verified.
- Vendor team membership is Vendor-wide; access to each Storefront is governed by Storefront assignments and existing permissions.
- Every product belongs to exactly one Storefront. Products and catalogue data are never implicitly shared between Storefronts.
- Inventory belongs to a Storefront and its Storefront-owned product variations. Orders belong to one Storefront. Customers remain Vendor-wide.
- Vendor WhatsApp is the default; a Storefront may override it.
- Paystack is for Vendors paying Zụta subscriptions only. Customer Orders use Vendor-configured customer payment methods such as Bank Transfer and COD.
- Keep archived Storefront, Order, invoice, receipt, payment, inventory-ledger, and audit relationships required for history. Never cascade-delete protected financial or historical records.
- Enforce tenant isolation with RLS, same-tenant composite foreign keys, server-side permission checks, and fixed-search-path secure RPCs. Client filtering is not authorization.
- Use text columns with `CHECK` constraints rather than PostgreSQL enums. Store public document tokens as cryptographic hashes only.

## Development rules

- Complete one coherent milestone end to end: inspect, plan, implement, test, document, and hand off.
- Make routine implementation decisions autonomously from the approved architecture and existing patterns. Avoid unnecessary questions and repeated investigations. Ask only when a destructive or production action needs approval, a genuinely ambiguous product decision blocks progress, or required access is unavailable.
- Inspect a working implementation before changing or replacing it. Prefer focused, minimal changes and existing dependencies/components.
- Preserve all modified, staged, untracked, and user-owned work. Never reset, clean, overwrite, or revert unrelated changes. Review diffs before editing shared files.
- Applied migrations are immutable. Use the next available forward migration after checking repository files and local migration history. Never edit, reorder, reapply, or delete applied migrations.
- Keep `PROGRESS.md`, the master plan, and architecture decisions accurate. Preserve useful history without allowing old handoffs to contradict current status.
- Do not commit, push, publish, or deploy without explicit authorization.

## Security and data preservation

- Keep RLS enabled on tenant-owned tables. Secure every RPC, including `SECURITY DEFINER` functions: derive the actor from trusted auth context, check Vendor/Storefront membership and permission, validate every ownership relationship, use a fixed `search_path`, and grant only required execution privileges.
- Validate prices, totals, inventory, payment, subscription, status, and ownership inputs on the server. Derive product prices and stock from trusted database rows.
- Keep stock reservation, deduction, release, restoration, and payment effects transactional and idempotent, with documented lock order.
- Preserve existing Vendors, Storefronts, products, inventory, Orders, customers, invoices, receipts, subscription and payment history, Auth users, and audit data.
- No database reset, Auth-user deletion, or business-data deletion. Destructive cleanup requires explicit approval and a reviewed preservation plan.
- No R2 object deletion without explicit approval and a verified safe cleanup design. Do not claim R2 cleanup is complete when it is not.
- No production or remote database/service changes without explicit approval. Identify the target before any database operation; local-only authorization never permits remote work.
- Never request, print, copy, or expose API keys, passwords, `.env` contents, session tokens, or other secrets. Do not invent credentials. Use variable names and redacted status only.
- Verify Paystack signatures and transactions server-side, with idempotency/replay protection. Never expose service-role or Paystack secrets in browser code.

## Testing and verification

- Run focused tests for changed behavior during implementation, then every relevant SQL regression suite, tenant-isolation/security tests, and payment tests before milestone completion. Do not skip these to save time.
- Inspect migration SQL and existing data mappings before applying. Verify RLS, grants, constraints, RPC authorization, and local migration history. Apply only to the authorized local database; never reset it.
- Run the available TypeScript check. If no type-check script/tool is available, state that exactly; a production build is not a standalone TypeScript check.
- Run `npm run build` and `git diff --check` at milestone completion. Report actual test/assertion counts and each unavailable or failed check honestly.
- Do not claim migration application, test, build, TypeScript, or security verification unless it was actually executed.

## Required milestone handoff

Every completed milestone updates `PROGRESS.md` and includes:

- Scope completed and evidence-based status.
- Files changed and important working-tree changes preserved.
- Migrations created, applied locally, and applied remotely (or explicitly not applied remotely).
- Database/schema/RLS/authorization changes and data-preservation result.
- Exact SQL, application, security, payment, TypeScript, and build results.
- Outstanding blockers and dependencies.
- Exact next milestone, its prerequisites, and the first concrete action.

Update `docs/v1-master-execution-plan.md` when a milestone status changes and `docs/architecture-decisions.md` when a new approved architectural decision is made.

## Universal-agent compatibility

No provider-specific file is required. If provider-specific instructions are added later, they must point to these universal instructions and the workflow, and must not duplicate or contradict them. No particular coding agent, model, tool, or plugin is necessary to continue this project.

## Existing local commands

- `npm run dev` — local Astro development server; use Astro background mode/status/logs/stop where available.
- `npm run build` — production build.
- `npm run preview` — local production preview.
- `npm run generate-types` — Cloudflare Worker types.
- Existing focused Node test scripts are listed in `package.json`; do not install packages merely to run a redundant check.
- Consult current official Astro documentation only when a task depends on version-specific framework behavior. Do not install packages without first establishing and explaining a concrete need.
