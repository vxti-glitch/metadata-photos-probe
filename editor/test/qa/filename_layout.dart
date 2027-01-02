// Dart · filename_layout.dart · Flutter · displayed names and spoken names
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void checkExtension(WidgetTester tester, String value) {
  final finder = find.byWidgetPredicate(
    (item) => item is Text && (item.semanticsLabel ?? item.data) == value,
  );
  expect(finder, findsOneWidget);
  final glyphs = find.descendant(of: finder, matching: find.byType(RichText));
  final p = tester.renderObject<RenderParagraph>(glyphs);
  final printed = p.text.toPlainText(includeSemanticsLabels: false);
  final dot = value.lastIndexOf('.');
  expect(p.didExceedMaxLines, isFalse);
  if (dot <= 0 || dot == value.length - 1) {
    expect(printed, value);
    return;
  }
  expect(
    printed,
    anyOf(value, '${value.substring(0, dot)}\u200b${value.substring(dot)}'),
  );
  final parts = p.getBoxesForSelection(
    TextSelection(
      baseOffset: printed.lastIndexOf('.'),
      extentOffset: printed.length,
    ),
  );
  expect(
    parts.map((box) => box.top.round()).toSet(),
    hasLength(1),
    reason: 'The extension of $value stays together.',
  );
}
