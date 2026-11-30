# Move hosting from the Raspberry Pi to a Cloudflare Worker

Date: 2026-11-30
Status: implemented on branch feat/cloudflare-worker; cutover pending

## Goal

Serve the app from a Cloudflare Worker with static assets at
`https://mlb-contract-calculator.owine.net`, deployed by Cloudflare Workers
Builds on every push to `main`, and retire the Docker image, the Pi container,
and the release machinery that only existed to publish that image.

## Today

- A Vite build produces `dist/`: `index.html` plus three content-hashed files
  under `dist/assets/` (two JS chunks, one CSS file). The app has no client-side
  router and never reads `location`; it is one page.
- `Dockerfile` builds `dist/` on `node:26-alpine` and serves it with
  `serve -s dist --config ../serve.json` on port 3000. `serve.json` adds five
  response headers: `Content-Security-Policy`, `X-Content-Type-Options`,
  `X-Frame-Options`, `Referrer-Policy`, `Permissions-Policy`.
- A Raspberry Pi runs that image. A Cloudflare Tunnel publishes it at
  `mlb-contract-calculator.owine.net` (zone `owine.net` is on Cloudflare DNS).
  The tunnel's public-hostname route owns a proxied CNAME for that hostname.
- `publish.yml` builds and pushes the multi-arch image to GHCR when a
  release-drafter draft is published. `ci.yml` has a `docker-build` job that
  builds the image and smoke-tests it on every PR.
- Draft PR #313 explored replacing `serve` with nginx inside the image. It is
  superseded by this design.

## Decisions

