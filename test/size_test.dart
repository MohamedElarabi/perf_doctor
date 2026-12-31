import 'dart:io';

import 'package:archive/archive.dart';
import 'package:perf_doctor/perf_doctor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('breaks an apk down by category and flags multiple abis', () {
    final dir = Directory.systemTemp.createTempSync('perf_doctor_size');
    final archive = Archive();
    void add(String name, int bytes) {
      archive.addFile(ArchiveFile(name, bytes, List<int>.filled(bytes, 0)));
    }

    add('classes.dex', 3000);
    add('lib/arm64-v8a/libapp.so', 9000);
    add('lib/x86_64/libapp.so', 9000);
    add('assets/flutter_assets/assets/logo.png', 400000);
    add('res/drawable/icon.png', 500);

    final path = p.join(dir.path, 'app.apk');
    final bytes = ZipEncoder().encode(archive);
    File(path).writeAsBytesSync(bytes);

    final report = analyzeArtifact(path);
    expect(report.isBundle, isFalse);
    expect(report.byCategory['native libs'], 18000);
    expect(report.byCategory['code (dex)'], 3000);

    // Shares are of the uncompressed content, so they add up to 100% even
    // though the file on disk is smaller than the sum of its entries.
    expect(report.contentBytes, 3000 + 9000 + 9000 + 400000 + 500);
    expect(report.contentBytes, greaterThanOrEqualTo(report.totalBytes));
    final shareSum = report.byCategory.values.fold<int>(0, (sum, v) => sum + v);
    expect(shareSum, report.contentBytes);
    final md = renderSizeReport(report, arabic: false);
    expect(md, contains('add up to 100%'));
    expect(md, isNot(contains('105.0%')));

    dir.deleteSync(recursive: true);
  });

  test('ranks the duplicated libraries above a big image', () {
    final dir = Directory.systemTemp.createTempSync('perf_doctor_rank');
    final archive = Archive();
    void add(String name, int bytes) {
      archive.addFile(ArchiveFile(name, bytes, List<int>.filled(bytes, 0)));
    }

    // Three copies of a 10 MB library, and a 500 KB GIF. The GIF is the file a
    // naive report leads with; the duplicated library is the real weight.
    for (final abi in ['arm64-v8a', 'armeabi-v7a', 'x86_64']) {
      add('lib/$abi/libapp.so', 10 * 1000 * 1000);
    }
    add('assets/flutter_assets/assets/banner.gif', 500 * 1000);
    add('classes.dex', 2000);

    final path = p.join(dir.path, 'app.apk');
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    final report = analyzeArtifact(path);

    expect(report.causes, isNotEmpty);
    expect(report.causes.first.code, 'ABI001');
    final image = report.causes.firstWhere((c) => c.code == 'ASSET001');
    expect(report.causes.indexOf(image), greaterThan(0),
        reason:
            'a 500 KB image must never outrank 20 MB of duplicated libraries');
    expect(report.causes.first.savingBytes, 20 * 1000 * 1000,
        reason:
            'three copies of one 10 MB library: keeping one saves two of them');
    expect(image.savingBytes, isNull,
        reason:
            'an in-APK image has no measured saving until it is re-encoded');

    // x86 is not counted twice: dropping to one ABI already removes it.
    expect(report.causes.any((c) => c.code == 'ABI002'), isTrue);
    expect(report.knownSaving, 20 * 1000 * 1000);

    final md = renderSizeReport(report, arabic: false);
    expect(md, contains('## Ranked by impact'));
    expect(md.indexOf('ABI001') < md.indexOf('banner.gif'), isTrue);

    dir.deleteSync(recursive: true);
  });

  test('json carries both languages for everything a person reads', () {
    final dir = Directory.systemTemp.createTempSync('perf_doctor_json');
    final archive = Archive();
    void add(String name, int bytes) {
      archive.addFile(ArchiveFile(name, bytes, List<int>.filled(bytes, 0)));
    }

    for (final abi in ['arm64-v8a', 'armeabi-v7a']) {
      add('lib/$abi/libapp.so', 5 * 1000 * 1000);
    }
    add('assets/flutter_assets/assets/banner.gif', 300 * 1000);

    final path = p.join(dir.path, 'app.apk');
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    final json = sizeJson(analyzeArtifact(path));

    Map<String, String> asLoc(Object? v) => (v as Map).cast<String, String>();

    for (final f in (json['findings'] as List)) {
      final loc = asLoc(f);
      expect(loc['en'], isNotEmpty);
      expect(loc['ar'], isNotEmpty);
      expect(loc['ar'], isNot(loc['en']),
          reason: 'Arabic must not be the English string');
    }
    final cause = (json['causes'] as List).first as Map;
    expect(asLoc(cause['title'])['ar'], isNot(asLoc(cause['title'])['en']));
    final action = asLoc(cause['action']);
    // An action that is literally a command reads the same in both languages.
    if (!action['en']!.startsWith('dart ') &&
        !action['en']!.startsWith('flutter ')) {
      expect(action['ar'], isNot(action['en']));
    }
    expect(action['ar'], isNotEmpty);
    final category = (json['categories'] as List).first as Map;
    expect(category['key'], isA<String>(),
        reason: 'machine facts stay plain values');
    expect(
        asLoc(category['label'])['ar'], isNot(asLoc(category['label'])['en']));
    // Machine facts stay plain.
    expect(json['totalBytes'], isA<int>());
    expect(json['knownSavingBytes'], isA<int>());

    dir.deleteSync(recursive: true);
  });

  test('prints no build command for what it can run itself', () {
    final dir = Directory.systemTemp.createTempSync('perf_doctor_cmd');
    final archive = Archive();
    void add(String name, int bytes) {
      archive.addFile(ArchiveFile(name, bytes, List<int>.filled(bytes, 0)));
    }

    for (final abi in ['arm64-v8a', 'armeabi-v7a']) {
      add('lib/$abi/libapp.so', 5 * 1000 * 1000);
    }
    add('assets/flutter_assets/fonts/Noto.ttf', 900 * 1000);
    add('assets/flutter_assets/assets/model.onnx', 30 * 1000 * 1000);

    final path = p.join(dir.path, 'app.apk');
    File(path).writeAsBytesSync(ZipEncoder().encode(archive));
    final md = renderSizeReport(analyzeArtifact(path), arabic: false);

    // The ABI work is done by --fix --build, so no flutter build command is printed.
    expect(md, isNot(contains('flutter build apk --split-per-abi')));
    expect(md, isNot(contains('flutter build appbundle')));
    // The two Python-tooling fixes are printed, and named as such.
    expect(md, contains('pyftsubset'));
    expect(md, contains('onnxruntime.quantization.quantize_dynamic'));
    expect(md, contains('## The two things this tool cannot do for you'));

    dir.deleteSync(recursive: true);
  });
}
