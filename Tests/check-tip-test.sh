#!/usr/bin/env bash
# Proves tools/check-tip.sh with temporary histories: a docs-only advance may
# publish, a source advance and a commit that is not on main may not.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/check-tip-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

origin="$tmp/origin.git"
work="$tmp/work"
advance="$tmp/advance"

git init -q --bare "$origin"
git -C "$origin" symbolic-ref HEAD refs/heads/main

git init -q "$work"
git -C "$work" checkout -q -b main
git -C "$work" config user.email "check-tip@example.com"
git -C "$work" config user.name "Check Tip Test"
git -C "$work" config commit.gpgsign false
git -C "$work" config core.autocrlf false
mkdir -p "$work/AudioToTab" "$work/docs"
printf 'base\n' > "$work/AudioToTab/app.txt"
printf 'base\n' > "$work/docs/notes.md"
git -C "$work" add -A
git -C "$work" commit -q -m "base"
git -C "$work" remote add origin "$origin"
git -C "$work" push -q -u origin main

git -c core.autocrlf=false clone -q "$origin" "$advance"
git -C "$advance" config user.email "check-tip@example.com"
git -C "$advance" config user.name "Check Tip Test"
git -C "$advance" config commit.gpgsign false
git -C "$advance" config core.autocrlf false

run() {
  ( cd "$work" && bash "$ROOT/tools/check-tip.sh" )
}

expect_pass() {
  local label=$1
  if ! run >"$tmp/out" 2>&1; then
    echo "FAIL: $label (expected a pass)"
    sed 's/^/  /' "$tmp/out"
    exit 1
  fi
  if ! grep -q "can publish" "$tmp/out"; then
    echo "FAIL: $label (no publish line)"
    sed 's/^/  /' "$tmp/out"
    exit 1
  fi
  echo "ok: $label"
}

expect_fail() {
  local label=$1
  local needle=$2
  if run >"$tmp/out" 2>&1; then
    echo "FAIL: $label (expected a failure)"
    sed 's/^/  /' "$tmp/out"
    exit 1
  fi
  if ! grep -q "$needle" "$tmp/out"; then
    echo "FAIL: $label (wrong error)"
    sed 's/^/  /' "$tmp/out"
    exit 1
  fi
  echo "ok: $label"
}

# A docs-only advance cannot change the app, so the older commit may publish.
printf 'docs\n' >> "$advance/docs/notes.md"
git -C "$advance" add docs/notes.md
git -C "$advance" commit -q -m "docs only"
git -C "$advance" push -q origin main
expect_pass "docs-only advance passes"

# A source advance changes the app, so the older commit must not publish.
printf 'source\n' >> "$advance/AudioToTab/app.txt"
git -C "$advance" add AudioToTab/app.txt
git -C "$advance" commit -q -m "source change"
git -C "$advance" push -q origin main
expect_fail "source advance fails" "main advanced with source changes"

# A commit that is not on main must not publish, even with no source change.
git -C "$work" checkout -q -b side
printf 'side\n' > "$work/docs/side.md"
git -C "$work" add docs/side.md
git -C "$work" commit -q -m "side commit"
expect_fail "non-ancestor fails" "is not on main"

echo "PASS  check-tip: docs-only advance, source advance, non-ancestor"
