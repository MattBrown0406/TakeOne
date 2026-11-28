#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
destination="${1:-booted}"
scratch_dir="$(mktemp -d)"
trap 'rm -rf "$scratch_dir"' EXIT
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
arch="$(uname -m)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$sdk" -target "$arch-apple-ios17.0-simulator" \
  TakeOne/{Models,MediaStorage,Library,FrameRenderer,Timeline,AudioPolish}.swift Checks/Simulator/RenderChecks.swift -o "$scratch_dir/RenderChecks"
codesign --force --sign - "$scratch_dir/RenderChecks"
xcrun simctl spawn "$destination" "$scratch_dir/RenderChecks"
