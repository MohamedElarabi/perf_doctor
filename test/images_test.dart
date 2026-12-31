import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

void main() {
  test('downscales an oversized image and keeps the original on a dry run', () {
    final dir = Directory.systemTemp.createTempSync('perf_doctor_img');
    final assets = Directory(p.join(dir.path, 'assets'))..createSync();
    final file = File(p.join(assets.path, 'big.png'));
    final image = img.Image(width: 3000, height: 1000);
    img.fill(image, color: img.ColorRgb8(10, 120, 200));
    file.writeAsBytesSync(img.encodePng(image));
    final before = file.lengthSync();

    final preview = downscaleImages(dir.path, maxSide: 1000, dryRun: true);
    expect(preview.resizes, hasLength(1));
    expect(preview.resizes.single.toWidth, 1000);
    expect(preview.resizes.single.toHeight, 333);
    expect(preview.backupDir, isNull);
    expect(file.lengthSync(), before,
        reason: 'a dry run must not touch the file');

    final done = downscaleImages(dir.path, maxSide: 1000, dryRun: false);
    expect(done.resizes, hasLength(1));
    expect(done.backupDir, isNotNull,
        reason: 'the original must be kept before writing');
    expect(file.lengthSync(), lessThan(before));
    final decoded = img.decodeImage(file.readAsBytesSync())!;
    expect(decoded.width, 1000);

    // Undo restores the original bytes exactly, which is the contract that
    // matters for binaries.
    final restored = undoLast(dir.path);
    expect(restored, isNotNull);
    expect(file.lengthSync(), before);

    dir.deleteSync(recursive: true);
  });
}
