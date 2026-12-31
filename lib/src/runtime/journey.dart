import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import 'session.dart';

/// One user journey on one timeline.
///
/// The other commands answer one question each: how many frames were late, how
/// much memory grew, which request was slow. A session joins them, so a problem
/// is located in the journey - this screen, this second, this request - instead
/// of in a single metric that has lost its context.
class JourneySample {
  JourneySample({
    required this.atMs,
    required this.screen,
    required this.heapBytes,
    required this.rssBytes,
    required this.frames,
    required this.janky,
    required this.requests,
    required this.exceptions,
  });

  final int atMs;
  final String screen;
  final int heapBytes;
  final int? rssBytes;

  /// Frames observed in this interval, not since the start. A cumulative count
  /// printed next to a per-window one reads as a contradiction: a screen that
  /// drew nothing would inherit the previous screen's total.
  final int frames;

  /// How many of those frames were over the budget.
  final int janky;
  final int requests;
  final int exceptions;

  Map<String, Object?> toJson() => {
        'atMs': atMs,
        'screen': screen,
        'heapBytes': heapBytes,
        if (rssBytes != null) 'rssBytes': rssBytes,
        'frames': frames,
        'janky': janky,
        'requests': requests,
        'exceptions': exceptions,
      };

  static JourneySample fromJson(Map<String, Object?> json) => JourneySample(
        atMs: (json['atMs'] as num?)?.toInt() ?? 0,
        screen: json['screen'] as String? ?? 'unknown',
        heapBytes: (json['heapBytes'] as num?)?.toInt() ?? 0,
        rssBytes: (json['rssBytes'] as num?)?.toInt(),
        frames: (json['frames'] as num?)?.toInt() ?? 0,
        janky: (json['janky'] as num?)?.toInt() ?? 0,
        requests: (json['requests'] as num?)?.toInt() ?? 0,
        exceptions: (json['exceptions'] as num?)?.toInt() ?? 0,
      );
}

/// A recorded journey: the samples, plus the events that happened inside it.
class Journey {
  Journey({
    required this.name,
    required this.startedAt,
    required this.seconds,
    required this.intervalMs,
    required this.samples,
    required this.frames,
    required this.requests,
    required this.exceptions,
    required this.notes,
  });

  final String name;
  final DateTime startedAt;
  final double seconds;
  final int intervalMs;
  final List<JourneySample> samples;

  /// Frame totals with the screen that was on top when they were observed.
  final List<({double ms, String screen})> frames;
  final List<({String url, int ms, int bytes, String screen})> requests;
  final List<({String message, String screen, int atMs})> exceptions;
  final List<Loc> notes;

  Map<String, Object?> toJson() => {
        'tool': 'perf_doctor',
        'command': 'session',
        'kind': 'journey',
        'name': name,
        'startedAt': startedAt.toIso8601String(),
        'seconds': seconds,
        'intervalMs': intervalMs,
        'samples': [for (final s in samples) s.toJson()],
        'frames': [
          for (final f in frames) {'ms': f.ms, 'screen': f.screen}
        ],
        'requests': [
          for (final r in requests)
            {'url': r.url, 'ms': r.ms, 'bytes': r.bytes, 'screen': r.screen}
        ],
        'exceptions': [
          for (final e in exceptions)
            {'message': e.message, 'screen': e.screen, 'atMs': e.atMs}
        ],
        'notes': [
          for (final n in notes) {'en': n.en, 'ar': n.ar}
        ],
      };

