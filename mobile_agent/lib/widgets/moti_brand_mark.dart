import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// Vector brand mark for Moti.
///
/// Renders a crisp obsidian-indigo squircle badge featuring the kinetic "M"
/// motion ribbon (ice-blue -> electric-violet -> warm coral/gold) and crown
/// play-spark via [CustomPaint], with zero async asset-loading flicker.
class MotiBrandMark extends StatelessWidget {
  const MotiBrandMark({
    super.key,
    this.size = 28,
    this.showWordmark = false,
  });

  final double size;
  final bool showWordmark;

  @override
  Widget build(BuildContext context) {
    final mark = SizedBox.square(
      dimension: size,
      child: const CustomPaint(
        painter: _MotiBrandMarkPainter(),
      ),
    );

    if (!showWordmark) {
      return Semantics(
        label: 'Moti',
        image: true,
        child: mark,
      );
    }

    final fontSize = (size * 0.68).clamp(13.0, 36.0);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        mark,
        SizedBox(width: (size * 0.30).clamp(6.0, 14.0)),
        Text(
          'Moti',
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            height: 1.0,
          ),
        ),
      ],
    );
  }
}

class _MotiBrandMarkPainter extends CustomPainter {
  const _MotiBrandMarkPainter();

  static const double _designSize = 512;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    canvas.save();
    canvas.scale(size.width / _designSize, size.height / _designSize);

    const bounds = Rect.fromLTWH(0, 0, _designSize, _designSize);
    final squircle = RRect.fromRectAndRadius(
      bounds,
      const Radius.circular(116),
    );
    canvas.clipRRect(squircle);

    _paintBackdrop(canvas, bounds);
    _paintRibbonEmblem(canvas);
    _paintPlaySpark(canvas);
    _paintMotionArcAndRim(canvas);

