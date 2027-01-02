#!/bin/bash
# bash · simulator.sh · sourced by run.sh inside a disposable macOS job.
export EDITOR_REMOTE_QA=1 EDITOR_DISPOSABLE_PHOTOS=1
qa_sdk="$QA_ROOT/.tools/flutter-3.47.6/bin"
qa_app="com.vxtiglitch.metadataeditor"
qa_derived="$QA_ROOT/build/editor/DerivedData"
qa_path="$QA_ROOT/scripts/qa"
qa_failed=0
if ! gem list --local --installed xcodeproj --version 1.28.1 >/dev/null; then
  phase xcodeproj gem install xcodeproj --version 1.28.1 --no-document --user-install
fi
phase flutter bash scripts/editor-bootstrap-flutter.sh
native_suite=1
case "$QA_MODE" in
  Workspace|Reconnect|Admission|Presentation|Places|PickerControl|Documents|Pickers|Journeys|Driven|Workflows|Visual|Video|Keychain|Performance) native_suite=0 ;;
esac
if [[ "$native_suite" == 1 ]]; then swift_controls; fi
if [[ "$QA_MODE" == Workspace ]]; then
  # The Home screen readiness check needs Pillow even on an XCTest-only run.
  phase python-tools python3 -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r scripts/qa/readers.txt
elif [[ "$QA_MODE" == Admission || "$QA_MODE" == Visual ]]; then
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1
  phase independent-tools brew install --quiet ffmpeg
  phase python-tools python3 -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r scripts/qa/readers.txt
else
  readers
fi
cd "$QA_ROOT/editor"
phase dependencies "$qa_sdk/flutter" --suppress-analytics pub get --enforce-lockfile
phase wire python3 "$QA_ROOT/scripts/generate-editor-wire.py" --check --dart "$qa_sdk/dart"
phase format "$qa_sdk/dart" format --output=none --set-exit-if-changed lib test
phase analyze "$qa_sdk/flutter" --suppress-analytics analyze --fatal-infos
entry=test/simulator_flow.dart
runtime="26.2"
if [[ "$QA_MODE" == Workflows ]]; then runtime="18.5"; fi
if [[ "$QA_MODE" == Documents || "$QA_MODE" == Reconnect || ( ( "$QA_MODE" == Presentation || "$QA_MODE" == Driven || "$QA_MODE" == Workspace ) && "$QA_HOST" == macos-26 ) ]]; then runtime="26.5"; fi
driven=0
if [[ "$QA_MODE" == Driven || "$QA_MODE" == Workflows || "$QA_MODE" == Performance ]]; then
  entry=test/qa/drive_main.dart
  driven=1
fi
phase configure "$qa_sdk/flutter" --suppress-analytics build ios --simulator --debug --config-only --no-codesign --target="$entry"
phase sync ruby "$QA_ROOT/scripts/editor-sync-project.rb"
if [[ "$QA_MODE" == Documents || "$QA_MODE" == Presentation || "$QA_MODE" == Places || "$QA_MODE" == Reconnect ]]; then
  destination="$(python3 "$qa_path/simulator_target.py" "$runtime" standard 2>"$QA_PRIVATE/selection.log")"
elif [[ "$QA_MODE" == Visual ]]; then
  case "$QA_LANE" in
    standard) runtime=18.5 ;;
    pro) runtime=26.1 ;;
    max|small) runtime=26.2 ;;
  esac
  destination="$(python3 "$qa_path/simulator_target.py" "$runtime" "$QA_LANE" 2>"$QA_PRIVATE/selection.log")"
else
  destination="$(python3 "$QA_ROOT/scripts/select-simulator.py" "$runtime" 2>"$QA_PRIVATE/selection.log")"
fi
device="${destination##*id=}"
app_path="$qa_derived/Build/Products/Debug-iphonesimulator/Runner.app"
target=(xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug
  -destination "$destination" -derivedDataPath "$qa_derived" -parallel-testing-enabled NO
  -enableCodeCoverage YES FLUTTER_TARGET="$entry" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=-)
# Xcode's scheme instruments Runner but can leave a local Swift package out.
# No package changes leave the isolated compile step, including on failure.
if [[ "$driven" == 1 ]]; then
  (
    cp "$QA_ROOT/Package.swift" "$QA_PRIVATE/manifest.before"
    trap 'cp "$QA_PRIVATE/manifest.before" "$QA_ROOT/Package.swift"' EXIT
    PYTHONPATH="$qa_path" python3 -c 'import line_coverage as c; c.instrument(c.ROOT / "Package.swift")'
    phase compile "${target[@]}" build-for-testing
  )
  cmp "$QA_PRIVATE/manifest.before" "$QA_ROOT/Package.swift"
