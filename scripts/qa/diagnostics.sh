#!/bin/bash
# bash · diagnostics.sh · bound build and execution separately on disposable runners.
qa_failed=0
run_instrument() {
  local tool="$1" path="$RUNNER_TEMP/instrument-$1" code=0
  phase "build-$tool" python3 scripts/qa/bounded.py 280 swift build --build-tests --scratch-path "$path" --disable-swift-testing --sanitize="$tool" || return 1
  phase "$tool" python3 scripts/qa/bounded.py 165 swift test --skip-build --scratch-path "$path" --disable-swift-testing --enable-xctest --sanitize="$tool" \
    --filter 'ProbeCoreTests/test(DateOnlyItemGeneratedByImageIO|EditorPhotoReadbackSamples|OnlyTheCompleteDatePacket|ImageIOBylineMirrors|JPEGWithoutMetadataHandlesNewTextProperties|JPEGUnselectedXMPStaysPartOfThePreservationCheck|JPEGCaptionProofRequiresOneExactStoredDescription)|ProbeCoreTests/testExistingEXIFRequiresExactGPSReferencesEvenAtZero|ExtendedImageEvidenceTests|PNGScreenshotTests|ExclusiveOutputTests|CompactDirectoryTests|FullMetadataTests|LocationAndContainerTests|IntegrityPolicyTests|MetadataIdentityTests|StoredMediaArchiveTests|RetainedMetadataDiagnosticsTests' || code=1
  python3 scripts/qa/require_tests.py "$QA_PRIVATE/$tool.log" 28 || code=1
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