    canvas.restore();
  }

  void _paintBackdrop(Canvas canvas, Rect bounds) {
    final basePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment(-0.86, -0.90),
        end: Alignment(0.86, 0.90),
        colors: [
          Color(0xFF1B1B3B),
          Color(0xFF121228),
          Color(0xFF0B0B1A),
        ],
        stops: [0.0, 0.48, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, basePaint);

    _drawRadialGlow(
      canvas,
      center: const Offset(132, 148),
      radius: 230,
      colors: const [
        Color(0x4056CCF2),
        Color(0x1056CCF2),
        Color(0x0056CCF2),
      ],
      stops: const [0.0, 0.55, 1.0],
    );
    _drawRadialGlow(
      canvas,
      center: const Offset(256, 326),
      radius: 220,
      colors: const [
        Color(0x4D8B5CF6),
        Color(0x148B5CF6),
        Color(0x008B5CF6),
      ],
      stops: const [0.0, 0.60, 1.0],
    );
    _drawRadialGlow(
      canvas,
      center: const Offset(384, 190),
      radius: 200,
      colors: const [
        Color(0x33FF6B6B),
        Color(0x12F5C26B),
        Color(0x00FF6B6B),
      ],
      stops: const [0.0, 0.55, 1.0],
    );
    _drawRadialGlow(
      canvas,
      center: const Offset(262, 146),
      radius: 92,
      colors: const [
        Color(0x5CF5C26B),
        Color(0x1FFF6B6B),
        Color(0x00FF6B6B),
      ],
      stops: const [0.0, 0.50, 1.0],
    );
  }

  void _drawRadialGlow(
    Canvas canvas, {
    required Offset center,
    required double radius,
    required List<Color> colors,
    required List<double> stops,
  }) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: colors,
        stops: stops,
      ).createShader(rect);
    canvas.drawCircle(center, radius, paint);
  }

  void _paintRibbonEmblem(Canvas canvas) {
    _strokeGradientLine(
      canvas,
      from: const Offset(126, 370),
      to: const Offset(126, 178),
      gradFrom: const Offset(126, 398),
      gradTo: const Offset(126, 150),
      width: 58,
      colors: const [
        Color(0xFF35A8F5),
        Color(0xFF4CC1F7),
        Color(0xFF2879B8),
        Color(0xFF1E5288),
      ],
      stops: const [0.0, 0.52, 0.76, 1.0],
    );
    _strokeGradientLine(
      canvas,
      from: const Offset(386, 178),
      to: const Offset(386, 370),
      gradFrom: const Offset(386, 150),
      gradTo: const Offset(386, 398),
      width: 58,
      colors: const [
        Color(0xFF9E3356),
        Color(0xFFD44C6B),
        Color(0xFFFF786B),
        Color(0xFFF5C26B),
      ],
      stops: const [0.0, 0.24, 0.52, 1.0],
    );
    _strokeGradientLine(
      canvas,
      from: const Offset(126, 178),
      to: const Offset(256, 314),
      gradFrom: const Offset(112, 164),
      gradTo: const Offset(262, 320),
      width: 58,
      colors: const [
        Color(0xFF84ECFF),
        Color(0xFF56CCF2),
        Color(0xFF7B62F2),
        Color(0xFF4A32B2),
      ],
      stops: const [0.0, 0.30, 0.72, 1.0],
    );
    _strokeGradientLine(
      canvas,
      from: const Offset(256, 314),
      to: const Offset(386, 178),
      gradFrom: const Offset(244, 322),
      gradTo: const Offset(398, 166),
      width: 58,
      colors: const [
        Color(0xFF8B5CF6),
        Color(0xFFCB63DF),
        Color(0xFFFF6B6B),
      ],
      stops: const [0.0, 0.48, 1.0],
    );
    _strokeGradientLine(
      canvas,
      from: const Offset(142, 180),
      to: const Offset(218, 260),
      gradFrom: const Offset(142, 180),
      gradTo: const Offset(220, 262),
      width: 5,
      colors: const [Color(0x57FFFFFF), Color(0x00FFFFFF)],
      stops: const [0.0, 1.0],
    );
    _strokeGradientLine(
      canvas,
      from: const Offset(370, 180),
      to: const Offset(294, 260),
      gradFrom: const Offset(370, 180),
      gradTo: const Offset(292, 262),
      width: 5,
      colors: const [Color(0x4DFFFFFF), Color(0x00FFFFFF)],
      stops: const [0.0, 1.0],
    );
  }

  void _strokeGradientLine(
    Canvas canvas, {
    required Offset from,
    required Offset to,
    required Offset gradFrom,
    required Offset gradTo,
    required double width,
    required List<Color> colors,
    required List<double> stops,
  }) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..shader = ui.Gradient.linear(gradFrom, gradTo, colors, stops);
    canvas.drawLine(from, to, paint);
  }

  void _paintPlaySpark(Canvas canvas) {
    final sparkPath = Path()
      ..moveTo(245.2, 114.9)
      ..lineTo(288.8, 139.2)
      ..quadraticBezierTo(301, 146, 288.8, 152.8)
      ..lineTo(245.2, 177.1)
      ..quadraticBezierTo(233, 184, 233, 170)
      ..lineTo(233, 122)
      ..quadraticBezierTo(233, 108, 245.2, 114.9)
      ..close();

    final fillPaint = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(232, 108),
        const Offset(298, 180),
        const [
          Color(0xFFFFF7DC),
          Color(0xFFF5C26B),
          Color(0xFFFF6B6B),
        ],
        const [0.0, 0.45, 1.0],
      );
    canvas.drawPath(sparkPath, fillPaint);

    final glintPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = const Color(0x7AFFFFFF);
    canvas.drawLine(
      const Offset(244, 123),
      const Offset(275, 140.5),
      glintPaint,
    );
  }

  void _paintMotionArcAndRim(Canvas canvas) {
    final arcPath = Path()
      ..moveTo(146, 418)
      ..quadraticBezierTo(256, 436, 366, 418);
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5
      ..strokeCap = StrokeCap.round
      ..shader = ui.Gradient.linear(
        const Offset(144, 418),
        const Offset(368, 418),
        const [
          Color(0x0056CCF2),
          Color(0x7A56CCF2),
          Color(0x948B5CF6),
          Color(0x7AF5C26B),
          Color(0x00FF6B6B),
        ],
        const [0.0, 0.28, 0.52, 0.76, 1.0],
      );
    canvas.drawPath(arcPath, arcPaint);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..shader = ui.Gradient.linear(
        const Offset(48, 24),
        const Offset(464, 488),
        const [
          Color(0x5C9BE7FF),
          Color(0x2E8B5CF6),
          Color(0x29F5C26B),
        ],
        const [0.0, 0.45, 1.0],
      );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2, 2, 508, 508),
        const Radius.circular(114),
      ),
      rimPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _MotiBrandMarkPainter oldDelegate) => false;
}
