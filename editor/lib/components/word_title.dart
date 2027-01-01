// Dart · word_title.dart · iOS Flutter · respect Dynamic Type up to a whole word.
import 'package:flutter/material.dart';

/// Wrap at word boundaries before fitting the longest word on compact screens.
class WordTitle extends StatelessWidget {
  const WordTitle(this.text, {super.key, required this.style, this.align});
  final String text;
  final TextStyle style;
  final TextAlign? align;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context);
      var effective = DefaultTextStyle.of(context).style.merge(style);
      if (MediaQuery.boldTextOf(context)) {
        effective = effective.merge(
          const TextStyle(fontWeight: FontWeight.bold),
        );
      }
      final size = effective.fontSize ?? 14;
      final measure = TextPainter(
        text: TextSpan(text: text, style: effective),
        textDirection: Directionality.of(context),
        textScaler: scale,
        locale: Localizations.maybeLocaleOf(context),
      )..layout();
      final widest = measure.minIntrinsicWidth.ceilToDouble();
      measure.dispose();
      return Text(
        text,
        style: style,
        textAlign: align,
        textScaler: widest > box.maxWidth && box.maxWidth > 0
            ? TextScaler.linear(
                scale.scale(size) / size * box.maxWidth / widest * .99,
              )
            : scale,
      );
    },
  );
}
