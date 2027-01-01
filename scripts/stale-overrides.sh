#!/usr/bin/env bash
# List the overrides in pnpm-workspace.yaml that are safe to delete, as a Markdown
# list. Prints nothing when all of them are still needed.
#
# Usage: scripts/stale-overrides.sh   (from the repo root)
#
# An override is safe to delete when resolving without it gives the same lockfile.
# Each one is tried with those already listed also gone, so the whole list can be
# deleted together even if two overrides cover for each other.
# Everything is resolved in a temp directory, so the repo's files are not touched.
# Exits non-zero if pnpm can't resolve, so a registry outage can't pass for an answer.
# Expects one `key: value` line per override. Run weekly by
# .github/workflows/stale-overrides.yml.
set -euo pipefail

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

# Line numbers of the entries in the top-level `overrides:` block.
entries=$(awk '
  /^overrides:/ { on = 1; next }
  /^[^ #]/      { on = 0 }
  on && /^ +[^ #]/ { print NR }
' pnpm-workspace.yaml)
[ -n "$entries" ] || exit 0

# relock NAME [LINES]: resolve without the workspace lines in LINES (space-separated),
# and write the lockfile minus its own copy of the overrides to $t/NAME.lock.
relock() {
  mkdir "$t/$1"
  cp package.json pnpm-lock.yaml .npmrc "$t/$1/"
  awk -v drop=" ${2:-} " 'index(drop, " " NR " ") == 0' pnpm-workspace.yaml > "$t/$1/pnpm-workspace.yaml"
  (cd "$t/$1" && pnpm install --lockfile-only --no-frozen-lockfile) >&2
  awk '/^[^ ]/ { skip = /^overrides:/ } !skip' "$t/$1/pnpm-lock.yaml" > "$t/$1.lock"
}

relock base
stale=
for n in $entries; do
  relock "$n" "$stale $n"
  if cmp -s "$t/base.lock" "$t/$n.lock"; then
    stale="$stale $n"
    sed -n "${n}s/^ *\(.*\)$/- \`\1\`/p" pnpm-workspace.yaml
  fi
done
