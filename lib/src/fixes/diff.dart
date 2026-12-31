/// A small unified-diff writer, so every change can be shown before it lands.
library;

import 'dart:typed_data';

/// Returns a unified diff of [before] -> [after], or an empty string when the
/// two are identical. [path] is only used in the hunk header.
String unifiedDiff(String path, String before, String after,
    {int context = 3}) {
  if (before == after) return '';
  final a = before.split('\n');
  final b = after.split('\n');

  final script = _editScript(a, b);
  if (script.isEmpty) return '';

  final out = <String>[];
  var i = 0;
  while (i < script.length) {
    if (script[i].kind == _Kind.equal) {
      i++;
      continue;
    }
    // Grow the hunk: [context] equal lines before, then every change until
    // [context] equal lines separate it from the next change.
    var start = i;
    var back = 0;
    while (
        start > 0 && script[start - 1].kind == _Kind.equal && back < context) {
      start--;
      back++;
    }
    var end = i;
    var trailingEqual = 0;
    while (end < script.length) {
      final e = script[end];
      if (e.kind == _Kind.equal) {
        trailingEqual++;
        if (trailingEqual > context * 2) break;
      } else {
        trailingEqual = 0;
      }
      end++;
    }
    while (end > start && script[end - 1].kind == _Kind.equal) {
      end--;
    }
    final tail = (end + context).clamp(end, script.length);
    end = tail;

    var aStart = 0;
    var bStart = 0;
    var aCount = 0;
    var bCount = 0;
    for (var k = 0; k < start; k++) {
      if (script[k].kind != _Kind.add) aStart++;
      if (script[k].kind != _Kind.remove) bStart++;
    }
    for (var k = start; k < end; k++) {
      if (script[k].kind != _Kind.add) aCount++;
      if (script[k].kind != _Kind.remove) bCount++;
    }
    out.add('--- a/$path');
    out.add('+++ b/$path');
    out.add('@@ -${aStart + 1},$aCount +${bStart + 1},$bCount @@');
    // Group each changed run as removals first, then additions, the way a
    // unified diff is read.
    var k = start;
    while (k < end) {
      final line = script[k];
      if (line.kind == _Kind.equal) {
        out.add(' ${line.text}');
        k++;
        continue;
      }
      final removed = <String>[];
      final added = <String>[];
      while (k < end && script[k].kind != _Kind.equal) {
        if (script[k].kind == _Kind.remove) {
          removed.add(script[k].text);
        } else {
          added.add(script[k].text);
        }
        k++;
      }
      for (final r in removed) {
        out.add('-$r');
      }
      for (final a in added) {
        out.add('+$a');
      }
    }
    i = end;
  }
  return out.join('\n');
}

enum _Kind { equal, remove, add }

class _Op {
  _Op(this.kind, this.text);
  final _Kind kind;
  final String text;
}

/// LCS-based edit script. Capped so a huge file cannot blow up the process.
List<_Op> _editScript(List<String> a, List<String> b) {
  if (a.length > 2000 || b.length > 2000) {
    return [
      for (final l in a) _Op(_Kind.remove, l),
      for (final l in b) _Op(_Kind.add, l),
    ];
  }
  final n = a.length;
  final m = b.length;
  final width = m + 1;
  // dp[i][j] = length of the longest common subsequence of a[i:] and b[j:].
  final dp = Uint32List((n + 1) * width);
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      if (a[i] == b[j]) {
        dp[i * width + j] = dp[(i + 1) * width + j + 1] + 1;
      } else {
        final down = dp[(i + 1) * width + j];
        final right = dp[i * width + j + 1];
        dp[i * width + j] = down >= right ? down : right;
      }
    }
  }
  final ops = <_Op>[];
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      ops.add(_Op(_Kind.equal, a[i]));
      i++;
      j++;
      continue;
    }
    final down = dp[(i + 1) * width + j];
    final right = dp[i * width + j + 1];
    if (down >= right) {
      ops.add(_Op(_Kind.remove, a[i]));
      i++;
    } else {
      ops.add(_Op(_Kind.add, b[j]));
      j++;
    }
  }
  while (i < n) {
    ops.add(_Op(_Kind.remove, a[i]));
    i++;
  }
  while (j < m) {
    ops.add(_Op(_Kind.add, b[j]));
    j++;
  }
  return ops;
}
