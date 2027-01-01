#!/bin/bash
# bash · picker-control.sh · UIKit-only comparator on an isolated GitHub simulator.
set -euo pipefail
[[ "$EDITOR_CI_HOST" == github-hosted && ( "$QA_LANE" == simulator || "$QA_LANE" == provider || "$QA_LANE" == places || "$QA_LANE" == reconnect ) && "$EDITOR_REMOTE_QA" == 1 ]]
[[ "$GITHUB_ACTIONS" == true && "$GITHUB_REF" == refs/heads/codex/metadata-editor-v2-remote-qa ]]
[[ "$1" =~ ^[a-fA-F0-9-]{36}$ ]]
case "$QA_MODE" in
  PickerControl|Places|Reconnect|Documents|Simulator|Pickers|Journeys) ;;
  *) exit 1 ;;
esac
root="$QA_PRIVATE/PickerControl.app"
mkdir "$root"
python3 - "$root/Info.plist" <<'PY'
from pathlib import Path
import sys, plistlib
Path(sys.argv[1]).write_bytes(plistlib.dumps(dict(
    CFBundleExecutable="PickerControl", CFBundleName="PickerControl",
    CFBundleDisplayName="Picker Lab", CFBundlePackageType="APPL",
    CFBundleIdentifier="io.local.fixture.PickerControl", CFBundleVersion="1",
    CFBundleShortVersionString="1.0", MinimumOSVersion="17.0",
    UILaunchScreen={}, UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes":False},
    UIFileSharingEnabled=True, LSSupportsOpeningDocumentsInPlace=True,
    CFBundleSupportedPlatforms=["iPhoneSimulator"], UIDeviceFamily=[1],
)))
PY
sdk="$(xcrun --sdk iphonesimulator --show-sdk-path)"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -sdk "$sdk" \
  -target "$(uname -m)-apple-ios17.0-simulator" "$QA_ROOT/scripts/qa/PickerControl.swift" \
  -o "$root/PickerControl"
codesign -s - "$root"
xcrun simctl install "$1" "$root"
data="$(xcrun simctl get_app_container "$1" io.local.fixture.PickerControl data)"
[[ -d "$data" && "$data" == */CoreSimulator/Devices/"$1"/data/Containers/Data/Application/* ]]
mkdir -p "$data/Documents"
cp -n "$QA_PRIVATE/picker/Canvas.png" "$data/Documents/TestCard.png"
if [[ "$QA_MODE" == Documents ]]; then
  PYTHONPATH="$QA_ROOT/scripts/qa" python3 - "$data/Documents/RecipeKit.json" <<'PY'
import picker_outputs, sys
with open(sys.argv[1], "xb") as handle:
    handle.write(picker_outputs.recipe_bytes())
PY
fi
if [[ "$QA_MODE" == Places || "$QA_MODE" == Reconnect ]]; then
  cp -n "$QA_PRIVATE/picker/Motion.mp4" "$data/Documents/TestFilm.mp4"
fi
echo "QA_CHECK picker-control-built"
