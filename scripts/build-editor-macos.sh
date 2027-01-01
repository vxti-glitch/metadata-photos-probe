#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
[[ "$(uname -s)" == Darwin ]] || { printf '%s\n' 'Flutter iOS compilation requires macOS and Xcode.' >&2; exit 1; }
task_build="$task_root/build/editor"
mkdir -p "$task_build/evidence"
# GitHub and local releases use the exact Apple toolchain tested on this branch.
# The older, separately configured Codemagic lane remains independent.
if [[ -n "${CM_BUILD_ID:-}" && -z "${GITHUB_ACTIONS:-}" ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
  task_expected_xcode='16.4'
  task_expected_sdk='18.5'
  task_expected_build='16F6'
  task_expected_swift='6.1.2'
else
  task_expected_xcode='26.2'
  task_expected_sdk='26.2'
  task_expected_build='17C52'
  task_expected_swift='6.2.3'
  for app in /Applications/Xcode_26.2.app /Applications/Xcode-26.2.app; do
    if [[ -d "$app/Contents/Developer" ]]; then
      export DEVELOPER_DIR="$app/Contents/Developer"
      break
    fi
  done
  export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
fi
task_toolchain="$(xcodebuild -version)"
if [[ "$task_toolchain" != "Xcode $task_expected_xcode"$'\n'"Build version $task_expected_build" ||
      "$(xcrun --sdk iphoneos --show-sdk-version)" != "$task_expected_sdk" ||
      "$(xcrun --sdk iphonesimulator --show-sdk-version)" != "$task_expected_sdk" ||
      "$(xcrun swift --version 2>&1)" != *"Apple Swift version $task_expected_swift "* ]]; then
  printf 'Unexpected Apple toolchain. Require Xcode %s (%s), Swift %s and iOS SDK %s.\n' \
    "$task_expected_xcode" "$task_expected_build" "$task_expected_swift" "$task_expected_sdk" >&2
  exit 1
fi
{
  date -u '+UTC %Y-%m-%dT%H:%M:%SZ'
  git rev-parse HEAD
  sw_vers
  uname -m
  printf 'Selected DEVELOPER_DIR=%s\n' "$DEVELOPER_DIR"
  xcodebuild -version
  xcodebuild -showsdks
  swift --version
  ruby --version
  if ! gem list --local --installed xcodeproj --version 1.28.1 >/dev/null; then
    gem install xcodeproj --version 1.28.1 --no-document --user-install
  fi
  ruby -e 'gem "xcodeproj", "= 1.28.1"; require "xcodeproj"; puts "xcodeproj #{Xcodeproj::VERSION}"'
  printf 'SDK %s\n' "$task_expected_sdk"
  xcrun simctl list devices available
} > "$task_build/evidence/toolchain.txt" 2>&1
cat "$task_build/evidence/toolchain.txt"
bash scripts/editor-bootstrap-flutter.sh 2>&1 | tee "$task_build/evidence/flutter-bootstrap.log"
task_flutter="$task_root/.tools/flutter-3.47.6/bin/flutter"
task_dart="$task_root/.tools/flutter-3.47.6/bin/dart"
"$task_flutter" --suppress-analytics --version --machine > "$task_build/evidence/flutter-version.json"
python3 scripts/test-build-scripts.py 2>&1 | tee "$task_build/evidence/signing-policy-tests.log"
python3 scripts/editor-package-tests.py 2>&1 | tee "$task_build/evidence/editor-packaging-tests.log"
# Standalone Intel and alternate lanes keep the original Swift-generated suite.
if [[ "$(uname -m)" == arm64 && "$task_expected_sdk" == 26.2 ]]; then
  python3 -I scripts/editor-video-controls.py 2>&1 | tee "$task_build/evidence/video-controls.log"
  export EDITOR_GENERATED_MOVIES=1
else
  unset EDITOR_GENERATED_MOVIES
fi
EDITOR_SYNTHETIC_READBACK=1 swift test 2>&1 | tee "$task_build/evidence/core-tests.log"
for sample in jpeg heic png png-removed mov mov-removed mp4 mp4-removed; do
  extension="${sample%%-*}"
  for file in "$sample.json" "$sample-source.$extension" "$sample-copy.$extension"; do
    [[ -s "$task_build/evidence/readback/$file" ]] || { printf 'Missing generated sample %s\n' "$file" >&2; exit 1; }
  done
done
if [[ "${EDITOR_GENERATED_MOVIES:-}" == 1 ]]; then
  for file in portrait20.mp4 variable44.mp4 two-tracks.mp4 pq10.mov prores.mov audio-first.mp4; do
    sample="${file%.*}"
    extension="${file##*.}"
    for output in "$sample.json" "$sample-source.$extension" "$sample-copy.$extension"; do
      [[ -s "$task_build/evidence/readback/$output" ]] || { printf 'Missing video output %s\n' "$output" >&2; exit 1; }
    done
  done
fi
python3 -I scripts/editor-screen-control.py
cd "$task_root/editor"
"$task_flutter" --suppress-analytics pub get --enforce-lockfile 2>&1 | tee "$task_build/evidence/dependency-resolution.log"
python3 "$task_root/scripts/generate-editor-wire.py" --check --dart "$task_dart"
"$task_dart" format --output=none --set-exit-if-changed lib test 2>&1 | tee "$task_build/evidence/flutter-format.log"
"$task_flutter" --suppress-analytics analyze --fatal-infos 2>&1 | tee "$task_build/evidence/flutter-analysis.log"
TZ=America/New_York "$task_flutter" --suppress-analytics test --dart-define=REQUIRE_DST=true --reporter expanded 2>&1 | tee "$task_build/evidence/flutter-tests.log"
# Generates the current Flutter framework and local plugin package before Xcode resolves it.
"$task_flutter" --suppress-analytics build ios --simulator --debug --config-only --no-codesign --target=test/simulator_flow.dart 2>&1 | tee "$task_build/evidence/flutter-ios-configuration.log"
# Exercise PhotoKit only on the hosted CI machine's disposable simulator.
unset EDITOR_DISPOSABLE_PHOTOS
if [[ "${GITHUB_ACTIONS:-}" == true && "${EDITOR_CI_HOST:-}" == github-hosted && "${EDITOR_GENERATED_MOVIES:-}" == 1 ]]; then
  export EDITOR_DISPOSABLE_PHOTOS=1
fi
ruby "$task_root/scripts/editor-sync-project.rb" 2>&1 | tee "$task_build/evidence/project-sync.log"
task_destination="$(python3 "$task_root/scripts/select-simulator.py" "$task_expected_sdk" 2>"$task_build/evidence/simulator.txt")"
cat "$task_build/evidence/simulator.txt"
# Serial execution ensures the host, permission grant and tests use the same simulator.
task_simulator_id="${task_destination##*id=}"
task_simulator_app="$task_build/DerivedData/Build/Products/Debug-iphonesimulator/Runner.app"
task_xcode=(xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug
  -destination "$task_destination" -derivedDataPath "$task_build/DerivedData" -parallel-testing-enabled NO
  FLUTTER_TARGET=test/simulator_flow.dart CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-)
task_test_action=test
task_access_status=0
if [[ "${EDITOR_DISPOSABLE_PHOTOS:-}" == 1 ]]; then
  "${task_xcode[@]}" build-for-testing 2>&1 | tee "$task_build/evidence/native-compile.log"
  xcrun simctl bootstatus "$task_simulator_id" -b
  xcrun simctl install "$task_simulator_id" "$task_simulator_app"
  # Respond to the expected PhotoKit prompt on the throwaway simulator. A
  # successful simctl grant can still leave readWrite undetermined on iOS 26.
  task_access_test=RunnerUITests/LaunchTests/testDisposableLibraryAccess
  set +e
  "${task_xcode[@]}" "-only-testing:$task_access_test" test-without-building \
    2>&1 | tee "$task_build/evidence/permission-tests.log"
  task_access_status=${PIPESTATUS[0]}
  set -e
  # Still collect all the other test evidence on an access failure.
  task_xcode+=("-skip-testing:$task_access_test")
  task_test_action=test-without-building
fi
set +e
"${task_xcode[@]}" -resultBundlePath "$task_build/NativeTests.xcresult" "$task_test_action" \
  2>&1 | tee "$task_build/evidence/native-tests.log"
task_native_status=${PIPESTATUS[0]}
set -e
printf '%s\n' "$task_native_status" > "$task_build/evidence/native-test-exit.txt"
python3 "$task_root/scripts/editor-test-results.py" --result "$task_build/NativeTests.xcresult" \
  --evidence "$task_build/evidence" 2>&1 | tee "$task_build/evidence/native-test-diagnostics.txt" || true
[[ "$task_native_status" == 0 ]] || exit "$task_native_status"
if [[ "${EDITOR_DISPOSABLE_PHOTOS:-}" == 1 ]]; then
  [[ "$task_access_status" == 0 ]] && grep -Eq 'testDisposableLibraryAccess.*passed' "$task_build/evidence/permission-tests.log" || {
    printf '%s\n' 'Simulator library access test did not pass.' >&2
    exit 1
  }
  grep -Fq 'EDITOR_FIXTURES_OK 12' "$task_build/evidence/native-tests.log" || {
    printf '%s\n' 'Synthetic fixture readback did not pass.' >&2
    exit 1
  }
  [[ -s "$task_build/evidence/editor-flow.json" ]] || { printf '%s\n' 'Missing exported editor test data.' >&2; exit 1; }
fi
# Never ship an archive if the actual Flutter-to-native customer journey was skipped.
grep -Eq 'testEditorThroughPlatformChannels.*passed' "$task_build/evidence/native-tests.log" || {
  printf '%s\n' 'Editor channel journey did not pass.' >&2
  exit 1
}
if [[ "${EDITOR_DISPOSABLE_PHOTOS:-}" == 1 ]]; then
  grep -Eq 'testDisposablePhotosOriginalEditSaveAndReimport.*passed' "$task_build/evidence/native-tests.log" || {
    printf '%s\n' 'PhotoKit round trip did not pass.' >&2
    exit 1
  }
fi
[[ -d "$task_simulator_app" ]] || { printf '%s\n' 'Simulator test build did not produce the editor app.' >&2; exit 1; }
if ! xcrun simctl list devices booted | grep -Fq "$task_simulator_id"; then
  xcrun simctl boot "$task_simulator_id"
fi
xcrun simctl bootstatus "$task_simulator_id" -b
xcrun simctl install "$task_simulator_id" "$task_simulator_app"
task_launch="$(xcrun simctl launch "$task_simulator_id" com.vxtiglitch.metadataeditor)"
printf '%s\n' "$task_launch" | tee "$task_build/evidence/simulator-launch.txt"
# Allow first-frame rendering; a screenshot documents simulator UI, never Photos provenance.
sleep 5
xcrun simctl spawn "$task_simulator_id" launchctl list | grep -F com.vxtiglitch.metadataeditor > "$task_build/evidence/simulator-running.txt"
xcrun simctl io "$task_simulator_id" screenshot "$task_build/evidence/simulator-editor.png"
"$task_flutter" --suppress-analytics build ipa --release --no-codesign --target=lib/main.dart 2>&1 | tee "$task_build/evidence/unsigned-archive.log"
cd "$task_root"
python3 scripts/editor-package.py --archive editor/build/ios/archive/Runner.xcarchive --output build/editor
git archive --format=zip --output="$task_build/Metadata-Editor-source.zip" HEAD
python3 scripts/editor-package.py --manifest-only --output build/editor
