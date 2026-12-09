#!/usr/bin/env bash
# Fails unless this run may move the live source. The build number now rises
# above the published build, so an old commit must not publish. A commit that
# only touches files the sideload workflow ignores is fine: it cannot change
# the app this run is about to publish.
set -euo pipefail

paths=(
  AudioToTab
  Shared
  Config
  AudioToTab.xcodeproj/project.pbxproj
  AudioToTab.xcodeproj/project.xcworkspace
  project.yml
  tools/appcast.mjs
  tools/check-tip.sh
  .github/workflows/sideload-ipa.yml
)

git fetch --quiet origin main
head=$(git rev-parse HEAD)
tip=$(git rev-parse FETCH_HEAD)

git merge-base --is-ancestor "$head" "$tip" || {
  echo "error: HEAD $head is not on main ($tip); start a new run from main" >&2
  exit 1
}

changed=$(git diff --name-only "$head" "$tip" -- "${paths[@]}")
if [ -n "$changed" ]; then
  echo "error: main advanced with source changes this run does not include:" >&2
  printf '  %s\n' "$changed" >&2
  echo "start a new run from $tip" >&2
  exit 1
fi

echo "ok: $head can publish; main tip is $tip"
