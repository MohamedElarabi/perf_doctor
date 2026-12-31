import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../fixes/apply.dart';
import '../model/finding.dart';
import '../report/renderer.dart';
import '../scanner/scanner.dart';
import '../util/localized.dart';
import '../runtime/session.dart';

/// One fix, measured on both sides of the change.
class FixOutcome {
  FixOutcome({
    required this.rule,
    required this.beforeMs,
    required this.afterMs,
    required this.noiseMs,
    required this.kept,
    required this.verdict,
    this.reverted = false,
    this.note,
    this.p95Ms = 0,
    this.frames = 0,
    this.launches = 0,
  });

  final String rule;
  final double beforeMs;
  final double afterMs;
  final double noiseMs;
  final bool kept;

  /// improved | worse | no measurable effect | unmeasured
  final String verdict;
  final bool reverted;
  final Loc? note;

  /// Context, not the verdict: the p95 of the same window and how many frames it
  /// held. A verdict on a window with a handful of frames is not worth much, so
  /// the count is printed.
  final double p95Ms;
  final int frames;

  /// Launches of the unchanged app the floor was measured from.
  final int launches;

  double get deltaMs => afterMs - beforeMs;

  Map<String, Object?> toJson() => {
        'rule': rule,
        'beforeMs': beforeMs,
        'afterMs': afterMs,
        'deltaMs': deltaMs,
        'noiseMs': noiseMs,
        'verdict': verdict,
        'kept': kept,
        'reverted': reverted,
        'p95Ms': p95Ms,
        'frames': frames,
        'launches': launches,
      };
}

/// Runs the app, measures it, applies one fix at a time, measures again, and
/// only claims a delta that beats the noise it measured on the unchanged app.
///
/// The noise floor is the point. Running the same app twice never gives the same
/// number, so a "saved 0.3 ms" that is smaller than the run-to-run spread is a
/// random number with a story attached. This measures the spread first and
/// refuses to call anything inside it an improvement.
class ProveRunner {
  ProveRunner({
    required this.project,
    required this.buildCommand,
    required this.launchCommand,
    this.seconds = 6,
    this.repeats = 2,
    this.launchWait = const Duration(seconds: 40),
    this.env = const {},
  });

  final String project;
  final String buildCommand;
  final String launchCommand;
  final int seconds;
  final int repeats;
  final Duration launchWait;
  final Map<String, String> env;

  final List<Loc> notes = [];

  /// How many times the app was launched for measurement, which is what the
  /// floor rests on.
  int launches = 0;

  /// p95 and frame count of the last window, reported as context next to the
  /// median the verdict is based on.
  double _lastP95 = 0;
  int _lastFrames = 0;

  Future<double?> _measureOnce() async {
    final app = await _launch();
    if (app == null) return null;
    try {
      final session = await VmSession.connect(app.uri);
      try {
        await session.startTimeline();
        await Future<void>.delayed(Duration(seconds: seconds));
        var frames = framesFromTimeline(await session.timeline());
        if (frames.isEmpty) {
          frames = framesFromSnapshot(await session.appSnapshot());
        }
        if (frames.isEmpty) return null;
        final totals = [for (final f in frames) f.totalMs];
        // The median frame total is the metric a delta is claimed on. p95 over a
        // few seconds of a quiet app is set by a handful of outlier frames, so it
        // moves for reasons that have nothing to do with the change under test;
        // the median is what the app actually spends on a typical frame.
        _lastP95 = _pct(totals, 0.95);
        _lastFrames = frames.length;
        return _pct(totals, 0.50);
      } finally {
        await session.close();
      }
    } finally {
      app.process.kill(ProcessSignal.sigkill);
      await app.process.exitCode
          .timeout(const Duration(seconds: 10), onTimeout: () => -1);
    }
  }

