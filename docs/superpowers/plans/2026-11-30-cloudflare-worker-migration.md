# Cloudflare Worker Migration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Serve the app from an assets-only Cloudflare Worker at `https://mlb-contract-calculator.owine.net`, deployed by Workers Builds on every push to `main`. Remove the Docker image, the Pi deployment and the release machinery.

**Architecture:** Vite still builds `dist/`. An assets-only Worker (no script) serves it:
- `public/_headers` carries the five security headers that `serve.json` used to set.
- `notFoundHandling: "single-page-application"` reproduces `serve -s`.
- `cloudflare.config.ts` is read by the `cf` CLI, and `wrangler.config.ts` holds the build settings, following `owine/resume`.

Workers Builds triggers are created through the Cloudflare API after the first deploy.

**Tech Stack:** Vite 8, pnpm 12, `cf` 1.0.0-rc.6, `wrangler` 4.168.0, Cloudflare Workers static assets, Workers Builds.

**Spec:** `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`. Read it first. It records the decisions and the 2026-11-30 spike results this plan relies on.

**Branch:** `feat/cloudflare-worker` (already exists; the spec commits are on it).

---

## File map

| Path | Action | Responsibility |
| --- | --- | --- |
| `package.json`, `pnpm-lock.yaml` | modify | add `cf` + `wrangler` devDependencies and a `deploy` script |
| `pnpm-workspace.yaml` | modify | deny the `esbuild`/`sharp`/`workerd` install scripts |
| `.gitignore` | modify | ignore `.wrangler/` and `.cloudflare/` |
| `cloudflare.config.ts` | create | Worker name, assets routing, domain, previews (read by `cf`) |
| `wrangler.config.ts` | create | build command, assets directory, Wrangler telemetry off |
| `public/_headers` | create | security headers; noindex on preview URLs |
| `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `serve.json`, `.rsyncignore` | delete | Docker / Pi deployment |
| `.github/workflows/publish.yml`, `.github/workflows/release-drafter.yml`, `.github/release-drafter.yml` | delete | image publishing and release drafting |
| `.github/workflows/ci.yml` | modify | drop the `docker-build` job |
| `renovate.json` | modify | drop the `:docker` preset |
| `README.md`, `CLAUDE.md` | modify | document the Worker deployment; remove Docker and release text |

Cloud-side changes (Task 6) are made with `cf` and the Cloudflare API, after merge, and **only with the owner's go-ahead**.

---

### Task 1: Add the Cloudflare toolchain

**Files:**
- Modify: `package.json`, `pnpm-lock.yaml` (via pnpm)
- Modify: `pnpm-workspace.yaml` (the `allowBuilds` block and the comment above it)
- Modify: `.gitignore`

- [ ] **Step 1: Deny the three install scripts.** In `pnpm-workspace.yaml`, replace everything from `# Build-script allowlist.` to the end of the file with:

```yaml
# Build-script allowlist. pnpm 11+ defaults strictDepBuilds: true, so an
# install fails when a dependency has an install/build script that is not
# listed here (and with ignore-scripts=true in .npmrc, scripts are off unless
# re-enabled here). Each `true` entry runs arbitrary code at install time.
#
# esbuild, sharp and workerd arrive with wrangler/cf. All three ship their
# native binaries as prebuilt, platform-specific optionalDependencies, so their
# install scripts only verify or re-download what pnpm already extracted. They
# are denied explicitly (false), as in owine/resume: a clean
# `pnpm install --frozen-lockfile`, `pnpm run build`, `pnpm test` and a local
# `wrangler dev` all work with them off (verified 2026-11-30). Change one to
# true only if a command actually fails without it.
allowBuilds:
  esbuild: false
  sharp: false
  workerd: false
```

- [ ] **Step 2: Add the dependencies with exact versions.**

Run: `pnpm add -D --save-exact cf@1.0.0-rc.6 wrangler@4.168.0`

Expected: it ends with `Done in …`, there's no `ERR_PNPM_` line, and `package.json` `devDependencies` gains `"cf": "1.0.0-rc.6"` and `"wrangler": "4.168.0"`. These versions are older than 3 days and are the ones `owine/resume` uses. Do not add `minimumReleaseAge` anywhere.

- [ ] **Step 3: Add the deploy script.** In `package.json` `scripts`, add after `"preview"`:

```json
    "deploy": "cf deploy",
```