| Question | Decision |
| --- | --- |
| Hostname | Custom Domain `mlb-contract-calculator.owine.net`, plus `mlb-contract-calculator.owine.workers.dev` (noindex; changed from "no workers.dev URL" at the owner's request, 2026-11-30) |
| Deploys | Workers Builds: `main` → `cf deploy`; every other branch → `cf workers versions create` (preview) |
| Docker / GHCR / Pi | Retired. Existing GHCR tags stay published but are no longer updated |
| Releases | release-drafter and versioned GitHub Releases dropped; `main` is what is deployed |
| Worker shape | Assets-only Worker: no Worker script |
| PR #313 | Closed as superseded |

### Why an assets-only Worker

Everything `serve` does for this app maps onto built-in static-asset features,
so there is no code to write or maintain:

| `serve` behaviour | Worker equivalent |
| --- | --- |
| Five security headers from `serve.json` | `public/_headers` (Vite copies `public/` into the build output) |
| `-s`: unknown paths return `index.html`, 200 | `assets.notFoundHandling: "single-page-application"` |
| `/index.html` → `/` | default `htmlHandling: "auto-trailing-slash"` |
| gzip/brotli, ETag | Cloudflare edge, built in |

With no Worker script, requests never invoke Worker code, so they are not
billed as Worker requests.

In SPA mode an assets-only Worker returns `index.html` with 200 for **every**
path that matches no file, including a missing `/assets/*.js`. That is exactly
what `serve -s` does today, so behaviour is unchanged. (The
`Sec-Fetch-Mode: navigate` distinction Cloudflare documents only applies when
a Worker script exists.)

Alternatives considered and rejected:

- **Assets plus a Worker script** (the `havethejetsmadetheplayoffsyet` shape).
  Only useful for dynamic behaviour (an API, host redirects, computed headers).
  This app has none.
- **Cloudflare Pages.** Cloudflare directs new static sites to Workers static
  assets, and the other owine sites have already moved off Pages.

## Design

### Files added

**`cloudflare.config.ts`**, read by the `cf` CLI. It follows the shape of
`owine/resume` and `owine/havethejetsmadetheplayoffsyet`:

- `worker.name: "mlb-contract-calculator"`. This must match the Worker name
  Workers Builds is connected to.
- No `entrypoint`.
- `compatibilityDate`: the date of the oldest installed `workerd` build
  (`pnpm why workerd`, version `1.YYYYMMDD.x`); on 2026-11-30 a single
  workerd, 1.20261123.1, was installed.
- `workersDev: true`: production is also at `mlb-contract-calculator.owine.workers.dev`
  (the account's workers.dev subdomain is `owine`). The `_headers` noindex rule
  covers it, so the Custom Domain stays the only indexable copy.
- `previewUrls: true`, so each PR gets a preview URL.
- `observability: { enabled: true }`.
- `assets: { notFoundHandling: "single-page-application" }`. `htmlHandling` is
  left at its default.
- `domains: ["mlb-contract-calculator.owine.net"]`, a Custom Domain. Cloudflare
  creates the DNS record and the certificate.
- `env`: no bindings. With no Worker script there is nothing to bind `ASSETS`
  to. The implementation must check whether `cf` requires or rejects
  `ASSETS: bindings.assets()` for an assets-only Worker, and record the result
  in a comment in this file. (Settled by the spike: `cf deploy --dry-run`
  reports "No bindings found" and succeeds, so no binding.) The comment should
  also note that `cf deploy`
  treats `env` as the complete binding list and deletes any secret not declared
  there, as `owine/resume` documents.

**`vite.config.ts`:** add the Cloudflare Vite plugin, `cloudflare()` from
`@cloudflare/vite-plugin`, after the existing `tailwindcss()` and `react()`
plugins.

- This is how `cf` builds a Vite project. `cf build` and `cf deploy` detect
  Vite, run `vite build` (the framework command, not the `build` script in
  `package.json`), and read the plugin's Build Output in
  `.cloudflare/output/v1/`. Without the plugin, `cf deploy --dry-run` fails with
  "No Build Output found … Check that your Vite config includes cloudflare()".
  There is therefore **no `wrangler.config.ts` and no `wrangler` dependency**.
  Those belong to the Wrangler build path that `owine/resume` uses because it
  isn't a Vite project. `cf init .` generates exactly this setup for a Vite app.
- Verified in the 2026-11-30 spike:
  - The build writes the static assets to
    `.cloudflare/output/v1/workers/default/assets/` (`index.html`, `_headers`,
    `assets/*`) instead of `dist/`.
  - `pnpm test` (Vitest loads `vite.config.ts`) still passes, 229/229.
  - `pnpm run preview` serves the build in the Workers runtime, with
    `_headers` and SPA handling. That makes it the local verification step.
  - `pnpm run dev` serves the SPA fallback but not `_headers`. That's fine for
    development.

**`public/_headers`:**

```text
/*
  Content-Security-Policy: <the exact value from serve.json>
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=()

https://:version.:subdomain.workers.dev/*
  X-Robots-Tag: noindex
```

- The CSP is copied character for character from `serve.json`. The app still
  loads Google Fonts, so the `fonts.googleapis.com` / `fonts.gstatic.com`
  sources stay.
- **No long-lived cache rule for `/assets/*`.** It was considered and rejected
  after a spike on 2026-11-30, run under `wrangler dev` 4.168.0 (the Workers
  asset runtime). `_headers` rules match on the *request* path, so a missing
  `/assets/does-not-exist.js`, which SPA mode answers with `index.html`, came
  back as `text/html` with `Cache-Control: public, max-age=31536000, immutable`.
  During a deploy's version skew, a browser could then cache HTML under a valid
  chunk URL, such as the lazily loaded `CbtBarChart` chunk, for a year.
  Cloudflare's default `public, max-age=0, must-revalidate` with an ETag stays.
  This keeps behaviour unchanged from today: serve sent no `Cache-Control`.
- The `workers.dev` rule keeps preview URLs and the production workers.dev URL
  (`mlb-contract-calculator.owine.workers.dev`) out of search indexes. The
  Custom Domain does not match it. Check the
  pattern against the preview URL format Workers Builds actually produces, and
  correct it if it differs.

**`package.json`:**

- Add `cf` (`1.0.0-rc.6`) and `@cloudflare/vite-plugin` (`2.0.0-rc.5`) as
  exact-pinned devDependencies, choosing versions published at least 3 days
  ago. The plugin's `rc.5` came out the day before `cf` `rc.6`, so they are the
  likeliest tested pair. `rc.6` and `rc.7` were younger than 3 days on
  2026-11-30. That matches the soak the shared Renovate
  preset applies. Do **not** add `minimumReleaseAge` to `pnpm-workspace.yaml`;
  its comment explains why.
- Add the script `"deploy": "cf deploy"`, a manual fallback to Workers Builds.
  The existing `dev`, `build` and `preview` scripts stay. With the plugin they
  run through the Workers runtime, and `cf dev` would only delegate to them.

**`.gitignore`:** add `.cloudflare/` (build output and generated types), plus
`.wrangler` and `.dev.vars*`, the entries `cf init` adds.

**`pnpm-workspace.yaml`:**

- Today it has `allowBuilds: {}`, and pnpm 11's default `strictDepBuilds: true`
  fails an install that hits an unlisted install script. `cf` and the Vite
  plugin bring in `sharp` and `workerd`, which have install scripts. `esbuild`
  is not in the tree: Vite 8 doesn't use it.
- Deny both explicitly, as `owine/resume` does:
  `allowBuilds: { sharp: false, workerd: false }`. Their native binaries
  arrive as prebuilt optional dependencies, so the scripts only verify or
  download.
- Rewrite the allowlist comment to say what is denied and why.
- Verify that `pnpm install --frozen-lockfile` and `pnpm run build` work with
  the scripts denied, and that `cf deploy` does too. The 2026-11-30 spike
  installed, built and passed `cf deploy --dry-run` cleanly with both denied. If anything fails, allow
  only the script that is actually needed and say why in the comment.

### Files removed

- `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `serve.json`
- `.rsyncignore`: left over from the Pi's rsync-based deploy (commit 5fddbf6).
  Nothing references it.
- `.github/workflows/publish.yml`
- `.github/workflows/release-drafter.yml` and `.github/release-drafter.yml`
- the `docker-build` job in `.github/workflows/ci.yml`. The `audit` and `test`
  jobs stay. The Workers Builds preview check becomes the "does it build" signal.

### Files changed

- **`renovate.json`:** drop `github>owine/renovate-config:docker`, since no
  Dockerfile is left. `:node` and `:automerge` remain, and they cover
  `cf` and `@cloudflare/vite-plugin` as npm dependencies.
- **`README.md`:** replace the Docker Deployment section with a Deployment
  section covering the Worker, the hostname, previews, and `pnpm run deploy`
  for a manual deploy. State that `ghcr.io/owine/mlb-contract-calculator` is
  frozen at its last release.
- **`CLAUDE.md`:**
  - Replace the Deployment paragraph.
  - Replace the Commit Conventions section's release-drafter material:
    conventional commits stay, versioning and release notes go. This includes
    the "GitHub Releases is the source of truth" paragraph. Its
    "(not the app, `vite.config.ts` or the Dockerfile)" aside goes too, but
    keep the fact that `package.json` `"version"` stays at `0.4.7` and nothing
    reads it.
  - Update the Renovate paragraph: it lists `:docker` and "the Dockerfile
    `npm install -g` custom manager", and neither applies after this change.
  - Remove the Docker command from Commands; add `pnpm run deploy` as a
    manual deploy.
  - Update the **Build** command line: the output is now
    `.cloudflare/output/v1/workers/default/assets/`, not `dist/`. Also add the
    `pnpm run preview` note: it serves the build in the Workers runtime.
  - Key Files: one line pointing to the Deployment section for
    `cloudflare.config.ts`, `public/_headers` and the plugin in
    `vite.config.ts`.
- **`CHANGELOG.md`:** unchanged. It is already frozen at v0.4.7.
- **`package.json` `"version"`:** unchanged at `0.4.7`, as today.

### Deploy pipeline

Workers Builds is configured through the Cloudflare API (`cf` or the
Cloudflare API MCP), not by hand in the dashboard. As of 2026-11-30:

- `cf` on the owner's machine and the Cloudflare API MCP are both
  authenticated to the account.
- The Cloudflare GitHub app can already read this repository: `config_autofill`
  for `owine/mlb-contract-calculator` returned its pnpm/Vite setup.

The setup mirrors `oliverwine-resume`'s two triggers exactly:

| Trigger | Branches | Build command | Deploy command |
| --- | --- | --- | --- |
| Deploy default branch | include `main` | (empty) | `pnpm exec cf deploy` |
| Deploy non-production branches | include `*`, exclude `main` | (empty) | `pnpm exec cf workers versions create` |

- Root directory `/`.
- The build command is empty, because `cf deploy` and `cf workers versions
  create` run `vite build` themselves.
- Build variable `CF_SEND_TELEMETRY=false`, which turns off `cf`'s telemetry.

A Workers Builds configuration attaches to an existing Worker. The Worker is
therefore created by the first production deploy (see Cutover), and the
triggers are created right after it.

This produces a `Workers Builds: mlb-contract-calculator` check on every PR,
the same as in `owine/resume`. Making it a required status check in the branch
ruleset is optional and left to the owner.

### Cutover

**How the hostname is served today** (read through the API on 2026-11-30):

- `mlb-contract-calculator.owine.net` has **no DNS record of its own**.
- It falls under the proxied wildcard `*.owine.net` CNAME to the `owine.net`
  tunnel, which is dashboard-managed (`remote_config: true`).
- That tunnel's wildcard ingress sends `*.owine.net` to `https://owine.net`, a
  reverse proxy in the owner's container stack that routes this hostname to the
  mlb container.

A Workers Custom Domain creates a DNS record for the exact hostname, and an
exact record takes precedence over the wildcard for that name. **No tunnel or
DNS edits are needed**, and the other `*.owine.net` services are untouched.

Order:

1. Merge the PR.
2. Run the first production deploy from `main` on the owner's machine with
   `pnpm run deploy`. This creates the Worker, uploads the assets and attaches
   the Custom Domain. From this moment the hostname is served by the Worker.
   - If the attach is refused because of the wildcard, stop and report.
     Fallback: give `mlb-contract-calculator.owine.net` a placeholder record,
     or attach the domain through the API, then deploy again.
3. Probe the live hostname with the checks below.
4. Create the Workers Builds configuration (see Deploy pipeline) and confirm a
   push to `main` deploys.
5. The owner removes the mlb service, and its reverse-proxy route, from the
   container stack.

There is no downtime window: the Pi keeps answering until step 2, and the
Worker answers after it.

**Rollback:** remove the Custom Domain from the Worker, with `cf` or in the
dashboard. The hostname then falls back to the wildcard and the tunnel. That
only works while the mlb service is still in the stack, so do step 5 only once
step 3 passes.

### Verification

These run locally before the PR, against the live hostname after cutover, and
against preview URLs on later PRs. This PR can't get a preview URL, because
Workers Builds can only be attached once the Worker exists. Locally,
`pnpm run build && pnpm run preview` serves the build in the Workers runtime.
Brotli and gzip only apply at the edge.

- `/` returns 200 with `<title>MLB Contract Calculator</title>`.
- All five security headers are present on `/`, on a deep path such as
  `/some/deep/route`, on a hashed asset, and on the `/index.html` redirect.
- `/some/deep/route` and `/assets/does-not-exist.js` both return 200 with the
  same body as `/` (SPA fallback, as with `serve -s` today).
- `/index.html` redirects to `/`. The spike saw a 307; serve sent a 301 chain.
  Either is fine.
- `/assets/<hashed>.js` returns 200, `Content-Type: text/javascript`.
- No response carries `Cache-Control: ... immutable`.
- A brotli or gzip request for the JS bundle returns compressed bytes that
  decode to the file.
- The preview URL and `mlb-contract-calculator.owine.workers.dev` carry
  `X-Robots-Tag: noindex`, and the Custom Domain does not.

- `pnpm run typecheck` passes. `tsconfig.json` has no `include`, so it now
  also checks `cloudflare.config.ts`, and the `cf/config` and
  `@cloudflare/vite-plugin` types must resolve (verified in the spike).
- `pnpm exec cf deploy --dry-run` completes, reads the assets directory and
  reports "No bindings found". This settles the `ASSETS`-binding question: none
  is needed.
  `pnpm run typecheck:engine` and `pnpm test` pass unchanged.

No test-suite change is needed: the engine and UI tests are untouched, and
hosting is configuration.

## Out of scope

- Deleting old GHCR image versions or the GHCR package.
- Required-status-check ruleset changes.
- Any app or UI change.
- Cloudflare Access on preview URLs.