  static Journey fromJson(Map<String, Object?> json) {
    final samples = <JourneySample>[
      for (final s in (json['samples'] as List? ?? const []))
        if (s is Map) JourneySample.fromJson(s.cast<String, Object?>())
    ];
    return Journey(
      name: json['name'] as String? ?? 'journey',
      startedAt: DateTime.tryParse(json['startedAt'] as String? ?? '') ??
          DateTime.now(),
      seconds: (json['seconds'] as num?)?.toDouble() ?? 0,
      intervalMs: (json['intervalMs'] as num?)?.toInt() ?? 0,
      samples: samples,
      frames: [
        for (final f in (json['frames'] as List? ?? const []))
          if (f is Map)
            (
              ms: (f['ms'] as num?)?.toDouble() ?? 0,
              screen: f['screen'] as String? ?? 'unknown',
            )
      ],
      requests: [
        for (final r in (json['requests'] as List? ?? const []))
          if (r is Map)
            (
              url: r['url'] as String? ?? '',
              ms: (r['ms'] as num?)?.toInt() ?? 0,
              bytes: (r['bytes'] as num?)?.toInt() ?? 0,
              screen: r['screen'] as String? ?? 'unknown',
            )
      ],
      exceptions: [
        for (final e in (json['exceptions'] as List? ?? const []))
          if (e is Map)
            (
              message: e['message'] as String? ?? '',
              screen: e['screen'] as String? ?? 'unknown',
              atMs: (e['atMs'] as num?)?.toInt() ?? 0,
            )
      ],
      notes: [
        for (final n in (json['notes'] as List? ?? const []))
          if (n is Map) Loc(n['en'] as String? ?? '', n['ar'] as String? ?? '')
      ],
    );
  }
}

/// Records a journey against a running app.
///
/// Polling the VM service costs the app a little time, which the report states:
/// a recorder that changes what it measures has to say so.
Future<Journey> recordJourney({
  required String uri,
  required String name,
  int seconds = 20,
  int intervalMs = 400,
  int refreshHz = 60,
}) async {
  final notes = <Loc>[];
  final session = await VmSession.connect(uri);
  final budget = frameBudgetMs(refreshHz);
  final startedAt = DateTime.now();
  final clock = Stopwatch()..start();
  final samples = <JourneySample>[];
  final frames = <({double ms, String screen})>[];
  var seenFrames = 0;
  var screen = 'unknown';
  var requestCount = 0;
  var exceptionCount = 0;
  Map<String, Object?>? lastSnapshot;

  try {
    await session.startTimeline();
    final deadline = clock.elapsedMilliseconds + seconds * 1000;
    while (clock.elapsedMilliseconds < deadline) {
      Map<String, Object?>? snapshot;
      try {
        snapshot = await session.appSnapshot();
      } catch (_) {
        snapshot = null;
      }
      if (snapshot != null) lastSnapshot = snapshot;
      final current = snapshot?['currentScreen'];
      if (current is String && current.isNotEmpty) screen = current;

      final all = framesFromSnapshot(snapshot);
      final fresh = all.length > seenFrames
          ? all.sublist(seenFrames)
          : const <FrameSample>[];
      seenFrames = all.length;
      var lateThisInterval = 0;
      for (final f in fresh) {
        frames.add((ms: f.totalMs, screen: screen));
        if (f.totalMs > budget) lateThisInterval++;
      }

      final net = (snapshot?['network'] as Map?)?.cast<String, Object?>();
      final requests = (net?['requests'] as List? ?? const []).whereType<Map>();
      requestCount = requests.length;

      final exc =
          (snapshot?['exceptions'] as List? ?? const []).whereType<Map>();
      exceptionCount = exc.length;

      var heap = 0;
      try {
        final mem = await session.memoryUsage();
        heap = mem.heap;
      } catch (_) {
        // A paused isolate refuses the call; the sample keeps its other fields.
      }
      final rss = (snapshot?['memory'] as Map?)?['rssBytes'];

      samples.add(JourneySample(
        atMs: clock.elapsedMilliseconds,
        screen: screen,
        heapBytes: heap,
        rssBytes: rss is num ? rss.toInt() : null,
        frames: fresh.length,
        janky: lateThisInterval,
        requests: requestCount,
        exceptions: exceptionCount,
      ));
      await Future<void>.delayed(Duration(milliseconds: intervalMs));
    }
  } finally {
    await session.close();
  }

  // Requests and exceptions are read once at the end: the app accumulates them
  // as a list, so the last snapshot holds every one of them with its screen.
  final net = (lastSnapshot?['network'] as Map?)?.cast<String, Object?>();
  final requests = <({String url, int ms, int bytes, String screen})>[];
  for (final r in (net?['requests'] as List? ?? const []).whereType<Map>()) {
    requests.add((
      url: r['url'] as String? ?? '',
      ms: (r['ms'] as num?)?.toInt() ?? 0,
      bytes: (r['bytes'] as num?)?.toInt() ?? 0,
      screen: r['screen'] as String? ?? screen,
    ));
  }
  final exceptions = <({String message, String screen, int atMs})>[];
  for (final e
      in (lastSnapshot?['exceptions'] as List? ?? const []).whereType<Map>()) {
    exceptions.add((
      message: e['message'] as String? ?? '',
      screen: e['screen'] as String? ?? screen,
      atMs: (e['atMs'] as num?)?.toInt() ?? 0,
    ));
  }

  final journey = Journey(
    name: name,
    startedAt: startedAt,
    seconds: clock.elapsedMilliseconds / 1000.0,
    intervalMs: intervalMs,
    samples: samples,
    frames: frames,
    requests: requests,
    exceptions: exceptions,
    notes: [
      Loc(
          'Recorded by polling the VM service every ${intervalMs}ms for '
              '${(clock.elapsedMilliseconds / 1000).toStringAsFixed(0)}s. The polling itself '
              'costs the app a little time, so a session is slightly heavier than an unobserved '
              'run.',
          'اتسجلت بسؤال الـVM service كل $intervalMs مللي لمدة '
              '${(clock.elapsedMilliseconds / 1000).toStringAsFixed(0)} ثانية. السؤال نفسه '
              'بيكلف التطبيق شوية وقت، فالجلسة أتقل شوية من تشغيلة عادية.'),
      ...notes,
    ],
  );
  return journey;
}

