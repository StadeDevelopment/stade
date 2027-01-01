#!/bin/bash
set -euo pipefail
usage="usage: run-simulator-tests.sh SIMULATOR_ID DERIVED_DATA SCREENSHOT_DIRECTORY [xcodebuild arguments]"
simulator="${1:?$usage}"
derived="${2:?$usage}"
screenshots="${3:?$usage}"
shift 3
project="$(cd "$(dirname "$0")/.." && pwd)/Stade.xcodeproj"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcodebuild -quiet -project "$project" -scheme Stade -derivedDataPath "$derived" \
  -destination "id=$simulator" build-for-testing
cp -R "$derived/Build/Products" "$work/Products"
description="$(find "$work/Products" -maxdepth 1 -name '*.xctestrun' | head -1)"
cd "$work"
set +e
xcodebuild test-without-building -xctestrun "$description" -destination "id=$simulator" \
  -derivedDataPath "$work/derived" -resultBundlePath "$work/result.xcresult" \
  -collect-test-diagnostics never "$@" 2>&1 \
  | grep --line-buffered -E '^Test (Suite|Case)|^[✔✘]|recorded an issue|error: |Executed [0-9]|\*\* TEST'
status="${PIPESTATUS[0]}"
set -e
xcrun xcresulttool export attachments --path "$work/result.xcresult" --output-path "$work/attachments" >/dev/null || true
python3 - "$work/attachments" "$screenshots" <<'PYTHON'
import json
import shutil
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
manifest = source / "manifest.json"
if manifest.exists():
    target.mkdir(parents=True, exist_ok=True)
    for test in json.loads(manifest.read_text()):
        for item in test["attachments"]:
            name = item["suggestedHumanReadableName"]
            if name.startswith("stade-") and name.endswith(".png"):
                shutil.copy(source / item["exportedFileName"], target / (name.split("_")[0] + ".png"))
PYTHON
exit "$status"