else
  phase compile "${target[@]}" build-for-testing
fi
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
phase boot xcrun simctl bootstatus "$device" -b
if [[ "$QA_LANE" == upgrade ]]; then
  phase previous-source python3 "$qa_path/upgrade.py" prepare
  (
    cd "$QA_PRIVATE/upgrade/editor"
    phase previous-dependencies "$qa_sdk/flutter" --suppress-analytics pub get --enforce-lockfile --offline
    phase previous-analysis "$qa_sdk/dart" analyze test/qa
    phase previous-configure "$qa_sdk/flutter" --suppress-analytics build ios --simulator --debug --config-only --no-codesign --target="$entry" --no-pub
    phase previous-sync ruby "$QA_PRIVATE/upgrade/scripts/editor-sync-project.rb"
    phase previous-compile xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Debug \
      -destination "$destination" -derivedDataPath "$QA_PRIVATE/previous-build" \
      FLUTTER_TARGET="$entry" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
  )
  phase install xcrun simctl install "$device" "$QA_PRIVATE/previous-build/Build/Products/Debug-iphonesimulator/Runner.app"
  phase previous-version python3 "$qa_path/upgrade.py" initial "$device"
else
  phase install xcrun simctl install "$device" "$app_path"
fi
phase springboard python3 "$qa_path/ready.py" "$device"
phase signature /usr/bin/codesign -d -vvv --entitlements - "$app_path"
phase flutter-info "$qa_sdk/flutter" --suppress-analytics --version --machine
recorder=
stop_record() {
  if [[ -n "$recorder" ]]; then
    if ! kill -INT "$recorder" 2>/dev/null; then qa_failed=1; fi
    if ! wait "$recorder"; then qa_failed=1; fi
    recorder=
  fi
}
trap stop_record EXIT
ui_run() {
  local lane="$1" suite="$2" name="$3"
  local video="$QA_PRIVATE/$lane.mov" bundle="$QA_PRIVATE/$lane.xcresult"
  xcrun simctl io "$device" recordVideo --codec=h264 "$video" > "$QA_PRIVATE/record-$lane.log" 2>&1 &
  recorder=$!
  if ! phase "capture-$lane" python3 "$qa_path/capture_clock.py" "$QA_PRIVATE/record-$lane.log"; then
    stop_record
    qa_failed=1
    return 0
  fi
  local budget=600
  if [[ "$lane" == layout ]]; then budget=825; fi
  phase "$lane" python3 "$qa_path/bounded.py" "$budget" "${target[@]}" "-only-testing:RunnerUITests/$suite/$name" -resultBundlePath "$bundle" test-without-building || qa_failed=1
  stop_record
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/$lane.log" 1 "$name" || qa_failed=1
  phase "screens-$lane" python3 "$qa_path/visual.py" "$lane" || qa_failed=1
}
if [[ "$driven" == 1 ]]; then
  export QA_DEVICE_APP="$app_path"
  stages=(checkpoint restart)
  verify=verify
  if [[ "$QA_MODE" == Workflows ]]; then stages=(workflows); verify=verify-series; fi
  if [[ "$QA_MODE" == Performance ]]; then stages=(profile); verify=verify; fi
  phase drive-seed python3 "$qa_path/driven.py" "$device" "$qa_app" seed
  for lane in "${stages[@]}"; do
    if [[ "$QA_LANE" == upgrade && "$lane" == restart ]]; then
      phase update xcrun simctl install "$device" "$app_path"
      phase current-version python3 "$qa_path/upgrade.py" replace "$device"
    fi
    phase "$lane" python3 "$qa_path/driven.py" "$device" "$qa_app" "$lane" || qa_failed=1
    phase "screens-$lane" python3 "$qa_path/visual.py" "$lane" || qa_failed=1
    if [[ "$qa_failed" == 1 ]]; then break; fi
  done
  if [[ "$qa_failed" == 0 || ( "$QA_MODE" == Performance && -e "$QA_PRIVATE/process.json" ) ]]; then
    phase independent python3 "$qa_path/driven.py" "$device" "$qa_app" "$verify" || qa_failed=1
  fi
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Workspace ]]; then
  # Keep these host-side frames distinct from the UIKit Simulator attachments.
  phase flutter-retry env EDITOR_QA_OUTPUT="$QA_PRIVATE/retry-view" FLUTTER_ROOT="$QA_ROOT/.tools/flutter-3.47.6" \
    "$qa_sdk/flutter" --suppress-analytics test --no-pub --concurrency=1 --reporter expanded \
    --file-reporter=json:"$QA_PRIVATE/retry.events" test/retry_scope_test.dart test/save_journal_outcomes_test.dart test/bridge_contract_test.dart test/handoff_contrast_test.dart test/journal_boundaries_test.dart test/undo_review_test.dart test/saved_input_edges_test.dart || qa_failed=1
  phase retry-panels python3 "$qa_path/retry_stills.py" || qa_failed=1
  phase workspace "${target[@]}" -only-testing:RunnerTests/WorkspaceTests -only-testing:RunnerTests/MapInteractionTests -only-testing:RunnerTests/TransportTests -resultBundlePath "$QA_PRIVATE/workspace.xcresult" test-without-building || qa_failed=1
  phase map-panels python3 "$qa_path/map_stills.py" || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/workspace.log" 60 testColdReopenRestoresSavedDecisionAfterDelayedAutomaticReceipt testLostPermissionAfterZIPPreparationRemovesOnlyStagedArchive testLateGroupCompletionRollsBackWhenLastOutputAlreadyReconciled testAutomaticSaveOnlyCleansItsOwnStagingFile testRetentionIgnoresMalformedLimitsBeforeAnEditorRewrite testOnlyTheUnresolvedAutomaticCopyHasASaveWarning testMismatchedProofBlocksBothReplayAndExportUntilRestored testInvalidSaveHistoryCannotEraseAnEarlierHandoff testMapBridgeAcceptsOnlyACompleteNumericPointOrExplicitlyEmptySelection testLegacyDeliveryNeedsExplicitNullAndCannotConfirmAnotherAttempt testPriorCheckDecisionCannotResolveANewerSaveOfTheSameCopy testVersionSwitchSurvivesLossOfTheFlutterReplyWithoutStaleJobs testVersionSwitchProtectsUnfinishedPlansAndLeavesUnrelatedQueuesAttached testPhotoPromptWaitsForActiveWindowAndRespectsCancellationOrReplacedLease testEditingOrClearingAQueryCancelsItsPendingResult testLargestTextLeavesRoomForAnInteractiveMap testProductionReaderEnforcesBothAnnouncedAndStreamedBounds testBooleanLegacyVersionsAreIsolatedWithoutReplacingPriorCopies testBoundedConfigurationReadersRejectTrailingBytesWrongTypesAndCancellation testPortablePresetEnvelopeBoundsRoundTripWithoutFormattingOverflow testVersionedPresetAndCancellationAreCheckedBeforeAcceptingContent || qa_failed=1
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Visual ]]; then
  case "$QA_LANE" in
    small) level=accessibility-medium; style=dark ;;
    standard) level=large; style=light ;;
    pro) level=extra-extra-extra-large; style=light ;;
    max) level=accessibility-large; style=dark ;;
  esac
  phase appearance xcrun simctl ui "$device" appearance "$style"
  phase text-scale xcrun simctl ui "$device" content_size "$level"
  phase display-ready python3 "$qa_path/ready.py" "$device" display
  ui_run layout LayoutTests testRotationAndAccessibility
  container="$(xcrun simctl get_app_container "$device" "$qa_app" data)"
  if [[ "$container" == */CoreSimulator/Devices/*/data/Containers/Data/Application/* ]]; then
    export QA_VIEW_CLOCK="$container/Library/Caches/editor-launch-clock.json"
  fi
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Presentation ]]; then
  phase seed bash "$qa_path/seed.sh" "$device" "$qa_app"
  ui_run library LaunchTests testDisposableLibraryAccess
  # A missing grant leaves a system prompt over Photos. Keep the UI evidence
  # and fail the prerequisite without presenting a second misleading error.
  if [[ "$qa_failed" != 0 ]] || ! grep -q EDITOR_LIBRARY_ACCESS_OK "$QA_PRIVATE/library.log"; then
    echo "QA_FAIL disposable-library"
    phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
    exit 1
  fi
  phase added python3 "$qa_path/bounded.py" 300 "${target[@]}" "-only-testing:RunnerTests/PhotosFlowTests/testExportForPhotosInfoPanel" -resultBundlePath "$QA_PRIVATE/added.xcresult" test-without-building || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/added.log" 1 testExportForPhotosInfoPanel || qa_failed=1
  phase verify-card python3 "$qa_path/presentation.py" "$device" "$qa_app" || qa_failed=1
  if [[ "$qa_failed" != 0 ]]; then
    echo "QA_FAIL missing-card-output"
    phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
    exit 1
  fi
  phase open-library python3 "$qa_path/bounded.py" 240 xcrun simctl launch "$device" com.apple.mobileslideshow -AppleLanguages '(en)' -AppleLocale en_US
  ui_run gallery PresentationTests testInformationInDisposablePhotos
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Places ]]; then
  phase seed bash "$qa_path/seed.sh" "$device" "$qa_app"
  phase comparator bash "$qa_path/picker-control.sh" "$device"
  ui_run library LaunchTests testDisposableLibraryAccess
  ui_run maps PickerTests testDenyMapCancelAndSaveCopyToPhotos
  phase receipt python3 "$qa_path/bounded.py" 300 "${target[@]}" "-only-testing:RunnerTests/PhotosFlowTests/testSimulatorUserInterfaceSavedExactlyOneCopy" -resultBundlePath "$QA_PRIVATE/receipt.xcresult" test-without-building || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/receipt.log" 1 testSimulatorUserInterfaceSavedExactlyOneCopy || qa_failed=1
  ui_run inspector PickerTests testInspectOriginalAndCompareWithoutProjects
  phase verify-inspector python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" inspector || qa_failed=1
  ui_run movie PickerTests testPhotoVideoToFiles
  phase verify-movie python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" movie || qa_failed=1
  phase grant-location xcrun simctl privacy "$device" grant location "$qa_app"
  # Never extract attachments or record the pin, including on failure.
  phase pin python3 "$qa_path/bounded.py" 600 "${target[@]}" "-only-testing:RunnerUITests/PickerTests/testPrivateMapPinRoundTrip" -resultBundlePath "$QA_PRIVATE/pin.xcresult" test-without-building || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/pin.log" 1 testPrivateMapPinRoundTrip || qa_failed=1
  phase verify-pins python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" pins || qa_failed=1
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Reconnect ]]; then
  phase seed bash "$qa_path/seed.sh" "$device" "$qa_app"
  phase comparator bash "$qa_path/picker-control.sh" "$device"
  phase disconnect python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" disconnect
  phase reset xcrun simctl privacy "$device" reset photos "$qa_app"
  ui_run reconnect PickerTests testLocateMissingOriginalsFromFilesAndPhotosAfterRelaunch
  phase verify-reconnect python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" reconnect || qa_failed=1
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == PickerControl ]]; then
  phase seed bash "$qa_path/seed.sh" "$device" "$qa_app"
  phase comparator bash "$qa_path/picker-control.sh" "$device"
  ui_run external PickerTests testOpenExternal
  ui_run duplicate PickerTests testOpenCopy
  ui_run direct PickerTests testOpenSingle
  ui_run inplace PickerTests testOpenInPlace
  phase providers python3 "$qa_path/provider_log.py" "$device" || qa_failed=1
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" == Keychain ]]; then
  ui_run startup LaunchTests testActivationAfterColdRelaunchAndResume
  ui_run admission JourneyTests testAdmissionAndAppearance
  ui_run renewal PickerTests testInterruptedActivationAndRevocation
  bundle="$QA_PRIVATE/license.xcresult"
  phase license "${target[@]}" -only-testing:RunnerTests/ZlarpLicenseTests -only-testing:RunnerTests/TransportTests -resultBundlePath "$bundle" test-without-building || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/license.log" 32 testRetryDuringDelayedActivationReportsProgressWithoutReposting testProductionReaderEnforcesBothAnnouncedAndStreamedBounds testSavedVerificationReportsCachedThroughOutageThenRecovers testKeychainRoundTripAndColdIdentityWithoutNetwork testMalformedKeychainRecordNeverAllowsAccess || qa_failed=1
  phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
  exit "$qa_failed"
fi
if [[ "$QA_MODE" != Admission ]]; then
  phase seed bash "$qa_path/seed.sh" "$device" "$qa_app"
  phase comparator bash "$qa_path/picker-control.sh" "$device"
  ui_run documents PickerTests testDocumentEditHandoffs
  phase providers python3 "$qa_path/provider_log.py" "$device" || qa_failed=1
  phase verify-documents python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" documents || qa_failed=1
  if [[ "$QA_MODE" == Documents ]]; then
    ui_run recipes PickerTests testPresetFileRoundTrip
    phase verify-recipes python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" recipes || qa_failed=1
    phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
    exit "$qa_failed"
  fi
  ui_run denied PickerTests testDenyThenOpenFiles
  phase reset xcrun simctl privacy "$device" reset photos "$qa_app"
  ui_run limited PickerTests testLimitedAccess
  phase full-reset xcrun simctl privacy "$device" reset photos "$qa_app"
  ui_run library LaunchTests testDisposableLibraryAccess
fi
if [[ "$QA_MODE" != Pickers ]]; then
  if [[ "$QA_MODE" != Admission ]]; then ui_run startup LaunchTests testActivationAfterColdRelaunchAndResume; fi
  ui_run admission JourneyTests testAdmissionAndAppearance
fi
if [[ "$QA_MODE" != Admission ]]; then
  ui_run photos PickerTests testPickPhotosBatch
  phase verify-photos python3 "$qa_path/picker_outputs.py" "$device" "$qa_app" photos || qa_failed=1
  if [[ "$QA_MODE" != Pickers ]]; then ui_run renewal PickerTests testInterruptedActivationAndRevocation; fi
fi
if [[ "$native_suite" == 1 ]]; then
  bundle="$QA_PRIVATE/native.xcresult"
  phase native-tests "${target[@]}" -only-testing:RunnerTests -resultBundlePath "$bundle" test-without-building || qa_failed=1
  phase map-panels python3 "$qa_path/map_stills.py" || qa_failed=1
  phase results python3 "$QA_ROOT/scripts/editor-test-results.py" --result "$bundle" --evidence "$QA_LAB" || qa_failed=1
  phase code-coverage xcrun xccov view --report --json "$bundle" || qa_failed=1
  python3 "$qa_path/require_tests.py" "$QA_PRIVATE/native-tests.log" 174 \
    testChangedWorkingFileBlocksBothSidesOfWriteAndReportsRecovery \
    testRetryDuringDelayedActivationReportsProgressWithoutReposting \
    testColdReopenRestoresSavedDecisionAfterDelayedAutomaticReceipt \
    testLostPermissionAfterZIPPreparationRemovesOnlyStagedArchive \
    testLateGroupCompletionRollsBackWhenLastOutputAlreadyReconciled \
    testRetentionIgnoresMalformedLimitsBeforeAnEditorRewrite \
    testAutomaticSaveOnlyCleansItsOwnStagingFile \
    testOnlyTheUnresolvedAutomaticCopyHasASaveWarning \
    testMismatchedProofBlocksBothReplayAndExportUntilRestored \
    testInvalidSaveHistoryCannotEraseAnEarlierHandoff \
    testStorageAndInspectionFailuresKeepTheirRecoveryActions \
    testMapBridgeAcceptsOnlyACompleteNumericPointOrExplicitlyEmptySelection \
    testLegacyDeliveryNeedsExplicitNullAndCannotConfirmAnotherAttempt \
    testPriorCheckDecisionCannotResolveANewerSaveOfTheSameCopy \
    testVersionSwitchSurvivesLossOfTheFlutterReplyWithoutStaleJobs \
    testVersionSwitchProtectsUnfinishedPlansAndLeavesUnrelatedQueuesAttached \
    testEditingOrClearingAQueryCancelsItsPendingResult \
    testLargestTextLeavesRoomForAnInteractiveMap \
    testProductionReaderEnforcesBothAnnouncedAndStreamedBounds \
    testPublicServiceReaderDistinguishesBadDataFromReachability \
    testRedirectHandlerDeclinesEvenAnHTTPSDestination \
    testSavedVerificationReportsCachedThroughOutageThenRecovers \
    testUnavailableStorageDuringBackoffKeepsRecoveryReason \
    testFailedClearPreservesRecoveryDuringInvalidAndConcurrentSubmissions \
    testUnrecognizedProviderRefusalCannotRetainAccessOrLeakArbitraryReason \
    testMovieAltitudeErrorsOfferSpecificOptionsWithoutRawContext \
    testOpaqueVideoLocationFailureExplainsAltitudeChoiceWithoutLeakingDetail \
    testPhotoPromptWaitsForActiveWindowAndRespectsCancellationOrReplacedLease testDisposablePhotosOriginalEditSaveAndReimport testEditorThroughPlatformChannels testKeychainRoundTripAndColdIdentityWithoutNetwork || qa_failed=1
  # Only materialize raw simulator outputs for independent readers on this runner.
  mv "$QA_PRIVATE/native-tests.log" "$QA_LAB/native-tests.log"
  cd "$QA_ROOT"
  verify_exports --flow
fi
phase device-summary python3 "$qa_path/measure.py" || qa_failed=1
exit "$qa_failed"
