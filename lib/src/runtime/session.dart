import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

import '../util/localized.dart';

/// One connection to a running VM, shared by every runtime command.
///
/// The commands differ in what they ask for; they should not differ in how they
/// connect, how they decide the build mode, or how they report that a stream was
/// unavailable. That lives here once.
class VmSession {
  VmSession._(this.service, this.isolate, this.assertsEnabled, this.notes);

  final VmService service;
  final IsolateRef isolate;

  /// True when the VM reports asserts enabled: that is a debug build, and
  /// Flutter's own docs say debug timings are not indicative.
  final bool assertsEnabled;
  final List<Loc> notes;

  String get buildMode => assertsEnabled ? 'debug' : 'profile/release';

  static Future<VmSession> connect(String uri, {String? isolateHint}) async {
    final notes = <Loc>[];
    final service = await vmServiceConnectUri(uri);
    final vm = await service.getVM();
    final isolates = vm.isolates ?? const <IsolateRef>[];
    if (isolates.isEmpty) {
      throw StateError('The VM service is connected but reports no isolates.');
    }
    IsolateRef chosen = isolates.first;
    for (final ref in isolates) {
      if (ref.name != null && ref.name!.contains('main')) {
        chosen = ref;
        break;
      }
    }
    if (isolateHint != null) {
      for (final ref in isolates) {
        if (ref.name == isolateHint || ref.id == isolateHint) {
          chosen = ref;
          break;
        }
      }
    }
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
    return VmSession._(service, chosen, asserts, notes);
  }

  Future<void> close() async {
    try {
      await service.dispose();
    } catch (_) {
      // The connection is already gone; nothing to do.
    }
  }

  /// The runtime helper's own snapshot, when the app registers it.
  Future<Map<String, Object?>?> appSnapshot() async {
    try {
      final isolateFull = await service.getIsolate(isolate.id!);
      final extensions = isolateFull.extensionRPCs ?? const <String>[];
      if (!extensions.contains('ext.perf_doctor.snapshot')) return null;
      final response = await service.callServiceExtension(
          'ext.perf_doctor.snapshot',
          isolateId: isolate.id);
      final json = response.json;
      if (json == null) return null;
      return (json['data'] as Map?)?.cast<String, Object?>() ??
          json.cast<String, Object?>();
    } catch (e) {
      notes.add(Loc('ext.perf_doctor.snapshot failed: $e',
          'ext.perf_doctor.snapshot فشل: $e'));
      return null;
    }
  }

  Future<void> startTimeline() async {
    try {
      await service.setVMTimelineFlags(const ['Dart', 'Embedder', 'GC']);
      await service.clearVMTimeline();
    } catch (_) {
      notes.add(const Loc(
          'The timeline streams could not be enabled on this VM.',
          'مقدرتش أشغّل timeline streams على الـVM ده.'));
    }
  }

  Future<List<dynamic>> timeline() async {
    try {
      final t = await service.getVMTimeline();
      return t.traceEvents ?? const <dynamic>[];
    } catch (e) {
      notes.add(Loc('Timeline read failed: $e', 'قراءة الـtimeline فشلت: $e'));
      return const [];
    }
  }

  Future<({int heap, int external})> memoryUsage() async {
    final m = await service.getMemoryUsage(isolate.id!);
    return (heap: m.heapUsage ?? 0, external: m.externalUsage ?? 0);
  }