  Future<({Process process, String uri})?> _launch() async {
    final parts = _split(launchCommand);
    Process process;
    try {
      process = await Process.start(parts.first, parts.skip(1).toList(),
          workingDirectory: project,
          environment: {...Platform.environment, ...env});
    } on ProcessException catch (e) {
      notes.add(Loc('Could not launch "$launchCommand": ${e.message}',
          'مقدرتش أشغّل "$launchCommand": ${e.message}'));
      return null;
    }
    final buffer = StringBuffer();
    final uriCompleter = Completer<String?>();
    // Flutter prints the VM service URI on stderr on Linux desktop and on stdout
    // on some platforms, so both streams are read for it.
    void scan(String chunk) {
      buffer.write(chunk);
      final match = RegExp(r'(?:ws|http)://127\.0\.0\.1:\d+/[^\s]*')
          .firstMatch(buffer.toString());
      if (match != null && !uriCompleter.isCompleted) {
        var uri = match.group(0)!;
        if (uri.startsWith('http')) {
          uri = 'ws${uri.substring(4)}';
          if (!uri.endsWith('/ws')) {
            uri = '${uri.replaceFirst(RegExp(r'/$'), '')}/ws';
          }
        }
        uriCompleter.complete(uri);
      }
    }

    process.stdout.transform(utf8.decoder).listen(scan);
    process.stderr.transform(utf8.decoder).listen(scan);
    final uri =
        await uriCompleter.future.timeout(launchWait, onTimeout: () => null);
    if (uri == null) {
      process.kill(ProcessSignal.sigkill);
      notes.add(Loc(
          'The app did not print a VM service URI within ${launchWait.inSeconds}s. '
              'Output so far: ${buffer.toString().trim().split('\n').take(3).join(' | ')}',
          'التطبيق ماطبعش VM service URI في ${launchWait.inSeconds} ثانية. '
              'المخرجات لحد دلوقتي: ${buffer.toString().trim().split('\n').take(3).join(' | ')}'));
      return null;
    }
    // Let the first frames settle before measuring.
    await Future<void>.delayed(const Duration(seconds: 2));
    return (process: process, uri: uri);
  }

  Future<bool> _build() async {
    final parts = _split(buildCommand);
    if (parts.isEmpty) {
      notes.add(const Loc(
          'The build command is empty, so nothing could be rebuilt.',
          'أمر البناء فاضي، فمفيش حاجة اتبنت.'));
      return false;
    }
    ProcessResult result;
    try {
      result = await Process.run(parts.first, parts.skip(1).toList(),
          workingDirectory: project,
          environment: {...Platform.environment, ...env});
    } on ProcessException catch (e) {
      // A command that cannot even start is a finding about the setup, not a
      // crash of this tool: report it and claim nothing.
      notes.add(Loc(
          'The build command could not run: ${parts.first} (${e.message}). Nothing was '
              'measured after it, so no delta is claimed.',
          'أمر البناء مش قادر يشتغل: ${parts.first} (${e.message}). مفيش حاجة اتقاست بعده، '
              'فمفيش فرق بنقوله.'));
      return false;
    }
    if (result.exitCode != 0) {
      notes.add(Loc(
          'The build command failed (exit ${result.exitCode}): $buildCommand',
          'أمر البناء فشل (exit ${result.exitCode}): $buildCommand'));
      return false;
    }
    return true;
  }

