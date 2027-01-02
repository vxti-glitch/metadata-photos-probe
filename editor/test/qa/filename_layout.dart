// Dart · filename_layout.dart · Flutter · displayed names and spoken names
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void checkExtension(WidgetTester tester, String value, {Finder? within}) {
  final match = find.byWidgetPredicate(
    (item) =>
        item is Text &&
        (item.semanticsLabel ?? item.data ?? item.textSpan?.toPlainText()) ==
            value,
  );
  final finder = within == null
      ? match
      : find.descendant(of: within, matching: match);
  expect(finder, findsOneWidget);
  final glyphs = find.descendant(of: finder, matching: find.byType(RichText));
  final p = tester.renderObject<RenderParagraph>(glyphs);
  final printed = p.text.toPlainText(includeSemanticsLabels: false);
  final firstLine = value.split('\n').first;
  final dot = firstLine.lastIndexOf('.');
  expect(p.didExceedMaxLines, isFalse);
  if (dot <= 0 || dot == firstLine.length - 1) {
    expect(printed, value);
    return;
  }
  expect(
    printed,
    anyOf(value, '${value.substring(0, dot)}\u200b${value.substring(dot)}'),
  );
  final filename = printed.split('\n').first;
  final parts = p.getBoxesForSelection(
    TextSelection(
      baseOffset: filename.lastIndexOf('.'),
      extentOffset: filename.length,
    ),
  );
  expect(
    parts.map((box) => box.top.round()).toSet(),
    hasLength(1),
    reason: 'The extension of $value stays together.',
  );
}
