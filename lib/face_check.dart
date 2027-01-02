import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:path_provider/path_provider.dart';

const _size = 480;

/// JPEG under 100 KB (quality lowered step by step), from a file or raw bytes.
Future<Uint8List?> _jpeg({String? path, Uint8List? bytes}) async {
  Uint8List? out;
  for (var q = 80; q >= 30; q -= 10) {
    out = path != null
        ? await FlutterImageCompress.compressWithFile(path, minWidth: _size, minHeight: _size, quality: q)
        : await FlutterImageCompress.compressWithList(bytes!, minWidth: _size, minHeight: _size, quality: q);
    if (out != null && out.length <= 100 * 1024) break;
  }
  return out;
}

Future<Uint8List?> shrinkToJpeg(String path) => _jpeg(path: path);

class FaceResult {
  const FaceResult.ok(this.jpeg) : problem = null;
  const FaceResult.fail(this.problem) : jpeg = null;

  final Uint8List? jpeg;
  final String? problem; // English text, show it through tr()
}

/// On-device check (ML Kit, no network): exactly one clear, front-facing face.
/// Returns a 480x480 head-and-shoulders JPEG centred on the face, or the reason
/// the photo was refused. Nothing but the photo itself is kept.
Future<FaceResult> checkFace(String path) async {
  final detector = FaceDetector(
    options: FaceDetectorOptions(performanceMode: FaceDetectorMode.accurate, enableClassification: true),
  );
  try {
    // upright copy (EXIF rotation baked in) so the detector and the cropper see the same pixels
    final tmp = '${(await getTemporaryDirectory()).path}/face_norm.jpg';
    final norm = await FlutterImageCompress.compressAndGetFile(path, tmp, minWidth: 1280, minHeight: 1280, quality: 90);
    if (norm == null) return const FaceResult.fail('Could not read the photo');

    final faces = await detector.processImage(InputImage.fromFilePath(norm.path));
    if (faces.isEmpty) return const FaceResult.fail('No face found');
    if (faces.length > 1) return const FaceResult.fail('More than one face in the photo');

    final bytes = await norm.readAsBytes();
    final img = (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;
    final w = img.width.toDouble(), h = img.height.toDouble();

    final f = faces.first, b = f.boundingBox;
    if (b.width < w * 0.18) return const FaceResult.fail('Too far. Move closer');
    if ((f.headEulerAngleY ?? 0).abs() > 15 || (f.headEulerAngleZ ?? 0).abs() > 15 || (f.headEulerAngleX ?? 0).abs() > 15) {
      return const FaceResult.fail('Look straight at the camera');
    }
    final l = f.leftEyeOpenProbability, r = f.rightEyeOpenProbability;
    if (l != null && r != null && l < 0.3 && r < 0.3) return const FaceResult.fail('Eyes are closed');

    // square around the face: the face is about half the frame, a little room for shoulders
    final side = math.min(math.max(b.width, b.height) * 2.1, math.min(w, h));
    final left = (b.center.dx - side / 2).clamp(0.0, w - side).toDouble();
    final top = (b.center.dy + side * 0.06 - side / 2).clamp(0.0, h - side).toDouble();

    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawImageRect(
      img,
      ui.Rect.fromLTWH(left, top, side, side),
      ui.Rect.fromLTWH(0, 0, _size.toDouble(), _size.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    final cropped = await rec.endRecording().toImage(_size, _size);
    final png = (await cropped.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    img.dispose();
    cropped.dispose();

    final jpg = await _jpeg(bytes: png);
    return jpg == null ? const FaceResult.fail('Could not read the photo') : FaceResult.ok(jpg);
  } catch (_) {
    return const FaceResult.fail('Could not check the photo'); // the user can still crop by hand
  } finally {
    await detector.close();
  }
}