- [ ] **Step 4: Ignore local Cloudflare state.** Append to `.gitignore`:

```gitignore

# Cloudflare (cf / wrangler local state)
.wrangler
.cloudflare
```

- [ ] **Step 5: Verify a frozen install and the existing checks.**

Run:
```bash
rm -rf node_modules && pnpm install --frozen-lockfile
pnpm audit --prod --audit-level=moderate
pnpm run typecheck && pnpm run typecheck:engine && pnpm test
```
Expected:
- the install prints `Done`;
- the audit prints `No known vulnerabilities found`;
- the type-checks print nothing;
- the tests print `Tests  229 passed (229)`. The count may be higher if tests were added since; it must not drop.

- [ ] **Step 6: Commit**

```bash
git add package.json pnpm-lock.yaml pnpm-workspace.yaml .gitignore
git commit -m "build: add cf and wrangler for the Cloudflare Worker deploy"
```

---

### Task 2: Worker configuration and headers

**Files:**
- Create: `cloudflare.config.ts`
- Create: `wrangler.config.ts`
- Create: `public/_headers`

- [ ] **Step 1: Create `cloudflare.config.ts`**

```ts
/**
 * Cloudflare Workers: an assets-only Worker serving the Vite build in ./dist.
 * Read by the `cf` CLI (`cf deploy`, `cf workers versions create`). Build-tool
 * settings (build command, assets directory) live in wrangler.config.ts,
 * because cf hands bundling to Wrangler. There is deliberately no
 * wrangler.jsonc: when both exist, cf silently prefers this file.
 *   https://developers.cloudflare.com/cf/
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
    // same reason there is no `env` block: an ASSETS binding only exists for a
    // Worker script to call. Note that `cf deploy` treats `env` as the
    // Worker's complete binding list and deletes any secret not declared there
    // (as owine/resume documents). The Worker has none.

    // Set this to the newest date the bundled runtime supports. Rule (from
    // owine/resume): use the OLDER of the workerd builds that cf and wrangler
    // bring (`pnpm why workerd`, version 1.YYYYMMDD.x). On 2026-11-30 both
    // resolved to workerd 1.20261123.1.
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

- [ ] **Step 2: Create `wrangler.config.ts`**

```ts
/**
 * Build-tool settings for `cf`, which builds through Wrangler. Worker settings
 * live in cloudflare.config.ts.
 *
 * sendMetrics: false turns off Wrangler's own telemetry only. cf has separate
 * telemetry, turned off in Workers Builds with the build variable
 * CF_SEND_TELEMETRY=false (and locally with the same env var, or DO_NOT_TRACK=1).
 */
import { defineWranglerConfig } from "wrangler/experimental-config";

export default defineWranglerConfig({
  sendMetrics: false,

  build: {
    command: "pnpm run build",
  },

  assetsDirectory: "./dist",
});
```

- [ ] **Step 3: Create `public/_headers`.** The CSP value must be **exactly** the one in `serve.json`. Generate the file from it rather than retyping it:

```bash
mkdir -p public
CSP=$(python3 -I -c 'import json;print(next(h["value"] for h in json.load(open("serve.json"))["headers"][0]["headers"] if h["key"]=="Content-Security-Policy"))')
cat > public/_headers <<EOF
# Response headers for every static-asset response (formerly serve.json).
# The Worker has no script, so these rules are the only place headers are set.
# If the app starts loading something from a new origin, add it to the CSP.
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
cat public/_headers
```

Expected: the printed file has a `Content-Security-Policy:` line that begins `default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com;` and ends `frame-ancestors 'none'`.

- [ ] **Step 4: Type-check and build**

Run: `pnpm run typecheck && pnpm run typecheck:engine && pnpm run build && ls -a dist`

Expected: both type-checks print nothing, the build prints `✓ built`, and `dist` lists `_headers`, `assets` and `index.html`.

- [ ] **Step 5: Probe the build in the Workers asset runtime.** `cf dev` only delegates to Vite, so it doesn't exercise `_headers`. Use `wrangler dev` with a throwaway config **outside the repo** (so no `wrangler.jsonc` is ever committed):

```bash
T=$(mktemp -d)
cat > "$T/wrangler.jsonc" <<EOF
{ "name": "mlb-contract-calculator", "compatibility_date": "2026-11-23",
  "assets": { "directory": "$PWD/dist", "not_found_handling": "single-page-application" } }
