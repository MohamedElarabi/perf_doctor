import 'dart:convert';

import 'package:vm_service/vm_service.dart';

/// Where a widget class is declared, as reported by Flutter's widget inspector.
class WidgetLocation {
  const WidgetLocation(this.widget, this.file, this.line);
  final String widget;
  final String file;
  final int line;

  String get address => '$file:$line';
}

/// Walks the JSON tree the inspector returns and keeps the first location for
/// each widget name.
///
/// The node shape comes from `WidgetInspectorService`:
/// `description` is the widget's short name and `creationLocation` is
/// `{file, line, column}`. Nodes without a creation location (framework
/// widgets) are skipped: they are not the user's code and pointing at them
/// would be noise.
Map<String, WidgetLocation> parseInspectorTree(String json) {
  final out = <String, WidgetLocation>{};
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } catch (_) {
    return out;
  }
  void visit(Object? node) {
    if (node is Map) {
      final description = node['description'];
      final location = node['creationLocation'];
      if (description is String && location is Map) {
        final file = location['file'];
        final line = location['line'];
        if (file is String && line is num && !out.containsKey(description)) {
          out[description] =
              WidgetLocation(description, _shorten(file), line.toInt());
        }
      }
      final children = node['children'];
      if (children is List) {
        for (final child in children) {
          visit(child);
        }
      }
      return;
    }
    if (node is List) {
      for (final child in node) {
        visit(child);
      }
    }
  }

  visit(decoded);
  return out;
}

String _shorten(String file) {
  final index = file.indexOf('/lib/');
  if (index >= 0) return file.substring(index + 1);
  final uriIndex = file.indexOf('file://');
  if (uriIndex == 0) return file.substring(7);
  return file;
}

/// Asks the running app for its widget tree. Returns an empty map when the
/// inspector is not available (release builds, or an app without it), so the
/// caller reports "no attribution" rather than inventing one.
Future<Map<String, WidgetLocation>> fetchWidgetLocations(
  VmService service,
  String isolateId, {
  List<String> availableExtensions = const [],
}) async {
  if (!availableExtensions.any((e) => e.startsWith('ext.flutter.inspector.'))) {
    return const {};
  }
  try {
    final response = await service.callServiceExtension(
      'ext.flutter.inspector.getRootWidgetTree',
      isolateId: isolateId,
      args: <String, String>{
        'objectGroup': 'perf_doctor',
        'groupName': 'perf_doctor'
      },
    );
    final result = response.json?['result'];
    if (result is String) return parseInspectorTree(result);
    if (result is Map) return parseInspectorTree(jsonEncode(result));
    return const {};
  } catch (_) {
    return const {};
  }
}
