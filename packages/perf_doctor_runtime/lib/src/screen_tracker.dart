import 'dart:io' show ProcessInfo;

import 'package:flutter/widgets.dart';

/// Everything measured while one screen was on top.
class ScreenSession {
  ScreenSession(this.name, this.startedAt);

  final String name;
  final DateTime startedAt;
  DateTime? endedAt;

  int frames = 0;
  int jankyFrames = 0;
  double buildMs = 0;
  double rasterMs = 0;
  int rebuilds = 0;
  int? rssAtEntry;
  int? rssAtExit;

  Duration get duration => (endedAt ?? DateTime.now()).difference(startedAt);

  Map<String, Object?> toJson() => <String, Object?>{
        'screen': name,
        'seconds': duration.inMilliseconds / 1000.0,
        'frames': frames,
        'jankyFrames': jankyFrames,
        'avgBuildMs': frames == 0 ? 0 : buildMs / frames,
        'avgRasterMs': frames == 0 ? 0 : rasterMs / frames,
        'rebuilds': rebuilds,
        'memoryDeltaBytes': (rssAtEntry != null && rssAtExit != null)
            ? rssAtExit! - rssAtEntry!
            : null,
      };
}

/// A [NavigatorObserver] that turns "the app is slow" into "this screen is slow".
///
/// Pass it once:
///
/// ```dart
/// MaterialApp(navigatorObservers: [PerfDoctor.navigatorObserver], ...)
/// ```
///
/// The screen name is the route's `settings.name` when it has one, otherwise the
/// widget type behind the route. No per-screen wiring is needed.
class ScreenTracker extends NavigatorObserver {
  final List<ScreenSession> _sessions = <ScreenSession>[];
  ScreenSession? _current;
  bool _enabled = true;

  /// Screens in the order they were opened.
  List<ScreenSession> get sessions => List.unmodifiable(_sessions);

  ScreenSession? get current => _current;

  set enabled(bool value) => _enabled = value;

  String _nameOf(Route<dynamic>? route) {
    final settings = route?.settings;
    final name = settings?.name;
    if (name != null && name.isNotEmpty) return name;
    final arguments = settings?.arguments;
    if (arguments is String && arguments.isNotEmpty) return arguments;
    return route.runtimeType.toString();
  }

  void _enter(Route<dynamic>? route) {
    if (!_enabled) return;
    _close();
    final session = ScreenSession(_nameOf(route), DateTime.now());
    try {
      session.rssAtEntry = ProcessInfo.currentRss;
    } catch (_) {
      session.rssAtEntry = null;
    }
    _sessions.add(session);
    _current = session;
  }

  void _close() {
    final open = _current;
    if (open == null) return;
    open.endedAt = DateTime.now();
    try {
      open.rssAtExit = ProcessInfo.currentRss;
    } catch (_) {
      open.rssAtExit = null;
    }
    _current = null;
  }

  /// Called by the collector for every frame, so frames are attributed to
  /// whichever screen is on top.
  void recordFrame(double buildMs, double rasterMs) {
    final open = _current;
    if (open == null) return;
    open.frames++;
    open.buildMs += buildMs;
    open.rasterMs += rasterMs;
    if (buildMs + rasterMs > 16.7) open.jankyFrames++;
  }

  void recordRebuild() {
    _current?.rebuilds += 1;
  }

  void reset() {
    _sessions.clear();
    _current = null;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _enter(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _close();
    if (previousRoute != null) _enter(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _enter(newRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _close();
}
