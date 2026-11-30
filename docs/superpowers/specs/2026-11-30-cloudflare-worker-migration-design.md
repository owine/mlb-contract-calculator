# Move hosting from the Raspberry Pi to a Cloudflare Worker

Date: 2026-11-30
Status: approved design, not yet implemented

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
| Hostname | Custom Domain `mlb-contract-calculator.owine.net`; no `workers.dev` production URL |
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
| Five security headers from `serve.json` | `public/_headers` (Vite copies `public/` into `dist/`) |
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
- `compatibilityDate`: the newest date both bundled `workerd` builds support,
  following the rule documented in `owine/resume`.
- `workersDev: false`, so there is no second production copy on `workers.dev`.
- `previewUrls: true`, so each PR gets a preview URL.
- `observability: { enabled: true }`.
- `assets: { notFoundHandling: "single-page-application" }`. `htmlHandling` is
  left at its default.
- `domains: ["mlb-contract-calculator.owine.net"]`, a Custom Domain. Cloudflare
  creates the DNS record and the certificate.
- `env`: no bindings. With no Worker script there is nothing to bind `ASSETS`
  to. The implementation must check whether `cf` requires or rejects
  `ASSETS: bindings.assets()` for an assets-only Worker, and record the result
  in a comment in this file. The comment should also note that `cf deploy`
  treats `env` as the complete binding list and deletes any secret not declared
  there, as `owine/resume` documents.

**`wrangler.config.ts`.** `cf` builds through Wrangler, and these are build-tool
settings:

- `build.command: "pnpm run build"`
- `assetsDirectory: "./dist"`
- `sendMetrics: false`

**`public/_headers`:**

```text
/*
  Content-Security-Policy: <the exact value from serve.json>
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=()

/assets/*
  Cache-Control: public, max-age=31536000, immutable

https://:version.:subdomain.workers.dev/*
  X-Robots-Tag: noindex
```

- The CSP is copied character for character from `serve.json`. The app still
  loads Google Fonts, so the `fonts.googleapis.com` / `fonts.gstatic.com`
  sources stay.
- `/assets/*` files are content-hashed by Vite, so long-lived immutable caching
  is safe for real files. Cloudflare's default would be
  `public, max-age=0, must-revalidate`. This is the only intentional behaviour
  change.
- **Condition on the immutable rule.** In SPA mode a request for a *missing*
  `/assets/*` path returns `index.html`. If `_headers` matches on the request
  path, that HTML would also be marked immutable for a year. During a deploy's
  version skew, a browser could then cache HTML under a valid new chunk URL,
  for example the lazily loaded `CbtBarChart` chunk, and keep it for a year.
  The verification below checks this. If the fallback response carries the
  immutable header, remove the `/assets/*` rule and keep Cloudflare's default.
  SPA fallback parity matters more than the caching gain.
- The `workers.dev` rule keeps preview URLs out of search indexes. The
  production hostname is a Custom Domain and does not match it. The exact
  placeholder pattern must be checked against the preview URL format Workers
  Builds actually produces, and corrected if it differs.

**`package.json`:**

- Add `cf` and `wrangler` as exact-pinned devDependencies, choosing versions
  published at least 3 days ago. That matches the soak the shared Renovate
  preset applies. Do **not** add `minimumReleaseAge` to `pnpm-workspace.yaml`;
  its comment explains why.
- Add scripts `"preview:worker": "cf dev"` and `"deploy": "cf deploy"`.
  `pnpm run dev` stays the Vite dev server.

**`.gitignore`:** add `.wrangler/`.

**`pnpm-workspace.yaml`:**

- Today it has `allowBuilds: {}`, and pnpm 11's default `strictDepBuilds: true`
  fails an install that hits an unlisted install script. `wrangler` and `cf`
  bring in `esbuild`, `sharp` and `workerd`, which have install scripts.
- Deny all three explicitly, as `owine/resume` does:
  `allowBuilds: { esbuild: false, sharp: false, workerd: false }`. Their native
  binaries arrive as prebuilt optional dependencies, so the scripts only
  verify or download. resume runs `cf dev` and `cf deploy` this way.
