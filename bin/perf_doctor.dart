import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:perf_doctor/perf_doctor.dart';
import 'package:perf_doctor/src/size/build.dart';
import 'package:perf_doctor/src/fixes/patches.dart';
import 'package:perf_doctor/src/prove/prove.dart';
import 'package:perf_doctor/src/report/pr_comment.dart';
import 'package:perf_doctor/src/measure/noise.dart';
import 'package:perf_doctor/src/runtime/isolates.dart';
import 'package:perf_doctor/src/runtime/journey.dart';
import 'package:perf_doctor/src/runtime/perfetto.dart';
import 'package:perf_doctor/src/runtime/privacy.dart';
import 'package:perf_doctor/src/report/device_profiles.dart';
import 'package:perf_doctor/src/report/history.dart';
import 'package:perf_doctor/src/report/multi_device.dart';
import 'package:perf_doctor/src/report/crashes.dart';
import 'package:perf_doctor/src/scanner/plugin_rules.dart';
import 'package:perf_doctor/src/runtime/symbols.dart';

const String version = '0.1.0';

Future<void> main(List<String> argv) async {
  final parser = ArgParser()
    ..addCommand('scan', _scanParser())
    ..addCommand('fix', _fixParser())
    ..addCommand('undo', ArgParser()..addFlag('json', negatable: false))
    ..addCommand(
        'config',
        ArgParser()
          ..addFlag('apply',
              negatable: false, help: 'Write the configuration changes.')
          ..addFlag('force',
              negatable: false,
              help:
                  'Remove unreferenced assets and fonts. A code search cannot see every reference; '
                  'this is the explicit decision to delete anyway.')
          ..addFlag('images',
              negatable: false,
              help:
                  'Also downscale images larger than --max-side (lossy, opt-in).')
          ..addOption('max-side',
              defaultsTo: '2048', help: 'Longest side kept, in pixels.')
          ..addFlag('dry-run', negatable: false, defaultsTo: true)
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'budget',
        ArgParser()
          ..addOption('device',
              help: 'Device tier for the thresholds: flagship, mid or low.')
          ..addFlag('json', negatable: false)
          ..addOption('measure',
              help:
                  'measure.json to check against the frame and memory thresholds.')
          ..addOption('size',
              help: 'size.json to check against the install-size threshold.')
          ..addOption('size-before',
              help: 'the earlier size.json, for the size increase.')
          ..addOption('startup',
              help: 'startup.json to check against the startup threshold.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'report',
        ArgParser()
          ..addOption('scan', help: 'scan --json output to include.')
          ..addOption('measure', help: 'measure --json output to include.')
          ..addOption('size', help: 'size --json output to include.')
          ..addOption('startup', help: 'startup --json output to include.')
          ..addOption('benchmark', help: 'benchmark --json output to include.')
          ..addOption('compare', help: 'compare --json output to include.')
          ..addOption('out',
              help:
                  'Write report.md, report.ar.md, report.json and report.html here.')
          ..addOption('html', help: 'Write the single-file HTML here.')
          ..addFlag('json', negatable: false)
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'doctor',
        ArgParser()
          ..addOption('uri', help: 'VM service URI to test reachability.')
          ..addFlag('json', negatable: false)
          ..addOption('out', help: 'Write doctor.json here.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'images',
        ArgParser()
          ..addOption('max-side', defaultsTo: '2048')
          ..addOption('quality', defaultsTo: '85')
          ..addFlag('json', negatable: false)
          ..addOption('out', help: 'Write images.json here.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'watch',
        ArgParser()
          ..addOption('uri')
          ..addOption('seconds', defaultsTo: '30')
          ..addOption('interval', defaultsTo: '2')
          ..addOption('refresh',
              defaultsTo: '60', help: 'Device refresh rate in Hz.')
          ..addOption('memory-warn-mb', defaultsTo: '20')
          ..addFlag('deep',
              negatable: false,
              help: 'Sample more often; costs the app time while it runs.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'trace',
        ArgParser()
          ..addOption('uri')
          ..addOption('seconds', defaultsTo: '10')
          ..addOption('refresh', defaultsTo: '60')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'memory',
        ArgParser()
          ..addOption('uri')
          ..addOption('seconds', defaultsTo: '15')
          ..addOption('device-memory-mb', defaultsTo: '2048')
          ..addFlag('deep',
              negatable: false,
              help: 'Force a GC and read a full allocation profile.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'cpu',
        ArgParser()
          ..addOption('uri')
          ..addOption('seconds', defaultsTo: '5')
          ..addFlag('deep',
              negatable: false,
              help: 'Longer sample window; the sampler costs time.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'network',
        ArgParser()
          ..addFlag('privacy',
              negatable: false,
              help:
                  'Keep timing, size and screen; drop paths, queries, headers and bodies.')
          ..addOption('uri')
          ..addOption('requests', help: 'JSON file of recorded requests.')
          ..addOption('measure',
              help: 'measure.json to correlate a slow screen with.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'startup',
        ArgParser()
          ..addOption('uri')
          ..addOption('log',
              help: 'JSON the app wrote with its startup timestamps.')
          ..addOption('previous',
              help: 'A previous startup.json to compare against.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'benchmark',
        ArgParser()
          ..addOption('uri')
          ..addOption('scenarios',
              help: 'JSON file: {"scenarios":[{"name":..,"seconds":..}]}')
          ..addOption('repeats', defaultsTo: '3')
          ..addOption('refresh', defaultsTo: '60')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'dashboard',
        ArgParser()
          ..addOption('out',
              help:
                  'Write dashboard.md, dashboard.ar.md and dashboard.html here.')
          ..addFlag('json', negatable: false)
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'native',
        ArgParser()
          ..addOption('file',
              help:
                  'dumpsys gfxinfo framestats output, a Perfetto JSON trace, or '
                  'a trace CSV.')
          ..addOption('refresh', defaultsTo: '60')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'devices',
        ArgParser()
          ..addOption('files',
              help: 'Comma-separated measurement JSONs, one per device.')
          ..addOption('labels',
              help:
                  'Comma-separated device names, in the same order as --files.')
          ..addOption('refresh', defaultsTo: '60')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'crashes',
        ArgParser()
          ..addOption('scan', help: 'scan --json output to correlate against.')
          ..addOption('crashes',
              help: 'Crash list JSON: [{message, screen, stack, count}].')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'session',
        ArgParser()
          ..addCommand(
              'record',
              ArgParser()
                ..addOption('uri', help: 'VM service URI of the running app.')
                ..addOption('name',
                    defaultsTo: 'journey', help: 'What this journey is called.')
                ..addOption('seconds', defaultsTo: '20')
                ..addOption('interval',
                    defaultsTo: '400', help: 'Sampling interval in ms.')
                ..addOption('refresh', defaultsTo: '60')
                ..addOption('out',
                    help:
                        'Where to write the session JSON (default session.json).'))
          ..addCommand(
              'analyze',
              ArgParser()
                ..addOption('refresh', defaultsTo: '60')
                ..addFlag('json', negatable: false)
                ..addOption('out')
                ..addOption('lang',
                    defaultsTo: 'both', allowed: ['en', 'ar', 'both'])))
    ..addCommand(
        'isolate',
        ArgParser()
          ..addOption('uri', help: 'VM service URI of the running app.')
          ..addOption('path',
              help: 'Project directory, for the source half of the report.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'symbols',
        ArgParser()
          ..addOption('file',
              help: 'The .symbols file flutter build --split-debug-info wrote.')
          ..addOption('address',
              help: 'One address to resolve, hex, e.g. 0x1f2a40.')
          ..addOption('stack',
              help: 'A stack trace file; every 0x address in it is resolved.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'pr-comment',
        ArgParser()
          ..addOption('scan', help: 'scan --json output from this run.')
          ..addOption('baseline',
              help: 'Baseline file (default: .perf_doctor/baseline.json).')
          ..addOption('size-compare', help: 'size --compare --json output.')
          ..addOption('measure', help: 'measure --json output.')
          ..addOption('startup', help: 'startup --json output.')
          ..addOption('fix-cmd',
              help: 'The fix command to print in the comment.')
          ..addOption('repo', help: 'owner/repo, for the footer.')
          ..addOption('run-url', help: 'Link to this CI run, for the footer.')
          ..addOption('sha', help: 'Commit SHA, for the footer.')
          ..addOption('out', help: 'Write the comment here instead of stdout.')
          ..addFlag('json', negatable: false)
          ..addOption('lang', defaultsTo: 'en', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'patch',
        ArgParser()
          ..addOption('only',
              help: 'Comma-separated rule codes to propose patches for.')
          ..addFlag('write',
              negatable: false,
              defaultsTo: true,
              help:
                  'Write the .patch files under .perf_doctor/patches/. Nothing is applied either way.')
          ..addFlag('json', negatable: false)
          ..addOption('out',
              help: 'Write patch.json and the markdown reports here.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'prove',
        ArgParser()
          ..addOption('build',
              help:
                  'Command that rebuilds the app, run from the project directory.')
          ..addOption('launch',
              help:
                  'Command that launches the app and prints its VM service URI.')
          ..addOption('seconds',
              defaultsTo: '6', help: 'Measurement window per run.')
          ..addOption('repeats',
              defaultsTo: '2',
              help:
                  'Runs per measurement. The spread between them is the noise floor.')
          ..addOption('max-fixes',
              defaultsTo: '3', help: 'How many fixes to try.')
          ..addOption('only', help: 'Comma-separated rule codes to try.')
          ..addFlag('json', negatable: false)
          ..addOption('out')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'baseline',
        ArgParser()
          ..addFlag('write',
              negatable: false,
              defaultsTo: true,
              help: 'Write .perf_doctor/baseline.json.')
          ..addFlag('json', negatable: false))
    ..addCommand(
        'compare',
        ArgParser()
          ..addOption('before',
              help: 'Path to a scan/measure JSON from before the fixes.')
          ..addOption('after',
              help: 'Path to a scan/measure JSON from after the fixes.')
          ..addOption('baseline',
              help: 'Baseline file (default: .perf_doctor/baseline.json).')
          ..addFlag('fail-on-regression',
              negatable: false,
              help:
                  'Exit 1 when any rule count went up since the baseline (CI budget), or when a '
                  'measured metric regressed past the noise floor.')
          ..addOption('metric',
              defaultsTo: 'p95Ms',
              help:
                  'With two benchmark JSON files: the metric compared across their runs.')
          ..addFlag('json', negatable: false)
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'measure',
        ArgParser()
          ..addOption('uri',
              help:
                  'VM service WebSocket URI from the run you want measured, e.g. '
                  'ws://127.0.0.1:52713/AbCdEf123=/ws. flutter run --profile prints it; '
                  'the port and token change on every run.')
          ..addOption('seconds', defaultsTo: '10', help: 'Measurement window.')
          ..addOption('isolate', help: 'Isolate name or id to measure.')
          ..addOption('device-memory-mb',
              defaultsTo: '2048',
              help:
                  'Device memory the leak projection assumes (stated in the report).')
          ..addFlag('deep',
              negatable: false,
              help:
                  'Deep mode: also sample CPU and keep the timeline longer. Costs the app time '
                  'while it runs, and the report says so.')
          ..addFlag('json', negatable: false)
          ..addOption('out',
              help: 'Write measure.json and the markdown reports here.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addCommand(
        'size',
        ArgParser()
          ..addFlag('json', negatable: false)
          ..addOption('artifact', help: 'Path to a built .apk or .aab')
          ..addOption('compare',
              help:
                  'Two artifacts to diff, as old.apk:new.apk. Reports what grew between the '
                  'builds and which dependency or asset family owns it, not two totals.')
          ..addOption('out',
              help: 'Write size.json and the markdown reports here.')
          ..addFlag('fix',
              negatable: false,
              help:
                  'Shrink the images in a Flutter project. Dry run unless --write is passed.')
          ..addFlag('write',
              negatable: false,
              help: 'Write the image fixes (a backup is kept).')
          ..addFlag('build',
              negatable: false,
              help:
                  'Run flutter build apk --split-per-abi (or the bundle) and measure what it produced.')
          ..addFlag('bundle',
              negatable: false,
              help: 'With --build: build an app bundle instead of APKs.')
          ..addOption('target-platform',
              help:
                  'With --build: pass through to flutter, e.g. android-arm64,android-arm.')
          ..addOption('max-side',
              defaultsTo: '2048',
              help: 'With --fix: longest side kept, in pixels.')
          ..addOption('quality',
              defaultsTo: '85', help: 'With --fix: JPEG/GIF re-encode quality.')
          ..addOption('lang',
              defaultsTo: 'both', allowed: ['en', 'ar', 'both']))
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('version', negatable: false);

  ArgResults args;
  try {
    args = parser.parse(argv);
  } on FormatException catch (e) {
    stderr.writeln('perf_doctor: ${e.message}\n');
    _printUsage(parser);
    exit(64);
  }

  if (args['version'] == true) {
    stdout.writeln('perf_doctor $version');
    return;
  }
  if (args['help'] == true || args.command == null) {
    _printUsage(parser);
    return;
  }

  switch (args.command!.name) {
    case 'scan':
      await _scan(args.command!);
    case 'fix':
      await _fix(args.command!);
    case 'budget':
      await _budget(args.command!);
    case 'undo':
      await _undo(args.command!);
    case 'size':
      await _size(args.command!);
    case 'patch':
      await _patch(args.command!);
    case 'pr-comment':
      await _prComment(args.command!);
    case 'session':
      await _session(args.command!);
    case 'devices':
      await _devices(args.command!);
    case 'crashes':
      await _crashes(args.command!);
    case 'isolate':
      await _isolate(args.command!);
    case 'symbols':
      await _symbols(args.command!);
    case 'prove':
      await _prove(args.command!);
    case 'measure':
      await _measure(args.command!);
    case 'config':
      await _config(args.command!);
    case 'compare':
      await _compare(args.command!);
    case 'baseline':
      await _baseline(args.command!);
    case 'report':
      await _aggregate(args.command!);
    case 'doctor':
      await _doctor(args.command!);
    case 'images':
      await _images(args.command!);
    case 'watch':
      await _watch(args.command!);
    case 'trace':
      await _trace(args.command!);
    case 'memory':
      await _memory(args.command!);
    case 'cpu':
      await _cpu(args.command!);
    case 'network':
      await _network(args.command!);
    case 'startup':
      await _startup(args.command!);
    case 'benchmark':
      await _benchmark(args.command!);
    case 'dashboard':
      await _dashboard(args.command!);
    case 'native':
      await _native(args.command!);
  }
}

ArgParser _scanParser() => ArgParser()
  ..addFlag('json', negatable: false, help: 'Machine-readable output.')
  ..addOption('out',
      help: 'Write report.md, report.ar.md and report.json here.')
  ..addOption('lang', defaultsTo: 'both', allowed: ['en', 'ar', 'both'])
  ..addOption('only', help: 'Comma-separated rule codes, e.g. MEM001,PERF003.')
  ..addFlag('include-tests', negatable: false)
  ..addOption('fail-on',
      allowed: ['never', 'high', 'medium', 'low'],
      defaultsTo: 'never',
      help:
          'Exit 1 when an issue at or above this severity is found (CI budget).')
  ..addFlag('sarif',
      negatable: false, help: 'Emit SARIF 2.1.0 instead of the report.')
  ..addFlag('new-only',
      negatable: false,
      help: 'Show only findings that are not in .perf_doctor/baseline.json.')
  ..addFlag('include-suppressed',
      negatable: false,
      help:
          'Ignore perf_doctor:ignore comments and the ignore file for this run.')
  ..addOption('rules',
      help:
          'Custom rules file. Defaults to .perf_doctor/rules.json when it exists.');

ArgParser _fixParser() => ArgParser()
  ..addFlag('apply',
      negatable: false,
      help: 'Write the changes. Without it this is a dry run.')
  ..addFlag('dry-run', negatable: false, defaultsTo: true)
  ..addFlag('verify',
      defaultsTo: true,
      help: 'Roll back if the result does not parse or analyzes worse.')
  ..addFlag('json', negatable: false)
  ..addOption('only')
  ..addOption('out')
  ..addOption('lang', defaultsTo: 'both', allowed: ['en', 'ar', 'both'])
  ..addFlag('include-tests', negatable: false);

/// Explains what a VM service URI looks like, so a pasted placeholder does not
/// turn into a FormatException.
String _uriHint(String what) => 'perf_doctor: $what.\n'
    '  The URI looks like ws://127.0.0.1:52713/AbCdEf123=/ws\n'
    '  Get it from the app you are measuring: flutter run --profile prints it, and '
    'PerfDoctor.start() logs it. The port and token change on every run, so a URI '
    'from an earlier run will not connect.';

String _pathOf(ArgResults r) {
  final rest = r.rest;
  if (rest.isEmpty) return p.normalize(Directory.current.path);
  return p.normalize(p.absolute(rest.first));
}

Set<String>? _only(ArgResults r) {
  final raw = r['only'] as String?;
  if (raw == null || raw.trim().isEmpty) return null;
  return raw
      .split(',')
      .map((s) => s.trim().toUpperCase())
      .where((s) => s.isNotEmpty)
      .toSet();
}

Future<void> _scan(ArgResults r) async {
  final root = _pathOf(r);
  final options = ScanOptions(
    only: _only(r),
    includeTests: r['include-tests'] == true,
    respectSuppressions: r['include-suppressed'] != true,
  );
  final ruleNotes = <Loc>[];
  final custom = readCustomRules(r['rules'] as String?, root);
  ruleNotes.addAll(custom.notes);
  var result = await scanProject(root,
      options: options, extraRules: custom.rules, ruleNotes: ruleNotes);

  // --new-only: everything the baseline does not already know about.
  Baseline? baseline;
  BaselineComparison? comparison;
  if (r['new-only'] == true) {
    baseline = Baseline.read(root);
    if (baseline == null) {
      stderr.writeln('perf_doctor: --new-only needs a baseline. Run '
          '`perf_doctor baseline $root` first.');
      exit(64);
    }
    comparison = compareToBaseline(
      [for (final i in result.issues) issueToFinding(i)],
      baseline,
    );
    final keep = comparison.isNew
        .map((f) => '${f.id}|${f.location!.file}|${f.location!.line}')
        .toSet();
    result = ScanResult(
      root: result.root,
      filesScanned: result.filesScanned,
      issues: result.issues
          .where((i) => keep.contains('${i.rule.code}|${i.file}|${i.line}'))
          .toList(),
      notes: result.notes,
      suppressed: result.suppressed,
    );
  }

  if (r['sarif'] == true) {
    final sarif = sarifReport(scanReport(result));
    final out = r['out'] as String?;
    if (out != null) {
      final dir = Directory(out)..createSync(recursive: true);
      final file = File(p.join(dir.path, 'perf_doctor.sarif'));
      file.writeAsStringSync(encodeJson(sarif));
      stderr.writeln('perf_doctor: wrote ${file.path}');
    } else {
      stdout.writeln(encodeJson(sarif));
    }
    return;
  }

  final json = r['json'] == true;
  final lang = r['lang'] as String;
  final out = r['out'] as String?;

  if (json) {
    stdout.writeln(encodeJson(renderJson(result)));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderMarkdown(result, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderMarkdown(result, arabic: true));
    }
  }

  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'report.md'))
        .writeAsStringSync(renderMarkdown(result, arabic: false));
    File(p.join(dir.path, 'report.ar.md'))
        .writeAsStringSync(renderMarkdown(result, arabic: true));
    File(p.join(dir.path, 'report.json'))
        .writeAsStringSync(encodeJson(renderJson(result)));
    stderr.writeln(
        'perf_doctor: wrote ${dir.path}/report.md, report.ar.md, report.json');
  }

  final failOn = r['fail-on'] as String;
  if (failOn != 'never') {
    final threshold =
        Severity.values[['high', 'medium', 'low'].indexOf(failOn)];
    final hits = result.issues
        .where((i) => i.rule.severity.index <= threshold.index)
        .length;
    if (hits > 0) {
      stderr.writeln(
          'perf_doctor: $hits issue(s) at or above "$failOn" - failing the budget.');
      exit(1);
    }
  }
}

Future<void> _fix(ArgResults r) async {
  final root = _pathOf(r);
  final apply = r['apply'] == true;
  final options = ScanOptions(
    only: _only(r),
    includeTests: r['include-tests'] == true,
  );
  final scan = await scanProject(root, options: options);
  final fixer = Fixer(root);
  final result = await fixer.apply(
    scan,
    dryRun: !apply,
    verify: r['verify'] == true,
  );

  if (r['json'] == true) {
    stdout.writeln(encodeJson(renderJson(scan, fixResult: result)));
  } else {
    final lang = r['lang'] as String? ?? 'both';
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderMarkdown(scan, arabic: false, fixResult: result));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderMarkdown(scan, arabic: true, fixResult: result));
    }
  }

  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'fix.md')).writeAsStringSync(
        renderMarkdown(scan, arabic: false, fixResult: result));
    File(p.join(dir.path, 'fix.ar.md')).writeAsStringSync(
        renderMarkdown(scan, arabic: true, fixResult: result));
    File(p.join(dir.path, 'fix.json'))
        .writeAsStringSync(encodeJson(renderJson(scan, fixResult: result)));
  }

  if (!apply) {
    stderr.writeln(
        'perf_doctor: dry run - nothing was written. Re-run with --apply to write these changes.');
  } else if (result.rolledBack) {
    stderr.writeln(
        'perf_doctor: rolled back - the fixes would have broken the code.');
    exit(2);
  } else {
    stderr.writeln(
        'perf_doctor: applied ${result.changes.length} file change(s).');
    stderr.writeln('perf_doctor: to undo, run: perf_doctor undo $root');
  }
}

Future<void> _config(ArgResults r) async {
  final root = _pathOf(r);
  final allowlistFile = File(p.join(root, '.perf_doctor', 'allow-delete'));
  final allowlist = allowlistFile.existsSync()
      ? allowlistFile
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && !l.startsWith('#'))
          .toSet()
      : const <String>{};
  final result = analyzeConfig(root,
      options:
          ConfigOptions(allowDelete: r['force'] == true, allowlist: allowlist));
  final apply = r['apply'] == true;

  if (r['json'] == true) {
    stdout.writeln(encodeJson({
      'root': root,
      'dryRun': !apply,
      'issues': [
        for (final i in result.issues)
          {
            'rule': i.rule.code,
            'file': i.file,
            'line': i.line,
            'title': Loc(i.rule.titleEn, i.rule.titleAr).toJson(),
            'detail': i.detailEn == null
                ? null
                : Loc(i.detailEn!, i.detailAr ?? i.detailEn!).toJson(),
          }
      ],
      'changes': [
        for (final c in result.changes)
          {
            'file': c.path,
            'rules': c.rules,
            'summary': c.summariesEn,
            'diff': c.diff
          }
      ],
      'notes': Loc.listToJson(result.notes),
    }));
  } else {
    final lang = r['lang'] as String? ?? 'both';
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderConfigReport(root, result, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderConfigReport(root, result, arabic: true));
    }
  }

  if (r['images'] == true) {
    final maxSide = int.tryParse(r['max-side'] as String) ?? 2048;
    final preview = downscaleImages(root, maxSide: maxSide, dryRun: true);
    if (preview.resizes.isEmpty) {
      stdout.writeln('No image under assets/ or images/ would get smaller '
          '(longest side above ${maxSide}px, or over 400 KB and re-encodable).');
    } else {
      stdout.writeln('Images that would shrink:');
      for (final resize in preview.resizes) {
        stdout.writeln('- ${resize.summaryEn}');
      }
      if (apply) {
        final done = downscaleImages(root, maxSide: maxSide, dryRun: false);
        stderr.writeln('perf_doctor: resized ${done.resizes.length} image(s), '
            'saved ${humanBytes(done.savedBytes)}; originals in ${done.backupDir}');
        stderr.writeln('perf_doctor: to undo, run: perf_doctor undo $root');
      } else {
        stderr.writeln(
            'perf_doctor: dry run - images untouched. Add --apply to rewrite them.');
      }
    }
  }

  if (apply && result.changes.isNotEmpty) {
    final backup = applyConfigChanges(root, result.changes);
    stderr.writeln(
        'perf_doctor: applied ${result.changes.length} configuration change(s); '
        'backup at $backup (undo with "perf_doctor undo $root").');
  } else if (!apply) {
    stderr.writeln(
        'perf_doctor: dry run - nothing was written. Re-run with --apply to write these changes.');
  }
}

Future<void> _baseline(ArgResults r) async {
  final root = _pathOf(r);
  final scan = await scanProject(root);
  final baseline = captureBaseline(scan);
  final path = p.join(root, '.perf_doctor', 'baseline.json');
  Directory(p.dirname(path)).createSync(recursive: true);
  final body = encodeJson(baseline.toJson());
  File(path).writeAsStringSync(body);
  if (r['json'] == true) {
    stdout.writeln(body);
  } else {
    stderr.writeln('perf_doctor: baseline written to $path '
        '(${scan.issues.length} issue(s) over ${scan.filesScanned} file(s)).');
  }
}

Future<void> _compare(ArgResults r) async {
  final beforePath = r['before'] as String?;
  final afterPath = r['after'] as String?;

  // Two modes: two files, or a stored baseline against a fresh scan.
  Map<String, dynamic> a;
  Map<String, dynamic> b;
  if (beforePath != null && afterPath != null) {
    a = jsonDecode(File(beforePath).readAsStringSync()) as Map<String, dynamic>;
    b = jsonDecode(File(afterPath).readAsStringSync()) as Map<String, dynamic>;
  } else {
    final root = _pathOf(r);
    final baselinePath = r['baseline'] as String? ??
        p.join(root, '.perf_doctor', 'baseline.json');
    final baseline = readBaseline(baselinePath);
    if (baseline == null) {
      stderr.writeln('perf_doctor: no baseline at $baselinePath - '
          'run "perf_doctor baseline" first.');
      exit(64);
    }
    a = baseline;
    b = renderJson(await scanProject(root));
  }

  // Comparability: a baseline taken on another Flutter version, another ruleset
  // or another build mode is not the same measurement.
  final compareRoot = beforePath != null && afterPath != null
      ? Directory.current.path
      : (r['baseline'] != null
          ? p.dirname(p.dirname(p.absolute(r['baseline'] as String)))
          : _pathOf(r));
  final storedBaseline = Baseline.read(compareRoot);
  final comparability = storedBaseline == null
      ? null
      : compareToBaseline(
          [
            for (final f in ((b['findings'] as List?) ?? const []))
              _findingFromJson(f as Map)
          ],
          storedBaseline,
        );

  final delta = compareReports(a, b);
  final broke = regressions(delta);
  final lang = r['lang'] as String? ?? 'both';

  // Repeated runs on both sides: the spread decides, not the difference.
  final metric = r['metric'] as String? ?? 'p95Ms';
  final noiseAssessments = <NoiseAssessment>[];
  if (beforePath != null && afterPath != null) {
    final aJson = a.cast<String, Object?>();
    final bJson = b.cast<String, Object?>();
    for (final scenario in {...scenariosOf(aJson), ...scenariosOf(bJson)}) {
      final beforeRuns = runsOf(aJson, metric, scenario: scenario);
      final afterRuns = runsOf(bJson, metric, scenario: scenario);
      if (beforeRuns.isEmpty && afterRuns.isEmpty) continue;
      noiseAssessments
          .add(assessRuns('$scenario $metric', beforeRuns, afterRuns));
    }
  }

  // With a budget in the project, a threshold decides, not any difference.
  final budget = Budget.read(compareRoot);
  List<BudgetCheck>? budgetChecks;
  if (r['fail-on-regression'] == true && budget != null && !budget.isEmpty) {
    budgetChecks = checkBudget(
      budget,
      measure: b.containsKey('frames') ? b.cast<String, Object?>() : null,
      size: b.containsKey('totalBytes') ? b.cast<String, Object?>() : null,
      sizeBefore:
          a.containsKey('totalBytes') ? a.cast<String, Object?>() : null,
    );
  }
  if (r['json'] == true) {
    stdout.writeln(encodeJson({
      ...delta,
      'regressions': broke,
      if (noiseAssessments.isNotEmpty)
        'noise': [for (final n in noiseAssessments) n.toJson()],
    }));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderCompare(delta, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderCompare(delta, arabic: true));
    }
    if (comparability != null && !comparability.comparable) {
      stdout.writeln('Not like-for-like:');
      for (final reason in comparability.reasons) {
        stdout.writeln('- ${lang == 'ar' ? reason.ar : reason.en}');
      }
      stdout.writeln();
    }
    if (noiseAssessments.isNotEmpty) {
      stdout.writeln('Repeated runs, and what the spread allows:');
      stdout.writeln();
      stdout.writeln(lang == 'ar'
          ? '| المقياس | قبل (الوسيط) | بعد (الوسيط) | الضوضاء | الحكم |'
          : '| Metric | Before (median) | After (median) | Noise floor | Verdict |');
      stdout.writeln('|---|---|---|---|---|');
      for (final n in noiseAssessments) {
        final bm =
            n.beforeMedian == null ? '?' : n.beforeMedian!.toStringAsFixed(2);
        final am =
            n.afterMedian == null ? '?' : n.afterMedian!.toStringAsFixed(2);
        final noise = n.noise == null ? 'unknown' : n.noise!.toStringAsFixed(2);
        stdout.writeln('| ${n.metric} | $bm | $am | $noise | ${n.label} |');
      }
      stdout.writeln();
      for (final n in noiseAssessments) {
        if (n.reason != null) stdout.writeln('- ${n.metric}: ${n.reason}');
      }
      stdout.writeln();
    }
    if (budgetChecks != null) {
      stdout.writeln('Budget decides this comparison:');
      stdout.writeln(_budgetTable(budgetChecks, arabic: lang == 'ar'));
    } else if (broke.isEmpty) {
      stdout.writeln('No rule got worse since the baseline.');
    } else {
      stdout.writeln('Regressions:');
      for (final row in broke) {
        stdout.writeln('- ${row['rule']}: ${row['before']} -> ${row['after']}');
      }
    }
  }
  if (budgetChecks != null) {
    if (budgetChecks.any((c) => !c.ok)) {
      stderr.writeln(
          'perf_doctor: a budget threshold was crossed or a metric is unmeasured - failing.');
      exit(1);
    }
    return;
  }
  if (r['fail-on-regression'] == true && broke.isNotEmpty) {
    stderr.writeln(
        'perf_doctor: ${broke.length} rule(s) regressed against the baseline - '
        'failing the performance budget.');
    exit(1);
  }
  final noiseRegressions = noiseAssessments
      .where((n) => n.verdict == NoiseVerdict.regression)
      .toList();
  if (r['fail-on-regression'] == true && noiseRegressions.isNotEmpty) {
    stderr.writeln(
        'perf_doctor: ${noiseRegressions.length} measured metric(s) regressed past '
        'the noise floor - failing. A metric inside the floor never fails this check.');
    exit(1);
  }
}

