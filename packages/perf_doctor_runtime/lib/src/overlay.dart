import 'dart:async';

import 'package:flutter/material.dart';

import 'perf_doctor.dart';

/// A small live readout for the screen on top. Debug and profile only.
///
/// Put it once, where it cannot affect layout:
///
/// ```dart
/// MaterialApp(
///   builder: (context, child) => PerfDoctorOverlay(child: child ?? const SizedBox()),
///   ...
/// )
/// ```
///
/// Hidden by default; [PerfDoctor.toggleOverlay] shows it.
class PerfDoctorOverlay extends StatefulWidget {
  const PerfDoctorOverlay({required this.child, super.key, this.interval = const Duration(seconds: 1)});

  final Widget child;

  /// How often the readout refreshes. Refreshing costs a rebuild of this widget
  /// only; it is deliberately slow.
  final Duration interval;

  @override
  State<PerfDoctorOverlay> createState() => _PerfDoctorOverlayState();
}

class _PerfDoctorOverlayState extends State<PerfDoctorOverlay> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (PerfDoctor.overlayVisible.value) {
      _timer = Timer.periodic(widget.interval, (_) {
        if (mounted) setState(() {});
      });
    }
    PerfDoctor.overlayVisible.addListener(_onToggle);
  }

  void _onToggle() {
    if (!mounted) return;
    _timer?.cancel();
    _timer = PerfDoctor.overlayVisible.value
        ? Timer.periodic(widget.interval, (_) {
            if (mounted) setState(() {});
          })
        : null;
    setState(() {});
  }

  @override
  void dispose() {
    PerfDoctor.overlayVisible.removeListener(_onToggle);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!PerfDoctor.overlayVisible.value) return widget.child;
    final snapshot = PerfDoctor.snapshot();
    final frames = snapshot['frames'] as Map<String, Object?>? ?? const {};
    final screen = PerfDoctor.currentScreen;
    final memory = PerfDoctor.memorySummary();

    return Stack(
      children: [
        widget.child,
        Positioned(
          left: 8,
          top: MediaQuery.of(context).padding.top + 8,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: DefaultTextStyle(
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontFamily: 'monospace',
                    height: 1.35,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('perf_doctor · ${screen?.name ?? "no screen"}'),
                      Text('frames ${frames['count'] ?? 0} · jank ${frames['janky'] ?? 0}'),
                      Text('build p95 ${_ms(frames['buildP95Ms'])} · raster p95 ${_ms(frames['rasterP95Ms'])}'),
                      Text('rss ${memory['rssMb'] ?? "-"} MB · image cache ${memory['imageCacheMb'] ?? "-"} MB'),
                      if ((screen?.rebuilds ?? 0) > 0) Text('rebuilds here ${screen!.rebuilds}'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  String _ms(Object? value) =>
      value is num ? '${value.toStringAsFixed(1)}ms' : '-';
}
