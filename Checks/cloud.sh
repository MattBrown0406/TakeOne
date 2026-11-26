#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch_dir="$(mktemp -d)"
trap 'rm -rf "$scratch_dir"' EXIT
export TAKEONE_LOCAL_ANON_KEY
TAKEONE_LOCAL_ANON_KEY="$(supabase status -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["ANON_KEY"])')"
swiftc -warnings-as-errors TakeOne/{Models,MediaStorage,ProjectCloudAPI}.swift Checks/Cloud/CloudChecks.swift -o "$scratch_dir/cloud"
"$scratch_dir/cloud"
