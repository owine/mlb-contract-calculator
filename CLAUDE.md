# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

- **Dev server:** `pnpm run dev` (serves on port 3000, binds 0.0.0.0)
- **Build:** `pnpm run build` (Vite production build; the Cloudflare plugin writes it to `.cloudflare/output/v1/workers/default/assets/`)
- **Preview build:** `pnpm run preview` (serves the build in the Workers runtime on port 4173, with `_headers` and the SPA fallback; check it with `scripts/check-deploy.sh http://localhost:4173`)
- **Tests:** `pnpm test` (Vitest, `vitest run`)
- **Coverage:** `pnpm test:coverage` (the CI test step). Covers `utils/` and fails below the thresholds in `vite.config.ts`, which has a separate floor for the engine (`utils/cbt/`).
- **Type-check:** `pnpm run typecheck` (whole project) and `pnpm run typecheck:engine` (strict, engine + presets); both run in CI
- **Workflow lint:** `.github/workflows/zizmor.yml` runs zizmor (GitHub Actions security lint) at medium severity and above, as a required check. It is a copy of the fleet's canonical file; see the zizmor section of the `owine/renovate-config` README for running it locally, and for fixing or ignoring a finding. Fix a finding a zizmor bump introduces in a PR to `main`, not on Renovate's branch.
- **Stale overrides:** `scripts/stale-overrides.sh` lists the `overrides` in `pnpm-workspace.yaml` that are safe to delete (nothing printed: all still needed). `.github/workflows/stale-overrides.yml` runs it weekly and opens an issue when there is one. Keep each override on one line.
- **Deploy:** `pnpm run deploy` (`cf deploy`; normally Workers Builds deploys every push to `main`)

There is no linter or code formatter. `.editorconfig` sets only editor whitespace rules (UTF-8, LF, 2-space indent, final newline, trimmed trailing whitespace) and the `.nvmrc` exception described under Deployment.

## Architecture

Single-page React + TypeScript app built with Vite. Calculates the MLB Competitive Balance Tax (CBT/luxury tax) charge of any contract — salaries, signing bonuses, options, opt-outs, deferred money — under Article XXIII of the CBA.

### Key Files

- `App.tsx` — State and layout only: holds the `ContractInput` and `Scenario`, validates, calls the engine, and lays out the components.
- `components/` — `ContractTerms`, `ScheduleEditor`, `DeferralEditor`, `PaymentsEditor`, `IssuesList` (inputs); `ScenarioPanel`, `ResultCards`, `FlagsCallout`, `CbtChart` (lazy-loads `CbtBarChart`, the only Recharts import, so Recharts gets its own chunk), `YearTable`, `FundingSchedule`, `FundingRules` (results); `PresetBar`, `fields.tsx` (shared inputs), `InfoTooltip`, `TagBadge`. Each `.tsx` exports only components, so React Fast Refresh can hot-swap it. Shared class strings live in `components/styles.ts`, and display labels (`KIND_LABELS`, `TAG_HELP`) in `components/labels.ts`.
- `utils/form.ts` — Pure helpers for editing a contract and keeping the scenario valid (`syncScenario`); tested in `utils/__tests__/form.test.ts`.
- `utils/format.ts` — Money formatting and parsing. `parseMoney` accepts k/m/b shorthand (`100k` → 100,000, `2.5m` → 2,500,000), rounded to the cent; every `MoneyInput` uses it and shows the expanded amount on blur. Compare two money totals with `moneyDifference`, not `-`: it returns exactly 0 for floating-point noise. Tested in `utils/__tests__/format.test.ts`.
- `utils/presets.ts` — `reconcile()`: a preset's reported CBT against the engine's, for the worst reported season; tested in `utils/__tests__/presets.test.ts`.
- `utils/cbt/` — CBT contract engine (pure functions). Implements every rule in `docs/superpowers/specs/2026-11-04-cbt-contract-engine-design.md`. `rules.ts` maps each rule id to its CBA citation and evidence tag. `calculate(input, scenario)` in `index.ts` is the entry point. Tests are in `utils/cbt/__tests__/` (worked examples W1–W18, presets, invariants). Strict type-check: `pnpm run typecheck:engine`.
- `data/presets.ts` — Real-contract presets with sources and reported CBT figures.
- `index.tsx` — React entry point, renders `<App />` into `#root`.
- `cloudflare.config.ts`, `public/_headers`, the `cloudflare()` plugin in `vite.config.ts`, `scripts/check-deploy.sh` — Cloudflare Worker hosting; see Deployment.

### Domain Concepts

