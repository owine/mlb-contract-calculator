# Cloudflare Worker Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve the app from an assets-only Cloudflare Worker at `https://mlb-contract-calculator.owine.net`, deployed by Workers Builds on every push to `main`. Remove the Docker image, the Pi deployment and the release machinery.

**Architecture:** The Cloudflare Vite plugin (`cloudflare()` in `vite.config.ts`) makes `vite build` emit Cloudflare's Build Output, which `cf deploy` uploads. There's no Worker script:
- `public/_headers` carries the five security headers that `serve.json` used to set.
- `notFoundHandling: "single-page-application"` in `cloudflare.config.ts` reproduces `serve -s`.

Workers Builds triggers are created through the Cloudflare API after the first deploy.

**Tech Stack:** Vite 8, pnpm 12, `cf` 1.0.0-rc.6, `@cloudflare/vite-plugin` 2.0.0-rc.5, Cloudflare Workers static assets, Workers Builds.

**Spec:** `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`. Read it first. It records the decisions and the 2026-11-30 spike results this plan relies on. One of them: for a Vite project, `cf` builds through the Vite plugin, so there's **no `wrangler.config.ts` and no Wrangler dependency**.

**Branch:** `feat/cloudflare-worker` (already exists; the spec commits are on it).

**Shell note for agents:** variables and background jobs don't survive between tool calls. Every step below is self-contained, and where a step starts a server, the same block also probes and stops it.

---

## File map

| Path | Action | Responsibility |
| --- | --- | --- |
| `package.json`, `pnpm-lock.yaml` | modify | add `cf` and `@cloudflare/vite-plugin`, plus a `deploy` script |
| `pnpm-workspace.yaml` | modify | deny the `sharp` and `workerd` install scripts |
| `vite.config.ts` | modify | add the `cloudflare()` plugin |
| `.gitignore` | modify | ignore `.cloudflare/`, `.wrangler`, `.dev.vars*` |
| `cloudflare.config.ts` | create | Worker name, SPA routing, domain, previews (read by `cf` and the plugin) |
| `public/_headers` | create | security headers; noindex on preview URLs |
| `scripts/check-deploy.sh` | create | the spec's verification checks against any base URL |
| `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `serve.json`, `.rsyncignore` | delete | Docker / Pi deployment |
| `.github/workflows/publish.yml`, `.github/workflows/release-drafter.yml`, `.github/release-drafter.yml` | delete | image publishing and release drafting |
| `.github/workflows/ci.yml` | modify | drop the `docker-build` job |
| `renovate.json` | modify | drop the `:docker` preset |
| `README.md`, `CLAUDE.md` | modify | document the Worker deployment; remove Docker and release text |

Cloud-side changes (Task 6) are made with `cf` and the Cloudflare API, after merge, and **only with the owner's go-ahead**.

---

### Task 1: Toolchain: `cf`, the Vite plugin, install-script policy

**Files:**
- Modify: `pnpm-workspace.yaml` (from `# Build-script allowlist.` to the end of the file)
- Modify: `package.json`, `pnpm-lock.yaml` (via pnpm), `vite.config.ts`, `.gitignore`

- [ ] **Step 1: Deny the two install scripts.** In `pnpm-workspace.yaml`, replace everything from `# Build-script allowlist.` to the end of the file with:

```yaml
# Build-script allowlist. pnpm 11+ defaults strictDepBuilds: true, so an
# install fails when a dependency has an install/build script that is not
# listed here (and with ignore-scripts=true in .npmrc, scripts are off unless
# re-enabled here). Each `true` entry runs arbitrary code at install time.
#
# sharp and workerd arrive with cf and @cloudflare/vite-plugin. Both ship their
# native binaries as prebuilt, platform-specific optionalDependencies, so their
# install scripts only verify or re-download what pnpm already extracted. They
# are denied explicitly (false), as in owine/resume: a clean
# `pnpm install --frozen-lockfile`, `pnpm run build`, `pnpm test`,
# `pnpm run preview` and `cf deploy --dry-run` all work with them off (verified
# 2026-11-30). esbuild is not in the tree (Vite 8 doesn't use it). Change an
# entry to true only if a command actually fails without it.
allowBuilds:
  sharp: false
  workerd: false
```

