import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

import 'home_page.dart';

void main() {
  // The runtime half is debug/profile only; it throws in a release build.
  if (kDebugMode || kProfileMode) {
    // The app hands the runtime a directory it owns, so the disk report
    // describes this app's files instead of the machine's temp directory.
    final cache = Directory('${Directory.systemTemp.path}/perf_doctor_demo_cache');
    cache.createSync(recursive: true);
    _seedCache(cache);
    PerfDoctor.start(diskDirs: [cache]);
  }
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'perf_doctor example',
      // Per-screen numbers need the observer; without it every frame is
      // attributed to nothing, which the report then says plainly.
      navigatorObservers: [PerfDoctor.navigatorObserver],
      home: const HomePage(),
    );
  }
}


/// A few files the demo app owns, so the disk section has something of its own
/// to report: a cache image, a log and a small database.
void _seedCache(Directory cache) {
  void put(String name, int bytes) {
    final file = File('${cache.path}/$name');
    if (file.existsSync() && file.lengthSync() == bytes) return;
    file.writeAsBytesSync(List<int>.filled(bytes, 7));
  }

  put('cached_photo.jpg', 620000);
  put('thumbnails.png', 180000);
  put('session.log', 42000);
  put('cache.db', 260000);
}
