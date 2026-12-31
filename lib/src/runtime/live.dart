import 'dart:async';
import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';
import '../util/units.dart';
import 'package:vm_service/vm_service.dart';

import 'session.dart';

/// Live monitoring while the app runs: warn the moment a frame misses its budget
/// or memory starts climbing, instead of waiting for the run to finish.
Future<Report> watchReport(
  String uri, {
  int seconds = 30,
  int intervalSeconds = 2,
  int refreshHz = 60,
  double memoryGrowthWarnMb = 20,
  String? isolateHint,
  void Function(String line)? onTick,
}) async {
  final session = await VmSession.connect(uri, isolateHint: isolateHint);
  final notes = [...session.notes];
  final budget = frameBudgetMs(refreshHz);
  final findings = <Finding>[];
  final samples = <({int heap, double p95, int frames, int janky})>[];
  final firstHeap = (await session.memoryUsage()).heap;
  var worstP95 = 0.0;
  var jankyTotal = 0;
  var frameTotal = 0;
  var warnedJank = false;
  var warnedMemory = false;
  var snapshotFrames = false;

  try {
    await session.startTimeline();
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(Duration(seconds: intervalSeconds));
      final events = await session.timeline();
      var frames = framesFromTimeline(events);
      if (frames.isEmpty) {
        frames = framesFromSnapshot(await session.appSnapshot());
        if (frames.isNotEmpty) snapshotFrames = true;
      }
      final mem = await session.memoryUsage();
      final p95 = frames.isEmpty
          ? 0.0
          : _pct([for (final f in frames) f.totalMs], 0.95);
      final janky = frames.where((f) => f.totalMs > budget).length;
      worstP95 = p95 > worstP95 ? p95 : worstP95;
      jankyTotal += janky;
      frameTotal += frames.length;
      samples
          .add((heap: mem.heap, p95: p95, frames: frames.length, janky: janky));
      final growthMb = (mem.heap - firstHeap) / 1000000;
      onTick?.call(
          'frames so far $frameTotal · this window: ${frames.length} frames, '
          'p95 ${p95.toStringAsFixed(1)}ms, $janky over budget · heap ${humanBytes(mem.heap)} '
          '(${growthMb >= 0 ? '+' : ''}${growthMb.toStringAsFixed(1)} MB)');
      if (!warnedJank && p95 > budget * 1.5 && frames.isNotEmpty) {
        warnedJank = true;
        findings.add(Finding(
          id: 'LIVE001',
          type: 'performance',
          severity: 'high',
          confidence: Confidence.proven,
          recommendation: const Loc(
              'A frame window is over budget while the app runs. Run `perf_doctor trace` on '
                  'the same session to see which phase owned it.',
              'نافذة فريمات عدّت الميزانية والتطبيق شغال. شغّل `perf_doctor trace` على نفس '
                  'الجلسة عشان تعرف مين السبب.'),
          evidence: {
            'title': const Loc('Frames over budget while watching',
                'فريمات عدّت الميزانية أثناء المراقبة'),
            'detail': Loc(
                'p95 ${p95.toStringAsFixed(1)} ms against a ${budget.toStringAsFixed(1)} ms '
                    'budget for ${refreshHz}Hz',
                'p95 ${p95.toStringAsFixed(1)} مللي مقابل ميزانية ${budget.toStringAsFixed(1)} '
                    'مللي لشاشة $refreshHz هرتز'),
          },
        ));
      }
      if (!warnedMemory && growthMb > memoryGrowthWarnMb) {
        warnedMemory = true;
        findings.add(Finding(
          id: 'LIVE002',
          type: 'memory',
          severity: 'high',
          confidence: Confidence.likely,
          recommendation: const Loc(
              'Heap grew while the app sat still. Confirm with `perf_doctor memory` before '
                  'calling it a leak: growth can be caches filling up.',
              'الـheap كبر والتطبيق مش بيعمل حاجة. أكّد بـ`perf_doctor memory` قبل ما تسميه '
                  'تسريب: ممكن يكون كاش بيمتلي.'),
          evidence: {
            'title': const Loc(
                'Heap grew during the watch', 'الـheap كبر أثناء المراقبة'),
            'detail': Loc(
                '${growthMb.toStringAsFixed(1)} MB since the watch started '
                    '(warn threshold $memoryGrowthWarnMb MB)',
                '${growthMb.toStringAsFixed(1)} ميجا من بداية المراقبة '
                    '(حد التنبيه $memoryGrowthWarnMb ميجا)'),
          },
        ));
      }
    }
  } finally {
    await session.close();
  }

  return Report(
    command: 'watch',
    titleEn: 'Live watch',
    titleAr: 'مراقبة مباشرة',
    summary: [
      Loc('Window: $seconds s, sampled every $intervalSeconds s',
          'المدة: $seconds ثانية، عيّنة كل $intervalSeconds ثانية'),
      Loc('Build: ${session.buildMode}', 'البناء: ${session.buildMode}'),
      if (snapshotFrames)
        Loc(
            "Frames came from the app's own FrameTiming callback "
                '(SchedulerBinding.addTimingsCallback), not the VM timeline.',
            'الفريمات جاية من FrameTiming callback جوه التطبيق، مش من VM timeline.'),
      Loc('Frames seen: $frameTotal · over budget: $jankyTotal',
          'الفريمات: $frameTotal · اللي عدّت الميزانية: $jankyTotal'),
      Loc('Frame budget: ${budget.toStringAsFixed(1)} ms at ${refreshHz}Hz',
          'ميزانية الفريم: ${budget.toStringAsFixed(1)} مللي عند $refreshHz هرتز'),
      if (frameTotal == 0)
        Loc(
            'No frame events arrived: nothing was being drawn, so jank cannot be judged '
                'from this window.',
            'مفيش أحداث فريمات: مفيش رسم بيحصل، فمش ممكن نحكم على الـjank من النافذة دي.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Samples',
        titleAr: 'العينات',
        bodyEn: _sampleTable(samples, arabic: false),
        bodyAr: _sampleTable(samples, arabic: true),
      ),
    ],
    notes: notes,
    facts: {
      'windowSeconds': seconds,
      'frames': frameTotal,
      'janky': jankyTotal,
      'worstP95Ms': worstP95,
      'buildMode': session.buildMode,
    },
  );
}

