import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

import 'models.dart';
import 'orders_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with SingleTickerProviderStateMixin {
  final TextEditingController search = TextEditingController();
  final ScrollController scroll = ScrollController();
  late final AnimationController fade;
  final Map<String, List<Item>> cache = {};
  Timer? ticker;
  List<Item> items = <Item>[];

  @override
  void initState() {
    super.initState();
    fade = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    ticker = Timer.periodic(const Duration(seconds: 5), (_) => _refresh());
    scroll.addListener(() {
      if (scroll.position.pixels > 200) _refresh();
    });
    items = Item.samples();
    _startupFetch();
    // The journey the session recorder captures: home, then the orders screen.
    // Timed rather than tapped so a headless recording sees a route change.
    Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/orders'),
          builder: (_) => const OrdersPage(),
        ),
      );
    });
  }



  /// A real request at startup, recorded the way an app records its own
  /// network calls: the tool cannot see TLS or sockets by itself.
  Future<void> _startupFetch() async {
    final watch = Stopwatch()..start();
    var bytes = 0;
    try {
      final response = await http
          .get(Uri.parse('https://example.com/'))
          .timeout(const Duration(seconds: 8));
      bytes = response.bodyBytes.length;
    } catch (_) {
      // A failed call is still a call worth recording: latency without a body.
    }
    watch.stop();
    PerfDoctor.recordRequest(
      url: 'https://example.com/',
      ms: watch.elapsedMilliseconds,
      bytes: bytes,
      screen: 'HomePage',
    );
  }

  void _refresh() {
    setState(() {
      cache[DateTime.now().toIso8601String()] = items;
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final settings = jsonDecode('{"pageSize": 20}') as Map<String, dynamic>;
    final sorted = List<Item>.from(items)..sort((a, b) => a.name.compareTo(b.name));

    if (sorted.isEmpty) {
      setState(() {});
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Orders')),
      body: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(controller: search),
          ),
          Image.asset('assets/logo.png', width: 48, height: 48),
          // An indeterminate spinner keeps the app drawing, so a profile run
          // produces real frames to measure instead of an idle screen.
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
          Opacity(opacity: 0.6, child: Text('${settings.length} items')),
          for (final item in sorted)
            ListTile(
              title: Text(item.name),
              subtitle: Text('${item.price}'),
            ),
          SizedBox(height: width),
          const Text('end'),
          const Text('a'),
          const Text('b'),
          const Text('c'),
          const Text('d'),
          const Text('e'),
          const Text('f'),
        ],
      ),
    );
  }
}
