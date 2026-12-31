import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:perf_doctor/src/model/finding.dart';
import 'package:perf_doctor/src/util/localized.dart';
import 'package:perf_doctor/src/report/crashes.dart';
import 'package:perf_doctor/src/report/device_profiles.dart';
import 'package:perf_doctor/src/report/history.dart';
import 'package:perf_doctor/src/report/multi_device.dart';
import 'package:perf_doctor/src/runtime/journey.dart';
import 'package:perf_doctor/src/runtime/perfetto.dart';
import 'package:perf_doctor/src/runtime/privacy.dart';
import 'package:perf_doctor/src/scanner/plugin_rules.dart';
import 'package:perf_doctor/src/scanner/scanner.dart';
import 'package:test/test.dart';

void main() {
  group('privacy mode', () {
    test('keeps timing and size, drops path, query, headers and body', () {
      const privacy = PrivacyMode();
      final redacted = privacy.redact({
        'url': 'https://api.example.com/v1/users/48213/orders?token=SECRET',
        'method': 'GET',
        'ms': 840,
        'bytes': 20480,
        'screen': 'OrdersPage',
        'headers': {'authorization': 'Bearer SECRET'},
        'body': '{"email":"mona@example.com"}',
      });
      expect(redacted['url'], 'https://api.example.com');
      expect(redacted['ms'], 840);
      expect(redacted['bytes'], 20480);
      expect(redacted['screen'], 'OrdersPage');
      expect(redacted.containsKey('headers'), isFalse);
      expect(redacted.containsKey('body'), isFalse);
      final text = jsonEncode(redacted);
      expect(text, isNot(contains('SECRET')));
      expect(text, isNot(contains('mona')));
      expect(text, isNot(contains('48213')));
    });

    test('the same path hashes the same way twice, different paths do not', () {
      const privacy = PrivacyMode();
      String label(String url) =>
          privacy.redact({'url': url})['pathLabel'] as String;
      expect(label('https://a.example.com/v1/orders'),
          label('https://b.example.com/v1/orders'));
      expect(label('https://a.example.com/v1/orders'),
          isNot(label('https://a.example.com/v1/users')));
    });
  });

  group('device profiles', () {
    test('a weak device is not held to a flagship frame budget', () {
      expect(DeviceProfile.byName('flagship')!.frameBudgetMs, lessThan(10));
      expect(DeviceProfile.byName('mid')!.frameBudgetMs, closeTo(16.7, 0.01));
      expect(DeviceProfile.byName('low')!.frameBudgetMs, greaterThan(30));
      expect(DeviceProfile.byName('nonsense'), isNull);
    });

    test('a memory size suggests a tier', () {
      expect(DeviceProfile.forMemoryMb(12000).name, 'flagship');
      expect(DeviceProfile.forMemoryMb(4000).name, 'mid');
      expect(DeviceProfile.forMemoryMb(2000).name, 'low');
    });
  });

  group('perfetto', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pd_pf_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads frame slices out of a JSON trace', () {
      final file = File(p.join(dir.path, 'trace.json'));
      file.writeAsStringSync(jsonEncode({
        'traceEvents': [
          {'name': 'Frame', 'ph': 'X', 'ts': 1000, 'dur': 8000},
          {'name': 'Frame', 'ph': 'X', 'ts': 20000, 'dur': 25000},
          {'name': 'BUILD', 'ph': 'X', 'ts': 1000, 'dur': 4000},
        ]
      }));
      final result = readPerfetto(file.path);
      expect(result.format, 'json-trace');
      expect(result.frames, [8.0, 25.0]);
      expect(result.slices['BUILD'], 4.0);
    });

    test('a binary trace is named, not guessed at', () {
      final file = File(p.join(dir.path, 'app.perfetto-trace'));
      file.writeAsBytesSync([0x0a, 0x9d, 0x02, 0x08, 0x01]);
      final result = readPerfetto(file.path);
      expect(result.format, 'protobuf');
      expect(result.frames, isEmpty);
      expect(result.notes.first.en, contains('binary Perfetto trace'));
      expect(result.notes.last.en, contains('perfetto --txt'));
    });
  });

  group('crashes', () {
    test('a stack frame in the same file is a match, a different screen is not',
        () {
      final findings = [
        Finding(
          id: 'MEM001',
          type: 'memory',
          severity: 'high',
          confidence: Confidence.proven,
          location: const Location(file: 'lib/home_page.dart', line: 19),
          recommendation: const Loc('x', 'x'),
          screen: '/',
        ),
        Finding(
          id: 'MEM001',
          type: 'memory',
          severity: 'high',
          confidence: Confidence.proven,
          location: const Location(file: 'lib/orders_page.dart', line: 16),
          recommendation: const Loc('x', 'x'),
          screen: '/orders',
        ),
      ];
      final crashes = [
        CrashEntry(
          message: 'null check',
          screen: '/',
          stack: ['#0 _HomePageState.build (package:app/home_page.dart:64:5)'],
        ),
        CrashEntry(
          message: 'wrong screen',
          screen: '/settings',
          stack: ['#0 x (package:app/orders_page.dart:31:5)'],
        ),
      ];
      final result = correlate(crashes, findings);
      expect(result.matches.length, 1);
      expect(result.matches.first.finding.location!.file, 'lib/home_page.dart');
    });
  });

  group('custom rules', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('pd_rules_');
      File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync(
          'name: demo\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\ndependencies:\n  flutter:\n    sdk: flutter\n');
      Directory(p.join(root.path, 'lib')).createSync();
      Directory(p.join(root.path, '.perf_doctor')).createSync();
      File(p.join(root.path, 'lib', 'home.dart')).writeAsStringSync('''
void main() {
  print('left in');
  debugPrint('fine');
}
''');
      File(p.join(root.path, '.perf_doctor', 'rules.json'))
          .writeAsStringSync(jsonEncode({
        'rules': [
          {
            'code': 'TEAM001',
            'title': {'en': 'print() in app code', 'ar': 'print() في الكود'},
            'why': {'en': 'Use the logger.', 'ar': 'استخدم اللوجر.'},
            'severity': 'medium',
            'pattern': r'(?<!\.)\bprint\(',
          }
        ]
      }));
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('a project rule runs through the normal scan', () async {
      final custom = readCustomRules(null, root.path);
      expect(custom.rules, hasLength(1));
      final result = await scanProject(root.path, extraRules: custom.rules);
      final hit = result.issues.where((i) => i.rule.code == 'TEAM001').toList();
      expect(hit, hasLength(1), reason: 'debugPrint must not match');
      expect(hit.first.line, 2);
    });

    test('a broken rule is skipped with a reason, not silently', () {
      File(p.join(root.path, '.perf_doctor', 'rules.json'))
          .writeAsStringSync('{"rules":[{"code":"X","pattern":"("}]}');
      final custom = readCustomRules(null, root.path);
      expect(custom.rules, isEmpty);
      expect(custom.notes, isNotEmpty);
    });
  });

  group('history', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pd_hist_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a rising metric becomes a trend finding', () {
      File(p.join(dir.path, 'a.json')).writeAsStringSync(jsonEncode({
        'command': 'size',
        'totalBytes': 50000000,
        'findings': [
          {'id': 'MEM001'}
        ],
      }));
      File(p.join(dir.path, 'b.json')).writeAsStringSync(jsonEncode({
        'command': 'size',
        'totalBytes': 61000000,
        'findings': [
          {'id': 'MEM001'},
          {'id': 'MEM001'},
        ],
      }));
      final history = readHistory(dir.path);
      final sizeSeries =
          history.series.firstWhere((s) => s.metric.contains('size'));
      expect(sizeSeries.isRising, isTrue);
      final findings = historyFindings(history);
      expect(findings.map((f) => f.id), contains('TREND002'));
      expect(findings.map((f) => f.id), contains('TREND003'));
    });
  });

  group('multi-device', () {
    test('two devices are shown side by side and no verdict is claimed', () {
      final report = multiDeviceReport([
        DeviceRun(
            label: 'Pixel 4a',
            source: 'a.json',
            frames: 300,
            p95Ms: 18.2,
            jankyPercent: 6),
        DeviceRun(
            label: 'Pixel 8',
            source: 'b.json',
            frames: 300,
            p95Ms: 7.9,
            jankyPercent: 0.3),
      ], frameBudgetMs: 16.7);
      final text = report.sections.first.bodyEn;
      expect(text, contains('Pixel 4a'));
      expect(text, contains('Pixel 8'));
      expect(
          report.notes.map((n) => n.en).join(' '), contains('not a verdict'));
      expect(report.findings.map((f) => f.id), contains('DEVICE001'));
    });
  });

  group('journey', () {
    test('a recorded journey reports per screen and keeps its caveats', () {
      final journey = Journey(
        name: 'home to orders',
        startedAt: DateTime.utc(2026, 12, 31, 10),
        seconds: 4,
        intervalMs: 400,
        // Per-interval counts: the second sample drew 0 frames, so its late
        // count is 0 too, not the first screen's number.
        samples: [
          JourneySample(
              atMs: 0,
              screen: '/',
              heapBytes: 10000000,
              rssBytes: 1,
              frames: 8,
              janky: 0,
              requests: 1,
              exceptions: 0),
          JourneySample(
              atMs: 2000,
              screen: '/orders',
              heapBytes: 12000000,
              rssBytes: 1,
              frames: 0,
              janky: 0,
              requests: 1,
              exceptions: 1),
        ],
        frames: [
          for (var i = 0; i < 8; i++) (ms: 5.0, screen: '/'),
          for (var i = 0; i < 4; i++) (ms: 22.0, screen: '/orders'),
        ],
        requests: [
          (url: 'https://example.com/', ms: 1400, bytes: 577, screen: '/')
        ],
        exceptions: [(message: 'boom', screen: '/orders', atMs: 2100)],
        notes: const [],
      );
      final report = journeyReport(journey);
      final ids = report.findings.map((f) => f.id).toList();
      expect(ids, contains('SESSION001'));
      expect(ids, contains('SESSION003'));
      expect(ids, contains('SESSION004'));
      final screenTable = report.sections[1].bodyEn;
      expect(screenTable, contains('/orders'));
      // The timeline must not show the previous screen's late frames on a
      // screen that drew nothing.
      final timeline = report.sections[0].bodyEn;
      expect(timeline, contains('Late in this interval'));
      final ordersRow = timeline
          .split('\n')
          .firstWhere((line) => line.contains('| /orders |'));
      expect(ordersRow, contains('| 0 | 0 |'));
      // Round-trips through JSON, because a session is written and read back.
      final again = Journey.fromJson(
          jsonDecode(jsonEncode(journey.toJson())) as Map<String, Object?>);
      expect(again.frames.length, journey.frames.length);
      expect(again.exceptions.length, 1);
    });
  });
}