  Future<int> rss() async {
    try {
      final p = await service.getProcessMemoryUsage();
      return p.root?.size ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// Current bytes and instance count per class. `gc: true` forces a collection
  /// first, which is what makes two readings comparable.
  Future<Map<String, ({int bytes, int instances})>> allocations(
      {bool gc = true}) async {
    final out = <String, ({int bytes, int instances})>{};
    try {
      final profile = await service.getAllocationProfile(isolate.id!, gc: gc);
      for (final m in profile.members ?? const <ClassHeapStats>[]) {
        final name = m.classRef?.name ?? '<unknown>';
        out[name] =
            (bytes: m.bytesCurrent ?? 0, instances: m.instancesCurrent ?? 0);
      }
    } catch (e) {
      notes.add(Loc('Allocation profile read failed: $e',
          'قراءة allocation profile فشلت: $e'));
    }
    return out;
  }

  /// CPU samples over a window. Sampling is the deepest thing this tool asks a
  /// VM for, so it is opt-in at the command level and the report says the
  /// measurement ran a sampler.
  /// Every sample the VM has kept. The service indexes samples on its own
  /// clock, which does not line up with wall time, so asking for a wall-clock
  /// window returns nothing; asking from zero returns the retained buffer, and
  /// the caller reports the span the samples actually cover.
  Future<CpuSamples?> cpuSamples() async {
    try {
      return await service.getCpuSamples(isolate.id!, 0, 1 << 50);
    } catch (e) {
      notes.add(
          Loc('CPU sample read failed: $e', 'قراءة عينات الـCPU فشلت: $e'));
      return null;
    }
  }
}

/// One frame's timing, taken from the Flutter timeline events.
class FrameSample {
  FrameSample(this.startMicros, this.buildMs, this.rasterMs, this.decodeMs);

  final int startMicros;
  final double buildMs;
  final double rasterMs;

  /// Time spent decoding images during this frame, when the timeline says so.
  final double decodeMs;

  double get totalMs => buildMs + rasterMs;

  /// Which phase owned the frame: what a reader needs to know to fix it.
  String get culprit {
    if (decodeMs > 0 && decodeMs >= buildMs && decodeMs >= rasterMs) {
      return 'image decode';
    }
    if (rasterMs > buildMs) return 'raster';
    return 'build';
  }
}

/// Reads Flutter frame events out of a timeline. Build and raster arrive as
/// separate events with the same frame number; they are paired here so a slow
/// frame can be attributed to a phase instead of blamed on the app as a whole.
List<FrameSample> framesFromTimeline(List<dynamic> events, {List<Loc>? notes}) {
  final build = <String, double>{};
  final raster = <String, double>{};
  final decode = <String, double>{};
  final start = <String, int>{};
  for (final event in events) {
    // vm_service wraps each trace event in TimelineEvent.json.
    final raw = event is Map ? event : (event as dynamic).json;
    if (raw is! Map) continue;
    final map = raw.map((k, v) => MapEntry(k.toString(), v));
    final name = (map['name'] ?? '').toString();
    final args =
        (map['args'] as Map?)?.map((k, v) => MapEntry(k.toString(), v)) ??
            const <String, dynamic>{};
    final dur = ((map['dur'] as num?) ?? 0) / 1000.0;
    final ts = ((map['ts'] as num?) ?? 0).toInt();
    if (name == 'Frame' || name.contains('Animator::BeginFrame')) {
      final n = (args['frame_number'] ?? args['frameNumber'] ?? '').toString();
      if (n.isEmpty) continue;
      start.putIfAbsent(n, () => ts);
      continue;
    }
    final number =
        (args['frame_number'] ?? args['frameNumber'] ?? '').toString();
    if (number.isEmpty) continue;
    if (name.contains('BUILD') || name == 'Frame') {
      build[number] = (build[number] ?? 0) + dur;
    } else if (name.contains('RASTER')) {
      raster[number] = (raster[number] ?? 0) + dur;
    } else if (name.contains('DecodeImage') ||
        name.contains('instantiateImageCodec')) {
      decode[number] = (decode[number] ?? 0) + dur;
    }
  }
  final keys = {...build.keys, ...raster.keys}..toList();
  final out = <FrameSample>[];
  for (final k in keys) {
    out.add(FrameSample(
      start[k] ?? 0,
      build[k] ?? 0,
      raster[k] ?? 0,
      decode[k] ?? 0,
    ));
  }
  out.sort((a, b) => a.startMicros.compareTo(b.startMicros));
  return out;
}

/// Frames the app measured itself, from the runtime helper's snapshot.
///
/// The VM timeline only carries frame events while it is being traced; the
/// framework's own timings callback always has them. When both exist the
/// timeline wins, because it can attribute a phase; when only this exists the
/// report says where the numbers came from.
List<FrameSample> framesFromSnapshot(Map<String, Object?>? snapshot) {
  final frames = (snapshot?['frames'] as Map?)?.cast<String, Object?>();
  final samples = (frames?['samples'] as List? ?? const []).whereType<Map>();
  var index = 0;
  return [
    for (final s in samples)
      FrameSample(
        index++,
        (s['buildMs'] as num?)?.toDouble() ?? 0,
        (s['rasterMs'] as num?)?.toDouble() ?? 0,
        0,
      )
  ];
}

/// Frame budget for a refresh rate, in milliseconds. Judging a frame against an
/// average is what hides jank; the budget is what a frame either fits in or does
/// not.
double frameBudgetMs(int refreshHz) => 1000 / refreshHz;

/// Decodes a JSON file the runtime helper or another tool wrote.
Map<String, Object?>? readJsonFile(String? path, List<Loc> notes) {
  if (path == null) return null;
  try {
    final text = (jsonDecode(_read(path)) as Map);
    return text.cast<String, Object?>();
  } catch (e) {
    notes.add(Loc('Could not read $path: $e', 'مقدرتش أقرأ $path: $e'));
    return null;
  }
}

String _read(String path) => File(path).readAsStringSync();
