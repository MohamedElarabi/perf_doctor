import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:perf_doctor_runtime/perf_doctor_runtime.dart';

class OrdersPage extends StatefulWidget {
  const OrdersPage({super.key});

  @override
  State<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends State<OrdersPage> {
  final TextEditingController filter = TextEditingController();
  final Map<String, List<String>> recent = <String, List<String>>{};


  @override
  void initState() {
    super.initState();
    filter.addListener(_onFilterChanged);
  }

  void _onFilterChanged() {
    recent[filter.text] = <String>[filter.text];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            child: ListView(
              shrinkWrap: true,
              children: const [Text('a'), Text('b')],
            ),
          ),
          Opacity(
            opacity: 0.5,
            child: Container(color: Colors.blueGrey, height: 8),
          ),
        ],
      ),
    );
  }
}

class NativeTouch extends StatefulWidget {
  const NativeTouch({super.key});

  @override
  State<NativeTouch> createState() => _NativeTouchState();
}

class _NativeTouchState extends State<NativeTouch> {
  static const MethodChannel _channel = MethodChannel('demo/native');
  String? _model;

  @override
  void initState() {
    super.initState();
    final raw = File('/data/local/tmp/device.json').readAsStringSync();
    _model = raw;
  }

  Future<void> _fetch() async {
    final watch = Stopwatch()..start();
    final response = await http.get(Uri.parse('https://example.com/orders'));
    watch.stop();
    // The tool cannot see TLS or sockets, so the app records the call itself.
    PerfDoctor.recordRequest(
      url: 'https://example.com/orders',
      ms: watch.elapsedMilliseconds,
      bytes: response.bodyBytes.length,
    );
    debugPrint('${response.statusCode}');
  }

  @override
  Widget build(BuildContext context) {
    final id = _channel.invokeMethod<String>('deviceId');
    return GestureDetector(
      onTap: _fetch,
      child: Text('$id ${_model ?? ''}'),
    );
  }
}