/// Turns a recorded journey into one report: the timeline, then what each
/// screen did, then the exceptions and the slow requests inside it.
Report journeyReport(Journey journey, {int refreshHz = 60}) {
  final budget = frameBudgetMs(refreshHz);
  final byScreenFrames = <String, List<double>>{};
  for (final f in journey.frames) {
    byScreenFrames.putIfAbsent(f.screen, () => []).add(f.ms);
  }
  // A screen the user was on but that drew nothing new still belongs in the
  // table: dropping it would make the journey look shorter than it was.
  final allScreens = <String>{
    for (final s in journey.samples) s.screen,
    ...byScreenFrames.keys,
  }.toList();
  for (final name in allScreens) {
    byScreenFrames.putIfAbsent(name, () => <double>[]);
  }

  final findings = <Finding>[];
  final ranked = byScreenFrames.entries.toList()
    ..sort((a, b) => b.value
        .where((ms) => ms > budget)
        .length
        .compareTo(a.value.where((ms) => ms > budget).length));
  if (ranked.isNotEmpty &&
      ranked.first.value.where((ms) => ms > budget).isNotEmpty) {
    final worst = ranked.first;
    final janky = worst.value.where((ms) => ms > budget).length;
    findings.add(Finding(
      id: 'SESSION001',
      type: 'performance',
      severity: 'high',
      confidence: Confidence.proven,
      screen: worst.key,
      recommendation: Loc(
        '${worst.key} carries $janky late frame(s) out of ${worst.value.length}. That is where '
            'the journey hurt, not the average across the session.',
        '${worst.key} عليها $janky فريم متأخر من ${worst.value.length}. هنا الجلسة وجعت، '
            'مش في المتوسط على كل الجلسة.',
      ),
      evidence: {
        'title': Loc('Worst screen in the journey', 'أسوأ شاشة في الجلسة'),
        'detail': Loc(
            '$janky frame(s) over the ${budget.toStringAsFixed(1)}ms budget',
            '$janky فريم فوق ميزانية ${budget.toStringAsFixed(1)} مللي'),
      },
    ));
  }
  // Heap growth per screen, from the samples: first and last heap while that
  // screen was on top.
  final heapByScreen = <String, ({int first, int last})>{};
  for (final sample in journey.samples) {
    final prev = heapByScreen[sample.screen];
    heapByScreen[sample.screen] = (
      first: prev?.first ?? sample.heapBytes,
      last: sample.heapBytes,
    );
  }
  for (final entry in heapByScreen.entries) {
    final growth = entry.value.last - entry.value.first;
    if (growth > 5 * 1024 * 1024) {
      findings.add(Finding(
        id: 'SESSION002',
        type: 'memory',
        severity: 'medium',
        confidence: Confidence.likely,
        screen: entry.key,
        recommendation: Loc(
          'The heap grew ${(growth / (1024 * 1024)).toStringAsFixed(1)} MB while '
              '${entry.key} was on top. A journey is the right place to see this: the same growth '
              'across five screens is a different problem from growth on one.',
          'الذاكرة كبرت ${(growth / (1024 * 1024)).toStringAsFixed(1)} ميجا و${entry.key} '
              'كانت فوق. الجلسة مكان كويس تشوف ده فيه: نفس النمو على خمس شاشات مشكلة مختلفة عن '
              'نمو على شاشة واحدة.',
        ),
        evidence: {
          'title': Loc(
              'Heap growth on ${entry.key}', 'نمو الذاكرة على ${entry.key}'),
          'detail': Loc('+${(growth / (1024 * 1024)).toStringAsFixed(1)} MB',
              '+${(growth / (1024 * 1024)).toStringAsFixed(1)} ميجا'),
        },
      ));
    }
  }
  for (final e in journey.exceptions.take(10)) {
    findings.add(Finding(
      id: 'SESSION003',
      type: 'stability',
      severity: 'high',
      confidence: Confidence.proven,
      screen: e.screen,
      recommendation: Loc(
        'An exception was raised while ${e.screen} was on top: ${e.message}',
        'حصل exception و${e.screen} كانت فوق: ${e.message}',
      ),
      evidence: {
        'title': Loc('Exception in the journey', 'استثناء في الجلسة'),
        'detail': Loc(e.message, e.message),
      },
    ));
  }
  for (final r in journey.requests.where((r) => r.ms > 1000)) {
    findings.add(Finding(
      id: 'SESSION004',
      type: 'network',
      severity: 'medium',
      confidence: Confidence.proven,
      screen: r.screen,
      recommendation: Loc(
        '${r.url} took ${r.ms}ms while ${r.screen} was on top. In a journey, that is the frame '
            'the user was staring at.',
        '${r.url} خد ${r.ms} مللي و${r.screen} كانت فوق. في الجلسة، ده الفريم اللي المستخدم '
            'كان بيبص عليه.',
      ),
      evidence: {
        'title': Loc('Slow request in the journey', 'طلب بطيء في الجلسة'),
        'detail': Loc(
            '${r.ms}ms · ${r.bytes} bytes', '${r.ms} مللي · ${r.bytes} بايت'),
      },
    ));
  }

  return Report(
    command: 'session',
    titleEn: 'Journey: ${journey.name}',
    titleAr: 'الجلسة: ${journey.name}',
    summary: [
      Loc(
          'Recorded ${journey.seconds.toStringAsFixed(0)}s at ${journey.intervalMs}ms intervals '
              '· ${journey.samples.length} samples · ${journey.frames.length} frames',
          'اتسجلت ${journey.seconds.toStringAsFixed(0)} ثانية كل ${journey.intervalMs} مللي · '
              '${journey.samples.length} عيّنة · ${journey.frames.length} فريم'),
      Loc(
          'Screens in the journey: ${allScreens.length} · '
              '${journey.exceptions.length} exception(s) · ${journey.requests.length} request(s)',
          'الشاشات في الجلسة: ${byScreenFrames.length} · ${journey.exceptions.length} استثناء · '
              '${journey.requests.length} طلب'),
      Loc(
          'Each timeline row is one interval: the frames that arrived in it and how many of '
              'those were late. The totals are in the last row and in the per-screen table.',
          'كل سطر في الخط الزمني فترة واحدة: الفريمات اللي وصلت فيها وكام واحد منهم اتأخر. '
              'الإجمالي في آخر سطر وفي جدول الشاشات.'),
      Loc(
          'Frames are attributed to the screen that was on top when the sample saw them, so '
              'a transition can land on either side. The totals are exact; the split during a '
              'route change is approximate, and this is why.',
          'الفريمات بتتنسل للشاشة اللي كانت فوق وقت العيّنة، فانتقال ممكن يتحسب على أي ناحية. '
              'الإجمالي دقيق؛ التقسيم وقت تغيير الشاشة تقريبي، وده السبب.'),
      Loc('Frame budget ${budget.toStringAsFixed(1)}ms at ${refreshHz}Hz',
          'ميزانية الفريم ${budget.toStringAsFixed(1)} مللي عند $refreshHz هرتز'),
    ],
    findings: findings,
    notes: journey.notes,
    sections: [
      ReportSection(
        titleEn: 'Timeline',
        titleAr: 'الخط الزمني',
        bodyEn: _timelineTable(journey, arabic: false),
        bodyAr: _timelineTable(journey, arabic: true),
      ),
      ReportSection(
        titleEn: 'Per screen',
        titleAr: 'لكل شاشة',
        bodyEn: _screenTable(byScreenFrames, budget, arabic: false),
        bodyAr: _screenTable(byScreenFrames, budget, arabic: true),
      ),
    ],
    facts: {
      'name': journey.name,
      'seconds': journey.seconds,
      'samples': journey.samples.length,
      'frames': journey.frames.length,
      'screens': allScreens,
      'exceptions': journey.exceptions.length,
      'requests': journey.requests.length,
    },
    showFindingTable: true,
  );
}