- **CBT AAV**: (Base Salary + signing bonus + deferred-money cost over the Guaranteed Years) ÷ number of Guaranteed Years (E(2)). Options, opt-outs, the Valley Charge and earned bonuses then adjust individual seasons.
- **Deferred money** counts in the season the contract attributes it to — sequential, pro-rata, or (CBA default) equally over the Guaranteed Years — discounted at the Imputed Loan Interest Rate (October mid-term AFR before the first Contract Year).
- **Article XVI funding**: separate 5% present value the club must hold from the second July 1 after each season.
- The spec's rule ids (A1, V4, F4c, …) appear in `utils/cbt/rules.ts`, in charge line items, and in the UI.

### Styling

Tailwind CSS v4 is a real dependency, wired through the `@tailwindcss/vite` plugin (see `vite.config.ts`). `style.css` is a single `@import "tailwindcss";` line, imported by `index.tsx`. There is no `tailwind.config.*` or PostCSS config — v4 is zero-config. Uses Inter font from Google Fonts (linked in `index.html`). Path alias `@/*` maps to project root.

### Commit Conventions

This project uses **conventional commits** and squash-merges only, so the PR title becomes the commit subject. There are no versioned releases: every push to `main` deploys (see Deployment), and `main` is the deployed version. `CHANGELOG.md` is frozen at v0.4.7, and `package.json` `"version"` stays at `0.4.7`. The package is private and nothing reads the field, so leave it alone rather than treating it as the current version.

Renovate produces `deps:` commits for all dependency PRs. `renovate.json` only extends the shared `owine/renovate-config` presets (base + `:automerge` + `:node`); `semanticCommitType: "deps"`, scheduling and automerge all come from those presets rather than being defined locally. `cf` and `@cloudflare/vite-plugin` are ordinary npm devDependencies, tracked the same way.

### Deployment

An assets-only Cloudflare Worker (no Worker script) serves the Vite build at `mlb-contract-calculator.owine.net`. Design and rationale: `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`.

- `cloudflare.config.ts` (read by `cf` and the Vite plugin) sets:
  - the Worker name and `compatibilityDate`. Keep the date at the oldest installed `workerd` build's date (`pnpm why workerd`, `1.YYYYMMDD.x`).
  - `notFoundHandling: "single-page-application"`: unknown paths get `index.html` with a 200, as `serve -s` did.
  - the Custom Domain, `workersDev: true` (production is also at `mlb-contract-calculator.owine.workers.dev`) and `previewUrls: true`.
  - Keep this file at the repo root under exactly this name. `cf` treats its presence as "already configured". Without it, `cf deploy` (including in Workers Builds) runs automatic setup and rewrites `vite.config.ts` and `package.json` without asking.
- `vite.config.ts` includes `cloudflare()` from `@cloudflare/vite-plugin`, which is how `cf` builds a Vite project:
  - `cf deploy` runs `vite build` itself (not the `build` script) and uploads the plugin's Build Output from `.cloudflare/output/`. There is deliberately no `wrangler.jsonc` or `wrangler.config.ts`.
  - The plugin is skipped when `process.env.VITEST` is set: `pnpm test` runs pure functions and needs no Workers runtime. Don't "fix" that conditional, and don't write tests that depend on the Workers runtime.
- `public/_headers` (Vite copies `public/` into the build) sets:
  - the CSP, `nosniff`, frame denial, Referrer-Policy and Permissions-Policy on every response. If the app starts loading something from a new origin, add it to the CSP there.
  - `noindex` on everything under `*.workers.dev` (the production workers.dev URL and preview URLs), so the Custom Domain is the only indexable copy.
  - Don't add a long-lived `Cache-Control` for `/assets/*`: rules match the request path, so the SPA fallback for a missing asset would be cached as immutable HTML.
- `pnpm-workspace.yaml` denies the `sharp` and `workerd` install scripts that come with `cf` and the plugin; their prebuilt binaries don't need them.
- Workers Builds is configured in Cloudflare, not in this repo:
  - `main` runs `pnpm exec cf deploy`;
  - other branches run `pnpm exec cf workers versions create`;
  - the build command is empty;
  - build variable `CF_SEND_TELEMETRY=false`.
- Workers Builds reads the Node version from `.nvmrc`. Keep that file as the bare version with no final newline; `.editorconfig` enforces this for editors. With a newline, Workers Builds treats `26.14.0\n` as the version for a Node release it doesn't know yet, and fails at "Installing nodejs". Renovate replaces only the version text, so its bumps keep the format. Once Cloudflare trims the value, the newline can come back.
- `scripts/check-deploy.sh <url>` runs the spec's verification checks against a local preview, a preview URL or production.
- `cf deploy` treats the config's `env` as the complete binding list and deletes undeclared secrets. There are none; declare one in `cloudflare.config.ts` before adding it.
