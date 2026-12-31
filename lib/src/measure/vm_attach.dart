import 'dart:async';
import 'dart:math' as math;

import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import '../util/localized.dart';
import '../util/units.dart';
import 'attribution.dart';
import 'projection.dart';

/// Frame timings collected from the VM timeline while the app ran.
class FrameStats {
  FrameStats(this.buildMs, this.rasterMs);

  final List<double> buildMs;
  final List<double> rasterMs;

  int get frames => buildMs.length;

  double _pct(List<double> values, double p) {
    if (values.isEmpty) return 0;
    final sorted = [...values]..sort();
    final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[index];
  }

  double get p50Build => _pct(buildMs, 0.5);
  double get p95Build => _pct(buildMs, 0.95);
  double get p95Raster => _pct(rasterMs, 0.95);
  double get worstBuild => buildMs.isEmpty ? 0 : buildMs.reduce(math.max);
  double get worstRaster => rasterMs.isEmpty ? 0 : rasterMs.reduce(math.max);

  int jankyFrames(double budgetMs) {
    var count = 0;
    for (var i = 0; i < frames; i++) {
      final raster = i < rasterMs.length ? rasterMs[i] : 0;
      if (buildMs[i] + raster > budgetMs) count++;
    }
    return count;
  }
}

class ClassAllocation {
  ClassAllocation(this.name, this.bytes, this.instances);
  final String name;
  final int bytes;
  final int instances;
}

/// Everything one measurement window produced.
class MeasureReport {
  MeasureReport({
    required this.uri,
    required this.isolateName,
    required this.isolateId,
    required this.assertsEnabled,
    required this.heapBefore,
    required this.heapAfter,
    required this.externalBefore,
    required this.externalAfter,
    required this.rss,
    this.deep = false,
    this.cpuSamples = 0,
    required this.frames,
    required this.biggest,
    required this.windowSeconds,
    required this.notes,
    this.appExtensionSnapshot,
    this.deviceMemoryMb = 2048,
  });

  final String uri;
  final String isolateName;
  final String isolateId;
  final bool assertsEnabled;
  final int heapBefore;
  final int heapAfter;
  final int externalBefore;
  final int externalAfter;
  final int rss;

  /// Deep mode changes the measurement: extra timeline streams and a CPU
  /// sampler run while the app is being measured.
  final bool deep;
  final int cpuSamples;
  final FrameStats frames;
  final List<ClassAllocation> biggest;
  final int windowSeconds;
  final List<Loc> notes;
  final Map<String, Object?>? appExtensionSnapshot;

  /// The device memory the projection assumes. Stated in the output, never
  /// presented as a measured figure.
  final int deviceMemoryMb;

  bool get isDebug => assertsEnabled;

  /// What the VM says about asserts. A Flutter debug build has them on; a
  /// profile or release build has them off. A plain Dart VM has them off too,
  /// so this is a signal about the build, not proof of a profile build.
  String get buildMode => assertsEnabled
      ? 'debug (asserts on)'
      : 'asserts off (profile or release)';
}

