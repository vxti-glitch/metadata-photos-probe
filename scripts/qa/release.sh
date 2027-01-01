#!/bin/bash
# bash · release.sh · isolated device compilation with production entrypoint only.
unset EDITOR_REMOTE_QA EDITOR_DISPOSABLE_PHOTOS EDITOR_GENERATED_MOVIES EDITOR_SYNTHETIC_READBACK
qa_sdk="$QA_ROOT/.tools/flutter-3.47.6/bin"
if ! gem list --local --installed xcodeproj --version 1.28.1 >/dev/null; then
  phase xcodeproj gem install xcodeproj --version 1.28.1 --no-document --user-install
fi
phase flutter bash scripts/editor-bootstrap-flutter.sh
phase flutter-info "$qa_sdk/flutter" --suppress-analytics --version --machine
cd "$QA_ROOT/editor"
phase dependencies "$qa_sdk/flutter" --suppress-analytics pub get --enforce-lockfile
phase configure "$qa_sdk/flutter" --suppress-analytics build ios --release --config-only --no-codesign --target=lib/main.dart
phase sync ruby "$QA_ROOT/scripts/editor-sync-project.rb"
phase archive python3 "$QA_ROOT/scripts/qa/bounded.py" 900 "$qa_sdk/flutter" --suppress-analytics build ipa --release --no-codesign --target=lib/main.dart
cd "$QA_ROOT"
phase package python3 -I scripts/editor-package.py --archive editor/build/ios/archive/Runner.xcarchive --output build/editor
phase release-checks python3 -I scripts/qa/release.py
