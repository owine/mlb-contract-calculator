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

    // Production is also served at mlb-contract-calculator.owine.workers.dev
    // (the account's workers.dev subdomain is `owine`). public/_headers marks
    // every *.workers.dev response noindex, so the Custom Domain stays the only
    // indexable copy.
    workersDev: true,
    // Preview URLs are a separate surface and stay on: each PR branch gets one
    // from Workers Builds. They also live on *.workers.dev and get the same
    // noindex (Cloudflare adds noindex to Preview URLs itself too).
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
    // services are unaffected. Applied by `cf deploy`; previews
    // (`cf workers versions create`) don't apply domains, per the cf
    // configuration reference.
    domains: ["mlb-contract-calculator.owine.net"],
  },
});