/// Attaches to a running Dart VM (a Flutter app in profile mode, typically) and
/// measures for [seconds]. Nothing is executed in the app beyond the timeline
/// flags and one allocation profile.
Future<MeasureReport> measureVm({
  required String uri,
  int seconds = 10,
  String? isolateHint,
  bool collectTimeline = true,
  int deviceMemoryMb = 2048,
  bool deep = false,
}) async {
  final notes = <Loc>[];
  final service = await vmServiceConnectUri(uri);
  try {
    final vm = await service.getVM();
    final isolates = vm.isolates ?? const <IsolateRef>[];
    if (isolates.isEmpty) {
      throw StateError('The VM service is connected but reports no isolates.');
    }
    IsolateRef? chosen;
    for (final ref in isolates) {
      if (ref.name != null && ref.name!.contains('main')) {
        chosen = ref;
        break;
      }
    }
    chosen ??= isolates.first;
    if (isolateHint != null) {
      for (final ref in isolates) {
        if (ref.name == isolateHint || ref.id == isolateHint) {
          chosen = ref;
          break;
        }
      }
    }
    final IsolateRef target = chosen ?? isolates.first;
    final isolate = await service.getIsolate(target.id!);

    var asserts = false;
    try {
      final flags = await service.getFlagList();
      for (final flag in flags.flags ?? const <Flag>[]) {
        if (flag.name == 'enable-asserts') {
          asserts = flag.valueAsString == 'true';
        }
      }
    } catch (_) {
      notes.add(const Loc(
          'Could not read the VM flags, so the build mode is unknown.',
          'مقدرتش أقرأ VM flags، فنوع البناء مش معروف.'));
    }

    final memBefore = await service.getMemoryUsage(target.id!);
    var rss = 0;
    try {
      final process = await service.getProcessMemoryUsage();
      rss = process.root?.size ?? 0;
    } catch (_) {
      notes.add(const Loc('Process RSS is not exposed by this VM service.',
          'الـRSS مش متاح من الـVM service ده.'));
    }

    if (collectTimeline) {
      try {
        // Deep mode turns on the API and compiler streams too. They cost the app
        // time, so the report says the measurement changed the thing it measured.
        await service.setVMTimelineFlags(deep
            ? const ['Dart', 'Embedder', 'GC', 'Compiler', 'API']
            : const ['Dart', 'Embedder', 'GC']);
        await service.clearVMTimeline();
      } catch (_) {
        notes.add(const Loc(
            'The timeline streams could not be enabled on this VM.',
            'مقدرتش أشغّل timeline streams على الـVM ده.'));
      }
    }

    await Future<void>.delayed(Duration(seconds: seconds));

    final frameStats = FrameStats(<double>[], <double>[]);
    if (collectTimeline) {
      try {
        final timeline = await service.getVMTimeline();
        _readFrames(timeline, frameStats, notes);
      } catch (e) {
        notes
            .add(Loc('Timeline read failed: $e', 'قراءة الـtimeline فشلت: $e'));
      }
    }

    final memAfter = await service.getMemoryUsage(target.id!);

    CpuSamples? cpuSamples;
    if (deep) {
      try {
        final now = DateTime.now().microsecondsSinceEpoch;
        cpuSamples =
            await service.getCpuSamples(target.id!, now - 2000000, 2000000);
      } catch (e) {
        notes.add(Loc('CPU samples unavailable in deep mode: $e',
            'عينات المعالج مش متاحة في الوضع العميق: $e'));
      }
    }

    final biggest = <ClassAllocation>[];
    try {
      final profile = await service.getAllocationProfile(target.id!, gc: true);
      final members = profile.members ?? const <ClassHeapStats>[];
      final sorted = [...members]
        ..sort((a, b) => (b.bytesCurrent ?? 0).compareTo(a.bytesCurrent ?? 0));
      for (final m in sorted.take(10)) {
        biggest.add(ClassAllocation(
          m.classRef?.name ?? '<unknown>',
          m.bytesCurrent ?? 0,
          m.instancesCurrent ?? 0,
        ));
      }
    } catch (e) {
      notes.add(Loc('Allocation profile read failed: $e',
          'قراءة allocation profile فشلت: $e'));
    }

    Map<String, Object?>? appSnapshot;
    final extensions = isolate.extensionRPCs ?? const <String>[];
    if (extensions.contains('ext.perf_doctor.snapshot')) {
      try {
        final response = await service.callServiceExtension(
            'ext.perf_doctor.snapshot',
            isolateId: target.id!);
        appSnapshot = response.json;
      } catch (e) {
        notes.add(Loc('ext.perf_doctor.snapshot failed: $e',
            'ext.perf_doctor.snapshot فشل: $e'));
      }
    } else {
      notes.add(const Loc(
          'perf_doctor_runtime is not registered in this app, so widget rebuild counts and '
              'image cache numbers are not available from this run.',
          'perf_doctor_runtime مش مسجّل في التطبيق ده، فعدد الـrebuilds وأرقام image cache '
              'مش متاحين من التشغيلة دي.'));
    }

    // Rebuild counts carry a widget name; the inspector knows where that widget
    // is declared. Join them so a count has an address.
    if (appSnapshot != null && appSnapshot['rebuilds'] is List) {
      final locations = await fetchWidgetLocations(service, target.id!,
          availableExtensions: extensions);
      if (locations.isEmpty) {
        notes.add(const Loc(
            'The widget inspector did not return creation locations, so rebuild counts '
                'carry the widget name only. The inspector is available in debug builds.',
            'الـwidget inspector مرجّعش أماكن الإنشاء، فعدد الـrebuilds جايب اسم الودجت بس. '
                'الـinspector متاح في بناء الـdebug.'));
      } else {
        for (final entry in (appSnapshot['rebuilds'] as List)) {
          if (entry is! Map) continue;
          final location = locations[entry['widget']];
          if (location != null) {
            entry['location'] = location.address;
          }
        }
      }
    }

    // The timeline only carries frame events while it is being traced. When it
    // has none, use the frames the app measured itself through the framework's
    // timings callback, and say where the numbers came from.
    if (frameStats.frames == 0 && appSnapshot != null) {
      final frames = (appSnapshot['frames'] as Map?)?.cast<String, Object?>();
      final samples =
          (frames?['samples'] as List? ?? const []).whereType<Map>();
      for (final s in samples) {
        frameStats.buildMs.add((s['buildMs'] as num?)?.toDouble() ?? 0);
        frameStats.rasterMs.add((s['rasterMs'] as num?)?.toDouble() ?? 0);
      }
      if (frameStats.frames > 0) {
        // The timeline's own "no frames" note no longer applies: the app
        // measured them itself, and leaving it would contradict the table above.
        notes.removeWhere(
            (n) => n.en.startsWith('No frame events were in the timeline'));
        notes.add(const Loc(
            'Frame numbers came from the app\'s own FrameTiming callback '
                '(SchedulerBinding.addTimingsCallback), because the VM timeline had no frame events.',
            'أرقام الفريمات جاية من FrameTiming callback جوه التطبيق، لأن الـVM timeline مفيهوش '
                'أحداث فريمات.'));
      }
    }

    return MeasureReport(
      uri: uri,
      isolateName: target.name ?? '<unnamed>',
      isolateId: target.id ?? '',
      assertsEnabled: asserts,
      heapBefore: memBefore.heapUsage ?? 0,
      heapAfter: memAfter.heapUsage ?? 0,
      externalBefore: memBefore.externalUsage ?? 0,
      externalAfter: memAfter.externalUsage ?? 0,
      rss: rss,
      frames: frameStats,
      biggest: biggest,
      windowSeconds: seconds,
      notes: notes,
      appExtensionSnapshot: appSnapshot,
      deviceMemoryMb: deviceMemoryMb,
      deep: deep,
      cpuSamples: cpuSamples?.samples?.length ?? 0,
    );
  } finally {
    await service.dispose();
  }
}