Future<void> _measure(ArgResults r) async {
  var uri = (r['uri'] as String?) ?? (r.rest.isEmpty ? null : r.rest.first);
  if (uri == null) {
    stderr.writeln(_uriHint('measure needs --uri'));
    exit(64);
  }
  uri = uri.trim();
  final parsed = Uri.tryParse(uri);
  if (parsed == null || parsed.host.isEmpty) {
    stderr.writeln(_uriHint('"$uri" is not a VM service URI'));
    exit(64);
  }
  if (parsed.scheme == 'http' || parsed.scheme == 'https') {
    uri = parsed
        .replace(scheme: parsed.scheme == 'https' ? 'wss' : 'ws')
        .toString();
  } else if (parsed.scheme != 'ws' && parsed.scheme != 'wss') {
    stderr.writeln(_uriHint('"$uri" is not a VM service URI'));
    exit(64);
  }
  final seconds = int.tryParse(r['seconds'] as String) ?? 10;
  try {
    final report = await measureVm(
      uri: uri,
      seconds: seconds,
      isolateHint: r['isolate'] as String?,
      deviceMemoryMb: int.tryParse(r['device-memory-mb'] as String) ?? 2048,
      deep: r['deep'] == true,
    );
    if (r['json'] == true) {
      stdout.writeln(encodeJson(measureJson(report)));
    } else {
      final lang = r['lang'] as String;
      if (lang == 'en' || lang == 'both') {
        stdout.writeln(renderMeasureReport(report, arabic: false));
      }
      if (lang == 'ar' || lang == 'both') {
        stdout.writeln(renderMeasureReport(report, arabic: true));
      }
    }
    final out = r['out'] as String?;
    if (out != null) {
      final dir = Directory(out)..createSync(recursive: true);
      File(p.join(dir.path, 'measure.json'))
          .writeAsStringSync(encodeJson(measureJson(report)));
      File(p.join(dir.path, 'measure.md'))
          .writeAsStringSync(renderMeasureReport(report, arabic: false));
      File(p.join(dir.path, 'measure.ar.md'))
          .writeAsStringSync(renderMeasureReport(report, arabic: true));
    }
  } catch (e) {
    stderr.writeln('perf_doctor: could not measure: $e');
    exit(5);
  }
}

