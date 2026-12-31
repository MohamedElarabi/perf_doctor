import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../fixes/apply.dart';
import '../util/units.dart';

/// One image that was (or would be) rewritten.
class ImageResize {
  ImageResize({
    required this.path,
    required this.beforeBytes,
    required this.afterBytes,
    required this.fromWidth,
    required this.fromHeight,
    required this.toWidth,
    required this.toHeight,
    this.frames = 1,
    this.format = '',
  });

  final String path;
  final int beforeBytes;

  /// What the re-encode actually produced. This is measured by encoding in
  /// memory, not estimated, so the saving below is a real number for this file.
  final int afterBytes;
  final int fromWidth;
  final int fromHeight;
  final int toWidth;
  final int toHeight;

  /// 1 for a still image, more for an animated GIF.
  final int frames;
  final String format;

  int get savedBytes => beforeBytes - afterBytes;
  double get savedPercent =>
      beforeBytes == 0 ? 0 : savedBytes * 100 / beforeBytes;

  String get summaryEn =>
      'Resized $path from ${fromWidth}x$fromHeight to ${toWidth}x$toHeight '
      '(${humanBytes(beforeBytes)} -> ${humanBytes(afterBytes)})';
  String get summaryAr =>
      'اتصغّرت $path من ${fromWidth}x$fromHeight لـ${toWidth}x$toHeight '
      '(${humanBytes(beforeBytes)} -> ${humanBytes(afterBytes)})';
}

/// Formats this can rewrite. Everything else is left alone rather than guessed at.
const Set<String> imageExtensions = {'.png', '.jpg', '.jpeg', '.gif'};

bool _isImage(String path) {
  final lower = path.toLowerCase();
  return imageExtensions.any(lower.endsWith);
}

/// Finds images under [root] worth shrinking and works out exactly what each one
/// would become. The new bytes are produced in memory, so the saving reported is
/// measured, not estimated. Nothing is written when [dryRun] is true.
///
/// An image is worth touching when its longest side is above [maxSide], or when a
/// lossy format (JPEG, GIF) is bigger than [maxBytes] and can be re-encoded smaller
/// at the same dimensions. A re-encode that comes out larger is dropped.
ImageFixResult downscaleImages(
  String root, {
  int maxSide = 2048,
  int jpegQuality = 85,
  int maxBytes = 400 * 1000,
  bool dryRun = true,
  List<String>? only,
}) {
  final candidates = <File>[];
  for (final dirName in ['assets', 'images']) {
    final dir = Directory(p.join(root, dirName));
    if (!dir.existsSync()) continue;
    for (final entity in dir.listSync(recursive: true)) {
      if (entity is! File) continue;
      if (!_isImage(entity.path)) continue;
      candidates.add(entity);
    }
  }
  if (only != null && only.isNotEmpty) {
    candidates.removeWhere((f) => !only.any((o) => f.path.endsWith(o)));
  }
  candidates.sort((a, b) => b.lengthSync().compareTo(a.lengthSync()));

  final planned = <(File, ImageResize, List<int>)>[];
  for (final file in candidates) {
    final resize = _planOne(file, root,
        maxSide: maxSide, jpegQuality: jpegQuality, maxBytes: maxBytes);
    if (resize == null) continue;
    planned.add((file, resize.$1, resize.$2));
  }
  if (planned.isEmpty) {
    return ImageFixResult(resizes: const [], backupDir: null);
  }

  // Backup first, always: the originals must exist before anything is written,
  // or `undo` would restore the fixed file over itself.
  String? backupDir;
  if (!dryRun) {
    backupDir = backupFiles(root, planned.map((x) => x.$2.path).toList(),
        reason: 'image-fix');
  }
  for (final (file, _, bytes) in planned) {
    if (!dryRun) file.writeAsBytesSync(bytes);
  }
  if (backupDir != null) {
    recordWrittenHashes(
        backupDir, root, planned.map((x) => x.$2.path).toList());
  }
  return ImageFixResult(
    resizes: [for (final x in planned) x.$2],
    backupDir: backupDir,
  );
}

/// What an image pass planned or did, and where the originals were kept.
class ImageFixResult {
  ImageFixResult({required this.resizes, required this.backupDir});

  final List<ImageResize> resizes;
  final String? backupDir;

  int get savedBytes => resizes.fold<int>(0, (sum, r) => sum + r.savedBytes);
}

/// Returns the plan and the bytes it would write, or null when the file should
/// be left alone.
(ImageResize, List<int>)? _planOne(
  File file,
  String root, {
  required int maxSide,
  required int jpegQuality,
  required int maxBytes,
}) {
  final before = file.lengthSync();
  final lower = file.path.toLowerCase();
  final isGif = lower.endsWith('.gif');
  final isPng = lower.endsWith('.png');

  img.Image? decoded;
  try {
    decoded = isGif
        ? img.decodeGif(file.readAsBytesSync())
        : img.decodeImage(file.readAsBytesSync());
  } catch (_) {
    return null;
  }
  if (decoded == null) return null;

  final frames = decoded.frames.isEmpty ? 1 : decoded.frames.length;
  final w = decoded.width;
  final h = decoded.height;
  final tooBig = w > maxSide || h > maxSide;
  final heavyLossy = !isPng && before > maxBytes;
  if (!tooBig && !heavyLossy) return null;

  final scale = tooBig ? maxSide / (w > h ? w : h) : 1.0;
  final newW = (w * scale).round();
  final newH = (h * scale).round();

  List<int> encoded;
  try {
    if (isGif && frames > 1) {
      final encoder = img.GifEncoder(repeat: decoded.loopCount);
      for (final frame in decoded.frames) {
        final resized = scale == 1.0
            ? frame
            : img.copyResize(frame,
                width: newW,
                height: newH,
                interpolation: img.Interpolation.average);
        encoder.addFrame(resized, duration: frame.frameDuration);
      }
      encoded = encoder.finish()!;
    } else if (isGif) {
      final image = scale == 1.0
          ? decoded
          : img.copyResize(decoded,
              width: newW,
              height: newH,
              interpolation: img.Interpolation.average);
      encoded = img.encodeGif(image);
    } else if (isPng) {
      final image = scale == 1.0
          ? decoded
          : img.copyResize(decoded,
              width: newW,
              height: newH,
              interpolation: img.Interpolation.average);
      encoded = img.encodePng(image, level: 6);
    } else {
      final image = scale == 1.0
          ? decoded
          : img.copyResize(decoded,
              width: newW,
              height: newH,
              interpolation: img.Interpolation.average);
      encoded = img.encodeJpg(image, quality: jpegQuality);
    }
  } catch (_) {
    return null;
  }

  // A re-encode that does not actually save anything is not a fix.
  if (encoded.length >= before) return null;

  return (
    ImageResize(
      path: p.relative(file.path, from: root).replaceAll(r'\', '/'),
      beforeBytes: before,
      afterBytes: encoded.length,
      fromWidth: w,
      fromHeight: h,
      toWidth: newW,
      toHeight: newH,
      frames: frames,
      format: isGif ? 'gif' : (isPng ? 'png' : 'jpeg'),
    ),
    encoded,
  );
}

/// Images inside a built artifact, largest first. Used by the size report to say
/// where the asset weight is without unpacking anything.
List<MapEntry<String, int>> artifactImages(
    List<MapEntry<String, int>> entries) {
  final images = entries
      .where((e) => _isImage(e.key) && e.key.contains('flutter_assets'))
      .where((e) => e.value > 100 * 1000)
      .toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return images;
}