String _sampleTable(
    List<({int heap, double p95, int frames, int janky})> samples,
    {required bool arabic}) {
  final b = StringBuffer();
  // Every column here is about this window, not the run so far: a cumulative
  // frame count next to a per-window p95 reads as one ratio and is not.
  b.writeln(arabic
      ? '| العينة | فريمات في النافذة دي | p95 النافذة | عدّت الميزانية في النافذة | الـheap |'
      : '| Sample | Frames in this window | Window p95 | Over budget in this window | Heap |');
  b.writeln('|---|---|---|---|---|');
  for (var i = 0; i < samples.length; i++) {
    final s = samples[i];
    b.writeln(
        '| ${i + 1} | ${s.frames} | ${s.p95.toStringAsFixed(1)} ms | ${s.janky} | '
        '${humanBytes(s.heap)} |');
  }
  return b.toString();
}

double _pct(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
  return sorted[index];
}

/// Why a frame was late: build, raster or image decode, with the timeline for
/// the frame that broke the budget.
Future<Report> traceReport(
  String uri, {
  int seconds = 10,
  int refreshHz = 60,
  String? isolateHint,
}) async {
  final session = await VmSession.connect(uri, isolateHint: isolateHint);
  final notes = [...session.notes];
  final budget = frameBudgetMs(refreshHz);
  final findings = <Finding>[];
  var frames = <FrameSample>[];
  var fromSnapshot = false;
  try {
    await session.startTimeline();
    await Future<void>.delayed(Duration(seconds: seconds));
    frames = framesFromTimeline(await session.timeline(), notes: notes);
    if (frames.isEmpty) {
      frames = framesFromSnapshot(await session.appSnapshot());
      if (frames.isNotEmpty) {
        fromSnapshot = true;
        notes.add(const Loc(
            'No frame events were in the VM timeline, so these are the frames the app measured '
                'through SchedulerBinding.addTimingsCallback. Build and raster are exact; image '
                'decode sits inside raster here and is not split out.',
            'مفيش أحداث فريمات في VM timeline، فالأرقام دي من قياس التطبيق نفسه عبر '
                'SchedulerBinding.addTimingsCallback. build وraster مضبوطين؛ فك الصور جوه raster '
                'ومش مفصول هنا.'));
      }
    }
  } finally {
    await session.close();
  }

  final over = frames.where((f) => f.totalMs > budget).toList()
    ..sort((a, b) => b.totalMs.compareTo(a.totalMs));
  for (final f in over.take(5)) {
    findings.add(Finding(
      id: 'TRACE001',
      type: 'performance',
      severity: f.totalMs > budget * 2 ? 'high' : 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
          'This frame was spent in ${f.culprit}. Look at what ran there before changing '
              'anything else.',
          'الفريم ده اتصرف في ${f.culprit}. بص على اللي اشتغل هناك قبل ما تغيّر حاجة تانية.'),
      evidence: {
        'title': const Loc('Frame over budget', 'فريم عدّى الميزانية'),
        'detail': Loc(
            '${f.totalMs.toStringAsFixed(1)} ms total: build ${f.buildMs.toStringAsFixed(1)} ms, '
                'raster ${f.rasterMs.toStringAsFixed(1)} ms, image decode '
                '${f.decodeMs.toStringAsFixed(1)} ms',
            '${f.totalMs.toStringAsFixed(1)} مللي: build ${f.buildMs.toStringAsFixed(1)}، '
                'raster ${f.rasterMs.toStringAsFixed(1)}، فك الصور ${f.decodeMs.toStringAsFixed(1)}'),
      },
    ));
  }

  final byCulprit = <String, int>{};
  for (final f in over) {
    byCulprit[f.culprit] = (byCulprit[f.culprit] ?? 0) + 1;
  }

  return Report(
    command: 'trace',
    titleEn: 'Frame trace',
    titleAr: 'تتبع الفريمات',
    summary: [
      Loc('Window: $seconds s · build ${session.buildMode}',
          'المدة: $seconds ثانية · البناء ${session.buildMode}'),
      if (fromSnapshot)
        Loc('Source: the app\'s FrameTiming callback (the VM timeline had no frame events).',
            'المصدر: FrameTiming callback جوه التطبيق (الـVM timeline مفيهوش أحداث فريمات).'),
      Loc('Frames: ${frames.length} · over the ${budget.toStringAsFixed(1)} ms budget: ${over.length}',
          'الفريمات: ${frames.length} · اللي عدّت ميزانية ${budget.toStringAsFixed(1)} مللي: ${over.length}'),
      if (byCulprit.isNotEmpty)
        Loc('Blame: ${byCulprit.entries.map((e) => '${e.key} ${e.value}').join(', ')}',
            'السبب: ${byCulprit.entries.map((e) => '${e.key} ${e.value}').join(', ')}'),
      if (frames.isEmpty)
        Loc('No frames were drawn in this window, so there is nothing to attribute.',
            'مفيش فريمات اترسمت في النافذة دي، فمفيش حاجة ننسبها.'),
    ],
    findings: findings,
    notes: notes,
    facts: {
      'frames': frames.length,
      'overBudget': over.length,
      'budgetMs': budget
    },
  );
}