- Rewrite the allowlist comment to say what is denied and why.
- Verify that `pnpm install --frozen-lockfile`, `pnpm run build` and `cf dev`
  all work with the scripts denied. If one doesn't, allow only the script that
  is actually needed and say why in the comment.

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
  `cf`/`wrangler` as npm dependencies.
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
  - Remove the Docker command from Commands; add `pnpm run preview:worker`.
  - Update the Key Files list.
- **`CHANGELOG.md`:** unchanged. It is already frozen at v0.4.7.
- **`package.json` `"version"`:** unchanged at `0.4.7`, as today.

### Deploy pipeline

Workers Builds is connected in the Cloudflare dashboard. This is a manual,
one-time step by the owner.

- Production branch `main`, deploy command `pnpm exec cf deploy`.
- Non-production branches, command `pnpm exec cf workers versions create`.
- The dashboard build command is empty, because `wrangler.config.ts` supplies
  `pnpm run build`.
- Build variable `CF_SEND_TELEMETRY=false`. `sendMetrics: false` in
  `wrangler.config.ts` only turns off Wrangler's telemetry, and `cf` has its own.
  This matches the repo's opt-out intent; the owner may skip it.

This produces a `Workers Builds: mlb-contract-calculator` check on every PR,
the same as in `owine/resume`. Making it a required status check in the branch
ruleset is optional and left to the owner.

### Cutover

Production starts serving from the Worker only once DNS moves. A Custom Domain
cannot be created while the tunnel's CNAME exists, so the order is:

1. Merge the PR. The first `main` build runs `cf deploy`.
   - Expected: the Custom Domain attach fails, or is left pending, because the
     tunnel's CNAME still holds the hostname.
   - Check what `cf deploy` actually does in that case. If it fails the whole
     deploy, the first production deploy is instead run manually (`pnpm run
     deploy`) after step 3.
2. Verify the deployed version on its preview or version URL with the probe
   checks below.
3. Remove the `mlb-contract-calculator.owine.net` public hostname from the
   Cloudflare Tunnel configuration. Delete its DNS record if it remains.
4. Re-run the deploy, by retrying the build or running `pnpm run deploy`, so
   `cf deploy` attaches the Custom Domain.
5. Probe the live hostname. Then stop and remove the container on the Pi, and
   remove the tunnel ingress rule if the tunnel is locally managed.

Expected downtime is the gap between steps 3 and 4: seconds to about a minute.

**Rollback:** re-add the tunnel public hostname. The Pi container stays
runnable until step 5 is confirmed.

### Verification

These run locally against `cf dev` before the PR, against a preview URL during
review, and against the live hostname after cutover:

- `/` returns 200 with `<title>MLB Contract Calculator</title>`.
- All five security headers are present on `/`, on a deep path such as
  `/some/deep/route`, and on a hashed asset.
- `/some/deep/route` returns 200 with the same body as `/`.
- `/index.html` redirects to `/`.
- `/assets/<hashed>.js` returns 200 with
  `Content-Type: application/javascript` (or `text/javascript`) and
  `Cache-Control: public, max-age=31536000, immutable`, unless the `/assets/*`
  rule was dropped because of the fallback check below.
- `/` does **not** carry the immutable `Cache-Control`.
- `/assets/does-not-exist.js` (SPA fallback) does **not** carry the immutable
  `Cache-Control`. If it does, apply the rule in the `public/_headers` section:
  drop the `/assets/*` rule. Local `cf dev` (miniflare) and the deployed asset
  service may match `_headers` differently on fallback responses, so the
  result on the **preview URL** decides.
- A brotli or gzip request for the JS bundle returns compressed bytes that
  decode to the file.

- `pnpm run typecheck` passes. `tsconfig.json` has no `include`, so it now
  also checks `cloudflare.config.ts` and `wrangler.config.ts`, and the
  `cf/config` and `wrangler/experimental-config` types must resolve.
  `pnpm run typecheck:engine` and `pnpm test` pass unchanged.

No test-suite change is needed: the engine and UI tests are untouched, and
hosting is configuration.

## Out of scope

- Deleting old GHCR image versions or the GHCR package.
- Required-status-check ruleset changes.
- Any app or UI change.
- Cloudflare Access on preview URLs.