/// Flutter emits frame events on the timeline. Field names have moved between
/// engine versions, so every plausible name is read and anything missing is
/// reported instead of guessed.
void _readFrames(Timeline timeline, FrameStats stats, List<Loc> notes) {
  final events = timeline.traceEvents ?? const <dynamic>[];
  var seen = 0;
  for (final dynamic event in events) {
    // vm_service wraps each trace event in TimelineEvent.json.
    final dynamic raw = (event is Map) ? event : event.json;
    if (raw is! Map) continue;
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final name = (map['name'] as String?) ?? '';
    final isFrame =
        name == 'Flutter.Frame' || name == 'Frame' || name == 'FrameTiming';
    if (!isFrame) continue;
    final dynamic rawArgs = map['args'];
    if (rawArgs is! Map) continue;
    final args = rawArgs.map((k, v) => MapEntry(k.toString(), v));
    final build = _micros(args, const ['build', 'buildTime', 'buildDuration']);
    final raster =
        _micros(args, const ['raster', 'rasterTime', 'rasterDuration']);
    if (build == null && raster == null) continue;
    seen++;
    stats.buildMs.add((build ?? 0) / 1000.0);
    stats.rasterMs.add((raster ?? 0) / 1000.0);
  }
  if (seen == 0) {
    notes.add(const Loc(
        'No frame events were in the timeline for this window. A release build does not '
            'emit them, and an idle app produces none; run a profile build and interact with it.',
        'مفيش أحداث فريمات في الـtimeline في النافذة دي. بناء الـrelease مش بيطلعها، '
            'والتطبيق الساكت مش بينتج حاجة؛ شغّل profile build واتعامل معاه.'));
  }
}

