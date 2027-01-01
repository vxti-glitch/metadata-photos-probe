// Dart · metadata_mark.dart · Flutter
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';

/// Continue the native launch storyboard during cold reads. In the app
/// switcher the same cover hides editor contents, keys and activity.
class LaunchCover extends StatelessWidget {
  const LaunchCover({super.key, this.message, this.themed = false});
  final String? message;
  // Stay with the native storyboard until a screen has already been shown.
  final bool themed;

  @override
  Widget build(BuildContext context) {
    final colors = themed ? AppTheme.of(context) : null;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: colors == AppTheme.light
          ? SystemUiOverlayStyle.dark
          : SystemUiOverlayStyle.light,
      child: ColoredBox(
        color: colors?.background ?? const Color(0xFF0B111B),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const Center(child: MetadataMark(size: 96)),
            if (message != null)
              LayoutBuilder(
                builder: (context, box) {
                  final y = box.maxHeight / 2 + 62;
                  return Padding(
                    padding: EdgeInsets.fromLTRB(20, y, 20, 0),
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          SizedBox(
                            width: 112,
                            child: LinearProgressIndicator(
                              color: colors?.accent ?? const Color(0xFF62AFFF),
                              backgroundColor:
                                  colors?.border ?? const Color(0xFF303948),
                              minHeight: 2,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              message!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14,
                                color: colors?.text ?? const Color(0xFFE2E6EF),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}

class MetadataMark extends StatelessWidget {
  const MetadataMark({super.key, this.size = 34});
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(
      size: Size(size, size),
      painter: const MetadataMarkPainter(),
    ),
  );
}

/// Mirrors branding/mark.svg: a clear viewfinder and three metadata rows.
class MetadataMarkPainter extends CustomPainter {
  const MetadataMarkPainter();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 32, size.height / 32);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 32, 32),
        const Radius.circular(8),
      ),
      Paint()..color = const Color(0xFF1C1C1E),
    );
    final stroke = Paint()
      ..color = const Color(0xFFF5F5F7)
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // Stronger corners remain legible in compact app and Settings marks.
    final corners = Path()
      ..moveTo(10, 6)
      ..lineTo(6, 6)
      ..lineTo(6, 10)
      ..moveTo(22, 6)
      ..lineTo(26, 6)
      ..lineTo(26, 10)
      ..moveTo(6, 22)
      ..lineTo(6, 26)
      ..lineTo(10, 26)
      ..moveTo(22, 26)
      ..lineTo(26, 26)
      ..lineTo(26, 22);
    canvas.drawPath(corners, stroke);

    // Crosshairs
    final crossPaint = Paint()
      ..color = const Color(0xFF48484A)
      ..strokeWidth = 0.8
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(16, 3), const Offset(16, 4.5), crossPaint);
    canvas.drawLine(const Offset(16, 27.5), const Offset(16, 29), crossPaint);
    canvas.drawLine(const Offset(3, 16), const Offset(4.5, 16), crossPaint);
    canvas.drawLine(const Offset(27.5, 16), const Offset(29, 16), crossPaint);

    // Telemetry lines
    final linePaint = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round;

    // One strong blue dot anchors evenly spaced rows.
    final dotPaint = Paint()..color = const Color(0xFF0A84FF);
    canvas.drawCircle(const Offset(10, 10), 1.35, dotPaint);
    canvas.drawLine(const Offset(13, 10), const Offset(23, 10), linePaint);

    // Line 2
    final line2Paint = Paint()
      ..color = const Color(0xFFD1D1D6)
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round;
    final dot2Paint = Paint()..color = const Color(0xFF636366);
    canvas.drawCircle(const Offset(10, 16), 0.8, dot2Paint);
    canvas.drawLine(const Offset(13, 16), const Offset(20, 16), line2Paint);

    // Line 3
    final line3Paint = Paint()
      ..color = const Color(0xFF8E8E93)
      ..strokeWidth = 1.65
      ..strokeCap = StrokeCap.round;
    final dot3Paint = Paint()..color = const Color(0xFF48484A);
    canvas.drawCircle(const Offset(10, 22), 0.8, dot3Paint);
    canvas.drawLine(const Offset(13, 22), const Offset(17, 22), line3Paint);

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant MetadataMarkPainter oldDelegate) => false;
}
