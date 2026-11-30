# MLB Contract Calculator

**Live:** <https://mlb-contract-calculator.owine.net>

A calculator for the Competitive Balance Tax (CBT / luxury tax) charge of any MLB contract under Article XXIII of the 2022–2026 Basic Agreement: year-by-year salaries, signing bonuses, club/mutual/vesting/player/dual options with buyouts, opt-outs (including the Valley Charge), earned bonuses, and deferred money (discounted at the Imputed Loan Interest Rate), plus the Article XVI funding requirement.

Pick what happens — options exercised or declined, an opt-out taken — and see the CBT charge season by season, with every line item traced to the CBA rule behind it and a callout for every result that depends on an interpretation. Presets reproduce the published figures for real contracts (Ohtani, Scherzer, Snell, Bregman, Guerrero Jr., Soto, Bellinger, Tucker, Alonso, Bichette, Jansen, Kim), each with its sources.

The rules, their CBA citations and every judgment call are documented in [`docs/superpowers/specs/2026-11-04-cbt-contract-engine-design.md`](docs/superpowers/specs/2026-11-04-cbt-contract-engine-design.md).

## Credits

Originally created by [WarrenAdams8](https://github.com/WarrenAdams8/MLB-Deferred-Contract-Calculator-) using Google AI Studio.

## Run Locally

**Prerequisites:** the exact Node.js version in `package.json` `engines.node` (`.npmrc` sets `engine-strict`, so other versions fail to install) and the pnpm version pinned in `package.json` `packageManager`. Node 25+ no longer bundles Corepack, so install it with `npm install -g pnpm@<version>`.

```bash
pnpm install
pnpm run dev
```

The app will be available at `http://localhost:3000`.

## Deployment

The app is a Cloudflare Worker with static assets, live at
<https://mlb-contract-calculator.owine.net> (also at
<https://mlb-contract-calculator.owine.workers.dev>). There is no server code: Cloudflare
serves the Vite build, with the response headers from `public/_headers`.

Cloudflare Workers Builds is connected to this repository:

- every push to `main` builds and deploys (`pnpm exec cf deploy`);
- every other branch uploads a preview version (`pnpm exec cf workers versions create`),
  reported on the pull request as the `Workers Builds: mlb-contract-calculator` check.

To deploy by hand (with `cf` logged in to the account): `pnpm run deploy`.
To check a deployment: `scripts/check-deploy.sh <url>`.

The Docker image (`ghcr.io/owine/mlb-contract-calculator`) is no longer built.
Its existing tags stay published but frozen at the last release.
