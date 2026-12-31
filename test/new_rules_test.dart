import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

const _native = r'''
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class _Touch extends StatefulWidget {
  const _Touch();
  @override
  State<_Touch> createState() => _TouchState();
}

class _TouchState extends State<_Touch> {
  static const MethodChannel channel = MethodChannel('demo/native');
  String? model;

  @override
  void initState() {
    super.initState();
    model = File('/tmp/x.json').readAsStringSync();
  }

  Future<void> fetch() async {
    final r = await http.get(Uri.parse('https://example.com'));
    debugPrint('${r.statusCode}');
  }

  @override
  Widget build(BuildContext context) {
    final id = channel.invokeMethod<String>('deviceId');
    return Text('$id ${model ?? ''}');
  }
}
''';

void main() {
  final issues = analyzeSource(relPath: 'lib/touch.dart', source: _native);

  test('synchronous file I/O is reported once per call', () {
    final sync = issues.where((i) => i.rule.code == 'PERF008').toList();
    expect(sync, hasLength(1));
    expect(sync.single.detailEn, contains('readAsStringSync'));
    expect(sync.single.fixable, isFalse);
  });

  test('a network call without a timeout is reported', () {
    final net = issues.where((i) => i.rule.code == 'PERF009').toList();
    expect(net, hasLength(1));
    expect(net.single.detailEn, contains('no timeout'));
  });

  test('heavy work in initState is reported once for the line', () {
    final init = issues.where((i) => i.rule.code == 'PERF010').toList();
    expect(init, hasLength(1));
    expect(init.single.detailEn, contains('before the first frame'));
  });

  test(
      'a channel call from build is flagged, and the channel surface is listed',
      () {
    expect(issues.where((i) => i.rule.code == 'NATIVE001'), hasLength(1));
    final surface = issues.where((i) => i.rule.code == 'NATIVE002').toList();
    expect(surface, hasLength(1));
    expect(surface.single.detailEn, contains('demo/native'));
  });

  test('a call with .timeout() is not reported', () {
    const source = '''
Future<void> go() async {
  await http.get(Uri.parse('https://example.com')).timeout(const Duration(seconds: 5));
}
''';
    final local = analyzeSource(relPath: 'lib/a.dart', source: source);
    expect(local.where((i) => i.rule.code == 'PERF009'), isEmpty);
  });
}
