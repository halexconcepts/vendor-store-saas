# Zụta

Zụta is a multi-tenant WhatsApp commerce platform built for Nigerian vendors. It combines business management for products, inventory, orders, invoices, and receipts with simple, mobile-first online storefronts and WhatsApp-based ordering.

## Tech Stack

- Astro
- React
- TypeScript
- Tailwind CSS 4
- Cloudflare Workers
- Supabase PostgreSQL and Authentication
- Cloudflare R2
- Paystack
- Cloudflare Turnstile

## Requirements

- Node.js 22.23.4 or newer
- npm
- Supabase CLI (installed as a dev dependency; run it with `npx supabase`)

## Getting Started

1. Install dependencies:

```sh
npm install
```

2. Start the local Supabase stack if it is not already running:

```sh
npx supabase start
```

3. Get the local Supabase URL and public anon/publishable key:

```sh
npx supabase status
```

Copy the `API URL` (normally `http://127.0.0.1:54321`) and the public anon or publishable key into a local `.env` file. Use `.env.example` as the template:

```sh
cp .env.example .env
```

```env
PUBLIC_SUPABASE_URL=http://127.0.0.1:54321
PUBLIC_SUPABASE_ANON_KEY=your-local-anon-or-publishable-key
```

Never use or expose the `service_role` key in `PUBLIC_*` variables or frontend code.

4. Start the development server:

```sh
npm run dev
```

The development server runs at `http://localhost:3001`.

Local auth redirects are configured in `supabase/config.jsonc`. The site URL is `http://localhost:3001`, and the exact callback URLs are `http://localhost:3001/auth/callback` and `http://127.0.0.1:3001/auth/callback`. Use `http://localhost:3001` consistently during a session because auth cookies are scoped to the origin.

After changing `supabase/config.jsonc`, restart local Supabase:

```sh
npx supabase stop
npx supabase start
```

## Environment Variables

| Variable | Purpose |
| --- | --- |
| `PUBLIC_SUPABASE_URL` | Local Supabase API URL, normally `http://127.0.0.1:54321`. |
| `PUBLIC_SUPABASE_ANON_KEY` | Public anon or publishable key from `npx supabase status`. Never use the `service_role` key. |

`.env` is ignored by Git. Commit only `.env.example`.

## Scripts

| Command | Action |
| --- | --- |
| `npm run dev` | Start the local development server at `http://localhost:3001`. |
| `npm run build` | Build the production site to `./dist/`. |
| `npm run preview` | Preview the production build locally. |
| `npm run generate-types` | Generate Cloudflare Worker types. |
| `npm run astro -- --help` | Show the Astro CLI help. |

## Project Structure

```text
/
├── docs/                  # Architecture and project documentation
├── public/                # Static assets
├── src/
│   ├── components/ui/     # Reusable React UI components
│   ├── layouts/           # Astro layouts
│   ├── lib/supabase/      # Browser and server Supabase clients
│   ├── pages/             # Astro file-based routes
│   └── styles/            # Tailwind import, Manrope font, design tokens
├── supabase/              # Local Supabase configuration and migrations
├── .env.example           # Public environment variable template
├── astro.config.mjs       # Astro, React, Tailwind, and Cloudflare configuration
├── cloudflare.config.ts   # Cloudflare Workers configuration
└── package.json
```

## Documentation

- [Astro documentation](https://docs.astro.build)
- [Database architecture](docs/database-architecture.md)