- [ ] **Step 2: Add the dependencies with exact versions.**

Run: `pnpm add -D --save-exact cf@1.0.0-rc.6 @cloudflare/vite-plugin@2.0.0-rc.5`

Expected: it ends with `Done in …`, there's no `ERR_PNPM_` line, and `package.json` `devDependencies` gains `"@cloudflare/vite-plugin": "2.0.0-rc.5"` and `"cf": "1.0.0-rc.6"`. Both are older than 3 days, and the plugin's `rc.5` preceded `cf` `rc.6` by a day. Do not add `minimumReleaseAge` anywhere.

- [ ] **Step 3: Add the deploy script.** In `package.json` `scripts`, add after `"preview": "vite preview",`:

```json
    "deploy": "cf deploy",
```

- [ ] **Step 4: Add the plugin to `vite.config.ts`.** The file becomes:

```ts
import path from 'path';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
// Builds the app as a Cloudflare Worker (static assets only): `vite build`
// writes Cloudflare's Build Output to .cloudflare/output/, which `cf deploy`
// uploads, and `vite preview` serves it in the Workers runtime. Worker settings
// live in cloudflare.config.ts.
import { cloudflare } from '@cloudflare/vite-plugin';

export default defineConfig(() => {
    return {
      server: {
        port: 3000,
        host: '0.0.0.0',
      },
      plugins: [tailwindcss(), react(), cloudflare()],
      resolve: {
        alias: {
          '@': path.resolve(import.meta.dirname, '.'),
        }
      }
    };
});
```

- [ ] **Step 5: Ignore local Cloudflare state.** Append to `.gitignore`:

```gitignore

# Cloudflare: build output and generated types (.cloudflare), local state
.cloudflare
.wrangler
.dev.vars*
```

- [ ] **Step 6: Verify.** `cloudflare.config.ts` doesn't exist until Task 2. The plugin tolerates that: in the 2026-11-30 spike, `pnpm test` (229/229) and even `pnpm run build` passed with `cloudflare()` loaded and no config file. This step checks the install and the existing gates.

```bash
rm -rf node_modules && pnpm install --frozen-lockfile \
  && pnpm audit --prod --audit-level=moderate \
  && pnpm run typecheck && pnpm run typecheck:engine && pnpm test
```
Expected:
- the install prints `Done`;
- the audit prints `No known vulnerabilities found`;
- the type-checks print nothing;
- the tests print `Tests  229 passed (229)`. The count may be higher if tests were added since; it must not drop.

- [ ] **Step 7: Commit**

```bash
git add package.json pnpm-lock.yaml pnpm-workspace.yaml vite.config.ts .gitignore
git commit -m "build: add cf and the Cloudflare Vite plugin"
```

---

### Task 2: Worker configuration, headers and the check script

**Files:**
- Create: `cloudflare.config.ts`
- Create: `public/_headers`
- Create: `scripts/check-deploy.sh` (executable)

- [ ] **Step 1: Create `cloudflare.config.ts`**