Future<void> _size(ArgResults r) async {
  if (r['fix'] == true) return _sizeFix(r);
  final compare = r['compare'] as String?;
  if (compare != null) return _sizeCompare(r, compare);
  final artifact =
      r['artifact'] as String? ?? (r.rest.isEmpty ? null : r.rest.first);
  if (artifact == null) {
    stderr.writeln(
        'perf_doctor: size needs --artifact path/to/app.apk (or .aab)');
    exit(64);
  }
  final report = analyzeArtifact(p.absolute(artifact));
  if (r['json'] == true) {
    stdout.writeln(encodeJson(sizeJson(report)));
  } else {
    final lang = r['lang'] as String;
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderSizeReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderSizeReport(report, arabic: true));
    }
  }
  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'size.json'))
        .writeAsStringSync(encodeJson(sizeJson(report)));
    File(p.join(dir.path, 'size.md'))
        .writeAsStringSync(renderSizeReport(report, arabic: false));
    File(p.join(dir.path, 'size.ar.md'))
        .writeAsStringSync(renderSizeReport(report, arabic: true));
    stderr.writeln(
        'perf_doctor: wrote size.json, size.md and size.ar.md in ${dir.path}');
  }
}

Future<void> _sizeFix(ArgResults r) async {
  final root = _pathOf(r);
  final lang = r['lang'] as String? ?? 'both';
  final ar = lang == 'ar';
  final write = r['write'] == true;

  if (!looksLikeFlutterProject(root)) {
    stderr.writeln(
        'perf_doctor: $root is not a Flutter project (no pubspec.yaml with a '
        'flutter dependency). size --fix works on the project, not on the APK.');
    exit(64);
  }

  // 1. Images. The new bytes are produced in memory, so the saving is measured.
  final imageFix = downscaleImages(
    root,
    maxSide: int.tryParse(r['max-side'] as String? ?? '2048') ?? 2048,
    jpegQuality: int.tryParse(r['quality'] as String? ?? '85') ?? 85,
    dryRun: !write,
  );
  final resizes = imageFix.resizes;
  final imageSaving = imageFix.savedBytes;

  if (lang == 'en' || lang == 'both') {
    stdout.writeln(write
        ? '# Image fixes written'
        : '# Image fixes (dry run, nothing written)');
    stdout.writeln();
    if (resizes.isEmpty) {
      stdout.writeln(
          'No image in assets/ or images/ would get smaller. Nothing to do.');
    } else {
      stdout.writeln('| File | Before | After | Saved | Size |');
      stdout.writeln('|---|---|---|---|---|');
      for (final x in resizes) {
        final frames = x.frames > 1 ? ' (${x.frames} frames)' : '';
        stdout.writeln(
            '| `${x.path}` | ${humanBytes(x.beforeBytes)} | ${humanBytes(x.afterBytes)} | '
            '${humanBytes(x.savedBytes)} (${x.savedPercent.toStringAsFixed(0)}%) | '
            '${x.fromWidth}x${x.fromHeight} -> ${x.toWidth}x${x.toHeight}$frames |');
      }
      stdout.writeln();
      stdout.writeln('Measured by re-encoding each file in memory: '
          '**${humanBytes(imageSaving)}** smaller across ${resizes.length} file(s).');
      if (!write) {
        stdout.writeln();
        stdout.writeln(
            'Nothing was written. Add --write to apply these, or leave it and '
            'use the numbers as they are.');
      }
    }
    stdout.writeln();
  }
  if (lang == 'ar' || lang == 'both') {
    stdout.writeln(ar ? '# إصلاح الصور' : '');
    if (ar) {
      if (resizes.isEmpty) {
        stdout
            .writeln('مفيش صورة في assets/ أو images/ هتصغر. مفيش حاجة تتعمل.');
      } else {
        stdout.writeln('المكسب المقاس: **${humanBytes(imageSaving)}** في '
            '${resizes.length} ملف، وده محسوب بإعادة الترميز في الذاكرة.');
        if (!write) {
          stdout.writeln('مفيش أي حاجة اتكتبت. ضيف --write لو عايز تطبّقها.');
        }
      }
      stdout.writeln();
    }
  }

  if (write && resizes.isNotEmpty) {
    stderr.writeln('perf_doctor: wrote ${resizes.length} image(s), '
        '${humanBytes(imageSaving)} smaller. Backup: ${imageFix.backupDir}');
    stderr.writeln('perf_doctor: to undo, run: perf_doctor undo $root');
  }

  // 2. Build, when asked, and measure what came out. No number here is a guess.
  if (r['build'] == true) {
    final beforePath = r['artifact'] as String?;
    final platforms = (r['target-platform'] as String? ?? '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    stdout.writeln(lang == 'ar' ? '## بناء وقياس' : '## Build and measure');
    stdout.writeln();
    final buildCmd = r['bundle'] == true
        ? 'flutter build appbundle --release'
        : 'flutter build apk --release --split-per-abi';
    final tpArg =
        platforms.isEmpty ? '' : ' --target-platform=${platforms.join(',')}';
    stdout.writeln('Running `$buildCmd$tpArg` in `$root`...');
    stdout.writeln();
    final outcome = await runFlutterBuild(root,
        bundle: r['bundle'] == true, targetPlatforms: platforms);
    if (!outcome.ok) {
      stderr.writeln(
          'perf_doctor: the build did not produce artifacts - ${outcome.reason}');
      if (outcome.outputTail.isNotEmpty) {
        stderr.writeln('--- last lines of the build ---');
        stderr.writeln(outcome.outputTail);
        stderr.writeln('--- end ---');
      }
      stderr.writeln(
          'perf_doctor: no saving is reported, because nothing was measured.');
      exit(6);
    }

    SizeReport? before;
    if (beforePath != null) {
      final f = File(p.absolute(beforePath));
      if (f.existsSync()) before = analyzeArtifact(f.path);
    }

    final after = <SizeReport>[];
    for (final a in outcome.artifacts) {
      after.add(analyzeArtifact(a));
    }
    after.sort((a, b) => a.totalBytes.compareTo(b.totalBytes));

    stdout.writeln('| Artifact | On disk | Content |');
    stdout.writeln('|---|---|---|');
    if (before != null) {
      stdout.writeln(
          '| `${p.basename(before.path)}` (before) | ${humanBytes(before.totalBytes)} | '
          '${humanBytes(before.contentBytes)} |');
    }
    for (final a in after) {
      stdout
          .writeln('| `${p.basename(a.path)}` | ${humanBytes(a.totalBytes)} | '
              '${humanBytes(a.contentBytes)} |');
    }
    stdout.writeln();
    if (before != null && after.isNotEmpty) {
      final smallest = after.first;
      final delta = before.totalBytes - smallest.totalBytes;
      stdout.writeln(
          'A device downloads one ABI, so compare the single-ABI APK with the old '
          'one: ${humanBytes(before.totalBytes)} -> ${humanBytes(smallest.totalBytes)} '
          '(${delta >= 0 ? 'smaller by' : 'bigger by'} ${humanBytes(delta.abs())}), measured '
          'on the files just built.');
      stdout.writeln();
      if (smallest.causes.isNotEmpty) {
        stdout.writeln(
            'Biggest remaining cause in `${p.basename(smallest.path)}`: '
            '${smallest.causes.first.titleEn} '
            '(${humanBytes(smallest.causes.first.atStakeBytes)} at stake).');
        stdout.writeln();
      }
    } else if (after.isNotEmpty) {
      stdout.writeln(
          'Pass --artifact path/to/the-old.apk to get the before/after delta.');
      stdout.writeln();
    }
    final out = r['out'] as String?;
    if (out != null) {
      final dir = Directory(out)..createSync(recursive: true);
      for (final a in after) {
        File(p.join(
                dir.path, 'size-${p.basenameWithoutExtension(a.path)}.json'))
            .writeAsStringSync(encodeJson(sizeJson(a)));
      }
      stderr.writeln(
          'perf_doctor: wrote ${after.length} size json file(s) in ${dir.path}');
    }
  }
}

Future<void> _budget(ArgResults r) async {
  final action = r.rest.isEmpty ? 'show' : r.rest.first;
  // The project path is the last argument: `budget set <metric> <value> [path]`,
  // `budget show [path]`, `budget check [path]`.
  final pathArg = switch (action) {
    'set' => r.rest.length >= 4 ? r.rest[3] : null,
    _ => r.rest.length >= 2 ? r.rest[1] : null,
  };
  final root = pathArg == null
      ? p.normalize(Directory.current.path)
      : p.normalize(p.absolute(pathArg));
  final lang = r['lang'] as String? ?? 'both';

  if (action == 'set') {
    if (r.rest.length < 3) {
      stderr.writeln(
          'perf_doctor: usage: perf_doctor budget set <metric> <value>\n'
          '  metrics: ${Budget.metricNames.join(', ')}');
      exit(64);
    }
    final metric = r.rest[1];
    final value = num.tryParse(r.rest[2]);
    if (!Budget.metricNames.contains(metric) || value == null) {
      stderr.writeln(
          'perf_doctor: "${r.rest[1]} ${r.rest[2]}" is not a metric and a number.\n'
          '  metrics: ${Budget.metricNames.join(', ')}');
      exit(64);
    }
    final current = Budget.read(root) ?? const Budget();
    final path = current.withMetric(metric, value).write(root);
    stderr.writeln('perf_doctor: budget set $metric = $value in $path');
    return;
  }

  var budget = Budget.read(root);
  final deviceName = r['device'] as String?;
  if (deviceName != null) {
    final profile = DeviceProfile.byName(deviceName);
    if (profile == null) {
      stderr.writeln('perf_doctor: unknown device tier "$deviceName". '
          'Use flagship, mid or low.');
      exit(64);
    }
    // The tier fills only what the budget file does not set: an explicit number
    // a team wrote down always wins over a profile.
    budget = Budget(
      p95FrameMs: budget?.p95FrameMs ?? profile.frameBudgetMs,
      jankyFramePercent:
          budget?.jankyFramePercent ?? profile.jankyBudgetPercent,
      memoryGrowthMbPerVisit: budget?.memoryGrowthMbPerVisit,
      installSizeIncreaseBytes: budget?.installSizeIncreaseBytes,
      startupMs: budget?.startupMs ?? profile.startupBudgetMs,
    );
    stderr.writeln('perf_doctor: using the ${profile.name} tier - '
        '${profile.label.en}');
  }
  if (budget == null || budget.isEmpty) {
    stderr.writeln(
        'perf_doctor: no budget at ${p.join(root, '.perf_doctor', 'budget')}.\n'
        '  Set one with: perf_doctor budget set p95FrameMs 16.7');
    exit(64);
  }

  if (action == 'show') {
    if (r['json'] == true) {
      stdout.writeln(encodeJson(budget.toJson()));
      return;
    }
    stdout.writeln('# ${lang == 'ar' ? 'حدود الأداء' : 'Performance budget'}');
    stdout.writeln();
    for (final e in budget.toJson().entries) {
      stdout.writeln('- ${e.key}: ${e.value}');
    }
    return;
  }

  if (action != 'check') {
    stderr.writeln('perf_doctor: budget takes set, show or check.');
    exit(64);
  }

  Map<String, Object?>? readJson(String? path) {
    if (path == null) return null;
    final f = File(p.absolute(path));
    if (!f.existsSync()) {
      stderr.writeln('perf_doctor: $path does not exist.');
      exit(64);
    }
    return (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>();
  }

  final checks = checkBudget(
    budget,
    measure: readJson(r['measure'] as String?),
    size: readJson(r['size'] as String?),
    sizeBefore: readJson(r['size-before'] as String?),
    baseline: Baseline.read(root) == null ? null : null,
    startup: readJson(r['startup'] as String?),
  );

  if (r['json'] == true) {
    stdout.writeln(encodeJson({
      'budget': budget.toJson(),
      'checks': [
        for (final c in checks)
          {
            'metric': c.metric,
            'limit': c.limit,
            'actual': c.actual,
            'unit': c.unit,
            'measured': c.measured,
            'ok': c.ok,
          }
      ],
      'ok': checks.every((c) => c.ok),
      'unknown': checks.where((c) => !c.measured).length,
    }));
  } else {
    final report = Report(
      command: 'budget',
      titleEn: 'Budget check',
      titleAr: 'فحص الحدود',
      root: root,
      summary: [
        Loc('Metrics checked: ${checks.length}',
            'المقاييس المفحوصة: ${checks.length}'),
        Loc('Passing: ${checks.where((c) => c.ok).length}',
            'اللي جوه الحد: ${checks.where((c) => c.ok).length}'),
        if (checks.any((c) => !c.measured))
          Loc(
              'Not measured: ${checks.where((c) => !c.measured).length} '
                  '- a metric with no measurement is unknown, not passing.',
              'مش مقاس: ${checks.where((c) => !c.measured).length} '
                  '- المقياس اللي مش مقاس مجهول، مش ناجح.'),
      ],
      sections: [
        ReportSection(
          titleEn: 'Against the thresholds',
          titleAr: 'مقابل الحدود',
          bodyEn: _budgetTable(checks, arabic: false),
          bodyAr: _budgetTable(checks, arabic: true),
        ),
      ],
      showFindingTable: false,
    );
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: true));
    }
  }

  if (checks.any((c) => !c.ok)) {
    stderr.writeln(
        'perf_doctor: a threshold was crossed or a metric is unmeasured - failing.');
    exit(1);
  }
}

