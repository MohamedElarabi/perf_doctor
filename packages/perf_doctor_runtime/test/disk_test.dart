import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

void main() {
  test('groups stored bytes by category and names the biggest files', () async {
    final root = Directory.systemTemp.createTempSync('perf_doctor_disk');
    final base = root.path;
    File('$base/photo.png').writeAsBytesSync(List<int>.filled(3000, 0));
    File('$base/orders.db').writeAsBytesSync(List<int>.filled(5000, 0));
    File('$base/app.log').writeAsBytesSync(List<int>.filled(1000, 0));
    Directory('$base/downloads').createSync();
    File('$base/downloads/report.pdf').writeAsBytesSync(List<int>.filled(7000, 0));

    final report = await DiskUsage.scan([root]);
    final byName = {for (final c in report.categories) c.name: c.bytes};
    expect(byName['images'], 3000);
    expect(byName['databases'], 5000);
    expect(byName['logs and text'], 1000);
    expect(byName['downloads'], 7000);
    expect(report.totalBytes, 16000);
    expect(report.biggest.first.bytes, 7000);
    expect(report.biggest.first.path, endsWith('report.pdf'));

    root.deleteSync(recursive: true);
  });

  test('an empty or missing directory is not a crash', () async {
    final missing = Directory('${Directory.systemTemp.path}/perf_doctor_missing_dir');
    final report = await DiskUsage.scan([missing]);
    expect(report.totalBytes, 0);
    expect(report.categories, isEmpty);
    expect(report.walkedDirs, isEmpty);
  });
}