double? _micros(Map<String, dynamic> args, List<String> keys) {
  for (final key in keys) {
    final value = args[key];
    if (value is num) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value);
      if (parsed != null) return parsed;
    }
  }
  return null;
}

/// Renders a measurement, and says plainly which numbers can be trusted.
String renderMeasureReport(MeasureReport r, {required bool arabic}) {
  final b = StringBuffer();
  final budget = 16.7;
  final jank = r.frames.jankyFrames(budget);
  final debugWarning = r.isDebug
      ? (arabic
          ? 'الأرقام دي من build فيه asserts مفتوحة (debug). فلاتر بيقول بنفسه إن توقيتات الديبج '
              'مش مؤشر على الأداء الحقيقي. اعمل build profile وشغّل عليه عشان الرقم يبقى له معنى.'
          : 'These numbers come from a build with asserts enabled (debug). Flutter itself says debug '
              'timings are not indicative of real performance. Run a profile build for numbers that mean something.')
      : null;

  if (arabic) {
    b.writeln('# قياس أثناء التشغيل');
    b.writeln();
    b.writeln('- الاتصال: `${r.uri}`');
    b.writeln('- العزل: `${r.isolateName}`');
    b.writeln('- نوع الـbuild: ${r.buildMode}');
    b.writeln('- مدة النافذة: ${r.windowSeconds} ثانية');
    b.writeln();
    if (debugWarning != null) {
      b.writeln('> $debugWarning');
      b.writeln();
    }
    b.writeln('## الفريمات');
    b.writeln();
    if (r.frames.frames == 0) {
      b.writeln('مفيش فريمات اتسجلت في النافذة دي.');
    } else {
      b.writeln('| المقياس | القيمة |');
      b.writeln('|---|---|');
      b.writeln('| فريمات | ${r.frames.frames} |');
      b.writeln(
          '| فريمات بطيئة (أكتر من ${budget.toStringAsFixed(1)}ms) | $jank |');
      b.writeln(
          '| build متوسط (p50) | ${r.frames.p50Build.toStringAsFixed(2)} ms |');
      b.writeln(
          '| build سيئ (p95) | ${r.frames.p95Build.toStringAsFixed(2)} ms |');
      b.writeln(
          '| raster سيئ (p95) | ${r.frames.p95Raster.toStringAsFixed(2)} ms |');
      b.writeln(
          '| أسوأ فريم | ${(r.frames.worstBuild + r.frames.worstRaster).toStringAsFixed(2)} ms |');
    }
    b.writeln();
    b.writeln('- $unitsNoteAr');
    if (r.deep) {
      b.writeln(
          '- وضع عميق: الـtimeline شغّل streams زيادة وسامبلر المعالج اشتغل، '
          'فالقياس ده غيّر الحاجة اللي بيقيسها (${r.cpuSamples} عيّنة).');
    }
    b.writeln();
    b.writeln('## الذاكرة');
    b.writeln();
    b.writeln('| المقياس | قبل | بعد | الفرق |');
    b.writeln('|---|---|---|---|');
    b.writeln(
        '| heap | ${humanBytes(r.heapBefore)} | ${humanBytes(r.heapAfter)} | '
        '${humanBytes(r.heapAfter - r.heapBefore)} |');
    b.writeln(
        '| external | ${humanBytes(r.externalBefore)} | ${humanBytes(r.externalAfter)} | '
        '${humanBytes(r.externalAfter - r.externalBefore)} |');
    if (r.rss > 0) b.writeln('| RSS | ${humanBytes(r.rss)} | - | - |');
    b.writeln();
    if (r.biggest.isNotEmpty) {
      b.writeln('## أكبر ماسكات الذاكرة');
      b.writeln();
      b.writeln('| الكلاس | الحجم | العدد |');
      b.writeln('|---|---|---|');
      for (final c in r.biggest) {
        b.writeln('| ${c.name} | ${humanBytes(c.bytes)} | ${c.instances} |');
      }
      b.writeln();
    }
  } else {
    b.writeln('# Runtime measurement');
    b.writeln();
    b.writeln('- Attached to: `${r.uri}`');
    b.writeln('- Isolate: `${r.isolateName}`');
    b.writeln('- Build: ${r.buildMode}');
    b.writeln('- Window: ${r.windowSeconds}s');
    b.writeln();
    if (debugWarning != null) {
      b.writeln('> $debugWarning');
      b.writeln();
    }
    b.writeln('## Frames');
    b.writeln();
    if (r.frames.frames == 0) {
      b.writeln('No frame events were recorded in this window.');
    } else {
      b.writeln('| Metric | Value |');
      b.writeln('|---|---|');
      b.writeln('| Frames | ${r.frames.frames} |');
      b.writeln('| Janky frames (> ${budget.toStringAsFixed(1)}ms) | $jank |');
      b.writeln('| Build p50 | ${r.frames.p50Build.toStringAsFixed(2)} ms |');
      b.writeln('| Build p95 | ${r.frames.p95Build.toStringAsFixed(2)} ms |');
      b.writeln('| Raster p95 | ${r.frames.p95Raster.toStringAsFixed(2)} ms |');
      b.writeln(
          '| Worst frame | ${(r.frames.worstBuild + r.frames.worstRaster).toStringAsFixed(2)} ms |');
    }
    b.writeln();
    b.writeln('- $unitsNoteEn');
    if (r.deep) {
      b.writeln(
          '- Deep mode: the timeline ran extra streams and a CPU sampler ran '
          '(${r.cpuSamples} samples), so this measurement changed the thing it measured.');
    }
    b.writeln();
    b.writeln('## Memory');
    b.writeln();
    b.writeln('| Metric | Before | After | Delta |');
    b.writeln('|---|---|---|---|');
    b.writeln(
        '| heap | ${humanBytes(r.heapBefore)} | ${humanBytes(r.heapAfter)} | '
        '${humanBytes(r.heapAfter - r.heapBefore)} |');
    b.writeln(
        '| external | ${humanBytes(r.externalBefore)} | ${humanBytes(r.externalAfter)} | '
        '${humanBytes(r.externalAfter - r.externalBefore)} |');
    if (r.rss > 0) b.writeln('| RSS | ${humanBytes(r.rss)} | - | - |');
    b.writeln();
    if (r.biggest.isNotEmpty) {
      b.writeln('## Biggest holders');
      b.writeln();
      b.writeln('| Class | Bytes | Instances |');
      b.writeln('|---|---|---|');
      for (final c in r.biggest) {
        b.writeln('| ${c.name} | ${humanBytes(c.bytes)} | ${c.instances} |');
      }
      b.writeln();
    }
  }

  final projections = r.appExtensionSnapshot == null
      ? const <MemoryProjection>[]
      : projectMemoryGrowth(r.appExtensionSnapshot!,
          deviceMemoryMb: r.deviceMemoryMb);
  if (projections.isNotEmpty) {
    b.write(renderProjections(projections, arabic: arabic));
  }

  if (r.appExtensionSnapshot != null) {
    final snapshot = r.appExtensionSnapshot!;
    final rebuilds = snapshot['rebuilds'];
    if (rebuilds is List && rebuilds.isNotEmpty) {
      b.writeln(
          arabic ? '## أكتر ودجت بتتبني من جديد' : '## Most rebuilt widgets');
      b.writeln();
      b.writeln(arabic
          ? '| الودجت | مرات | المكان |'
          : '| Widget | Rebuilds | Where |');
      b.writeln('|---|---|---|');
      for (final row in rebuilds) {
        if (row is! Map) continue;
        final where = row['location'] ?? (arabic ? 'مش معروف' : 'not resolved');
        b.writeln('| ${row['widget']} | ${row['rebuilds']} | `$where` |');
      }
      b.writeln();
    }
    final screens = snapshot['screens'];
    if (screens is List && screens.isNotEmpty) {
      b.writeln(arabic ? '## لكل شاشة' : '## Per screen');
      b.writeln();
      b.writeln(arabic
          ? '| الشاشة | ثواني | فريمات | بطيئة | build متوسط | rebuilds | فرق الذاكرة |'
          : '| Screen | Seconds | Frames | Janky | Avg build | Rebuilds | Memory delta |');
      b.writeln('|---|---|---|---|---|---|---|');
      for (final row in screens) {
        if (row is! Map) continue;
        final seconds = (row['seconds'] as num?)?.toStringAsFixed(1) ?? '-';
        final avgBuild = (row['avgBuildMs'] as num?)?.toStringAsFixed(2) ?? '-';
        final delta = row['memoryDeltaBytes'];
        final deltaText = delta is num ? humanBytes(delta.toInt()) : '-';
        b.writeln(
            '| ${row['screen']} | $seconds | ${row['frames']} | ${row['jankyFrames']} | '
            '$avgBuild ms | ${row['rebuilds']} | $deltaText |');
      }
      b.writeln();
      final current = snapshot['currentScreen'];
      if (current != null) {
        b.writeln(arabic
            ? '- الشاشة الحالية: $current'
            : '- On top right now: $current');
        b.writeln();
      }
    }

    final disk = snapshot['disk'];
    if (disk is Map) {
      final start = snapshot['diskAtStart'];
      final startCats = <String, int>{};
      if (start is Map && start['categories'] is List) {
        for (final row in (start['categories'] as List)) {
          if (row is Map) {
            startCats['${row['category']}'] =
                (row['bytes'] as num?)?.toInt() ?? 0;
          }
        }
      }
      b.writeln(
          arabic ? '## التخزين على الجهاز' : '## What the app stores on disk');
      b.writeln();
      b.writeln(arabic
          ? '| النوع | الحجم | عدد الملفات | النمو من البداية |'
          : '| Category | Size | Files | Growth since start |');
      b.writeln('|---|---|---|---|');
      final categories = (disk['categories'] as List?) ?? const [];
      for (final row in categories) {
        if (row is! Map) continue;
        final name = '${row['category']}';
        final bytes = (row['bytes'] as num?)?.toInt() ?? 0;
        final before = startCats[name] ?? 0;
        b.writeln('| $name | ${humanBytes(bytes)} | ${row['files']} | '
            '${humanBytes(bytes - before)} |');
      }
      b.writeln();
      b.writeln(arabic
          ? '- الحجم الكلي المخزّن: ${humanBytes((disk['totalBytes'] as num?)?.toInt() ?? 0)}'
          : '- Total stored: ${humanBytes((disk['totalBytes'] as num?)?.toInt() ?? 0)}');
      b.writeln(arabic
          ? '- حجم التثبيت (الـAPK) وحجم بيانات التطبيق رقمين مختلفين: النمو على مدى أيام '
              'غالبه ملفات متخزنة، مش التطبيق نفسه.'
          : '- Install size and app-data size are different numbers: growth over days is almost '
              'always stored files, not the app itself.');
      b.writeln();
      final biggest = (disk['biggest'] as List?) ?? const [];
      if (biggest.isNotEmpty) {
        b.writeln(arabic ? '### أكبر الملفات' : '### Biggest files');
        b.writeln();
        for (final row in biggest) {
          if (row is! Map) continue;
          b.writeln(
              '- `${row['path']}` ${humanBytes((row['bytes'] as num?)?.toInt() ?? 0)}');
        }
        b.writeln();
      }
      final walked = (disk['walkedDirs'] as List?) ?? const [];
      if (walked.isEmpty) {
        b.writeln(arabic
            ? '- مفيش مجلدات اتقاست. مرّر مجلدات التطبيق من التطبيق نفسه عبر '
                'PerfDoctor.start(diskDirs: [...]).'
            : '- No directories were walked. Pass the app directories from the app itself with '
                'PerfDoctor.start(diskDirs: [...]).');
        b.writeln();
      }
    }

    final cache = snapshot['imageCache'];
    if (cache is Map) {
      b.writeln(arabic ? '## كاش الصور' : '## Image cache');
      b.writeln();
      b.writeln(arabic ? '| المقياس | القيمة |' : '| Metric | Value |');
      b.writeln('|---|---|');
      b.writeln('| liveImageCount | ${cache['liveImageCount']} |');
      b.writeln(
          '| currentSizeBytes | ${humanBytes((cache['currentSizeBytes'] as num?)?.toInt() ?? 0)} |');
      b.writeln(
          '| maximumSizeBytes | ${humanBytes((cache['maximumSizeBytes'] as num?)?.toInt() ?? 0)} |');
      b.writeln();
    }
    b.writeln(
        arabic ? '## من داخل التطبيق (خام)' : '## From inside the app (raw)');
    b.writeln();
    b.writeln('```json');
    b.writeln(snapshot);
    b.writeln('```');
    b.writeln();
  }
  if (r.notes.isNotEmpty) {
    b.writeln(arabic ? '## ملاحظات' : '## Notes');
    b.writeln();
    for (final n in r.notes) {
      b.writeln('- ${arabic ? n.ar : n.en}');
    }
    b.writeln();
  }
  return b.toString();
}