  /// Runs the whole loop. Returns one outcome per fix it tried.
  Future<List<FixOutcome>> run({int maxFixes = 3, Set<String>? only}) async {
    final outcomes = <FixOutcome>[];
    final scan = await scanProject(project);
    final fixable = <String, int>{};
    for (final issue in scan.issues) {
      if (issue.fix == null) continue;
      if (only != null && only.isNotEmpty && !only.contains(issue.rule.code)) {
        continue;
      }
      fixable[issue.rule.code] = (fixable[issue.rule.code] ?? 0) + 1;
    }
    if (fixable.isEmpty) {
      notes.add(const Loc(
          'Nothing in this project has an automatic fix, so there is nothing '
              'to prove.',
          'مفيش حاجة في المشروع ده ليها إصلاح تلقائي، فمفيش حاجة نثبتها.'));
      return outcomes;
    }

    // Two control groups, each a set of separate launches of the unchanged app.
    //
    // One group is not enough. The spread inside a single set of launches
    // understates how far the app moves between sessions, and a fix measured
    // later is compared against a session that has drifted. Two groups measured
    // back to back give both numbers: the spread within a group, and the drift
    // between groups. The floor is the larger of the two, so a delta has to
    // clear the noise that actually exists here.
    final controlA = <double>[];
    for (var i = 0; i < repeats; i++) {
      final value = await _measureOnce();
      if (value == null) {
        notes.add(const Loc(
            'A control run produced no frames, so no delta can be claimed. Is the app '
                'drawing anything?',
            'تشغيلة تحكم مطلعتش فريمات، فمفيش فرق نقدر نقوله. التطبيق بيرسم حاجة؟'));
        return outcomes;
      }
      controlA.add(value);
      launches++;
    }
    final controlB = <double>[];
    for (var i = 0; i < repeats; i++) {
      final value = await _measureOnce();
      if (value == null) break;
      controlB.add(value);
      launches++;
    }
    if (controlB.isEmpty) controlB.addAll(controlA);
    final baselineMean = _mean([...controlA, ...controlB]);
    final drift = (_median(controlB) - _median(controlA)).abs();
    // The range of a handful of launches is a lower bound on the spread, not an
    // estimate of it: four runs that happen to agree say the app agreed those
    // four times, not that it always agrees. So the floor is three pooled
    // standard deviations of the control launches - roughly the width a single
    // new launch has to fall outside before it is distinguishable - and never
    // smaller than the drift between the two groups.
    final controlAll = [...controlA, ...controlB];
    final sigma = _stdDev(controlAll);
    final floorFromSigma = 3 * sigma;
    final noise = [floorFromSigma, drift].reduce((a, b) => a > b ? a : b);
    final floorLaunches = launches;
    notes.add(Loc(
        'Floor ${noise.toStringAsFixed(2)} ms = the larger of 3 x the pooled standard deviation '
            'of the control launches (3 x ${sigma.toStringAsFixed(2)} = '
            '${floorFromSigma.toStringAsFixed(2)} ms) and the drift between the two control groups '
            '(${drift.toStringAsFixed(2)} ms). From $launches launches of the unchanged app '
            '(${controlAll.map((v) => v.toStringAsFixed(2)).join(', ')} ms).',
        'الحد ${noise.toStringAsFixed(2)} مللي = الأكبر بين 3 × الانحراف المعياري المجمّع '
            'لتشغيلات التحكم (3 × ${sigma.toStringAsFixed(2)} = ${floorFromSigma.toStringAsFixed(2)} '
            'مللي) والانحراف بين مجموعتي التحكم (${drift.toStringAsFixed(2)} مللي). من $launches '
            'تشغيلة للتطبيق من غير تغيير (${controlAll.map((v) => v.toStringAsFixed(2)).join('، ')} '
            'مللي).'));

    final codes = fixable.keys.toList()
      ..sort((a, b) => fixable[b]!.compareTo(fixable[a]!));
    for (final code in codes.take(maxFixes)) {
      final fixer = Fixer(project);
      final fresh = await scanProject(project);
      final result =
          await fixer.apply(fresh, dryRun: false, verify: false, only: {code});
      if (result.changes.isEmpty) continue;

      final built = await _build();
      if (!built) {
        undoLast(project);
        outcomes.add(FixOutcome(
          rule: code,
          beforeMs: baselineMean,
          afterMs: baselineMean,
          noiseMs: noise,
          kept: false,
          verdict: 'unmeasured',
          reverted: true,
          note: const Loc(
              'The build failed after this fix, so it was reverted and no delta '
                  'is claimed.',
              'البناء فشل بعد الإصلاح ده، فاتشال ومفيش فرق بنقوله.'),
        ));
        continue;
      }

      final after = <double>[];
      var measured = true;
      for (var i = 0; i < repeats; i++) {
        final value = await _measureOnce();
        if (value == null) {
          measured = false;
          break;
        }
        after.add(value);
        launches++;
      }
      if (!measured) {
        undoLast(project);
        outcomes.add(FixOutcome(
          rule: code,
          beforeMs: baselineMean,
          afterMs: baselineMean,
          noiseMs: noise,
          kept: false,
          verdict: 'unmeasured',
          reverted: true,
          note: const Loc(
              'No frames came back after this fix, so it was reverted and no delta '
                  'is claimed.',
              'مفيش فريمات رجعت بعد الإصلاح، فاتشال ومفيش فرق بنقوله.'),
        ));
        continue;
      }

      // The comparison is against the control measured most recently, so drift
      // between the start of the run and this point is not charged to the fix.
      final afterMean = _mean(after);
      final reference = _median(controlB);
      final delta = afterMean - reference;
      final withinNoise = delta.abs() <= noise;
      final improved = delta < -noise;
      if (!improved) undoLast(project);
      outcomes.add(FixOutcome(
        rule: code,
        beforeMs: reference,
        afterMs: afterMean,
        noiseMs: noise,
        kept: improved,
        p95Ms: _lastP95,
        frames: _lastFrames,
        launches: floorLaunches,
        verdict: withinNoise
            ? 'no measurable effect'
            : (improved ? 'improved' : 'worse'),
        reverted: !improved,
        note: withinNoise
            ? Loc(
                'Reverted: the change is inside the ${noise.toStringAsFixed(2)} ms floor '
                    'measured from $floorLaunches launches of the unchanged app (spread within the '
                    'control groups plus drift between them), so no effect is claimed.',
                'اتشال: التغيير جوه حد ${noise.toStringAsFixed(2)} مللي المقاس من $launches '
                    'تشغيلة للتطبيق من غير تغيير (الفرق جوه مجموعات التحكم زائد الانحراف بينهم)، '
                    'فمش بنقول إن له أثر.')
            : (improved
                ? Loc(
                    'Kept: ${delta.abs().toStringAsFixed(2)} ms faster per frame, above the '
                        '${noise.toStringAsFixed(2)} ms noise floor.',
                    'اتحفظ: أسرع بـ${delta.abs().toStringAsFixed(2)} مللي للفريم، فوق حد '
                        'ضوضاء ${noise.toStringAsFixed(2)} مللي.')
                : Loc(
                    'Reverted: ${delta.toStringAsFixed(2)} ms slower per frame than the '
                        'control, above the ${noise.toStringAsFixed(2)} ms floor measured from '
                        '$floorLaunches launches of the unchanged app. The fix is not kept on this '
                        'evidence.',
                    'اتشال: أبطأ بـ${delta.toStringAsFixed(2)} مللي للفريم من التحكم، فوق حد '
                        '${noise.toStringAsFixed(2)} مللي المقاس من $launches تشغيلة للتطبيق من غير '
                        'تغيير. الإصلاح مش محتفظ بيه على الدليل ده.')),
      ));
    }
    return outcomes;
  }
}

