import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'data.dart';
import 'lang.dart';
import 'theme.dart';

/// Strokes of one signature. Exports a transparent PNG (black ink) so it
/// prints cleanly on the nota; the pad itself is white so it looks like paper.
class SignatureController extends ChangeNotifier {
  final strokes = <List<Offset>>[];
  Size size = Size.zero;

  /// Needs real ink, not one accidental tap.
  bool get isEmpty => strokes.fold<int>(0, (n, s) => n + s.length) < 8;

  void start(Offset p) {
    strokes.add([p]);
    notifyListeners();
  }

  void add(Offset p) {
    if (strokes.isEmpty) return;
    strokes.last.add(p);
    notifyListeners();
  }

  void clear() {
    strokes.clear();
    notifyListeners();
  }

  void paintInk(Canvas canvas, double scale) {
    final pen = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3 * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final s in strokes) {
      if (s.length == 1) {
        canvas.drawCircle(
          s.first * scale,
          1.5 * scale,
          pen..style = PaintingStyle.fill,
        );
        pen.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(s.first.dx * scale, s.first.dy * scale);
      for (var i = 1; i < s.length - 1; i++) {
        // smooth: quadratic curve through the midpoints
        final mid = (s[i] + s[i + 1]) / 2;
        path.quadraticBezierTo(
          s[i].dx * scale,
          s[i].dy * scale,
          mid.dx * scale,
          mid.dy * scale,
        );
      }
      path.lineTo(s.last.dx * scale, s.last.dy * scale);
      canvas.drawPath(path, pen);
    }
  }

  /// 480 px wide PNG (about 5-15 KB), transparent background.
  Future<Uint8List> toPng() async {
    const w = 480.0;
    final scale = w / size.width;
    final h = (size.height * scale).round();
    final rec = ui.PictureRecorder();
    paintInk(Canvas(rec), scale);
    final img = await rec.endRecording().toImage(w.round(), h);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }
}

class _InkPainter extends CustomPainter {
  _InkPainter(this.c) : super(repaint: c);
  final SignatureController c;

  @override
  void paint(Canvas canvas, Size size) => c.paintInk(canvas, 1);

  @override
  bool shouldRepaint(covariant _InkPainter old) => false;
}

class SignaturePad extends StatelessWidget {
  const SignaturePad({super.key, required this.controller});
  final SignatureController controller;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 2.5,
    child: LayoutBuilder(
      builder: (_, box) {
        controller.size = box.biggest;
        return GestureDetector(
          onPanStart: (d) => controller.start(d.localPosition),
          onPanUpdate: (d) => controller.add(d.localPosition),
          child: ClipRect(
            child: Container(
              color: Colors.white,
              child: CustomPaint(
                painter: _InkPainter(controller),
                size: Size.infinite,
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Step 1: penyerah signs. Step 2: the phone goes to penerima, who reads the
/// item list and signs. Pops with (penyerah PNG, penerima PNG), or null.
class SignScreen extends StatefulWidget {
  const SignScreen({
    super.key,
    required this.fromId,
    required this.toId,
    required this.items,
  });

  final String fromId, toId;
  final List<String> items; // "HT (2)  SN: a, b"

  @override
  State<SignScreen> createState() => _SignScreenState();
}

class _SignScreenState extends State<SignScreen> {
  final _a = SignatureController(), _b = SignatureController();
  Uint8List? _first;
  int _step = 0;

  @override
  void dispose() {
    _a.dispose();
    _b.dispose();
    super.dispose();
  }

  SignatureController get _ctl => _step == 0 ? _a : _b;

  Future<void> _next() async {
    if (_ctl.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('Please sign first'))));
      return;
    }
    if (_step == 0) {
      final png = await _a.toPng();
      if (mounted) {
        setState(() {
          _first = png;
          _step = 1;
        });
      }
    } else {
      final png = await _b.toPng();
      if (mounted) Navigator.pop(context, (_first!, png));
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = _step == 0 ? widget.fromId : widget.toId;
    final p = Db.people.get(id);
    final photo = p?['photo'] as Uint8List?;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          tr(_step == 0 ? 'SIGN: HANDED OVER BY' : 'SIGN: RECEIVED BY'),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (photo != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Image.memory(
                      photo,
                      width: 56,
                      height: 56,
                      fit: BoxFit.cover,
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${p?['pangkat'] != null ? '${p!['pangkat']} ' : ''}${Db.name(id)}',
                        style: kBold,
                      ),
                      Text(
                        'NRP: ${p?['nrp'] ?? '-'}  |  ${p?['satuan_kerja'] ?? '-'}',
                        style: kLabel,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            Text(tr('ITEMS OUT'), style: kLabel),
            const SizedBox(height: 4),
            Expanded(
              child: ListView(
                children: [
                  for (final s in widget.items)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(s, style: const TextStyle(fontSize: 16)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Text(
              tr(
                _step == 0
                    ? 'Sign inside the box'
                    : 'Check the item list above, then sign inside the box',
              ),
              style: kLabel,
            ),
            const SizedBox(height: 6),
            SignaturePad(key: ValueKey(_step), controller: _ctl),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton(onPressed: _ctl.clear, child: Text(tr('CLEAR'))),
                const Spacer(),
                FilledButton(
                  onPressed: _next,
                  child: Text(
                    tr(_step == 0 ? 'NEXT: RECEIVER SIGNS' : 'CONFIRM'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