EOF
WRANGLER_SEND_METRICS=false pnpm exec wrangler dev -c "$T/wrangler.jsonc" --port 8788 --ip 127.0.0.1 > "$T/dev.log" 2>&1 &
until grep -q 'Ready on\|Parsed' "$T/dev.log"; do sleep 1; done; sleep 2
grep 'header rules' "$T/dev.log"
```
Expected: `✨ Parsed 2 valid header rules.`

Then run the probe script from Task 5 Step 1 with `BASE=http://127.0.0.1:8788`. Expected: `ALL CHECKS PASSED`, except the noindex check, which only applies on a workers.dev URL and is skipped locally.

Stop the server: `kill %1` (or `pkill -f "wrangler dev -c $T"`).

- [ ] **Step 6: Commit**

```bash
git add cloudflare.config.ts wrangler.config.ts public/_headers
git commit -m "feat: serve the app as an assets-only Cloudflare Worker"
```

---

### Task 3: Remove the Docker and release machinery

**Files:**
- Delete: `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `serve.json`, `.rsyncignore`
- Delete: `.github/workflows/publish.yml`, `.github/workflows/release-drafter.yml`, `.github/release-drafter.yml`
- Modify: `.github/workflows/ci.yml` (remove the `docker-build` job, from its leading `# Build the image on every PR.` comment to the end of the file)
- Modify: `renovate.json`

- [ ] **Step 1: Delete the files**

```bash
git rm -q Dockerfile .dockerignore docker-compose.yml serve.json .rsyncignore \
  .github/workflows/publish.yml .github/workflows/release-drafter.yml .github/release-drafter.yml
```

- [ ] **Step 2: Remove the `docker-build` job from `ci.yml`.** Delete from the line `  # Build the image on every PR. publish.yml only runs on a published release,` through the end of the file, which is the end of the job's `Smoke test` step. Keep the `audit` and `test` jobs exactly as they are, and make sure the file ends with a single newline after `run: pnpm test`.

Run: `ruby -ryaml -e 'puts YAML.load_file(".github/workflows/ci.yml")["jobs"].keys'`
Expected:
```
audit
test
```

Run: `actionlint .github/workflows/ci.yml` (if installed).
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

- [ ] **Step 4: Check nothing else references the removed pieces**

Run: `git grep -n -i -E 'docker|serve\.json|ghcr|release-drafter|publish\.yml|rsync' -- ':!docs/superpowers' ':!CHANGELOG.md' ':!pnpm-lock.yaml'`

Expected: matches only in `README.md` and `CLAUDE.md`. Task 4 rewrites those. `CHANGELOG.md` and the old `docs/superpowers` files are historical records and stay as they are.

- [ ] **Step 5: Commit**

```bash
git add -A .github renovate.json
git commit -m "chore: remove the Docker image, Pi deployment and release workflows"
```

---

### Task 4: Documentation

**Files:**
- Modify: `README.md` (the `## Docker Deployment` section to the end of the file)
- Modify: `CLAUDE.md` (the Commands list, the Commit Conventions section and the Deployment section)

- [ ] **Step 1: README.** Replace everything from `## Docker Deployment` to the end of the file with:

```markdown
## Deployment

The app is a Cloudflare Worker with static assets, live at
<https://mlb-contract-calculator.owine.net>. There is no server code: Cloudflare
serves the Vite build in `dist/`, with the response headers from
`public/_headers`.

Cloudflare Workers Builds is connected to this repository:

- every push to `main` builds and deploys (`pnpm exec cf deploy`);
- every other branch uploads a preview version (`pnpm exec cf workers versions create`),
  reported on the pull request as the `Workers Builds: mlb-contract-calculator` check.

To deploy by hand (with `cf` logged in to the account): `pnpm run deploy`.

The Docker image (`ghcr.io/owine/mlb-contract-calculator`) is no longer built.
Its existing tags stay published but frozen at the last release.
```

- [ ] **Step 2: CLAUDE.md Commands.** Replace the line

```
- **Docker:** `docker-compose up -d` (builds and serves on port 3000)
```
with
```
- **Deploy:** `pnpm run deploy` (`cf deploy`; normally Workers Builds deploys every push to `main`)
```

- [ ] **Step 3: CLAUDE.md Commit Conventions.** Replace the whole section body, from `This project uses **conventional commits**` through the Renovate paragraph that ends `rather than being defined locally.`, with:

