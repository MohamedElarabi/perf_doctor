import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'disk.dart';
import 'process_start.dart';
import 'screen_tracker.dart';

/// One frame's build and raster durations, in milliseconds.
class _FrameSample {
  const _FrameSample(this.buildMs, this.rasterMs);
  final double buildMs;
  final double rasterMs;
}

/// Collects the numbers the CLI cannot read from the VM service alone:
/// rebuild counts per widget, where each of those widgets is declared, and the
/// state of Flutter's image cache.
///
/// Start it from `main()` in debug or profile:
///
/// ```dart
/// void main() {
///   if (kDebugMode || kProfileMode) PerfDoctor.start();
///   runApp(const App());
/// }
/// ```
///
/// Then, from the machine running the app:
///
/// ```bash
/// dart run perf_doctor measure --uri ws://127.0.0.1:PORT/ws
/// ```
abstract final class PerfDoctor {
  static bool _started = false;
  static bool _extensionsRegistered = false;
  static bool _trackRebuilds = false;
  static bool _trackScreens = true;

  /// Live visibility of [PerfDoctorOverlay]. Toggled by [toggleOverlay] or from
  /// the service extension, so a running app can show it without a rebuild.
  static final ValueNotifier<bool> overlayVisible = ValueNotifier<bool>(false);

  static final ScreenTracker _screens = ScreenTracker();

  static List<Directory> _diskDirs = const [];
  static Map<String, Object?>? _diskAtStart;

  /// Pass this once to `MaterialApp(navigatorObservers: [...])`. It is how a
  /// frame and a rebuild get attributed to the screen that was on top.
  static NavigatorObserver get navigatorObserver => _screens;

  /// The screen currently on top, or null when tracking is off or no route was
  /// pushed yet.
  static ScreenSession? get currentScreen => _trackScreens ? _screens.current : null;

  static List<ScreenSession> get screens => _screens.sessions;

  static void toggleOverlay([bool? visible]) {
    overlayVisible.value = visible ?? !overlayVisible.value;
  }

  static final List<_FrameSample> _frames = <_FrameSample>[];
  static final Map<Type, int> _rebuilds = <Type, int>{};
  static final Map<Type, Element> _firstElement = <Type, Element>{};
  static int _rebuildsObserved = 0;
  static const int _maxFrames = 3000;

  /// The directories to measure for stored data. The app knows them; the tool
  /// does not guess. Without this, only the platform temp directory is walked,
  /// which on Android and iOS is the app's cache directory.
  static Future<void> measureDisk([List<Directory>? dirs]) async {
    if (dirs != null) _diskDirs = dirs;
    final report = await DiskUsage.scan(_diskDirs.isEmpty ? [Directory.systemTemp] : _diskDirs);
    _diskAtStart ??= report.toJson();
    _lastDisk = report.toJson();
  }

  static Map<String, Object?>? _lastDisk;

