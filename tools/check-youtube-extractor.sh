#!/usr/bin/env bash
# Typecheck the Sideload extractor against a checked-in YTDLP stub, then run
# its fake-runner tests. macOS only: this compiles the real AVFoundation-backed
# AudioAcquirer, but never starts embedded Python or makes a network request.
set -euo pipefail

cd "$(dirname "$0")/.."

work="$(mktemp -d "${TMPDIR:-/tmp}/audio-to-tab-ytdlp.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Build the stand-in as a separate module: `import YTDLP` in the extractor must
# resolve exactly as it does with the package. The stub is compile-only and is
# never linked into either app target.
swiftc -swift-version 5 -parse-as-library -emit-module -module-name YTDLP \
  -emit-module-path "$work/YTDLP.swiftmodule" \
  Tests/Stubs/YTDLP.swift
swiftc -swift-version 5 -parse-as-library -emit-library -module-name YTDLP \
  Tests/Stubs/YTDLP.swift \
  -o "$work/libYTDLP.dylib"

# This is the typecheck that the package-backed Xcode build performs: the real
# extractor under -D SIDELOAD, with the package replaced by the stub only here.
swiftc -swift-version 5 -typecheck -D SIDELOAD -I "$work" \
  AudioToTab/Analysis/NoteEvent.swift \
  AudioToTab/Audio/AudioAcquirer.swift \
  AudioToTab/Audio/AudioLinkImporter.swift \
  AudioToTab/Audio/YouTubeExtractor.swift

# Compile and run the cancellation/cleanup contract against a fake runner.
swiftc -swift-version 5 -parse-as-library -D SIDELOAD -I "$work" -L "$work" -lYTDLP \
  -Xlinker -rpath -Xlinker "$work" \
  AudioToTab/Analysis/NoteEvent.swift \
  AudioToTab/Audio/AudioAcquirer.swift \
  AudioToTab/Audio/AudioLinkImporter.swift \
  AudioToTab/Audio/YouTubeExtractor.swift \
  Tests/YouTubeExtractorTests.swift \
  -o "$work/youtube-extractor-tests"
DYLD_LIBRARY_PATH="$work${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
  "$work/youtube-extractor-tests"