Map<String, Object?> measureJson(MeasureReport r) => {
      'uri': r.uri,
      'isolate': r.isolateName,
      'buildMode': r.buildMode,
      'windowSeconds': r.windowSeconds,
      'frames': {
        'count': r.frames.frames,
        'janky': r.frames.jankyFrames(16.7),
        'buildP50Ms': r.frames.p50Build,
        'buildP95Ms': r.frames.p95Build,
        'rasterP95Ms': r.frames.p95Raster,
      },
      'memory': {
        'heapBefore': r.heapBefore,
        'heapAfter': r.heapAfter,
        'externalBefore': r.externalBefore,
        'externalAfter': r.externalAfter,
        'rss': r.rss,
      },
      'biggest': [
        for (final c in r.biggest)
          {'class': c.name, 'bytes': c.bytes, 'instances': c.instances}
      ],
      'appSnapshot': r.appExtensionSnapshot,
      'projections': [
        if (r.appExtensionSnapshot != null)
          for (final p in projectMemoryGrowth(r.appExtensionSnapshot!,
              deviceMemoryMb: r.deviceMemoryMb))
            {
              'screen': p.screen,
              'visitsMeasured': p.visits,
              'growthPerVisitBytes': p.growthPerVisitBytes,
              'deviceMemoryMb': p.deviceMemoryMb,
              'visitsUntilDeath': p.visitsUntilDeath,
              'assumption': Loc(p.assumptionEn, p.assumptionAr).toJson(),
            }
      ],
      'deep': r.deep,
      'cpuSamples': r.cpuSamples,
      'notes': Loc.listToJson(r.notes),
    };
