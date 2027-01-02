#!/bin/bash
# bash · diagnostics.sh · bound build and execution separately on disposable runners.
qa_failed=0
phase generate python3 -I scripts/editor-video-controls.py
export EDITOR_SYNTHETIC_READBACK=1 EDITOR_GENERATED_MOVIES=1
readers
run_instrument() {
  local tool="$1" path="$RUNNER_TEMP/instrument-$1" code=0
  phase "build-$tool" python3 scripts/qa/bounded.py 360 swift build --build-tests --scratch-path "$path" --disable-swift-testing --sanitize="$tool" || return 1
  phase "$tool" python3 scripts/qa/bounded.py 420 swift test --skip-build --scratch-path "$path" --disable-swift-testing --enable-xctest --sanitize="$tool" || code=1
  python3 scripts/qa/require_tests.py "$QA_PRIVATE/$tool.log" 219 \
    testMoviePinWithExplicitAltitudeRemovalReplacesOpaqueISOLocation \
    testFullGPSReplacementCannotLeaveAnAlternateLocation \
    testVerifyGPSChangesAcrossEverySupportedStore \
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
    testExtendedReadbackOfGeneratedMovies testMovieLocationUpdatesKeepUneditedPrecision || code=1
  # Both instruments use the same generated inputs. Never let the second
  # suite validate the first suite's files or overwrite its receipts.
  if [[ -d "$QA_LAB/readback" && ! -e "$QA_PRIVATE/$tool" ]]; then
    mkdir "$QA_PRIVATE/$tool" || return 1
    mv "$QA_LAB/readback" "$QA_PRIVATE/$tool/readback" || return 1
    phase "read-$tool" python3 scripts/qa/verify.py "$QA_PRIVATE/$tool" || code=1
  else
    code=1
  fi
  phase "inspect-$tool" python3 scripts/qa/sanitizers.py "$tool" "$path" || code=1
  return "$code"
}
for tool in address thread; do
  run_instrument "$tool" || qa_failed=1
done
# Match Xcode to this Swift-only target. A compiler rejection is a
# capability result, never counted as instrumentation.
phase undefined-probe python3 scripts/qa/undefined.py || qa_failed=1
if [[ -f "$QA_PRIVATE/undefined-enabled" ]]; then
  run_instrument undefined || qa_failed=1
fi
exit "$qa_failed"