/// Rebuilds a finding from report JSON, for comparability checks. Only the
/// fields a comparison needs are read back.
Finding _findingFromJson(Map raw) {
  final m = raw.cast<String, Object?>();
  final loc = (m['location'] as Map?)?.cast<String, Object?>();
  final rec = (m['recommendation'] as Map?)?.cast<String, Object?>();
  return Finding(
    id: m['id'] as String? ?? '?',
    type: m['type'] as String? ?? '?',
    severity: m['severity'] as String? ?? 'info',
    confidence: Confidence.values.firstWhere(
      (c) => c.name == m['confidence'],
      orElse: () => Confidence.likely,
    ),
    recommendation:
        Loc(rec?['en'] as String? ?? '', rec?['ar'] as String? ?? ''),
    location: loc == null
        ? null
        : Location(
            file: loc['file'] as String? ?? '',
            line: (loc['line'] as num?)?.toInt() ?? 0,
          ),
  );
}

String _budgetTable(List<BudgetCheck> checks, {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic
      ? '| المقياس | المقاس | الحد | الحالة |'
      : '| Metric | Measured | Limit | State |');
  b.writeln('|---|---|---|---|');
  for (final c in checks) {
    final actual = c.actual == null
        ? (arabic ? 'مش مقاس' : 'not measured')
        : c.actual!.toStringAsFixed(c.unit == 'bytes' ? 0 : 1);
    final state = !c.measured
        ? (arabic ? 'مجهول' : 'unknown')
        : (c.ok
            ? (arabic ? 'جوه الحد' : 'within')
            : (arabic ? 'تجاوز' : 'over'));
    final actualCell = c.actual == null ? actual : '$actual ${c.unit}';
    b.writeln('| ${c.metric} | $actualCell | '
        '${c.limit.toStringAsFixed(c.unit == 'bytes' ? 0 : 1)} ${c.unit} | $state |');
  }
  return b.toString();
}

