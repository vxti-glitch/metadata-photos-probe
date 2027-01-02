#!/bin/bash
# bash · run.sh · disposable GitHub-hosted macOS only. All raw output stays here.
set -euo pipefail
[[ "$(uname)" == Darwin && "$GITHUB_ACTIONS" == true && "$EDITOR_CI_HOST" == github-hosted ]]
[[ "$GITHUB_REF" == refs/heads/codex/metadata-editor-v2-remote-qa ]]
cd "$(dirname "$0")/../.."
export QA_ROOT="$PWD" QA_PRIVATE="$PWD/build/qa-private" QA_LAB="$PWD/build/editor/evidence"
mkdir -p "$QA_PRIVATE" "$QA_LAB"
phase() {
  local name="$1" start=$SECONDS result
  shift
  printf 'Start %s\n' "$name"
  if "$@" > "$QA_PRIVATE/$name.log" 2>&1; then result=0; else result=$?; fi
  printf '%s %d %d\n' "$name" "$result" "$((SECONDS - start))" >> "$QA_PRIVATE/stages"
  printf 'Finish %s with code %d after %ds\n' "$name" "$result" "$((SECONDS - start))"
  return "$result"
}
require_tests() {
  python3 scripts/qa/require_tests.py "$QA_PRIVATE/$1.log" "$2"
}
swift_controls() {
  phase generate python3 -I scripts/editor-video-controls.py
  export EDITOR_SYNTHETIC_READBACK=1 EDITOR_GENERATED_MOVIES=1
  phase engine swift test --enable-code-coverage
  python3 scripts/qa/require_tests.py "$QA_PRIVATE/engine.log" 219 \
    testMoviePinWithExplicitAltitudeRemovalReplacesOpaqueISOLocation \
    testFullGPSReplacementCannotLeaveAnAlternateLocation \
    testVerifyGPSChangesAcrossEverySupportedStore \
    testAltitudeRemovalProofIncludesLegacyAndAlternateTuples \
    testMapPinCannotDiscardAnUnrequestedMovieAltitude \
    testMovieLocationUpdatesKeepUneditedPrecision \
    testMovieCoordinateChangeRetiresStaleFieldsAtMediaScope \
    testMovieLocationScopeAliasesAndExactDecimals \
    testUneditedMovieBytesCannotProveAnUnwrittenEdit \
    testPreviewLocatorPairsAndSecondaryDirectoryRemoval \
    testTinyNonzeroExposureCannotRoundToAnExifZero \
    testMissingStageAndMissingParentLeaveNoDestination \
    testJpegMarkerFillAndUnexpectedMarkersBeforeAScan \
    testMovieWriterRejectsUnknownBrandsUserDataAndDirectories \
    testSharedExifCannotUseReferenceCodesAsImageTypes \
    testSharedExifWithCodedToneMapInputsPreservesReferences \
    testPartialMovieCoordinatesAreRejectedBeforeSerialization \
    testLegacyExifDateConversionMaintainsTimeAndChecksOffsets \
    testNoChangePngCopyAndCameraOnlyPathPreserveSamples \
    testMovieReadbackRefusesMissingAndDuplicateMovieHeaders \
    testRequestedMovieValuesAndRemovalsStayBlockingWithMatchingSamples \
    testMovieSetRetiresCompetingValuesAcrossTrackAndMediaStores \
    testTrackSetRetiresCompetingMovieAndMediaAliases \
    testMovieSetsPreserveSiblingsNormalizeDuplicatesAndRefreshLegacyValues \
    testNestedTrackInspectorRefusesCompetingAliases \
    testPlayableCaptureEditsLeaveNoStaleCameraValuesInAnyScope \
    testMediaMetadataPlaybackProofAcceptsOnlyRequestedItemRetirement \
    testAbsentAltitudeRemovalDoesNotCreateAPoint \
    testAltitudeOnlyRemovalOnPlayableMoviesPreservesBothStreams \
    testRemovingCoordinatesMustExplicitlyRemoveExistingAltitude \
    testDateAndOffsetConsumeTheWholeField \
    testAltitudeNeedsAnExistingOrEditedVideoLocation
  touch "$QA_PRIVATE/swift-complete"
  phase screenshot-control python3 -I scripts/editor-screen-control.py
}
readers() {
  export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1
  phase independent-tools brew install --quiet ffmpeg exiftool
  phase python-tools python3 -m pip install --disable-pip-version-check --require-hashes --only-binary=:all: -r scripts/qa/readers.txt
}
verify_exports() {
  phase independent python3 scripts/qa/verify.py "$QA_LAB" "$@"
  tail -n 1 "$QA_PRIVATE/independent.log" > "$QA_PRIVATE/media.json"
}
case "$QA_LANE" in
 native)
   phase policy python3 scripts/test-build-scripts.py -v
   phase packaging python3 scripts/editor-package-tests.py -v
   swift_controls
   if [[ "$QA_MODE" != Native && "$QA_MODE" != Quick ]]; then
     readers
     verify_exports
   fi
   ;;
 corpus)
   readers
   phase webp brew install --quiet webp
   phase inputs python3 scripts/qa/fixtures.py "$QA_PRIVATE"
   phase controls python3 scripts/qa/corpus.py "$QA_PRIVATE"
   phase requests python3 scripts/qa/field_checks.py
   failed=0
   phase directories swift test -Xswiftc -DEDITOR_REMOTE_CORPUS --filter CompactDirectoryTests || failed=1
   require_tests directories 5 || failed=1
   phase simultaneous swift test -Xswiftc -DEDITOR_REMOTE_CORPUS --filter PNGScreenshotTests/testConcurrent || failed=1
   require_tests simultaneous 2 || failed=1
   phase mirrors swift test -Xswiftc -DEDITOR_REMOTE_CORPUS --filter PNGScreenshotTests/testTextMirrors || failed=1
   require_tests mirrors 2 || failed=1
   phase transactions swift test -Xswiftc -DEDITOR_REMOTE_CORPUS --filter HostedCorpusTests || failed=1
   python3 scripts/qa/require_tests.py "$QA_PRIVATE/transactions.log" 4 testNumericAndTextBoundariesOnUnmodifiedSources testIndividualScreenshotFields testFileTransactionsAcrossIndependentFormats testEveryDeclaredFieldThroughRepeatedFileTransactions || failed=1
   phase readback python3 scripts/qa/transactions.py || failed=1
   exit "$failed"
   ;;
 sanitizers) source scripts/qa/diagnostics.sh ;;
 simulator|reconnect|presentation|provider|places|series|interruption|upgrade|profile|standard|small|pro|max) source scripts/qa/simulator.sh ;;
 release) source scripts/qa/release.sh ;;
 *) exit 2 ;;
esac
