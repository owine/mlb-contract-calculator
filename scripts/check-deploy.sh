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
