# Universal Agent Workflow

This workflow is provider- and model-independent. Follow it for every coding task and milestone. The goal is fast continuation from verified repository state, not repeated discovery or a provider-specific ceremony.

## 1. DISCOVER

Read, in this order:

1. `AGENTS.md`
2. `PROGRESS.md`
3. `docs/agent-workflow.md`
4. `docs/v1-master-execution-plan.md`
5. `docs/architecture-decisions.md`
6. `docs/database-architecture.md`

Then inspect only relevant technical documentation. `PROGRESS.md` identifies the active milestone and previous evidence; the master plan retains the full V1 scope. Do not scan unrelated files or reread unchanged history.

## 2. VERIFY

- Inspect `git status --short` before work. Identify the baseline changes and preserve them.
- Inspect the relevant application flow, database functions/tables/constraints/RLS/grants, migrations, tests, and current environment.
- Verify local migration history against migration files before selecting a migration number. Identify database targets explicitly and never infer remote authorization from local authorization.
- Check actual code and tests before treating a progress statement as complete. Reuse prior test evidence only when its inputs have not changed.
- Inspect existing data mappings with aggregate/read-only queries first. Stop before changes if ownership is ambiguous or relationships conflict; report the affected scope without guessing.
- Never read secret values or `.env` contents.

## 3. SELECT

Select the first incomplete milestone whose dependencies are satisfied, starting from `PROGRESS.md` and `docs/v1-master-execution-plan.md`, then validate it against the repository.

- Respect prerequisite order and the one-active-Storefront restriction.
- Do not start a later migration or feature just because it is convenient.
- Keep post-launch affiliate/referral work outside the V1 critical path.
- If the user explicitly selects a different milestone, follow that direction while preserving its dependencies and safety boundaries.

## 4. PLAN

Before editing, record a short plan in working notes or commentary with:

- Objective and user-visible outcome.
- In-scope behavior and explicit exclusions.
- Dependencies and existing decisions being preserved.
- Affected files and database objects.
- Existing-data mapping and preservation approach.
- Authorization, RLS, tenant-isolation, payment, and concurrency implications.
- Acceptance criteria and focused/regression tests.

Choose routine implementation details from repository patterns without asking the user. Do not create duplicate systems, columns, policies, RPCs, or test suites when existing ones can be extended safely.

## 5. EXECUTE

- Finish the coherent milestone across database, application/API, tests, and docs; do not stop after a migration or a partial UI.
- Preserve uncommitted and untracked work. Keep changes focused and review every affected function and query.
- For schema changes, create a forward migration only after inspecting the current schema and data. Never edit an applied migration. Review the complete SQL and regression test before applying.
- Apply migrations to the local development database only. Never reset the database. No business-data/Auth deletion, R2 object deletion, remote/production change, deploy, commit, or push without the approvals required by `AGENTS.md`.
- Keep server-side authorization authoritative. Do not weaken RLS or permissions to satisfy a test.
- Stop for approval only when a destructive/production action requires it, a security-sensitive choice needs user direction, or a genuinely ambiguous product decision prevents a safe implementation. Explain the concrete reason and continue independent safe work.

## 6. VERIFY

Run the checks appropriate to the changed behavior:

1. Focused application/unit/API tests.
2. Relevant migration and SQL regression suites, including permissions and cross-tenant failures.
3. Payment and webhook tests if payment behavior or data is touched.
4. Available TypeScript check; report when tooling is absent. Build success alone is not a separate TypeScript check.
5. Local database migration history, schema constraints, RLS, grants, and data-preservation checks.
6. Production build (`npm run build`).
7. `git diff --check`.

Record exact assertion/test counts, database target, build result, and unavailable or failed checks. Do not overstate coverage. A static lock-definition check is not a two-session concurrency stress test.

## 7. HANDOFF

Update `PROGRESS.md` with the verified current state and exact next action. Update `docs/v1-master-execution-plan.md` when statuses or dependencies change. Update `docs/architecture-decisions.md` only for a new approved decision, clearly distinguishing it from unresolved questions.

Every handoff states:

- Completed scope and acceptance evidence.
- Files changed.
- Migration created/applied status for local and remote environments.
- Database, RLS, and authorization effects.
- Data preservation findings.
- SQL/application/security/payment test counts, TypeScript result, build result, and diff-check result.
- Remaining blockers and outstanding working-tree changes.
- Exact next milestone, prerequisites, and first inspection/action.

Do not commit or push unless explicitly authorized. Leave the tree ready for a different agent to continue without conversation history.
