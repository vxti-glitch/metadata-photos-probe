// Dart · handoff_contrast_test.dart · Flutter iOS · repaints after a provider returns
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart';

import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final dark in [false, true]) {
    testWidgets('Filled actions stay legible during delivery dark $dark', (
      t,
    ) async {
      configure(
        t,
        displays[1],
        dark: dark,
        scale: 1,
        reduce: false,
        bold: false,
        index: 1,
      );
      final layer = GlobalKey();
      final available = ValueNotifier(false);
      addTearDown(available.dispose);
      var count = 0;
      await t.pumpWidget(
        RepaintBoundary(
          key: layer,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme(),
            darkTheme: AppTheme.darkTheme(),
            home: Scaffold(
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: available,
                    builder: (_, enabled, _) => Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(
                          onPressed: enabled ? () => count++ : null,
                          icon: const Icon(Icons.folder_shared_outlined),
                          label: const Text('Export to Files'),
                        ),
                        const SizedBox(height: 18),
                        MainAction(
                          label: 'Retry this edit',
                          icon: Icons.refresh,
                          onPressed: enabled ? () => count++ : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final issues = <String>[];
      final surface = dark
          ? AppTheme.dark.background
          : AppTheme.light.background;
      for (final enabled in [true, false]) {
        available.value = enabled;
        await t.pump();
        var last = 0;
        for (final ms in [0, 16, 32, 64, 96, 128, 160, 192, 240]) {
          if (ms > last) {
            await t.pump(Duration(milliseconds: ms - last));
          }
          last = ms;
          for (final label in ['Export to Files', 'Retry this edit']) {
            final title = find.text(label);
            final scope = find.ancestor(
              of: title,
              matching: find.byType(FilledButton),
            );
            final button = t.widget<FilledButton>(scope);
            expect(button.enabled, enabled);
            final body = t.widget<Material>(
              find.descendant(of: scope, matching: find.byType(Material)).first,
            );
            final background = Color.alphaBlend(body.color!, surface);
            final foreground = Color.alphaBlend(
              DefaultTextStyle.of(t.element(title)).style.color!,
              background,
            );
            final a = background.computeLuminance() + .05;
            final b = foreground.computeLuminance() + .05;
            final ratio = a > b ? a / b : b / a;
            if (ratio < 4.5) {
              issues.add(
                '$label enabled=$enabled at ${ms}ms (${ratio.toStringAsFixed(2)})',
              );
            }
          }
          if (ms == 16 &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(
              t,
              layer,
              'contrast-${dark ? 3 : 2}-${enabled ? 1 : 0}',
              folder: 'states',
            );
          }
        }
        await t.tap(find.text('Export to Files'));
        await t.pumpAndSettle();
        expect(count, 1);
      }
      expect(t.takeException(), isNull);
      expect(issues, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