/// Shared output for the new commands: the same renderer, the same --out layout,
/// the same JSON. No command formats its own output.
void _emitReport(
  Report report,
  ArgResults r, {
  String fileStem = 'report',
  bool html = false,
}) {
  final json = r['json'] == true;
  final lang = r['lang'] as String? ?? 'both';
  if (json) {
    stdout.writeln(encodeJson(reportJson(report)));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: true));
    }
  }
  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, '$fileStem.md'))
        .writeAsStringSync(renderReport(report, arabic: false));
    File(p.join(dir.path, '$fileStem.ar.md'))
        .writeAsStringSync(renderReport(report, arabic: true));
    File(p.join(dir.path, '$fileStem.json'))
        .writeAsStringSync(encodeJson(reportJson(report)));
    if (html) {
      File(p.join(dir.path, '$fileStem.html'))
          .writeAsStringSync(renderHtml(report));
    }
    stderr.writeln(
        'perf_doctor: wrote $fileStem.md, $fileStem.ar.md and $fileStem.json in ${dir.path}');
  }
}

String _requireUri(ArgResults r) {
  final uri = r['uri'] as String?;
  if (uri == null || uri.trim().isEmpty) {
    stderr.writeln(_uriHint('this command needs --uri'));
    exit(64);
  }
  return uri.trim();
}

