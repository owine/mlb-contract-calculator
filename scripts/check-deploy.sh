#!/usr/bin/env bash
# Check a deployment of the app against the hosting spec's Verification list
# (docs/superpowers/specs/2026-11-30-cloudflare-worker-migration-design.md).
#
# Usage: scripts/check-deploy.sh BASE_URL [expect-noindex|expect-indexable]
#   local:      pnpm run build && pnpm run preview   ->  scripts/check-deploy.sh http://localhost:4173
#   preview:    scripts/check-deploy.sh https://<preview>.workers.dev expect-noindex
#   production: scripts/check-deploy.sh https://mlb-contract-calculator.owine.net expect-indexable
# Exits 1 if any check fails, 2 on an unknown mode. Compression: with no mode
# (a local preview, which doesn't compress) a missing Content-Encoding is only a
# note; with a mode (a deployed URL, where the edge compresses) it is a FAIL.
# Either way the decoded body must match the uncompressed one (the br decode
# is skipped if this curl can't decode brotli).
B=${1:?usage: $0 BASE_URL [expect-noindex|expect-indexable]}; B=${B%/}
MODE=${2:-}
case "$MODE" in ""|expect-noindex|expect-indexable) ;; *) echo "unknown mode: $MODE"; exit 2;; esac
fail=0; gf=0; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
SEC="Content-Security-Policy X-Content-Type-Options X-Frame-Options Referrer-Policy Permissions-Policy"
ok(){ echo "ok   $1"; }; bad(){ echo "FAIL $1"; fail=1; gf=1; }
get(){
  rm -f "$t/h" "$t/hh" "$t/b"
  if curl -s --max-time 20 -D "$t/h" -o "$t/b" "$B$1"; then
    tr -d '\r' < "$t/h" > "$t/hh"
  else
    bad "request $1 failed"; : > "$t/hh"; : > "$t/b"
  fi
}
hdr(){ grep -i "^$1:" "$t/hh" | head -1 | cut -d' ' -f2-; }
status(){ head -1 "$t/hh" | awk '{print $2}'; }
sec(){ for h in $SEC; do [ -n "$(hdr "$h")" ] || bad "$h missing on $1"; done; }

get /; cp "$t/b" "$t/index"
if [ "$(status)" = 200 ] && grep -q '<title>MLB Contract Calculator</title>' "$t/index"; then
  ok "/ is 200 with the app title"
else
  bad "/ is 200 with the app title"
fi
asset=$(grep -o '/assets/index-[^"]*\.js' "$t/index" | head -1)
[ -n "$asset" ] || { bad "no /assets/index-*.js referenced from index.html"; echo "SOME CHECKS FAILED"; exit 1; }

gf=0
for p in / /some/deep/route "$asset"; do get "$p"; sec "$p"; done
if [ $gf = 0 ]; then ok "security headers checked on /, /some/deep/route, $asset"; fi

for p in /some/deep/route /assets/does-not-exist.js; do
  get "$p"
  if [ "$(status)" = 200 ] && cmp -s "$t/b" "$t/index"; then
    ok "$p serves index.html (200)"
  else
    bad "$p serves index.html (200)"
  fi
done

get /index.html; s=$(status)
case "$s" in
  301|302|307|308)
    if [ "$(hdr location)" = / ]; then ok "/index.html redirects to / ($s)"; else bad "/index.html Location is $(hdr location)"; fi;;
  *) bad "/index.html returned $s, expected a redirect";;
esac
gf=0; sec "the /index.html redirect"
if [ $gf = 0 ]; then ok "security headers present on the redirect"; fi

get "$asset"
case "$(hdr content-type)" in *javascript*) ok "asset Content-Type $(hdr content-type)";; *) bad "asset Content-Type $(hdr content-type)";; esac

gf=0
for p in / "$asset" /assets/does-not-exist.js; do
  get "$p"; case "$(hdr cache-control)" in *immutable*) bad "immutable Cache-Control on $p";; esac
done
if [ $gf = 0 ]; then ok "no immutable Cache-Control checked"; fi

# Baseline for the decode checks: the asset fetched without compression.
if curl -s --max-time 20 -H "Accept-Encoding: identity" -D "$t/ph" -o "$t/plain" "$B$asset" \
  && [ "$(head -1 "$t/ph" | awk '{print $2}')" = 200 ]; then
  have_plain=1
else
  have_plain=0; bad "identity fetch of $asset did not return 200"
fi
# macOS's system curl has no brotli support and can't decode br.
curl -V | grep -qi brotli && curl_br=1 || curl_br=0

applied(){ # $1 = encoding: the Content-Encoding header is set
  if curl -s --max-time 20 -H "Accept-Encoding: $1" -D "$t/eh" -o /dev/null "$B$asset"; then
    e=$(tr -d '\r' < "$t/eh" | grep -i '^content-encoding:' | head -1 | cut -d' ' -f2)
    if [ "$e" = "$1" ]; then ok "$1 applied"
    elif [ -n "$MODE" ]; then bad "$1 not applied (got '${e:-none}')"
    else echo "note $1 not applied (got '${e:-none}')"; fi
  else
    bad "request $asset ($1) failed"
  fi
}
decodes(){ # $1 = encoding: the decoded body equals the identity body
  if [ "$1" = br ] && [ "$curl_br" = 0 ]; then
    echo "note this curl can't decode br; skipped the br decode check"; return
  fi
  [ "$have_plain" = 1 ] || return
  rm -f "$t/dec"
  if ! curl -s --max-time 20 --compressed -H "Accept-Encoding: $1" -o "$t/dec" "$B$asset"; then
    bad "$1 decode request failed"
  elif cmp -s "$t/dec" "$t/plain"; then
    ok "$1 decodes to the identity body"
  else
    bad "$1 decoded body differs from the identity body"
  fi
}
for enc in br gzip; do applied "$enc"; decodes "$enc"; done

case "$MODE" in
  expect-noindex)
    get /; x=$(hdr X-Robots-Tag | tr '[:upper:]' '[:lower:]')
    case "$x" in *noindex*) ok "X-Robots-Tag noindex present (preview)";; *) bad "X-Robots-Tag noindex missing on preview (got '$x')";; esac;;
  expect-indexable)
    get /; x=$(hdr X-Robots-Tag | tr '[:upper:]' '[:lower:]')
    case "$x" in *noindex*) bad "X-Robots-Tag noindex on production";; *) ok "no X-Robots-Tag noindex (production)";; esac;;
esac

if [ "$fail" = 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; exit 1; fi