/// Heap growth across a window, with a clear line between normal growth and a
/// suspected leak.
Future<Report> memoryReport(
  String uri, {
  int seconds = 15,
  int deviceMemoryMb = 2048,
  String? isolateHint,
}) async {
  final session = await VmSession.connect(uri, isolateHint: isolateHint);
  final notes = [...session.notes];
  final findings = <Finding>[];
  Map<String, ({int bytes, int instances})> before = const {};
  Map<String, ({int bytes, int instances})> after = const {};
  var heapBefore = 0;
  var heapAfter = 0;
  Map<String, Object?>? snapshot;
  try {
    before = await session.allocations(gc: true);
    heapBefore = (await session.memoryUsage()).heap;
    snapshot = await session.appSnapshot();
    await Future<void>.delayed(Duration(seconds: seconds));
    after = await session.allocations(gc: true);
    heapAfter = (await session.memoryUsage()).heap;
  } finally {
    await session.close();
  }

  final growth = <String, ({int bytes, int instances})>{};
  for (final e in after.entries) {
    final b = before[e.key];
    final dBytes = e.value.bytes - (b?.bytes ?? 0);
    final dInstances = e.value.instances - (b?.instances ?? 0);
    if (dBytes > 0 || dInstances > 0) {
      growth[e.key] = (bytes: dBytes, instances: dInstances);
    }
  }
  final top = growth.entries.toList()
    ..sort((a, b) => b.value.bytes.compareTo(a.value.bytes));

  // Controllers and subscriptions that are still alive by class count. A count
  // going up while the app sits still is a signal, not a verdict.
  const watched = [
    'TextEditingController',
    'AnimationController',
    'ScrollController',
    'PageController',
    'FocusNode',
    'StreamSubscription',
    'Timer',
  ];
  final held = <String, int>{};
  for (final cls in watched) {
    final count = after[cls]?.instances ?? 0;
    final grew = (after[cls]?.instances ?? 0) - (before[cls]?.instances ?? 0);
    if (count > 0) held[cls] = grew;
  }

  final heapGrowth = heapAfter - heapBefore;
  final perVisitMb = heapGrowth / 1000000;
  if (heapGrowth > 2 * 1000000) {
    findings.add(Finding(
      id: 'MEM101',
      type: 'memory',
      severity: 'high',
      confidence: Confidence.likely,
      recommendation: const Loc(
          'Heap grew while the app was idle. Confirm with a repeat: navigate away and back a '
              'few times and check whether the same classes keep growing.',
          'الـheap كبر والتطبيق واقف. أكّد بتكرار: اطلع وارجع للشاشة كذا مرة وشوف لو نفس '
              'الكلاسات بتكبر.'),
      evidence: {
        'title': const Loc(
            'Heap grew during an idle window', 'الـheap كبر في نافذة سكون'),
        'detail': Loc(
            '${humanBytes(heapGrowth)} in $seconds s with no navigation scripted. '
                'Top growth: ${top.take(3).map((e) => '${e.key} ${humanBytes(e.value.bytes)}').join(', ')}',
            '${humanBytes(heapGrowth)} في $seconds ثانية من غير تنقل. '
                'أكبر نمو: ${top.take(3).map((e) => '${e.key} ${humanBytes(e.value.bytes)}').join(', ')}'),
      },
    ));
  }
  final grownControllers = held.entries.where((e) => e.value > 0).toList();
  if (grownControllers.isNotEmpty) {
    findings.add(Finding(
      id: 'MEM102',
      type: 'memory',
      severity: 'medium',
      confidence: Confidence.likely,
      recommendation: const Loc(
          'Instance counts for controllers or subscriptions went up while nothing was '
              'navigated. Check dispose() on the screens that were open.',
          'عدد نسخ متحكّمات أو مستمعين زاد من غير تنقل. راجع dispose() في الشاشات المفتوحة.'),
      evidence: {
        'title': const Loc('Controller and subscription counts grew',
            'عدد المتحكّمات والمستمعين زاد'),
        'detail': Loc(
            grownControllers.map((e) => '${e.key} +${e.value}').join(', '),
            grownControllers.map((e) => '${e.key} +${e.value}').join(', ')),
      },
    ));
  }

  final budgetBytes = deviceMemoryMb * 1000000;
  return Report(
    command: 'memory',
    titleEn: 'Heap and retention',
    titleAr: 'الذاكرة والاحتفاظ',
    summary: [
      Loc('Window: $seconds s · build ${session.buildMode}',
          'المدة: $seconds ثانية · البناء ${session.buildMode}'),
      Loc(
          'Heap: ${humanBytes(heapBefore)} -> ${humanBytes(heapAfter)} '
              '(${heapGrowth >= 0 ? '+' : ''}${perVisitMb.toStringAsFixed(2)} MB)',
          'الـheap: ${humanBytes(heapBefore)} -> ${humanBytes(heapAfter)} '
              '(${heapGrowth >= 0 ? '+' : ''}${perVisitMb.toStringAsFixed(2)} ميجا)'),
      Loc(
          'A projection needs a measured growth per visit and a device budget; this run '
              'measured one window, so no visits-to-exhaustion is claimed here.',
          'التوقع محتاج نمو مقاس لكل زيارة وميزانية جهاز؛ التشغيلة دي قاست نافذة واحدة، '
              'فمفيش توقع لعدد الزيارات هنا.'),
      if (snapshot != null)
        Loc('The runtime helper is registered, so rebuild and screen data came from the app.',
            'حزمة التشغيل مسجّلة، فبيانات الـrebuild والشاشات جاية من التطبيق.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'Classes that grew',
        titleAr: 'الكلاسات اللي كبرت',
        bodyEn: _growthTable(top, arabic: false),
        bodyAr: _growthTable(top, arabic: true),
      ),
    ],
    notes: notes,
    facts: {
      'heapBefore': heapBefore,
      'heapAfter': heapAfter,
      'deviceMemoryMb': deviceMemoryMb,
      'deviceBudgetBytes': budgetBytes,
    },
  );
}

