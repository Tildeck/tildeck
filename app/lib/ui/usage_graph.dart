import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../ssh/server_monitor.dart';
import '../theme.dart';

String percentText(double share) => '${(share * 100).round()}%';

class UsageGraph extends StatefulWidget {
  const UsageGraph({super.key, required this.samples, required this.of});

  final List<UsageSample> samples;
  final double Function(UsageSample sample) of;

  @override
  State<UsageGraph> createState() => _UsageGraphState();
}

class _UsageGraphState extends State<UsageGraph> {
  double? _pointer;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final samples = widget.samples;
      final step = box.maxWidth / (ServerMonitor.mostSamples - 1);
      final first = ServerMonitor.mostSamples - samples.length;
      final pointer = _pointer;
      final nearest = pointer == null || samples.isEmpty
          ? null
          : ((pointer / step).round() - first).clamp(0, samples.length - 1);
      final pointed = nearest == null ? null : samples[nearest];
      return MouseRegion(
        onHover: (event) => setState(() => _pointer = event.localPosition.dx),
        onExit: (_) => setState(() => _pointer = null),
        child: GestureDetector(
          onTapDown: (details) => setState(() => _pointer = details.localPosition.dx),
          onHorizontalDragUpdate: (details) => setState(() => _pointer = details.localPosition.dx),
          onHorizontalDragEnd: (_) => setState(() => _pointer = null),
          onTapUp: (_) => setState(() => _pointer = null),
          child: CustomPaint(
            size: Size(box.maxWidth, 56),
            painter: _GraphPainter(
              values: [for (final sample in samples) widget.of(sample)],
              pointed: nearest,
              note: pointed == null
                  ? null
                  : '${percentText(widget.of(pointed))}  ${DateFormat.Hms().format(pointed.at.toLocal())}',
              colors: context.colors,
            ),
          ),
        ),
      );
    },
  );
}

class _GraphPainter extends CustomPainter {
  const _GraphPainter({required this.values, required this.pointed, required this.note, required this.colors});

  final List<double> values;
  final int? pointed;
  final String? note;
  final TildeckColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = colors.line
      ..strokeWidth = 1;
    for (final height in [0.5, size.height / 2, size.height - 0.5]) {
      canvas.drawLine(Offset(0, height), Offset(size.width, height), grid);
    }
    if (values.isEmpty) return;
    final step = size.width / (ServerMonitor.mostSamples - 1);
    final first = ServerMonitor.mostSamples - values.length;
    Offset at(int i) => Offset((first + i) * step, 1 + (1 - values[i]) * (size.height - 2));
    final line = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < values.length; i++) {
      line.lineTo(at(i).dx, at(i).dy);
    }
    canvas.drawPath(
      Path.from(line)
        ..lineTo(size.width, size.height)
        ..lineTo(at(0).dx, size.height)
        ..close(),
      Paint()..color = colors.brand.withValues(alpha: 0.12),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = colors.brand
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
    if ((pointed, note) case (final pointed?, final note?)) _paintPointed(canvas, size, at(pointed), note);
  }

  void _paintPointed(Canvas canvas, Size size, Offset point, String note) {
    canvas
      ..drawLine(Offset(point.dx, 0), Offset(point.dx, size.height), Paint()..color = colors.muted)
      ..drawCircle(point, 5, Paint()..color = colors.surface)
      ..drawCircle(point, 4, Paint()..color = colors.brand);
    final text = TextPainter(
      text: TextSpan(
        text: note,
        style: TextStyle(fontFamily: 'Heebo', fontSize: 11, color: colors.ink, fontWeight: FontWeight.w700),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final beside = point.dx + 8 + text.width <= size.width ? point.dx + 8 : point.dx - 8 - text.width;
    final corner = Offset(beside.clamp(0, size.width), point.dy > size.height / 2 ? 3 : size.height - text.height - 3);
    canvas.drawRRect(
      RRect.fromRectAndRadius((corner & text.size).inflate(3), const Radius.circular(4)),
      Paint()..color = colors.surface,
    );
    text.paint(canvas, corner);
  }

  @override
  bool shouldRepaint(_GraphPainter old) => true;
}