Future<void> _aggregate(ArgResults r) async {
  final root = _pathOf(r);
  final inputs = <String, Map<String, Object?>>{};
  for (final key in [
    'scan',
    'measure',
    'size',
    'startup',
    'benchmark',
    'compare'
  ]) {
    final path = r[key] as String?;
    if (path == null) continue;
    final file = File(p.absolute(path));
    if (!file.existsSync()) {
      stderr.writeln('perf_doctor: $path does not exist.');
      exit(64);
    }
    inputs[key] =
        (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
  }
  final report = await aggregateReport(root: root, inputs: inputs);
  _emitReport(report, r, fileStem: 'report', html: true);
  final htmlPath = r['html'] as String?;
  if (htmlPath != null) {
    final file = File(p.absolute(htmlPath));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(renderHtml(report));
    stderr.writeln('perf_doctor: wrote ${file.path}');
  }
}

Future<void> _doctor(ArgResults r) async {
  final report = await doctorReport(uri: r['uri'] as String?);
  _emitReport(report, r, fileStem: 'doctor');
  if (report.facts['missing'] != 0) exit(1);
}

Future<void> _images(ArgResults r) async {
  final root = _pathOf(r);
  final report = imagesReport(
    root,
    maxSide: int.tryParse(r['max-side'] as String? ?? '2048') ?? 2048,
    jpegQuality: int.tryParse(r['quality'] as String? ?? '85') ?? 85,
  );
  _emitReport(report, r, fileStem: 'images');
}

Future<void> _watch(ArgResults r) async {
  final uri = _requireUri(r);
  final deep = r['deep'] == true;
  final report = await watchReport(
    uri,
    seconds: int.tryParse(r['seconds'] as String? ?? '30') ?? 30,
    intervalSeconds:
        deep ? 1 : (int.tryParse(r['interval'] as String? ?? '2') ?? 2),
    refreshHz: int.tryParse(r['refresh'] as String? ?? '60') ?? 60,
    memoryGrowthWarnMb:
        double.tryParse(r['memory-warn-mb'] as String? ?? '20') ?? 20,
    onTick: (line) => stderr.writeln('perf_doctor: $line'),
  );
  _emitReport(report, r, fileStem: 'watch');
  if (report.findings.isNotEmpty) exit(1);
}

Future<void> _trace(ArgResults r) async {
  final uri = _requireUri(r);
  final report = await traceReport(
    uri,
    seconds: int.tryParse(r['seconds'] as String? ?? '10') ?? 10,
    refreshHz: int.tryParse(r['refresh'] as String? ?? '60') ?? 60,
  );
  _emitReport(report, r, fileStem: 'trace');
}

Future<void> _memory(ArgResults r) async {
  final uri = _requireUri(r);
  final report = await memoryReport(
    uri,
    seconds: int.tryParse(r['seconds'] as String? ?? '15') ?? 15,
    deviceMemoryMb:
        int.tryParse(r['device-memory-mb'] as String? ?? '2048') ?? 2048,
  );
  _emitReport(report, r, fileStem: 'memory');
}

Future<void> _cpu(ArgResults r) async {
  final uri = _requireUri(r);
  final deep = r['deep'] == true;
  final report = await cpuReport(
    uri,
    seconds: deep
        ? (int.tryParse(r['seconds'] as String? ?? '5') ?? 5) * 3
        : (int.tryParse(r['seconds'] as String? ?? '5') ?? 5),
    deep: deep,
  );
  _emitReport(report, r, fileStem: 'cpu');
}

Future<void> _network(ArgResults r) async {
  final notes = <Loc>[];
  Map<String, Object?>? requests;
  final path = r['requests'] as String?;
  if (path != null) {
    final file = File(p.absolute(path));
    if (!file.existsSync()) {
      stderr.writeln('perf_doctor: $path does not exist.');
      exit(64);
    }
    requests =
        (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
  } else if (r['uri'] != null) {
    final session = await VmSession.connect(r['uri'] as String);
    try {
      final snapshot = await session.appSnapshot();
      requests = (snapshot?['network'] as Map?)?.cast<String, Object?>();
    } finally {
      await session.close();
    }
  }
  final measurePath = r['measure'] as String?;
  Map<String, Object?>? measure;
  if (measurePath != null && File(p.absolute(measurePath)).existsSync()) {
    measure =
        (jsonDecode(File(p.absolute(measurePath)).readAsStringSync()) as Map)
            .cast<String, Object?>();
  }
  if (r['privacy'] == true && requests != null) {
    const privacy = PrivacyMode();
    requests = privacy.redactFile(requests);
    notes.add(privacy.note);
  }
  final report =
      await networkReport(requests: requests, notes: notes, measure: measure);
  _emitReport(report, r, fileStem: 'network');
}

Future<void> _startup(ArgResults r) async {
  final previousPath = r['previous'] as String?;
  int? previousMs;
  if (previousPath != null && File(p.absolute(previousPath)).existsSync()) {
    final data =
        (jsonDecode(File(p.absolute(previousPath)).readAsStringSync()) as Map)
            .cast<String, Object?>();
    previousMs = (data['timeToFirstFrameMs'] as num?)?.toInt();
  }
  final report = await startupReport(
    uri: r['uri'] as String?,
    logPath: r['log'] as String?,
    projectRoot: _pathOf(r),
    previousMs: previousMs,
  );
  _emitReport(report, r, fileStem: 'startup');
}

Future<void> _benchmark(ArgResults r) async {
  final uri = _requireUri(r);
  final notes = <Loc>[];
  final scenarios = readScenarios(r['scenarios'] as String?, notes);
  if (scenarios.isEmpty) {
    stderr.writeln('perf_doctor: no scenarios to run.');
    exit(64);
  }
  final report = await benchmarkReport(
    uri,
    scenarios: scenarios,
    repeats: int.tryParse(r['repeats'] as String? ?? '3') ?? 3,
    refreshHz: int.tryParse(r['refresh'] as String? ?? '60') ?? 60,
  );
  _emitReport(report, r, fileStem: 'benchmark');
}

Future<void> _dashboard(ArgResults r) async {
  final root = _pathOf(r);
  final base = dashboardReport(root);
  final history = readHistory(root);
  // History is part of the dashboard rather than a command of its own: a trend
  // without the reports it came from is a graph with no evidence behind it.
  final report = Report(
    command: 'dashboard',
    titleEn: base.titleEn,
    titleAr: base.titleAr,
    root: root,
    summary: [
      ...base.summary,
      Loc('Builds in the history: ${history.builds.length}',
          'البناآت في السجل: ${history.builds.length}'),
    ],
    findings: [...base.findings, ...historyFindings(history)],
    sections: [...base.sections, historySection(history, arabic: false)],
    notes: base.notes,
    facts: {
      ...base.facts,
      'history': {
        'builds': history.builds.length,
        'series': [for (final s in history.series) s.toJson()],
        'persistentRules': {
          for (final e in history.persistentRules) e.key: e.value.builds
        },
      },
    },
  );
  _emitReport(report, r, fileStem: 'dashboard', html: true);
}

Future<void> _native(ArgResults r) async {
  final file = r['file'] as String?;
  if (file == null) {
    stderr.writeln(
        'perf_doctor: native needs --file with a dumpsys gfxinfo framestats '
        'capture or a trace CSV.');
    exit(64);
  }
  final refresh = int.tryParse(r['refresh'] as String? ?? '60') ?? 60;
  final absolute = p.absolute(file);
  final kind = describeCaptureKind(absolute);
  final Report report;
  if (kind == 'perfetto' || kind == 'perfetto-json') {
    report = perfettoReport(readPerfetto(absolute), refreshHz: refresh);
  } else {
    report = nativeReport(path: absolute, refreshHz: refresh);
  }
  _emitReport(report, r, fileStem: 'native');
}

Future<void> _undo(ArgResults r) async {
  final root = _pathOf(r);
  final result = undoLast(root);
  if (r['json'] == true) {
    stdout.writeln(encodeJson({
      'root': root,
      'restoredFrom': result.restoredFrom,
      'restored': result.restored,
      'conflicts': result.conflicts,
    }));
    if (!result.restored) exit(result.conflicts.isEmpty ? 3 : 7);
    return;
  }
  if (result.missingBackup) {
    stderr.writeln('perf_doctor: no backup to undo in $root');
    exit(3);
  }
  if (result.conflicts.isNotEmpty) {
    stderr.writeln(
        'perf_doctor: undo refused - these files changed after the fix was '
        'written, so restoring them would throw that work away:');
    for (final c in result.conflicts) {
      stderr.writeln('  - $c');
    }
    stderr.writeln(
        'Nothing was touched. Commit or stash those files, or undo the backup '
        'by hand from ${result.restoredFrom}/files.');
    exit(7);
  }
  stderr.writeln('perf_doctor: restored the files from ${result.restoredFrom}');
}

Future<void> _sizeCompare(ArgResults r, String spec) async {
  final parts = spec.split(':');
  if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
    stderr.writeln(
        'perf_doctor: --compare takes two artifacts as old.apk:new.apk');
    exit(64);
  }
  final before = p.absolute(parts[0]);
  final after = p.absolute(parts[1]);
  for (final path in [before, after]) {
    if (!File(path).existsSync()) {
      stderr.writeln('perf_doctor: no such artifact: $path');
      exit(66);
    }
  }
  final report = compareArtifacts(before, after);
  final lang = r['lang'] as String;
  if (r['json'] == true) {
    stdout.writeln(encodeJson(report.facts));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: true));
    }
  }
  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'size-compare.json'))
        .writeAsStringSync(encodeJson(report.facts));
    File(p.join(dir.path, 'size-compare.md'))
        .writeAsStringSync(renderReport(report, arabic: false));
    File(p.join(dir.path, 'size-compare.ar.md'))
        .writeAsStringSync(renderReport(report, arabic: true));
    stderr.writeln(
        'perf_doctor: wrote size-compare.json, .md and .ar.md in ${dir.path}');
  }
}