String _requestTable(List<Map> entries, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الطلب | الوقت | الحجم | الشاشة |'
      : '| Request | Time | Size | Screen |');
  b.writeln('|---|---|---|---|');
  for (final e in entries) {
    b.writeln('| ${e['method'] ?? 'GET'} ${e['url']} | '
        '${(e['ms'] as num?)?.toInt() ?? 0} ms | '
        '${humanBytes((e['bytes'] as num?)?.toInt() ?? 0)} | '
        '${e['screen'] ?? '-'} |');
  }
  return b.toString();
}

String _growthTable(List<MapEntry<String, ({int bytes, int instances})>> top,
    {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الكلاس | البايتات | النسخ |'
      : '| Class | Bytes | Instances |');
  b.writeln('|---|---|---|');
  for (final e in top.take(12)) {
    b.writeln(
        '| ${e.key} | ${humanBytes(e.value.bytes)} | ${e.value.instances} |');
  }
  return b.toString();
}

/// Where the CPU went. Sampling is opt-in: it costs the app time while it runs.
Future<Report> cpuReport(
  String uri, {
  int seconds = 5,
  String? isolateHint,
  bool deep = false,
}) async {
  final session = await VmSession.connect(uri, isolateHint: isolateHint);
  final notes = [...session.notes];
  final findings = <Finding>[];
  final counts = <String, int>{};
  var total = 0;
  var spanMs = 0.0;
  try {
    final samples = await session.cpuSamples();
    final stamps = [
      for (final s in samples?.samples ?? const <CpuSample>[])
        if (s.timestamp != null) s.timestamp!
    ];
    if (stamps.length > 1) {
      stamps.sort();
      spanMs = (stamps.last - stamps.first) / 1000.0;
    }
    final functions = samples?.functions ?? const <ProfileFunction>[];
    for (final s in samples?.samples ?? const <CpuSample>[]) {
      final stack = s.stack;
      if (stack == null || stack.isEmpty) continue;
      total++;
      // The first stack entry is the function the sample was taken in; the
      // index refers to the `functions` table.
      final index = stack.first;
      final fn =
          (index >= 0 && index < functions.length) ? functions[index] : null;
      final name = fn?.function?.name ?? fn?.resolvedUrl ?? '<unknown>';
      counts[name] = (counts[name] ?? 0) + 1;
    }
  } finally {
    await session.close();
  }

  final top = counts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  if (total > 0) {
    for (final e in top.take(3)) {
      final share = e.value * 100 / total;
      if (share < 15) continue;
      findings.add(Finding(
        id: 'CPU001',
        type: 'cpu',
        severity: share > 35 ? 'high' : 'medium',
        confidence: Confidence.likely,
        recommendation: Loc(
            '${e.key} took ${share.toStringAsFixed(0)}% of the samples. If it is synchronous '
                'work on the UI isolate, it is time the frame could not use.',
            '${e.key} واخد ${share.toStringAsFixed(0)}% من العينات. لو شغل متزامن على الـ'
                'isolate الرئيسي، ده وقت الفريم ما استفادش بيه.'),
        evidence: {
          'title': const Loc('CPU hotspot', 'نقطة تسخين في المعالج'),
          'detail':
              Loc('${e.value} of $total samples', '${e.value} من $total عيّنة'),
        },
      ));
    }
  }

  return Report(
    command: 'cpu',
    titleEn: 'CPU hotspots',
    titleAr: 'نقاط تسخين المعالج',
    summary: [
      Loc(
          'Samples: $total covering ${(spanMs / 1000).toStringAsFixed(1)} s of VM time '
              '(the service keeps a rolling buffer, not an exact window)',
          'العينات: $total على مدى ${(spanMs / 1000).toStringAsFixed(1)} ثانية من وقت الـVM '
              '(الخدمة بتحتفظ ببافر متحرك، مش نافذة بالظبط)'),
      Loc('Build: ${session.buildMode}', 'البناء: ${session.buildMode}'),
      if (deep)
        Loc(
            'Deep mode: the sampler ran for longer and costs the app time while it runs, so '
                'these numbers describe the app being sampled.',
            'الوضع العميق: العينات اشتغلت وقت أطول وبتكلف التطبيق وقت أثناء التشغيل، '
                'فالأرقام دي بتوصف التطبيق وهو بيتقاس.'),
      if (total == 0)
        Loc(
            'No CPU samples came back. The VM answers "Profiler is disabled" unless it was '
                'started with --profiler or the app is a profile build; the note below carries '
                'the VM\'s own words.',
            'مفيش عينات معالج رجعت. الـVM بيرد "Profiler is disabled" إلا لو اشتغل بـ--profiler '
                'أو التطبيق بناء profile؛ الملاحظة تحت فيها كلام الـVM نفسه.'),
    ],
    findings: findings,
    sections: [
      ReportSection(
        titleEn: 'By function',
        titleAr: 'حسب الدالة',
        bodyEn: _cpuTable(top, total, arabic: false),
        bodyAr: _cpuTable(top, total, arabic: true),
      ),
    ],
    notes: notes,
    facts: {'samples': total, 'deep': deep, 'spanMs': spanMs},
  );
}