```markdown
This project uses **conventional commits** and squash-merges only, so the PR title becomes the commit subject. There are no versioned releases: every push to `main` deploys (see Deployment), and `main` is the deployed version. `CHANGELOG.md` is frozen at v0.4.7, and `package.json` `"version"` stays at `0.4.7`. The package is private and nothing reads the field, so leave it alone rather than treating it as the current version.

Renovate produces `deps:` commits for all dependency PRs. `renovate.json` only extends the shared `owine/renovate-config` presets (base + `:automerge` + `:node`); `semanticCommitType: "deps"`, scheduling and automerge all come from those presets rather than being defined locally. `cf` and `wrangler` are ordinary npm devDependencies, tracked the same way.
```

- [ ] **Step 4: CLAUDE.md Deployment.** Replace the whole Deployment paragraph, starting `Multi-stage Dockerfile.`, with:

```markdown
An assets-only Cloudflare Worker (no Worker script) serves the Vite build at `mlb-contract-calculator.owine.net`. Design and rationale: `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`.

- `cloudflare.config.ts` (read by the `cf` CLI): Worker name, `compatibilityDate`, `notFoundHandling: "single-page-application"` (unknown paths get `index.html` with a 200, as `serve -s` did), the Custom Domain, `workersDev: false`, `previewUrls: true`. Keep `compatibilityDate` at the older of the bundled `workerd` builds' dates (`pnpm why workerd`).
- `wrangler.config.ts`: build command (`pnpm run build`) and assets directory (`./dist`). There is deliberately no `wrangler.jsonc`.
- `public/_headers` (Vite copies `public/` into `dist/`): the CSP, `nosniff`, frame denial, Referrer-Policy and Permissions-Policy on every response, and `noindex` on `*.workers.dev` preview URLs. If the app starts loading something from a new origin, add it to the CSP there. Don't add a long-lived `Cache-Control` for `/assets/*`: rules match the request path, so the SPA fallback for a missing asset would be cached as immutable HTML.
- `pnpm-workspace.yaml` denies the `esbuild`, `sharp` and `workerd` install scripts that `cf`/`wrangler` bring; their prebuilt binaries don't need them.
- Workers Builds (configured in Cloudflare, not in this repo): `main` → `pnpm exec cf deploy`; other branches → `pnpm exec cf workers versions create`; build command empty (it comes from `wrangler.config.ts`); build variable `CF_SEND_TELEMETRY=false`.
- `cf dev` only delegates to Vite, so it doesn't exercise `_headers` or the SPA fallback. To check those locally, run `wrangler dev` against `dist/` with a throwaway config outside the repo (see the plan in `docs/superpowers/plans/2026-11-30-cloudflare-worker-migration.md`, Task 2).
- `cf deploy` treats the config's `env` as the complete binding list and deletes undeclared secrets. There are none; declare one in `cloudflare.config.ts` before adding it.
```

- [ ] **Step 5: Re-run the reference check**

Run: `git grep -n -i -E 'docker|serve\.json|ghcr|release-drafter|publish\.yml|rsync' -- ':!docs/superpowers' ':!CHANGELOG.md' ':!pnpm-lock.yaml'`

Expected: only the README sentence about the frozen GHCR image, and the `serve -s` comparison in CLAUDE.md. Neither is stale.

- [ ] **Step 6: Commit**

```bash
git add README.md CLAUDE.md
git commit -m "docs: document the Cloudflare Worker deployment"
```

---

### Task 5: Full verification and pull request

- [ ] **Step 1: Save the probe script** to a temp file, not the repo, as `$PROBE`:

```bash
PROBE=$(mktemp)
cat > "$PROBE" <<'EOF'
#!/usr/bin/env bash
# probe BASE_URL [expect-noindex]  ->  checks from the design spec's Verification section
B=$1; NOINDEX=${2:-skip}; fail=0; t=$(mktemp -d)
ok(){ echo "ok   $1"; }; bad(){ echo "FAIL $1"; fail=1; }
get(){ curl -s -D "$t/h" -o "$t/b" "${@:2}" "$B$1"; tr -d '\r' < "$t/h" > "$t/hh"; }
hdr(){ grep -i "^$1:" "$t/hh" | head -1 | cut -d' ' -f2-; }
status(){ head -1 "$t/hh" | awk '{print $2}'; }
get /; cp "$t/b" "$t/index"
[ "$(status)" = 200 ] && grep -q '<title>MLB Contract Calculator</title>' "$t/index" && ok "/ 200 + title" || bad "/ 200 + title"
asset=$(grep -o '/assets/index-[^"]*\.js' "$t/index" | head -1)
for p in / /some/deep/route "$asset"; do
  get "$p"
  for h in Content-Security-Policy X-Content-Type-Options X-Frame-Options Referrer-Policy Permissions-Policy; do
    [ -n "$(hdr $h)" ] || bad "$h missing on $p"
  done
done; ok "security headers checked on /, deep route, $asset"
for p in /some/deep/route /assets/does-not-exist.js; do
  get "$p"; [ "$(status)" = 200 ] && cmp -s "$t/b" "$t/index" && ok "$p -> index.html 200" || bad "$p -> index.html 200"
done
get /index.html; s=$(status)
case "$s" in 301|302|307|308) [ "$(hdr location)" = / ] && ok "/index.html -> / ($s)" || bad "/index.html Location";; *) bad "/index.html status $s";; esac
[ -n "$(hdr Content-Security-Policy)" ] && ok "headers on redirect" || bad "headers on redirect"
get "$asset"; case "$(hdr content-type)" in *javascript*) ok "asset content-type";; *) bad "asset content-type $(hdr content-type)";; esac
for p in / "$asset" /assets/does-not-exist.js; do get "$p"; case "$(hdr cache-control)" in *immutable*) bad "immutable on $p";; esac; done; ok "no immutable cache-control"
for enc in br gzip; do
  curl -s -H "Accept-Encoding: $enc" -D "$t/eh" -o "$t/e" "$B$asset"
  e=$(tr -d '\r' < "$t/eh" | grep -i '^content-encoding:' | cut -d' ' -f2)
  [ "$e" = "$enc" ] && ok "$enc encoding offered" || echo "note $enc not applied (got '${e:-none}'), check by hand"
done
if [ "$NOINDEX" = expect-noindex ]; then get /; [ -n "$(hdr X-Robots-Tag)" ] && ok "noindex on preview" || bad "noindex on preview"
elif [ "$NOINDEX" = expect-indexable ]; then get /; [ -z "$(hdr X-Robots-Tag)" ] && ok "no noindex on production" || bad "noindex on production"; fi
[ $fail = 0 ] && echo "ALL CHECKS PASSED" || { echo "SOME CHECKS FAILED"; exit 1; }
EOF
chmod +x "$PROBE"
```

Brotli and gzip are reported as `note` lines rather than failures. A local `wrangler dev` may not compress; the edge does. Check by hand that the live hostname answers `br`.

- [ ] **Step 2: Run the whole local gate**

```bash
rm -rf node_modules dist && pnpm install --frozen-lockfile && pnpm audit --prod --audit-level=moderate \
  && pnpm run typecheck && pnpm run typecheck:engine && pnpm test && pnpm run build
```
Then repeat Task 2 Step 5 (`wrangler dev` plus `"$PROBE" http://127.0.0.1:8788`).

Expected: every command succeeds, and the probe ends with `ALL CHECKS PASSED`.

- [ ] **Step 3: Push and open the PR** (not draft; no auto-merge)

```bash
git push -u origin feat/cloudflare-worker
gh pr create --base main --head feat/cloudflare-worker \
  --title "feat: move hosting from the Pi to a Cloudflare Worker" \
  --body-file <(cat <<'EOF'
Moves the app from the Docker image on the Raspberry Pi to an assets-only Cloudflare Worker at https://mlb-contract-calculator.owine.net. Design: `docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md`; plan: `docs/superpowers/plans/2026-11-30-cloudflare-worker-migration.md`.

- `cloudflare.config.ts` / `wrangler.config.ts` / `public/_headers`: the Worker, its SPA fallback and the five security headers from `serve.json`
- removes the Dockerfile, compose file, `serve.json`, `.rsyncignore`, `publish.yml`, release-drafter, the CI `docker-build` job and the `:docker` Renovate preset
- denies the `esbuild` / `sharp` / `workerd` install scripts, as in owine/resume

Verified locally in the Workers asset runtime (`wrangler dev` on `dist/`): all spec checks pass. This PR has no Workers Builds preview: Builds can only be attached once the Worker exists, which happens at cutover.

**After merge (cutover, with the owner):** first `pnpm run deploy` from `main` (creates the Worker and attaches the Custom Domain, which overrides the `*.owine.net` tunnel wildcard for this one hostname), probe the live site, create the Workers Builds triggers through the API, close #313, then remove the mlb service from the container stack.

Supersedes #313.
EOF
)
```

Expected: the command prints the PR URL, and CI's `audit` and `test` jobs pass. Show it in the Browser workgroup member:
`~/.config/iterm2/it2 session set-var --peer-name Browser user.browserURL '<PR URL>'` (ignore failures).

---

### Task 6: Cutover (after merge, owner's go-ahead required for each cloud-side step)

Every step here changes production or Cloudflare account state. Confirm with the owner before starting, and stop and report on any unexpected result.

- [ ] **Step 1: First production deploy** from an up-to-date `main`:

```bash
git switch main && git pull --ff-only && pnpm install --frozen-lockfile
CF_SEND_TELEMETRY=false pnpm run deploy
```
Expected: `cf` builds, uploads `index.html` and the three `/assets/*` files, creates Worker `mlb-contract-calculator`, and attaches `mlb-contract-calculator.owine.net`.
- If it refuses the domain because of the `*.owine.net` wildcard, **stop**. Report the exact error, and use the spec's fallback (attach the domain through the API, then deploy again) only with the owner's OK.
- If it complains about a missing `ASSETS` binding, add `env: { ASSETS: bindings.assets() }` (and import `bindings` from `"cf/config"`). Update the config comment to record that `cf` requires it, then commit that as a follow-up PR.

- [ ] **Step 2: Probe production**

```bash
dig +short mlb-contract-calculator.owine.net
"$PROBE" https://mlb-contract-calculator.owine.net expect-indexable
curl -sI https://mlb-contract-calculator.owine.net/ | grep -i -E 'content-disposition|server'
```
Expected:
- `ALL CHECKS PASSED`, with `br` and `gzip` both applied;
- no `content-disposition` header (that was serve's) and `server: cloudflare`, which proves the Worker answered, not the Pi.

- [ ] **Step 3: Create the Workers Builds configuration** through the Cloudflare API, mirroring `oliverwine-resume`'s triggers. Use the Cloudflare API MCP `execute` tool, or `cf` if a command exists (`cf cli search "create workers builds trigger"`).
1. Read resume's configuration for the exact field shapes:
   - `GET /accounts/{account_id}/workers/scripts`, to find `oliverwine-resume`'s `tag`;
   - `GET /accounts/{account_id}/builds/workers/{tag}/triggers`;
   - `GET /accounts/{account_id}/builds/workers/{tag}`.
2. `PUT /accounts/{account_id}/builds/repos/connections` for GitHub `owine/mlb-contract-calculator` (repo id `1164881041`, owner id `4283702`), unless one already exists.
3. `POST /accounts/{account_id}/builds/triggers` twice for the new Worker's tag. Both use root `/` and an empty build command:
   - "Deploy default branch": branch_includes `["main"]`, deploy `pnpm exec cf deploy`.
   - "Deploy non-production branches": branch_includes `["*"]`, branch_excludes `["main"]`, deploy `pnpm exec cf workers versions create`.
4. `PATCH .../builds/triggers/{uuid}/environment_variables` with `CF_SEND_TELEMETRY=false` on both triggers.

Expected: `GET .../builds/workers/{tag}/triggers` lists both triggers with those values.

- [ ] **Step 4: Prove the pipeline.** Open a trivial docs-only PR, such as one adding the live URL to the README intro.

Expected:
- the `Workers Builds: mlb-contract-calculator` check appears and passes;
- its preview URL passes `"$PROBE" <preview-url> expect-noindex`;
- after merging, a production build runs and the live probe still passes.

If the noindex check fails, the preview URL format doesn't match `https://:version.:subdomain.workers.dev/*`. Fix the pattern in `public/_headers` in that PR.

- [ ] **Step 5: Close #313**

```bash
gh pr close 313 --comment "Superseded: hosting moved to a Cloudflare Worker (see the Worker migration PR); there is no Docker image any more." --delete-branch
```

- [ ] **Step 6: Owner removes the mlb service** and its reverse-proxy route from the container stack. Then re-run Step 2's probe. Expected: still `ALL CHECKS PASSED`, which confirms nothing depended on the Pi.

**Rollback (before Step 6 only):** remove the Custom Domain from the Worker. The hostname then falls back to the `*.owine.net` wildcard and the tunnel to the still-running Pi container.
