#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch_dir="$(mktemp -d)"
trap 'rm -rf "$scratch_dir"' EXIT
swiftc -warnings-as-errors TakeOne/{Models,MediaStorage,CreativeModels}.swift Checks/{TimelineChecks,CreativeChecks}.swift -o "$scratch_dir/checks"
"$scratch_dir/checks"
swiftc -frontend -parse TakeOne/*.swift
swift Checks/ProjectCheck.swift
plutil -lint -- TakeOne.xcodeproj/project.pbxproj TakeOne/Info.plist TakeOne/PrivacyInfo.xcprivacy
if command -v xcodebuild >/dev/null; then
  xcodebuild -project TakeOne.xcodeproj -scheme TakeOne -configuration Release \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$scratch_dir/build" CODE_SIGNING_ALLOWED=NO build
fi
if command -v gitleaks >/dev/null; then
  gitleaks dir . --redact --no-banner
fi