Future<void> _patch(ArgResults r) async {
  final root = _pathOf(r);
  if (!looksLikeFlutterProject(root)) {
    stderr.writeln(
        'perf_doctor: $root is not a Flutter project (no pubspec.yaml with a '
        'flutter dependency).');
    exit(64);
  }
  final only = (r['only'] as String?)
      ?.split(',')
      .where((s) => s.trim().isNotEmpty)
      .toSet();
  final scan = await scanProject(root);
  final notes = <Loc>[];
  var proposals = buildPatches(scan, root, notes: notes);
  if (only != null && only.isNotEmpty) {
    proposals = proposals.where((x) => only.contains(x.rule)).toList();
  }
  final written =
      r['write'] == true ? writePatches(proposals, root) : const <String>[];
  final report = patchReport(proposals, root: root);
  final lang = r['lang'] as String;
  if (r['json'] == true) {
    stdout.writeln(encodeJson({
      ...report.facts,
      'proposals': [
        for (final x in proposals)
          {
            'rule': x.rule,
            'file': x.file,
            'line': x.line,
            'reason': {'en': x.reason.en, 'ar': x.reason.ar},
            'patch': written.isEmpty
                ? x.fileName
                : p.relative(written[proposals.indexOf(x)]),
            'diff': x.diff,
          }
      ],
    }));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: true));
    }
    if (written.isNotEmpty) {
      stderr.writeln('perf_doctor: wrote ${written.length} proposal(s) under '
          '${p.join(root, '.perf_doctor', 'patches')}. Nothing was applied.');
    }
  }
  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'patch.json'))
        .writeAsStringSync(encodeJson(report.facts));
    File(p.join(dir.path, 'patch.md'))
        .writeAsStringSync(renderReport(report, arabic: false));
    File(p.join(dir.path, 'patch.ar.md'))
        .writeAsStringSync(renderReport(report, arabic: true));
    stderr.writeln(
        'perf_doctor: wrote patch.json, patch.md and patch.ar.md in ${dir.path}');
  }
}

Future<void> _prove(ArgResults r) async {
  final root = _pathOf(r);
  final build = r['build'] as String?;
  final launch = r['launch'] as String?;
  if (build == null || launch == null) {
    stderr.writeln(
        'perf_doctor: prove needs --build "command that rebuilds" and '
        '--launch "command that launches the app and prints its VM service URI".');
    stderr.writeln(
        'Nothing is measured without them: prove runs your app, it does not guess.');
    exit(64);
  }
  if (!looksLikeFlutterProject(root)) {
    stderr.writeln('perf_doctor: $root is not a Flutter project.');
    exit(64);
  }
  final seconds = int.tryParse(r['seconds'] as String? ?? '6') ?? 6;
  final repeats = int.tryParse(r['repeats'] as String? ?? '2') ?? 2;
  final maxFixes = int.tryParse(r['max-fixes'] as String? ?? '3') ?? 3;
  final only = (r['only'] as String?)
      ?.split(',')
      .where((s) => s.trim().isNotEmpty)
      .toSet();

  stdout.writeln(
      'perf_doctor: measuring the unchanged app in two control groups of $repeats '
      'launch(es) each (${seconds}s windows) to find the noise floor, then one fix at a time. '
      'This runs the app, so it takes a while.');
  final runner = ProveRunner(
    project: root,
    buildCommand: build,
    launchCommand: launch,
    seconds: seconds,
    repeats: repeats,
  );
  final outcomes = await runner.run(maxFixes: maxFixes, only: only);
  final noise = outcomes.isEmpty ? 0.0 : outcomes.first.noiseMs;
  final report = proveReport(outcomes,
      project: root, noiseMs: noise, repeats: repeats, notes: runner.notes);
  final lang = r['lang'] as String;
  if (r['json'] == true) {
    stdout.writeln(encodeJson(report.facts));
  } else {
    if (lang == 'en' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: false));
    }
    if (lang == 'ar' || lang == 'both') {
      stdout.writeln(renderReport(report, arabic: true));
    }
  }
  final out = r['out'] as String?;
  if (out != null) {
    final dir = Directory(out)..createSync(recursive: true);
    File(p.join(dir.path, 'prove.json'))
        .writeAsStringSync(encodeJson(report.facts));
    File(p.join(dir.path, 'prove.md'))
        .writeAsStringSync(renderReport(report, arabic: false));
    File(p.join(dir.path, 'prove.ar.md'))
        .writeAsStringSync(renderReport(report, arabic: true));
    stderr.writeln(
        'perf_doctor: wrote prove.json, prove.md and prove.ar.md in ${dir.path}');
  }
}

Future<void> _prComment(ArgResults r) async {
  final root = _pathOf(r);
  final baselinePath =
      r['baseline'] as String? ?? p.join(root, '.perf_doctor', 'baseline.json');
  final comment = PrComment(
    root: root,
    repo: r['repo'] as String?,
    runUrl: r['run-url'] as String?,
    headSha: r['sha'] as String?,
    scan: PrComment.readJson(r['scan'] as String?),
    baseline: readBaseline(baselinePath),
    sizeCompare: PrComment.readJson(r['size-compare'] as String?),
    measure: PrComment.readJson(r['measure'] as String?),
    startup: PrComment.readJson(r['startup'] as String?),
    fixCommand: r['fix-cmd'] as String?,
  );
  final markdown = comment.render();
  final out = r['out'] as String?;
  if (out != null) {
    final file = File(out);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(markdown);
    stderr
        .writeln('perf_doctor: wrote the pull request comment to ${file.path}');
  } else {
    stdout.writeln(markdown);
  }
}

Future<void> _isolate(ArgResults r) async {
  final uri = r['uri'] as String?;
  if (uri == null) {
    stderr.writeln(
        'perf_doctor: isolate needs --uri with the VM service URI of a running '
        'app (flutter run --profile prints it).');
    exit(64);
  }
  final projectRoot = r['path'] as String? ?? _pathOf(r);
  final source = looksLikeFlutterProject(projectRoot)
      ? readIsolateSource(projectRoot)
      : (uses: <IsolateSourceUse>[], inlineWork: <IsolateSourceUse>[]);
  final notes = <Loc>[];
  List<IsolateSnapshot> isolates;
  try {
    final live = await readIsolates(uri);
    isolates = live.isolates;
    notes.addAll(live.notes);
  } catch (e) {
    isolates = const [];
    notes.add(Loc('Could not read the isolates from $uri: $e',
        'مقدرتش أقرا الـisolates من $uri: $e'));
  }
  final report = isolateReport(
    isolates: isolates,
    uses: source.uses,
    inlineWork: source.inlineWork,
    notes: notes,
    root: projectRoot,
  );
  _emitReport(report, r, fileStem: 'isolate');
}

