# Metadata Editor 2.0 for iPhone

This branch is for qualification. The app edits a separate copy of each selected file. The original source remains in place. The minimum deployment target is iOS 17. A Zlarp license and periodic connectivity are required for the app.

## First edit

1. Select a photo or video from Photos or Files. Choose multiple files for a batch. Use Inspect for a read-only report. Photos originals and compatible edited renditions are distinct choices. A Live Photo can be inspected as a pair. Editing the pair is unsupported.
2. Check the automatically prepared changes, phone, camera and location. Open Manual editing for individual fields, filename options, saved presets or removal. Unknown hardware values are never inferred from an unrelated phone. The catalog contains 44 profiles and 151 camera choices. The optional illustrations explain lens positions.
3. Choose Review changes for a field-level comparison. One file opens with its values visible. Open individual batch rows to see differences or change a file. Common compatible values are shared by default. Each output gets its own reserved name. A retry uses the reviewed values.
4. Create the copy. If a batch stops, reopen it from Home or history. Resume waiting files or retry only the affected rows. Check the destination before repeating an uncertain external save.
5. Check the results. Save to Files, explicitly add a new asset to Photos, or hand a copy to another app. Optional instructions describe importing a file into iCloud Photos through Safari where supported. A Files receipt proves that destination only. Photos controls its own presentation and attribution.

Settings includes appearance, defaults, history, storage, presets, license help, diagnostics and upgrade information. Review support information before sharing. Never include real licenses, signed URLs, signing keys or private media in issues, fixtures or build logs.

## Boundaries and source map

- [Flutter](lib/) owns navigation, review, the draft and recovery controls. [Workspace](lib/workspace/) separates generation and date rules, file selection, batches, inspection, receipts, presets and settings. [Tests](test/) use controlled fixtures and injected bridges.
- [iOS](ios/Runner/) owns picker operations, file references, protected storage, Keychain and export. A versioned SQLite ledger coordinates jobs and save receipts. Migration keeps the prior workspace available for recovery. Inspect missing or damaged records individually before starting over.
- [ProbeCore](../Sources/ProbeCore/) contains the shared native media engine. The native registry controls editable fields for JPEG, HEIC, PNG, MOV and MP4. Supported inputs depend on their contents. Unknown structures can limit writes or prevent an output. Preview images are for display only.
- Source dimensions, codec, frame rate, audio, HDR and orientation come from the media. A metadata change never upgrades them. Requested edits and media integrity are checked separately. A known mismatch prevents delivery. Limited evidence requires review. A failed requested removal blocks the copy. Extra proprietary information can remain outside the supported fields.
- [Bridge generator](../scripts/generate-editor-wire.py) keeps the Dart and Swift workspace contract in sync. [Native tests](ios/RunnerTests/) cover ledger, provider, persistence and license behavior with isolated fixtures. The [Swift package tests](../Tests/ProbeCoreTests/) exercise the media engine. Older probe and 0.x material is historical.

## Development checks

Use the pinned Flutter 3.47.6 checkout with Dart 3.13.5. Run from this directory. Add `--offline` to `pub get` for a prepared local cache.

```sh
flutter --suppress-analytics pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter --suppress-analytics analyze --fatal-infos --no-pub
flutter --suppress-analytics test --no-pub
python ../scripts/generate-editor-wire.py --check
```

From the repository root, run `python scripts/editor-package-tests.py` and `python scripts/test-build-scripts.py`. On an authorized Mac, follow [the editor workflow](../.github/workflows/ios-editor.yml) and [build script](../scripts/build-editor-macos.sh) with Xcode 26.2 build 17C52 and its iOS 26.2 SDK. The workflow records the exact source revision, dependency hashes, XCTest evidence, simulator launch, arm64 archive and unsigned package checksums.

## Release gates

`Metadata-Editor-UNSIGNED-NOT-INSTALLABLE.ipa` is input to a separate authorized signing process. Preserve the installed app and back up data before considering an upgrade. Check the effective bundle ID, signing team and Keychain access group against the prior installation. The source identifier is `com.vxtiglitch.metadataeditor`. A change to the installed identity can break access to saved data.

Use a physical iPhone to validate launch, activation, migration, multi-file recovery, large imports, every intended export route and the actual Photos displays. Reinspect exported copies independently. Keep signed installation, physical acceptance and approval to distribute as separate decisions.