List<String> _split(String command) =>
    command.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();

/// Pooled standard deviation of the control launches.
double _stdDev(List<double> values) {
  if (values.length < 2) return 0;
  final mean = _mean(values);
  final variance =
      values.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) /
          (values.length - 1);
  return variance <= 0 ? 0 : _sqrt(variance);
}

double _sqrt(double value) {
  if (value <= 0) return 0;
  var x = value;
  for (var i = 0; i < 40; i++) {
    x = 0.5 * (x + value / x);
  }
  return x;
}

double _median(List<double> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid]
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

double _mean(List<double> values) =>
    values.isEmpty ? 0 : values.reduce((a, b) => a + b) / values.length;

double _pct(List<double> values, double p) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  final index = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
  return sorted[index];
}

Report proveReport(
  List<FixOutcome> outcomes, {
  required String project,
  required double noiseMs,
  required int repeats,
  required List<Loc> notes,
}) {
  final improved = outcomes.where((o) => o.verdict == 'improved').length;
  final nulls =
      outcomes.where((o) => o.verdict == 'no measurable effect').length;
  return Report(
    command: 'prove',
    titleEn: 'Proven fixes',
    titleAr: 'إصلاحات مثبتة',
    root: project,
    summary: [
      Loc(
          'Metric: median frame total time (build + raster) over each window. '
              'p95 is reported next to it but no verdict is based on p95 alone.',
          'المقياس: وسيط إجمالي وقت الفريم (بناء + رسم) على كل نافذة. p95 بيتقال جنبه بس '
              'مفيش حكم مبني عليه لوحده.'),
      Loc(
          'Noise floor on the unchanged app: ${noiseMs.toStringAsFixed(2)} ms '
              '(3 x the pooled standard deviation of $repeats launches in each of two control '
              'groups, or the drift between the groups if that is larger)',
          'حد الضوضاء على التطبيق من غير تغيير: ${noiseMs.toStringAsFixed(2)} مللي '
              '(الفرق بين $repeats تشغيلة)'),
      Loc('Fixes tried: ${outcomes.length} · improved: $improved · no measurable effect: $nulls',
          'إصلاحات اتجربت: ${outcomes.length} · حسّنت: $improved · من غير أثر مقاس: $nulls'),
      Loc(
          'A delta is only claimed when it is larger than the floor, which is the larger of '
              'the spread within the control groups and the drift between them. More launches '
              'give a tighter floor: --repeats 3 or more.',
          'الفرق بيتقال بس لما يكون أكبر من فرق التشغيلات المتكررة على التطبيق من غير تغيير. '
              'تشغيلتين بيدّوا حد خشن؛ استخدم --repeats 3 أو أكتر لحد أدق.'),
    ],
    findings: [
      for (final o in outcomes)
        Finding(
          id: 'PROVE001',
          type: 'performance',
          severity: o.verdict == 'improved' ? 'info' : 'low',
          confidence:
              o.verdict == 'unmeasured' ? Confidence.guess : Confidence.proven,
          recommendation: o.verdict == 'improved'
              ? Loc(
                  'Kept: ${o.deltaMs.toStringAsFixed(2)} ms better than before, above the '
                      '${o.noiseMs.toStringAsFixed(2)} ms noise floor.',
                  'اتحفظ: أحسن بـ${o.deltaMs.toStringAsFixed(2)} مللي، فوق حد ضوضاء '
                      '${o.noiseMs.toStringAsFixed(2)} مللي.')
              : (o.note ??
                  Loc('Reverted: not an improvement beyond the noise floor.',
                      'اتشال: مش تحسين فوق حد الضوضاء.')),
          evidence: {
            'title': Loc('${o.rule}: ${o.verdict}', '${o.rule}: ${o.verdict}'),
            'detail': Loc(
                'control median ${o.beforeMs.toStringAsFixed(2)} -> after median '
                    '${o.afterMs.toStringAsFixed(2)} ms, delta ${o.deltaMs >= 0 ? '+' : ''}'
                    '${o.deltaMs.toStringAsFixed(2)} ms, floor ${o.noiseMs.toStringAsFixed(2)} ms '
                    '· ${o.frames} frames in the window · p95 ${o.p95Ms.toStringAsFixed(2)} ms',
                'وسيط التحكم ${o.beforeMs.toStringAsFixed(2)} -> وسيط بعد '
                    '${o.afterMs.toStringAsFixed(2)} مللي، الفرق ${o.deltaMs >= 0 ? '+' : ''}'
                    '${o.deltaMs.toStringAsFixed(2)} مللي، الحد ${o.noiseMs.toStringAsFixed(2)} '
                    'مللي · ${o.frames} فريم في النافذة · p95 '
                    '${o.p95Ms.toStringAsFixed(2)} مللي'),
          },
        ),
    ],
    notes: notes,
    facts: {
      'noiseMs': noiseMs,
      'outcomes': [for (final o in outcomes) o.toJson()],
    },
    showFindingTable: true,
  );
}
