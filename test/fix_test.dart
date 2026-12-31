import 'dart:io';

import 'package:perf_doctor/perf_doctor.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('perf_doctor_test');
    Directory(p.join(dir.path, 'lib')).createSync();
    File(p.join(dir.path, 'lib', 'home.dart')).writeAsStringSync('''
import 'package:flutter/material.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController search = TextEditingController();

  @override
  Widget build(BuildContext context) {
    return Text('hello');
  }
}
''');
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('dry run reports the change and writes nothing', () async {
    final scan = await scanProject(dir.path);
    final result = await Fixer(dir.path).apply(scan, dryRun: true);
    expect(result.changes, isNotEmpty);
    expect(File(p.join(dir.path, 'lib', 'home.dart')).readAsStringSync(),
        isNot(contains('dispose')));
  });

  test('applying adds dispose, backs up, and undo restores the file', () async {
    final scan = await scanProject(dir.path);
    final result =
        await Fixer(dir.path).apply(scan, dryRun: false, verify: false);
    expect(result.rolledBack, isFalse);
    expect(result.backupDir, isNotNull);

    final after = File(p.join(dir.path, 'lib', 'home.dart')).readAsStringSync();
    expect(after, contains('void dispose()'));
    expect(after, contains('search.dispose();'));

    // The fix removes the finding it was meant to remove.
    final rescan = await scanProject(dir.path);
    expect(rescan.issues.where((i) => i.rule.code == 'MEM001'), isEmpty);

    final restored = undoLast(dir.path);
    expect(restored, isNotNull);
    expect(File(p.join(dir.path, 'lib', 'home.dart')).readAsStringSync(),
        isNot(contains('dispose')));
  });

  test('a diff names the file and marks the added lines', () {
    final diff = unifiedDiff('lib/a.dart', 'a\nb\nc\n', 'a\nb\nc\nd\n');
    expect(diff, contains('--- a/lib/a.dart'));
    expect(diff, contains('+++ b/lib/a.dart'));
    expect(diff, contains('+d'));
  });
}