```ts
/**
 * Cloudflare Workers: an assets-only Worker serving this Vite app. Read by the
 * `cf` CLI (`cf deploy`, `cf workers versions create`) and by the Cloudflare
 * Vite plugin in vite.config.ts, which produces the build `cf` uploads. There
 * is deliberately no wrangler.jsonc or wrangler.config.ts: `cf` builds a Vite
 * project through the plugin, not through Wrangler.
 *   https://developers.cloudflare.com/cf/projects/cloudflare-config/
 *
 * Design and the reasoning behind each setting:
 * docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md
 */
import { defineConfig } from "cf/config";

export default defineConfig({
  worker: {
    // Must match the Worker that Workers Builds is attached to.
    name: "mlb-contract-calculator",

    // No entrypoint: there is no Worker script. Requests are answered by the
    // static-assets runtime alone, so they never invoke Worker code. For the
    // same reason there is no `env` block: `cf deploy --dry-run` reports
    // "No bindings found" and succeeds without an ASSETS binding (2026-11-30).
    // Note that `cf deploy` treats `env` as the Worker's complete binding list
    // and deletes any secret not declared there; the Worker has none.

    // Keep this at the newest date the bundled runtime supports: the date in
    // the OLDEST workerd build installed (`pnpm why workerd`, version
    // 1.YYYYMMDD.x). On 2026-11-30 that was workerd 1.20261123.1, the same
    // date `cf init` chose.
    compatibilityDate: "2026-11-23",

    // No *.workers.dev production URL: it would be a second public copy of the
    // site next to the Custom Domain.
    workersDev: false,
    // Preview URLs are a separate surface and stay on: each PR branch gets one
    // from Workers Builds. They live on *.workers.dev, where public/_headers
    // marks them noindex.
    previewUrls: true,

    observability: {
      enabled: true,
    },

    assets: {
      // `serve -s` parity: any path that matches no file gets /index.html with
      // a 200. With no Worker script this applies to every request, missing
      // /assets/* files included. It is also why public/_headers sets no
      // long-lived Cache-Control on /assets/*: header rules match the request
      // path, so the HTML fallback would inherit it.
      notFoundHandling: "single-page-application",
      // htmlHandling stays at its default (auto-trailing-slash), which
      // redirects /index.html to /.
    },

    // A Custom Domain: Cloudflare creates the DNS record and the certificate.
    // The exact-name record takes precedence over the zone's *.owine.net
    // wildcard (a CNAME to the owine.net tunnel), so the other wildcard
    // services are unaffected. Applied by `cf deploy`; `cf workers versions
    // create` (previews) leaves domains alone.
    domains: ["mlb-contract-calculator.owine.net"],
  },
});
```

- [ ] **Step 2: Create `public/_headers`.** The CSP value must be **exactly** the one in `serve.json`, so generate the file from it:

```bash
mkdir -p public
CSP=$(python3 -I -c 'import json;print(next(h["value"] for h in json.load(open("serve.json"))["headers"][0]["headers"] if h["key"]=="Content-Security-Policy"))')
cat > public/_headers <<EOF
# Response headers for every static-asset response (they replace the old
# server's config). The Worker has no script, so these rules are
# the only place headers are set. If the app starts loading something from a
# new origin, add it to the CSP.
#
# Deliberately no long-lived Cache-Control on /assets/*: rules match the
# request path, so a missing /assets/x.js (answered with index.html by the
# SPA fallback) would be cached as immutable HTML too. See the design spec.
/*
  Content-Security-Policy: $CSP
  X-Content-Type-Options: nosniff
  X-Frame-Options: DENY
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: camera=(), microphone=(), geolocation=()

# Preview and version URLs live on workers.dev: keep them out of search results.
https://:version.:subdomain.workers.dev/*
  X-Robots-Tag: noindex
EOF
grep -c "frame-ancestors 'none'" public/_headers
```

Expected: `1`. The `Content-Security-Policy:` line begins `default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com;`.

- [ ] **Step 3: Create `scripts/check-deploy.sh`** and make it executable (`chmod +x scripts/check-deploy.sh`):

```bash
#!/usr/bin/env bash
# Check a deployment of the app against the hosting spec's Verification list
# (docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md).
#
# Usage: scripts/check-deploy.sh BASE_URL [expect-noindex|expect-indexable]
#   local:      pnpm run build && pnpm run preview   ->  scripts/check-deploy.sh http://localhost:4173
#   preview:    scripts/check-deploy.sh https://<preview>.workers.dev expect-noindex
#   production: scripts/check-deploy.sh https://mlb-contract-calculator.owine.net expect-indexable
# Exits non-zero if any check fails. Compression is reported, not enforced:
# the local preview doesn't compress, the edge does.
B=${1:?usage: $0 BASE_URL [expect-noindex|expect-indexable]}; B=${B%/}
MODE=${2:-}; fail=0; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
ok(){ echo "ok   $1"; }; bad(){ echo "FAIL $1"; fail=1; }
get(){ curl -s -D "$t/h" -o "$t/b" "${@:2}" "$B$1"; tr -d '\r' < "$t/h" > "$t/hh"; }
hdr(){ grep -i "^$1:" "$t/hh" | head -1 | cut -d' ' -f2-; }
status(){ head -1 "$t/hh" | awk '{print $2}'; }

get /; cp "$t/b" "$t/index"
[ "$(status)" = 200 ] && grep -q '<title>MLB Contract Calculator</title>' "$t/index" \
  && ok "/ is 200 with the app title" || bad "/ is 200 with the app title"
asset=$(grep -o '/assets/index-[^"]*\.js' "$t/index" | head -1)
[ -n "$asset" ] || bad "no /assets/index-*.js referenced from index.html"

for p in / /some/deep/route "$asset"; do
  get "$p"
  for h in Content-Security-Policy X-Content-Type-Options X-Frame-Options Referrer-Policy Permissions-Policy; do
    [ -n "$(hdr "$h")" ] || bad "$h missing on $p"
  done
done
ok "security headers checked on /, /some/deep/route, $asset"

for p in /some/deep/route /assets/does-not-exist.js; do
  get "$p"
  [ "$(status)" = 200 ] && cmp -s "$t/b" "$t/index" && ok "$p serves index.html (200)" || bad "$p serves index.html (200)"
done

get /index.html; s=$(status)
case "$s" in
  301|302|307|308) [ "$(hdr location)" = / ] && ok "/index.html redirects to / ($s)" || bad "/index.html Location is $(hdr location)";;
  *) bad "/index.html returned $s, expected a redirect";;
esac
[ -n "$(hdr Content-Security-Policy)" ] && ok "headers present on the redirect" || bad "headers missing on the redirect"

get "$asset"
case "$(hdr content-type)" in *javascript*) ok "asset Content-Type $(hdr content-type)";; *) bad "asset Content-Type $(hdr content-type)";; esac

for p in / "$asset" /assets/does-not-exist.js; do
  get "$p"; case "$(hdr cache-control)" in *immutable*) bad "immutable Cache-Control on $p";; esac
done
ok "no immutable Cache-Control checked"

for enc in br gzip; do
  curl -s -H "Accept-Encoding: $enc" -D "$t/eh" -o /dev/null "$B$asset"
  e=$(tr -d '\r' < "$t/eh" | grep -i '^content-encoding:' | cut -d' ' -f2)
  [ "$e" = "$enc" ] && ok "$enc applied" || echo "note $enc not applied (got '${e:-none}')"
done

case "$MODE" in
  expect-noindex)   get /; [ -n "$(hdr X-Robots-Tag)" ] && ok "X-Robots-Tag present (preview)" || bad "X-Robots-Tag missing on preview";;
  expect-indexable) get /; [ -z "$(hdr X-Robots-Tag)" ] && ok "no X-Robots-Tag (production)" || bad "X-Robots-Tag on production";;
esac

[ $fail = 0 ] && echo "ALL CHECKS PASSED" || { echo "SOME CHECKS FAILED"; exit 1; }
```

- [ ] **Step 4: Type-check and build**

Run: `pnpm run typecheck && pnpm run typecheck:engine && pnpm run build && ls -a .cloudflare/output/v1/workers/default/assets`

Expected: both type-checks print nothing, the build prints `✓ built`, and the listing shows `_headers`, `assets` and `index.html`.

- [ ] **Step 5: Run the dry-run deploy.** It builds and validates without uploading anything. It needs `cf` to be logged in (`pnpm exec cf auth whoami` shows `"authenticated": true`).

Run: `CF_SEND_TELEMETRY=false pnpm exec cf deploy --dry-run`

Expected: the output includes `Read 6 files from the assets directory …/.cloudflare/output/v1/workers/default/assets`, `No bindings found.` and `--dry-run: exiting now.`, with no `Error` box. If it reports a binding or config error, stop and report it; don't add bindings speculatively.

- [ ] **Step 6: Check the build in the Workers runtime** (one shell block: start, check, stop):

```bash
LOG=$(mktemp); pnpm run build >/dev/null && (pnpm run preview > "$LOG" 2>&1 &)
for i in $(seq 60); do grep -q 'localhost:4173' "$LOG" && break; sleep 1; done
grep -q 'localhost:4173' "$LOG" || { echo "preview did not start"; cat "$LOG"; }
scripts/check-deploy.sh http://localhost:4173; rc=$?
lsof -ti tcp:4173 | xargs kill 2>/dev/null; pkill -f 'workerd serve' 2>/dev/null; exit $rc
```

Expected: every check prints `ok`, the two compression lines print `note … not applied` (the local preview doesn't compress), and the last line is `ALL CHECKS PASSED`.

- [ ] **Step 7: Commit**

```bash
git add cloudflare.config.ts public/_headers scripts/check-deploy.sh
git commit -m "feat: serve the app as an assets-only Cloudflare Worker"
```

---

### Task 3: Remove the Docker and release machinery

**Files:**
- Delete: `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `serve.json`, `.rsyncignore`
- Delete: `.github/workflows/publish.yml`, `.github/workflows/release-drafter.yml`, `.github/release-drafter.yml`
- Modify: `.github/workflows/ci.yml`, `renovate.json`

- [ ] **Step 1: Delete the files**

```bash
git rm -q Dockerfile .dockerignore docker-compose.yml serve.json .rsyncignore \
  .github/workflows/publish.yml .github/workflows/release-drafter.yml .github/release-drafter.yml
```

- [ ] **Step 2: Remove the `docker-build` job from `ci.yml`.** Delete from the line `  # Build the image on every PR. publish.yml only runs on a published release,` through the end of the file, which is the end of that job's `Smoke test` step. Keep the `audit` and `test` jobs exactly as they are, and make sure the file ends with a single newline after `        run: pnpm test`.

Run: `ruby -ryaml -e 'puts YAML.load_file(".github/workflows/ci.yml")["jobs"].keys'`
Expected:
```
audit
test
```

Run (if installed): `actionlint .github/workflows/ci.yml`
Expected: no findings other than `label "ubuntu-26.04" is unknown`. That is pre-existing: actionlint's bundled runner list predates the label.

- [ ] **Step 3: Drop the `:docker` preset.** `renovate.json` becomes:

```json
{
  "$schema": "https://docs.renovatebot.com/renovate-schema.json",
  "extends": [
    "github>owine/renovate-config",
    "github>owine/renovate-config:automerge",
    "github>owine/renovate-config:node"
  ]
}
```

- [ ] **Step 4: Check for leftover references**

Run: `git grep -n -i -E 'docker|serve\.json|ghcr|release-drafter|publish\.yml|rsync' -- ':!docs/superpowers' ':!CHANGELOG.md' ':!pnpm-lock.yaml'`

Expected: matches only in `README.md` (its `## Docker Deployment` section) and `CLAUDE.md` (Commands, Commit Conventions, Deployment). Task 4 rewrites both. `CHANGELOG.md` and the older `docs/superpowers` files are historical records and stay as they are.

- [ ] **Step 5: Commit**

```bash
git add -A .github renovate.json
git commit -m "chore: remove the Docker image, Pi deployment and release workflows"
```

---

### Task 4: Documentation

**Files:**
- Modify: `README.md` (from `## Docker Deployment` to the end of the file)
- Modify: `CLAUDE.md` (the Commands list, the Key Files list, Commit Conventions and Deployment)

- [ ] **Step 1: README.** Replace everything from `## Docker Deployment` to the end of the file with:

```markdown
## Deployment

The app is a Cloudflare Worker with static assets, live at
<https://mlb-contract-calculator.owine.net>. There is no server code: Cloudflare
serves the Vite build, with the response headers from `public/_headers`.

Cloudflare Workers Builds is connected to this repository:

- every push to `main` builds and deploys (`pnpm exec cf deploy`);
- every other branch uploads a preview version (`pnpm exec cf workers versions create`),
  reported on the pull request as the `Workers Builds: mlb-contract-calculator` check.

To deploy by hand (with `cf` logged in to the account): `pnpm run deploy`.
To check a deployment: `scripts/check-deploy.sh <url>`.

The Docker image (`ghcr.io/owine/mlb-contract-calculator`) is no longer built.
Its existing tags stay published but frozen at the last release.
```

- [ ] **Step 2: CLAUDE.md Commands.** Make three line replacements.

Replace
```
- **Build:** `pnpm run build` (Vite production build to `dist/`)
- **Preview build:** `pnpm run preview`
```
with
```
- **Build:** `pnpm run build` (Vite production build; the Cloudflare plugin writes it to `.cloudflare/output/v1/workers/default/assets/`)
- **Preview build:** `pnpm run preview` (serves the build in the Workers runtime on port 4173, with `_headers` and the SPA fallback; check it with `scripts/check-deploy.sh http://localhost:4173`)
```

Replace
```
- **Docker:** `docker-compose up -d` (builds and serves on port 3000)
```
with
```
- **Deploy:** `pnpm run deploy` (`cf deploy`; normally Workers Builds deploys every push to `main`)
```

- [ ] **Step 3: CLAUDE.md Key Files.** Add this bullet at the end of the `### Key Files` list, after the `index.tsx` bullet:

```markdown
- `cloudflare.config.ts`, `public/_headers`, the `cloudflare()` plugin in `vite.config.ts`, `scripts/check-deploy.sh` — Cloudflare Worker hosting; see Deployment.
```

- [ ] **Step 4: CLAUDE.md Commit Conventions.** Replace the section body, from `This project uses **conventional commits**` through the Renovate paragraph that ends `rather than being defined locally.`, with:

```markdown
This project uses **conventional commits** and squash-merges only, so the PR title becomes the commit subject. There are no versioned releases: every push to `main` deploys (see Deployment), and `main` is the deployed version. `CHANGELOG.md` is frozen at v0.4.7, and `package.json` `"version"` stays at `0.4.7`. The package is private and nothing reads the field, so leave it alone rather than treating it as the current version.

Renovate produces `deps:` commits for all dependency PRs. `renovate.json` only extends the shared `owine/renovate-config` presets (base + `:automerge` + `:node`); `semanticCommitType: "deps"`, scheduling and automerge all come from those presets rather than being defined locally. `cf` and `@cloudflare/vite-plugin` are ordinary npm devDependencies, tracked the same way.
```

- [ ] **Step 5: CLAUDE.md Deployment.** Replace the whole Deployment paragraph, starting `Multi-stage Dockerfile.`, with:

```markdown
An assets-only Cloudflare Worker (no Worker script) serves the Vite build at `mlb-contract-calculator.owine.net`. Design and rationale: `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`.

- `cloudflare.config.ts` (read by `cf` and the Vite plugin) sets:
  - the Worker name and `compatibilityDate`. Keep the date at the oldest installed `workerd` build's date (`pnpm why workerd`, `1.YYYYMMDD.x`).
  - `notFoundHandling: "single-page-application"`: unknown paths get `index.html` with a 200, as `serve -s` did.
  - the Custom Domain, `workersDev: false` and `previewUrls: true`.
- `vite.config.ts` includes `cloudflare()` from `@cloudflare/vite-plugin`. That plugin is how `cf` builds a Vite project: `cf deploy` runs `vite build` itself, not the `build` script, and uploads the plugin's Build Output from `.cloudflare/output/`. There is deliberately no `wrangler.jsonc` or `wrangler.config.ts`.
- `public/_headers` (Vite copies `public/` into the build) sets:
  - the CSP, `nosniff`, frame denial, Referrer-Policy and Permissions-Policy on every response. If the app starts loading something from a new origin, add it to the CSP there.
  - `noindex` on `*.workers.dev` preview URLs.

  Don't add a long-lived `Cache-Control` for `/assets/*`: rules match the request path, so the SPA fallback for a missing asset would be cached as immutable HTML.
- `pnpm-workspace.yaml` denies the `sharp` and `workerd` install scripts that come with `cf` and the plugin; their prebuilt binaries don't need them.
- Workers Builds is configured in Cloudflare, not in this repo:
  - `main` runs `pnpm exec cf deploy`;
  - other branches run `pnpm exec cf workers versions create`;
  - the build command is empty;
  - build variable `CF_SEND_TELEMETRY=false`.
- `scripts/check-deploy.sh <url>` runs the spec's verification checks against a local preview, a preview URL or production.
- `cf deploy` treats the config's `env` as the complete binding list and deletes undeclared secrets. There are none; declare one in `cloudflare.config.ts` before adding it.
```

- [ ] **Step 6: Re-run the reference check**

Run: `git grep -n -i -E 'docker|serve\.json|ghcr|release-drafter|publish\.yml|rsync' -- ':!docs/superpowers' ':!CHANGELOG.md' ':!pnpm-lock.yaml'`

Expected: exactly one match, the README line naming the frozen image (`The Docker image (\`ghcr.io/owine/mlb-contract-calculator\`) is no longer built.`).

- [ ] **Step 7: Commit**

```bash
git add README.md CLAUDE.md
git commit -m "docs: document the Cloudflare Worker deployment"
```

---

### Task 5: Full verification and pull request

- [ ] **Step 1: Run the whole local gate**

```bash
rm -rf node_modules .cloudflare && pnpm install --frozen-lockfile \
  && pnpm audit --prod --audit-level=moderate \
  && pnpm run typecheck && pnpm run typecheck:engine && pnpm test \
  && CF_SEND_TELEMETRY=false pnpm exec cf deploy --dry-run
```
Then repeat Task 2 Step 6 (the preview check block).

Expected: every command succeeds, the dry run ends `--dry-run: exiting now.`, and the check script ends `ALL CHECKS PASSED`.

- [ ] **Step 2: Push and open the PR** (not draft; no auto-merge)

```bash
git push -u origin feat/cloudflare-worker
gh pr create --base main --head feat/cloudflare-worker \
  --title "feat: move hosting from the Pi to a Cloudflare Worker" \
  --body-file - <<'EOF'
Moves the app from the Docker image on the Raspberry Pi to an assets-only Cloudflare Worker at https://mlb-contract-calculator.owine.net.

- Design: `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`
- Plan: `docs/superpowers/plans/2026-11-30-cloudflare-worker-migration.md`

**Added**
- `cloudflare.config.ts`, the `cloudflare()` Vite plugin and `public/_headers`: the Worker, its SPA fallback, and the five security headers from `serve.json`.
- `scripts/check-deploy.sh`: runs the spec's checks against any URL.

**Removed**
- The Dockerfile, compose file, `serve.json`, `.rsyncignore`, `publish.yml` and release-drafter.
- The CI `docker-build` job and the `:docker` Renovate preset.

**Install scripts:** denies the `sharp` and `workerd` install scripts, as in owine/resume.

**Verified locally:**
- `cf deploy --dry-run` passes: it reads 6 asset files and needs no bindings.
- `pnpm run preview` (Workers runtime) passes every check in `scripts/check-deploy.sh`.
- There is no Workers Builds preview for this PR: Builds can only be attached once the Worker exists, which happens at cutover.

**After merge (cutover, with the owner):**
1. Run the first `pnpm run deploy` from `main`. It creates the Worker and attaches the Custom Domain, which overrides the `*.owine.net` tunnel wildcard for this one hostname.
2. Check the live site.
3. Create the Workers Builds triggers through the API.
4. Close #313.
5. Remove the mlb service from the container stack.

Supersedes #313.
EOF
```

Expected: the command prints the PR URL, and CI's `audit` and `test` jobs pass. Show it in the Browser workgroup member:
`~/.config/iterm2/it2 session set-var --peer-name Browser user.browserURL '<PR URL>'` (ignore failures).

---

### Task 6: Cutover (after merge, owner's go-ahead required for each cloud-side step)

Every step here changes production or Cloudflare account state. Confirm with the owner before starting, and stop and report on any unexpected result.

- [ ] **Step 1: First production deploy** from an up-to-date `main`:

```bash
git switch main && git pull --ff-only && pnpm install --frozen-lockfile
CF_SEND_TELEMETRY=false pnpm exec cf deploy --dry-run && CF_SEND_TELEMETRY=false pnpm run deploy
```
Expected: the dry run passes again, then `cf` uploads the assets, creates Worker `mlb-contract-calculator`, and attaches `mlb-contract-calculator.owine.net`.

If it refuses the domain because of the `*.owine.net` wildcard, **stop** and report the exact error. Use the spec's fallback (attach the domain through the API, then deploy again) only with the owner's OK.

- [ ] **Step 2: Check production**

```bash
dig +short mlb-contract-calculator.owine.net
scripts/check-deploy.sh https://mlb-contract-calculator.owine.net expect-indexable
curl -sI https://mlb-contract-calculator.owine.net/ | grep -i -E '^(content-disposition|server):'
```
Expected:
- `ALL CHECKS PASSED`, with `br applied` and `gzip applied`;
- `server: cloudflare` and **no** `content-disposition` header. That header was the old `serve`'s, so its absence proves the Worker answered, not the Pi.

- [ ] **Step 3: Create the Workers Builds configuration** through the Cloudflare API, mirroring `oliverwine-resume`. Use the Cloudflare API MCP `execute` tool. `accountId` is predefined there for a single-account session; otherwise get it from the MCP `whoami` tool or `pnpm exec cf auth whoami`.
1. Read resume's configuration for the exact field shapes:
   - `GET /accounts/{account_id}/workers/scripts`, to find the `tag` for `oliverwine-resume` and for `mlb-contract-calculator`;
   - `GET /accounts/{account_id}/builds/workers/{resume tag}/triggers`;
   - `GET /accounts/{account_id}/builds/workers/{resume tag}`.
2. `PUT /accounts/{account_id}/builds/repos/connections` for GitHub `owine/mlb-contract-calculator` (repo id `1164881041`, owner id `4283702`), unless one already exists.
3. `POST /accounts/{account_id}/builds/triggers` twice for the new Worker's tag. Both use root `/` and an empty build command:
   - "Deploy default branch": branch_includes `["main"]`, deploy `pnpm exec cf deploy`.
   - "Deploy non-production branches": branch_includes `["*"]`, branch_excludes `["main"]`, deploy `pnpm exec cf workers versions create`.
4. `PATCH .../builds/triggers/{uuid}/environment_variables` with `CF_SEND_TELEMETRY=false` on both triggers.

Expected: `GET .../builds/workers/{mlb tag}/triggers` lists both triggers with those values.

- [ ] **Step 4: Prove the pipeline.** Open a trivial docs-only PR, such as one adding the live URL to the README intro.

Expected:
- the `Workers Builds: mlb-contract-calculator` check appears and passes;
- its preview URL passes `scripts/check-deploy.sh <preview-url> expect-noindex`;
- if the build log shows `pnpm install` failing on `engine-strict`, the builder's Node doesn't match `.nvmrc` (`26.13.1`). Set the Workers Builds `NODE_VERSION` build variable to match, then retry;
- after merging, a production build runs and `scripts/check-deploy.sh https://mlb-contract-calculator.owine.net expect-indexable` still passes.

If the noindex check fails, the preview URL format doesn't match `https://:version.:subdomain.workers.dev/*`. Fix the pattern in `public/_headers` in that PR.

- [ ] **Step 5: Close #313**

```bash
gh pr close 313 --comment "Superseded: hosting moved to a Cloudflare Worker (see the Worker migration PR); there is no Docker image any more." --delete-branch
```

- [ ] **Step 6: The owner removes the mlb service** and its reverse-proxy route from the container stack. Then re-run Step 2's checks. Expected: still `ALL CHECKS PASSED`, which confirms nothing depended on the Pi.

**Rollback (before Step 6 only):** remove the Custom Domain from the Worker. The hostname then falls back to the `*.owine.net` wildcard and the tunnel to the still-running Pi container.