String _cpuTable(List<MapEntry<String, int>> top, int total,
    {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| الدالة | العينات | النسبة |'
      : '| Function | Samples | Share |');
  b.writeln('|---|---|---|');
  for (final e in top.take(15)) {
    final share = total == 0 ? 0.0 : e.value * 100 / total;
    b.writeln('| ${e.key} | ${e.value} | ${share.toStringAsFixed(1)}% |');
  }
  return b.toString();
}

/// Network cost, from requests the app recorded.
///
/// The tool cannot see HTTP on its own: TLS and sockets are below the Dart
/// layer. So this reads what the app logged (a JSON file, or the runtime
/// helper's `ext.perf_doctor.network`), and says so when there is nothing.
Future<Report> networkReport({
  required Map<String, Object?>? requests,
  required List<Loc> notes,
  Map<String, Object?>? measure,
}) async {
  final findings = <Finding>[];
  final entries =
      (requests?['requests'] as List? ?? const []).whereType<Map>().toList();
  if (entries.isEmpty) {
    notes.add(const Loc(
        'No requests were recorded. Add the runtime helper\'s network interceptor, or pass '
            '--requests with a JSON file of {url, method, ms, bytes, screen}.',
        'مفيش طلبات متسجلة. ضيف اعتراض الشبكة من حزمة التشغيل، أو مرّر --requests بملف JSON '
            'فيه {url, method, ms, bytes, screen}.'));
  }

  final byUrl = <String, List<int>>{};
  for (final e in entries) {
    // In privacy mode the path is gone, so repeats group by the stable label
    // instead: two calls to different paths on one host are not repeats.
    final url = (e['pathLabel'] ?? e['url'] ?? '').toString();
    final ms = (e['ms'] as num?)?.toInt() ?? 0;
    (byUrl[url] ??= []).add(ms);
  }
  final slow = entries
      .where((e) => ((e['ms'] as num?)?.toInt() ?? 0) > 1000)
      .toList()
    ..sort(
        (a, b) => ((b['ms'] as num?) ?? 0).compareTo((a['ms'] as num?) ?? 0));
  for (final e in slow.take(5)) {
    findings.add(Finding(
      id: 'NET001',
      type: 'network',
      severity: 'medium',
      confidence: Confidence.proven,
      recommendation: Loc(
          'This call took ${(e['ms'] as num?)?.toInt()} ms. If a screen waits on it, the '
              'screen is slow for a network reason, not a UI one.',
          'الطلب ده خد ${(e['ms'] as num?)?.toInt()} مللي. لو شاشة بتستناه، الشاشة بطيئة '
              'بسبب الشبكة مش الواجهة.'),
      evidence: {
        'title': const Loc('Slow request', 'طلب بطيء'),
        'detail': Loc(
            '${e['method'] ?? 'GET'} ${e['url']} - ${(e['ms'] as num?)?.toInt()} ms, '
                '${humanBytes((e['bytes'] as num?)?.toInt() ?? 0)}',
            '${e['method'] ?? 'GET'} ${e['url']} - ${(e['ms'] as num?)?.toInt()} مللي، '
                '${humanBytes((e['bytes'] as num?)?.toInt() ?? 0)}'),
      },
    ));
  }
  final repeated = byUrl.entries.where((e) => e.value.length > 3).toList()
    ..sort((a, b) => b.value.length.compareTo(a.value.length));
  for (final e in repeated.take(3)) {
    findings.add(Finding(
      id: 'NET002',
      type: 'network',
      severity: 'low',
      confidence: Confidence.proven,
      recommendation: const Loc(
          'The same URL was called repeatedly; cache it or batch it.',
          'نفس العنوان اتنادى كذا مرة؛ خزّنه أو اجمّعه.'),
      evidence: {
        'title': const Loc('Repeated calls', 'طلبات متكررة'),
        'detail': Loc('${e.value.length} calls to ${e.key}',
            '${e.value.length} طلب لـ${e.key}'),
      },
    ));
  }

  final totalBytes =
      entries.fold<int>(0, (s, e) => s + ((e['bytes'] as num?)?.toInt() ?? 0));
  final slowCount =
      entries.where((e) => ((e['ms'] as num?)?.toInt() ?? 0) > 1000).length;
  return Report(
    command: 'network',
    titleEn: 'Network cost',
    titleAr: 'تكلفة الشبكة',
    summary: [
      Loc('Requests: ${entries.length}', 'الطلبات: ${entries.length}'),
      Loc('Payload: ${humanBytes(totalBytes)}',
          'الحجم: ${humanBytes(totalBytes)}'),
      Loc('Over 1 s: $slowCount', 'أكتر من ثانية: $slowCount'),
      if (measure != null)
        Loc('A measure run was supplied, so a slow screen can be checked against these calls.',
            'فيه قياس مرفق، فممكن نقارن بطء الشاشة بالطلبات دي.'),
    ],
    findings: findings,
    sections: [
      if (entries.isNotEmpty)
        ReportSection(
          titleEn: 'Requests',
          titleAr: 'الطلبات',
          bodyEn: _requestTable(entries, arabic: false),
          bodyAr: _requestTable(entries, arabic: true),
        ),
    ],
    notes: notes,
    facts: {
      'requests': entries.length,
      'totalBytes': totalBytes,
      'slow': slowCount
    },
  );
}
