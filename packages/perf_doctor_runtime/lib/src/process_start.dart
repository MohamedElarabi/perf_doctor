import 'dart:io';

/// How long this process has been running, in milliseconds.
///
/// The origin matters: a clock started inside the app says almost nothing about
/// startup, because the work before it is exactly what a user waits for. On
/// Linux and Android the kernel knows when the process started, so this reads
/// `/proc/self/stat` field 22 (start time in clock ticks since boot) against
/// `/proc/uptime`. No plugin, no platform channel.
///
/// Returns null where the platform does not expose it (iOS, web, Windows,
/// macOS), and the caller reports no number rather than zero.
int? processElapsedMs() {
  try {
    final stat = File('/proc/self/stat').readAsStringSync();
    // The second field is the executable name in parentheses and may contain
    // spaces, so fields are counted from after the closing parenthesis.
    final close = stat.lastIndexOf(')');
    if (close < 0) return null;
    final fields = stat.substring(close + 2).trim().split(RegExp(r'\s+'));
    // Field 22 of the file is index 19 here: fields after ')' start at 3.
    if (fields.length <= 19) return null;
    final startTicks = int.tryParse(fields[19]);
    if (startTicks == null) return null;
    final uptimeText = File('/proc/uptime').readAsStringSync();
    final uptimeSeconds = double.tryParse(uptimeText.split(RegExp(r'\s+')).first);
    if (uptimeSeconds == null) return null;
    const ticksPerSecond = 100; // Linux USER_HZ
    final uptimeMs = (uptimeSeconds * 1000).round();
    final startMs = (startTicks * 1000) ~/ ticksPerSecond;
    final elapsed = uptimeMs - startMs;
    return elapsed >= 0 ? elapsed : null;
  } catch (_) {
    return null;
  }
}

/// Where [processElapsedMs] gets its number, for the report to quote.
const String processOriginDescription =
    'process launch, from /proc/self/stat field 22 against /proc/uptime';