Future<void> _symbols(ArgResults r) async {
  final path = r['file'] as String?;
  if (path == null) {
    stderr.writeln(
        'perf_doctor: symbols needs --file with the .symbols file that '
        'flutter build --split-debug-info wrote (for example app.android-arm64.symbols).');
    exit(64);
  }
  final SymbolTable table;
  try {
    table = SymbolTable.read(p.absolute(path));
  } on FormatException catch (e) {
    stderr.writeln('perf_doctor: ${e.message}');
    exit(65);
  }
  final resolved = <({int address, String? name})>[];
  final addresses = <int>[];
  final single = r['address'] as String?;
  if (single != null) {
    final parsed = int.tryParse(single.replaceFirst('0x', ''), radix: 16);
    if (parsed == null) {
      stderr.writeln('perf_doctor: --address "$single" is not a hex address.');
      exit(64);
    }
    addresses.add(parsed);
  }
  String? stackOut;
  final stackPath = r['stack'] as String?;
  if (stackPath != null) {
    final text = File(stackPath).readAsStringSync();
    for (final match in RegExp(r'0x([0-9a-fA-F]{4,16})').allMatches(text)) {
      addresses.add(int.parse(match.group(1)!, radix: 16));
    }
    stackOut = table.resolveStack(text);
  }
  if (addresses.isEmpty) {
    stderr.writeln(
        'perf_doctor: symbols needs --address 0x... or --stack file to resolve '
        'something. The file itself has ${table.symbols.length} functions.');
    exit(64);
  }
  for (final address in addresses) {
    resolved.add((address: address, name: table.lookup(address)?.name));
  }
  final report = symbolsReport(
    table: table,
    resolved: resolved,
    stack: stackOut,
    root: _pathOf(r),
  );
  _emitReport(report, r, fileStem: 'symbols');
}

Future<void> _session(ArgResults r) async {
  final sub = r.command;
  if (sub == null) {
    stderr.writeln('perf_doctor: session needs a subcommand: '
        'session record --uri URI, or session analyze session.json');
    exit(64);
  }
  if (sub.name == 'record') {
    final uri = sub['uri'] as String?;
    if (uri == null) {
      stderr.writeln(
          'perf_doctor: session record needs --uri with the VM service URI.');
      exit(64);
    }
    final seconds = int.tryParse(sub['seconds'] as String? ?? '20') ?? 20;
    final interval = int.tryParse(sub['interval'] as String? ?? '400') ?? 400;
    final refresh = int.tryParse(sub['refresh'] as String? ?? '60') ?? 60;
    final name = sub['name'] as String? ?? 'journey';
    final out = sub['out'] as String? ?? 'session.json';
    final Journey journey;
    try {
      journey = await recordJourney(
        uri: uri,
        name: name,
        seconds: seconds,
        intervalMs: interval,
        refreshHz: refresh,
      );
    } catch (e) {
      stderr.writeln('perf_doctor: could not record the session: $e');
      exit(5);
    }
    final file = File(p.absolute(out));
    file.writeAsStringSync(encodeJson(journey.toJson()));
    stderr
        .writeln('perf_doctor: recorded ${journey.samples.length} samples over '
            '${journey.seconds.toStringAsFixed(0)}s into ${file.path}');
    stderr.writeln(
        'perf_doctor: analyse it with "perf_doctor session analyze ${file.path}"');
    return;
  }
  if (sub.name == 'analyze') {
    final path = sub.rest.isEmpty ? null : sub.rest.first;
    if (path == null) {
      stderr
          .writeln('perf_doctor: session analyze needs the session JSON path.');
      exit(64);
    }
    final Journey journey;
    try {
      journey = readJourney(path);
    } on FormatException catch (e) {
      stderr.writeln('perf_doctor: ${e.message}');
      exit(65);
    }
    final refresh = int.tryParse(sub['refresh'] as String? ?? '60') ?? 60;
    final report = journeyReport(journey, refreshHz: refresh);
    _emitReport(report, sub, fileStem: 'session');
    return;
  }
  stderr.writeln('perf_doctor: unknown session subcommand "${sub.name}"');
  exit(64);
}

Future<void> _devices(ArgResults r) async {
  final raw =
      r['files'] as String? ?? (r.rest.isEmpty ? null : r.rest.join(','));
  if (raw == null) {
    stderr.writeln(
        'perf_doctor: devices needs --files with two or more measurement JSONs, '
        'comma-separated, one per device.');
    exit(64);
  }
  final paths = raw.split(',').where((s) => s.trim().isNotEmpty).toList();
  final labels = (r['labels'] as String? ?? '')
      .split(',')
      .where((s) => s.trim().isNotEmpty)
      .toList();
  final runs = readDeviceRuns(paths, labels: labels);
  if (runs.isEmpty) {
    stderr.writeln(
        'perf_doctor: none of those files parsed as measurement JSON.');
    exit(65);
  }
  final refresh = int.tryParse(r['refresh'] as String? ?? '60') ?? 60;
  final report = multiDeviceReport(runs, frameBudgetMs: 1000 / refresh);
  _emitReport(report, r, fileStem: 'devices');
}

Future<void> _crashes(ArgResults r) async {
  final crashPath = r['crashes'] as String?;
  if (crashPath == null) {
    stderr.writeln(
        'perf_doctor: crashes needs --crashes with a crash list JSON.');
    exit(64);
  }
  final scanPath = r['scan'] as String?;
  final findings = <Finding>[];
  if (scanPath != null) {
    final json = PrComment.readJson(scanPath);
    for (final f in (json?['findings'] as List? ?? const [])) {
      if (f is Map) findings.add(_findingFromJson(f));
    }
  } else {
    stderr.writeln(
        'perf_doctor: no --scan given, so there are no findings to correlate '
        'against; the report will only count the crashes.');
  }
  final List<CrashEntry> crashes;
  try {
    crashes = readCrashes(crashPath);
  } on FormatException catch (e) {
    stderr.writeln('perf_doctor: ${e.message}');
    exit(65);
  }
  final result = correlate(crashes, findings);
  final report = crashReport(
      crashes: crashes, matches: result.matches, notes: result.notes);
  _emitReport(report, r, fileStem: 'crashes');
}

void _printUsage(ArgParser parser) {
  stdout.writeln('''
perf_doctor $version - find, fix and re-measure Flutter performance problems.

Usage:
  perf_doctor scan [path] [--json] [--sarif] [--new-only] [--only CODES] [--rules FILE]
  perf_doctor fix  [path] [--apply] [--only CODES] [--json] [--lang en|ar|both]
  perf_doctor undo [path]
  perf_doctor config [path] [--apply] [--force] [--images] [--json]
  perf_doctor size --artifact path/to/app.apk|.aab|.ipa [--json] [--out DIR] [--lang en|ar|both]
  perf_doctor size --fix [project] [--write] [--build] [--bundle] [--artifact old.apk]
  perf_doctor size --compare old.apk:new.apk [--json] [--lang en|ar|both]
  perf_doctor patch [project] [--only CODES] [--json]
  perf_doctor pr-comment [project] [--scan scan.json] [--size-compare size.json] [--out comment.md]
  perf_doctor session record --uri URI --name "checkout" --seconds 20 --out session.json
  perf_doctor session analyze session.json [--refresh 60] [--json]
  perf_doctor devices --files a.json,b.json [--refresh 60]
  perf_doctor crashes --scan scan.json --crashes crash.json
  perf_doctor isolate --uri URI [path] [--json]
  perf_doctor symbols --file app.symbols [--address 0x1f2a40 | --stack crash.txt]
  perf_doctor prove [project] --build "cmd" --launch "cmd" [--repeats 2] [--max-fixes 3]
  perf_doctor baseline [path] [--json]
  perf_doctor compare [path] [--fail-on-regression] [--baseline FILE] [--json]
  perf_doctor budget set <metric> <value> [path] | budget show [path] | budget check [path] [--device flagship|mid|low]
  perf_doctor measure --uri ws://127.0.0.1:52713/AbCdEf123=/ws [--seconds 10] [--deep]
  perf_doctor watch --uri URI [--seconds 30] [--refresh 120] [--deep]
  perf_doctor trace --uri URI [--seconds 10] [--refresh 120]
  perf_doctor memory --uri URI [--seconds 15] [--deep]
  perf_doctor cpu --uri URI [--seconds 5] [--deep]
  perf_doctor network [--requests file.json] [--measure measure.json] [--uri URI] [--privacy]
  perf_doctor startup [project] [--log startup.json] [--uri URI] [--previous startup.json]
  perf_doctor benchmark --uri URI [--scenarios file.json] [--repeats 3]
  perf_doctor images [project] [--json] [--out DIR]
  perf_doctor report [--scan f] [--measure f] [--size f] [--startup f] [--benchmark f] [--html f]
  perf_doctor doctor [--uri URI] [--json]
  perf_doctor dashboard [dir-of-reports] [--out DIR]
  perf_doctor native --file gfxinfo.txt|trace.json|trace.perfetto-trace [--refresh 60]

`fix` is a dry run unless you pass --apply. Every applied change is backed up
under .perf_doctor/ and undone with `perf_doctor undo [path]`.

`patch` writes unified diffs for the findings `fix` will not touch. It never
applies them: you read each one, and the file says why it is only a proposal.

`prove` measures the app unchanged, then applies one fix at a time and measures
again. It reports a delta only when it is larger than the run-to-run spread it
measured on the unchanged app, and says "no measurable effect" otherwise.
''');
}
