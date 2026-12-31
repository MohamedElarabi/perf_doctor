import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) => const Text('home');
}

class _Details extends StatelessWidget {
  const _Details();

  @override
  Widget build(BuildContext context) => const Text('details');
}

void main() {
  tearDown(() {
    PerfDoctor.stop();
    PerfDoctor.toggleOverlay(false);
  });

  testWidgets('attributes time, frames and rebuilds to the screen on top', (tester) async {
    PerfDoctor.start();
    final navKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      navigatorObservers: [PerfDoctor.navigatorObserver],
      routes: {
        '/': (_) => const _Home(),
        '/details': (_) => const _Details(),
      },
    ));
    await tester.pumpAndSettle();

    expect(PerfDoctor.currentScreen, isNotNull);
    expect(PerfDoctor.currentScreen!.name, '/');

    // Frames are normally reported by the engine; feed the tracker directly so
    // the attribution arithmetic is exercised without a renderer.
    final tracker = PerfDoctor.navigatorObserver as ScreenTracker;
    tracker.recordFrame(10, 4);
    tracker.recordFrame(30, 9);

    navKey.currentState!.pushNamed('/details');
    await tester.pumpAndSettle();
    expect(PerfDoctor.currentScreen!.name, '/details');
    tracker.recordFrame(6, 3);

    final sessions = PerfDoctor.screens;
    expect(sessions.map((s) => s.name), containsAll(['/', '/details']));
    final home = sessions.firstWhere((s) => s.name == '/');
    expect(home.frames, 2);
    expect(home.jankyFrames, 1, reason: '10+4 is under 16.7ms, 30+9 is not');
    final details = sessions.firstWhere((s) => s.name == '/details');
    expect(details.frames, 1);
    expect(details.jankyFrames, 0);

    // Snapshot carries the screens so the CLI can print them.
    final snapshot = PerfDoctor.snapshot();
    expect(snapshot['screens'], isA<List>());
    expect((snapshot['screens'] as List), hasLength(2));
    expect(snapshot['currentScreen'], '/details');
    expect(snapshot['memory'], isA<Map>());
    PerfDoctor.stop();
  });

  testWidgets('the overlay stays out of the way until it is turned on', (tester) async {
    PerfDoctor.start();
    await tester.pumpWidget(MaterialApp(
      home: PerfDoctorOverlay(
        interval: const Duration(milliseconds: 50),
        child: const Scaffold(body: Text('app')),
      ),
    ));

    expect(find.text('app'), findsOneWidget);
    expect(find.textContaining('perf_doctor'), findsNothing);

    PerfDoctor.toggleOverlay(true);
    await tester.pump();
    expect(find.textContaining('perf_doctor'), findsOneWidget);
    expect(find.textContaining('frames'), findsOneWidget);

    PerfDoctor.toggleOverlay(false);
    await tester.pump();
    expect(find.textContaining('perf_doctor'), findsNothing);
    expect(find.text('app'), findsOneWidget);
    PerfDoctor.stop();
  });
}