String _timelineTable(Journey journey, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الوقت | الشاشة | فريمات في الفترة دي | متأخرة في الفترة دي | الذاكرة |'
      : '| t | Screen | Frames in this interval | Late in this interval | Heap |');
  b.writeln('|---|---|---|---|---|');
  for (final s in journey.samples.take(30)) {
    b.writeln(
        '| ${(s.atMs / 1000).toStringAsFixed(1)}s | ${s.screen} | ${s.frames} | '
        '${s.janky} | ${(s.heapBytes / (1024 * 1024)).toStringAsFixed(1)} MB |');
  }
  final totalFrames = journey.samples.fold<int>(0, (sum, s) => sum + s.frames);
  final totalLate = journey.samples.fold<int>(0, (sum, s) => sum + s.janky);
  b.writeln(
      '| ${arabic ? 'الإجمالي' : 'total'} | | $totalFrames | $totalLate | |');
  if (journey.samples.length > 30) {
    b.writeln();
    b.writeln(arabic
        ? '_${journey.samples.length - 30} عيّنة كمان في الـJSON._'
        : '_${journey.samples.length - 30} more samples in the JSON._');
  }
  return b.toString();
}

String _screenTable(Map<String, List<double>> byScreen, double budget,
    {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الشاشة | فريمات | متأخرة | أوسط | أسوأ |'
      : '| Screen | Frames | Late | Median | Worst |');
  b.writeln('|---|---|---|---|---|');
  final entries = byScreen.entries.toList()
    ..sort((a, b) => b.value.length.compareTo(a.value.length));
  for (final e in entries) {
    if (e.value.isEmpty) {
      b.writeln('| ${e.key} | 0 | - | - | - |');
      continue;
    }
    final values = [...e.value]..sort();
    final median = values.isEmpty ? 0.0 : values[values.length ~/ 2];
    final worst = values.isEmpty ? 0.0 : values.last;
    b.writeln('| ${e.key} | ${values.length} | '
        '${values.where((ms) => ms > budget).length} | '
        '${median.toStringAsFixed(2)} ms | ${worst.toStringAsFixed(2)} ms |');
  }
  return b.toString();
}

/// Reads a recorded session file.
Journey readJourney(String path) {
  final json = jsonDecode(File(path).readAsStringSync());
  if (json is! Map<String, Object?> || json['kind'] != 'journey') {
    throw FormatException(
        '$path is not a session file. Record one with "perf_doctor session record --uri URI".');
  }
  return Journey.fromJson(json);
}