  /// Registers the extension and starts collecting.
  ///
  /// Throws [StateError] in a release build: this is instrumentation, and
  /// instrumentation in a release build is a defect, not a feature.
  static void start({
    bool trackRebuilds = true,
    bool trackScreens = true,
    List<Directory>? diskDirs,
  }) {
    if (kReleaseMode) {
      throw StateError(
        'perf_doctor_runtime must never start in a release build. '
        'Guard the call with kDebugMode || kProfileMode.',
      );
    }
    if (_started) return;
    // The bindings must exist before a scheduler callback or a frame timing can
    // be registered. A host app normally calls this itself; doing it here means
    // start() works from main() either way.
    WidgetsFlutterBinding.ensureInitialized();
    _started = true;

    _trackScreens = trackScreens;
    _screens.enabled = trackScreens;
    if (diskDirs != null) _diskDirs = diskDirs;
    // Fire and forget: the first disk read must not delay the first frame.
    unawaited(measureDisk());

    _processStartElapsedMs = processElapsedMs();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      // Measured from process launch when the platform can tell us, and from
      // start() otherwise; the snapshot says which.
      _firstFrameMs ??= processElapsedMs() ?? _clock.elapsedMilliseconds;
    });
    SchedulerBinding.instance.addTimingsCallback(_onTimings);

    // Exceptions are part of a journey: a screen that throws is a screen with a
    // problem, and a session that does not record it explains nothing. The
    // previous handler still runs, so the app behaves exactly as before.
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (_exceptions.length > 200) _exceptions.removeAt(0);
      _exceptions.add(<String, Object?>{
        'message': details.exceptionAsString().split('\n').first,
        'library': details.library ?? '',
        'screen': _screens.current?.name,
        'atMs': _clock.elapsedMilliseconds,
      });
      previousOnError?.call(details);
    };

    // Rebuild counting is a debug-only framework hook.
    if (trackRebuilds && kDebugMode) {
      _trackRebuilds = true;
      debugProfileBuildsEnabled = true;
      debugOnRebuildDirtyWidget = _onRebuild;
    }

    // Registered through dart:developer rather than BindingBase, which marks
    // registerServiceExtension as protected. This is a no-op in release mode,
    // which is the behaviour we want. Registration is once per isolate: a
    // second start() after stop() reuses what is already there.
    if (!_extensionsRegistered) {
      _extensionsRegistered = true;
      developer.registerExtension('ext.perf_doctor.snapshot', _snapshot);
      developer.registerExtension('ext.perf_doctor.reset', _reset);
      developer.registerExtension('ext.perf_doctor.overlay', _overlay);
    }
  }

  /// Stops collecting. The service extensions stay registered but return empty.
  static void stop() {
    if (!_started) return;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
    if (_trackRebuilds) {
      debugOnRebuildDirtyWidget = null;
      debugProfileBuildsEnabled = false;
    }
    _started = false;
  }

  static void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      if (_frames.length >= _maxFrames) _frames.removeAt(0);
      final build = timing.buildDuration.inMicroseconds / 1000.0;
      final raster = timing.rasterDuration.inMicroseconds / 1000.0;
      _frames.add(_FrameSample(build, raster));
      if (_trackScreens) _screens.recordFrame(build, raster);
    }
  }

  /// One increment and one map lookup per rebuild: deliberately cheap, because
  /// instrumentation that costs frames is measuring itself.
  static void _onRebuild(Element element, bool builtOnce) {
    _rebuildsObserved++;
    final type = element.widget.runtimeType;
    _rebuilds[type] = (_rebuilds[type] ?? 0) + 1;
    _firstElement.putIfAbsent(type, () => element);
    if (_trackScreens) _screens.recordRebuild();
  }

  static final Stopwatch _clock = Stopwatch()..start();
  static int? _processStartElapsedMs;
  static int? _firstFrameMs;
  static final List<Map<String, Object?>> _requests = [];

  /// Records a network request so `perf_doctor network` can read it. Call it
  /// from your own HTTP interceptor: the tool cannot see TLS or sockets itself.
  static void recordRequest({
    required String url,
    String method = 'GET',
    required int ms,
    int bytes = 0,
    String? screen,
  }) {
    if (kReleaseMode) return;
    _requests.add({
      'url': url,
      'method': method,
      'ms': ms,
      'bytes': bytes,
      'screen': screen ?? _screens.current?.name,
      'atMs': _clock.elapsedMilliseconds,
    });
  }

  /// Everything collected so far, as plain JSON-able values. This is what the
  /// service extension returns, and it is public so it can be tested without a
  /// running VM service.
  static Map<String, Object?> snapshot() => <String, Object?>{
        'started': _started,
        'rebuildTracking': _trackRebuilds,
        'rebuildsObserved': _rebuildsObserved,
        'frames': _frameSummary(),
        'rebuilds': _rebuildSummary(),
        'imageCache': _imageCacheSummary(),
        'memory': memorySummary(),
        'screens': [for (final s in _screens.sessions) s.toJson()],
        'disk': _lastDisk,
        'diskAtStart': _diskAtStart,
        'currentScreen': _screens.current?.name,
        'overlayVisible': overlayVisible.value,
        'startup': {
          'timeToFirstFrameMs': _firstFrameMs,
          'measuredFrom': _processStartElapsedMs == null
              ? 'PerfDoctor.start()'
              : processOriginDescription,
          'processLaunchAvailable': _processStartElapsedMs != null,
        },
        'network': {'requests': _requests},
        'exceptions': _exceptions,
      };

  /// Process memory and image cache, in the shape the overlay and the CLI read.
  /// Flutter errors seen since start, newest last. Bounded so a loop that throws
  /// on every frame cannot grow without limit.
  static final List<Map<String, Object?>> _exceptions = <Map<String, Object?>>[];

  static Map<String, Object?> memorySummary() {
    int? rss;
    try {
      rss = ProcessInfo.currentRss;
    } catch (_) {
      rss = null;
    }
    final cache = PaintingBinding.instance.imageCache;
    return <String, Object?>{
      'rssBytes': rss,
      'rssMb': rss == null ? null : (rss / (1024 * 1024)).toStringAsFixed(1),
      'imageCacheBytes': cache.currentSizeBytes,
      'imageCacheMb': (cache.currentSizeBytes / (1024 * 1024)).toStringAsFixed(1),
      'liveImages': cache.liveImageCount,
    };
  }

  static Future<developer.ServiceExtensionResponse> _overlay(
      String method, Map<String, String> parameters) async {
    final value = parameters['enabled'];
    if (value != null) toggleOverlay(value == 'true');
    return developer.ServiceExtensionResponse.result(
        jsonEncode({'overlayVisible': overlayVisible.value}));
  }

  static Future<developer.ServiceExtensionResponse> _snapshot(
      String method, Map<String, String> parameters) async {
    return developer.ServiceExtensionResponse.result(jsonEncode(snapshot()));
  }

  /// Drops everything collected so far, so a measurement can start from zero.
  static void reset() {
    _diskAtStart = null;
    _lastDisk = null;
    _frames.clear();
    _rebuilds.clear();
    _firstElement.clear();
    _rebuildsObserved = 0;
    _requests.clear();
    _screens.reset();
  }

  static Future<developer.ServiceExtensionResponse> _reset(
      String method, Map<String, String> parameters) async {
    reset();
    return developer.ServiceExtensionResponse.result(jsonEncode({'ok': true}));
  }

  static Map<String, Object?> _frameSummary() {
    if (_frames.isEmpty) {
      return <String, Object?>{'count': 0};
    }
    final builds = _frames.map((f) => f.buildMs).toList()..sort();
    final rasters = _frames.map((f) => f.rasterMs).toList()..sort();
    double pct(List<double> sorted, double p) =>
        sorted[((sorted.length - 1) * p).round().clamp(0, sorted.length - 1)];
    var janky = 0;
    for (final f in _frames) {
      if (f.buildMs + f.rasterMs > 16.7) janky++;
    }
    return <String, Object?>{
      'count': _frames.length,
      'janky': janky,
      'buildP50Ms': pct(builds, 0.5),
      'buildP95Ms': pct(builds, 0.95),
      'rasterP95Ms': pct(rasters, 0.95),
      'worstFrameMs': _frames
          .map((f) => f.buildMs + f.rasterMs)
          .reduce((a, b) => a > b ? a : b),
      // The last frames as measured by the framework's own timings callback.
      // The CLI uses these when the VM timeline has no frame events, which is
      // what happens on a desktop build that is not being traced.
      'samples': [
        for (final f in _frames.length > 300
            ? _frames.sublist(_frames.length - 300)
            : _frames)
          {'buildMs': f.buildMs, 'rasterMs': f.rasterMs}
      ],
      'source': 'SchedulerBinding.addTimingsCallback',
    };
  }

  static List<Map<String, Object?>> _rebuildSummary() {
    final entries = _rebuilds.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final out = <Map<String, Object?>>[];
    for (final entry in entries.take(15)) {
      out.add(<String, Object?>{
        'widget': entry.key.toString(),
        'rebuilds': entry.value,
        // The framework does not expose a public creation-location lookup for
        // an arbitrary Element, so the CLI resolves file:line from the widget
        // inspector tree and joins on the widget name.
        'location': null,
      });
    }
    return out;
  }

  static Map<String, Object?> _imageCacheSummary() {
    final cache = PaintingBinding.instance.imageCache;
    return <String, Object?>{
      'currentSize': cache.currentSize,
      'currentSizeBytes': cache.currentSizeBytes,
      'liveImageCount': cache.liveImageCount,
      'pendingImageCount': cache.pendingImageCount,
      'maximumSize': cache.maximumSize,
      'maximumSizeBytes': cache.maximumSizeBytes,
    };
  }
}
