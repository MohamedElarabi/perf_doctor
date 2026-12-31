import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

class _Counter extends StatefulWidget {
  const _Counter({super.key});

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int value = 0;

  void bump() => setState(() => value++);

  @override
  Widget build(BuildContext context) {
    return Text('value $value');
  }
}

void main() {
  // The framework asserts that its debug hooks are unset after a test, which is
  // also the contract of this package: start() must always be paired with stop().
  tearDown(PerfDoctor.stop);

  testWidgets('counts rebuilds per widget and reports the image cache', (tester) async {
    PerfDoctor.start();
    final key = GlobalKey<_CounterState>();
    await tester.pumpWidget(MaterialApp(home: _Counter(key: key)));

    for (var i = 0; i < 5; i++) {
      key.currentState!.bump();
      await tester.pump();
    }

    final snapshot = PerfDoctor.snapshot();
    expect(snapshot['started'], isTrue);
    expect(snapshot['rebuildTracking'], isTrue, reason: 'debug builds track rebuilds');
    expect(snapshot['rebuildsObserved'], greaterThanOrEqualTo(5));

    final rebuilds = snapshot['rebuilds'] as List;
    expect(rebuilds, isNotEmpty);
    final counter = rebuilds.cast<Map>().firstWhere((r) => '${r['widget']}' == '_Counter');
    expect(counter['rebuilds'], greaterThanOrEqualTo(5));

    final imageCache = snapshot['imageCache'] as Map;
    expect(imageCache['maximumSizeBytes'], isA<int>());
    expect(imageCache['currentSizeBytes'], isA<int>());
    expect(imageCache['liveImageCount'], isA<int>());

    PerfDoctor.stop();
  });

  testWidgets('reset clears what was collected', (tester) async {
    PerfDoctor.start();
    final key = GlobalKey<_CounterState>();
    await tester.pumpWidget(MaterialApp(home: _Counter(key: key)));
    key.currentState!.bump();
    await tester.pump();
    expect((PerfDoctor.snapshot()['rebuilds'] as List), isNotEmpty);

    PerfDoctor.reset();
    final after = PerfDoctor.snapshot();
    expect(after['rebuildsObserved'], 0);
    expect(after['rebuilds'], isEmpty);
    PerfDoctor.stop();
  });
}
