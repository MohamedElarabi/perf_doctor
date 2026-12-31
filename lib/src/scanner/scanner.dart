import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;

import '../model/issue.dart';
import '../util/localized.dart';
import 'plugin_rules.dart';
import 'suppressions.dart';
import '../model/rules.dart';

/// Directories that never contain app code worth scanning.
const Set<String> _skipDirs = {
  '.git',
  '.dart_tool',
  '.idea',
  '.vscode',
  'build',
  '.perf_doctor',
  'Pods',
  'node_modules',
  '.gradle',
  '.symlinks',
  'ephemeral',
};

class ScanOptions {
  const ScanOptions({
    this.only,
    this.includeTests = false,
    this.maxFiles = 4000,
    this.respectSuppressions = true,
  });

  /// Rule codes to run. Null means every rule.
  final Set<String>? only;
  final bool includeTests;
  final int maxFiles;

  /// Inline `// perf_doctor:ignore CODE` comments and `.perf_doctor/ignore`.
  final bool respectSuppressions;

  bool allows(Rule r) => only == null || only!.contains(r.code);
}

class ScanResult {
  ScanResult({
    required this.root,
    required this.filesScanned,
    required this.issues,
    required this.notes,
    this.suppressed = const [],
  });

  final String root;
  final int filesScanned;
  final List<Issue> issues;

  /// Issues removed by an ignore comment or an ignore file. Counted, not hidden:
  /// the report says how many were suppressed.
  final List<Issue> suppressed;

  /// Things the scanner could not read, and why. Never silently dropped.
  final List<Loc> notes;

  int countOf(String code) => issues.where((i) => i.rule.code == code).length;
  int get fixableCount => issues.where((i) => i.fixable).length;
}

/// Scans every Dart file under [rootPath] and returns the findings.
Future<ScanResult> scanProject(String rootPath,
    {ScanOptions options = const ScanOptions(),
    List<CustomRule> extraRules = const [],
    List<Loc>? ruleNotes}) async {
  final root = p.normalize(p.absolute(rootPath));
  final notes = <Loc>[];
  if (!Directory(root).existsSync()) {
    throw ArgumentError('No such directory: $root');
  }

  final files = _dartFiles(root, options, notes);
  final issues = <Issue>[];

  for (final file in files) {
    final rel = p.relative(file, from: root).replaceAll(r'\', '/');
    String source;
    try {
      source = File(file).readAsStringSync();
    } on FileSystemException catch (e) {
      notes.add(Loc('$rel: could not read (${e.message})',
          '$rel: مقدرتش أقرأه (${e.message})'));
      continue;
    }
    try {
      issues.addAll(
          analyzeSource(relPath: rel, source: source, options: options));
    } catch (e) {
      notes.add(Loc('$rel: parse failed ($e)', '$rel: فشل التحليل ($e)'));
    }
  }

  // Custom rules run over the same files and enter the same list, so everything
  // downstream (suppression, baseline, SARIF, the CI comment) treats them as
  // ordinary rules.
  if (extraRules.isNotEmpty) {
    try {
      issues.addAll(runCustomRules(extraRules, root));
    } catch (e) {
      ruleNotes?.add(Loc(
          'A custom rule failed and its findings are missing: $e',
          'قاعدة مخصصة فشلت ونتايجها مش موجودة: $e'));
    }
  }

  // Suppressions are applied here, after every rule has run, so an ignore file
  // and an inline comment behave the same and the count is reported.
  final suppressions = options.respectSuppressions
      ? loadSuppressions(root)
      : const Suppressions.empty();
  final suppressed = <Issue>[];
  if (options.respectSuppressions) {
    issues.removeWhere((issue) {
      final hit = suppressions.matches(issue, root);
      if (hit == null) return false;
      suppressed.add(issue);
      return true;
    });
  }

  issues.sort((a, b) {
    final s = a.rule.severity.index.compareTo(b.rule.severity.index);
    if (s != 0) return s;
    final f = a.file.compareTo(b.file);
    if (f != 0) return f;
    return a.line.compareTo(b.line);
  });

  return ScanResult(
    root: root,
    filesScanned: files.length,
    issues: issues,
    notes: notes,
    suppressed: suppressed,
  );
}

List<String> _dartFiles(String root, ScanOptions options, List<Loc> notes) {
  final out = <String>[];
  final libDir = Directory(p.join(root, 'lib'));
  final searchRoots = <Directory>[
    if (libDir.existsSync()) libDir else Directory(root),
  ];
  for (final dir in searchRoots) {
    for (final entity in dir.listSync(recursive: true, followLinks: false)) {
      if (out.length >= options.maxFiles) {
        notes.add(Loc(
            'Stopped at ${options.maxFiles} files; the scan is partial.',
            'وقفت عند ${options.maxFiles} ملف؛ الفحص جزئي.'));
        return out;
      }
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final rel = p.relative(entity.path, from: root).replaceAll(r'\', '/');
      final parts = rel.split('/');
      if (parts.any(_skipDirs.contains)) continue;
      if (!options.includeTests &&
          parts.isNotEmpty &&
          (parts.first == 'test' || parts.contains('test'))) {
        continue;
      }
      out.add(entity.path);
    }
  }
  out.sort();
  return out;
}

/// Analyses one file's source. Exposed for tests.
List<Issue> analyzeSource({
  required String relPath,
  required String source,
  ScanOptions options = const ScanOptions(),
}) {
  final parsed = parseString(
    content: source,
    path: relPath,
    throwIfDiagnostics: false,
  );
  final visitor = _FileVisitor(relPath, source, parsed.lineInfo);
  parsed.unit.accept(visitor);
  return visitor.finish(options);
}

// ---------------------------------------------------------------------------
// Collected facts about one file
// ---------------------------------------------------------------------------

class _Field {
  _Field(this.name, this.typeText, this.hasInitializer, this.line, this.offset);
  final String name;
  final String typeText;
  final bool hasInitializer;
  final int line;
  final int offset;

  String get baseType {
    var t = typeText.trim();
    final generic = t.indexOf('<');
    if (generic > 0) t = t.substring(0, generic);
    return t.replaceAll('?', '').trim();
  }

  bool get isNullable => typeText.trim().endsWith('?');
}

class _MethodInfo {
  _MethodInfo(this.name, this.body, this.line, this.offset);
  final String name;
  final FunctionBody? body;
  final int line;
  final int offset;
}

class _ClassCtx {
  _ClassCtx(this.node, this.superText, this.line);
  final ClassDeclaration node;
  final String? superText;
  final int line;
  final List<_Field> fields = [];
  final List<_MethodInfo> methods = [];

  String get name => _tokenText(node.name) ?? '<anonymous>';
  bool get isStateSubclass {
    final s = superText;
    if (s == null) return false;
    return s == 'State' || s.startsWith('State<') || s.endsWith('State');
  }
}

class _CallInfo {
  _CallInfo(this.node, this.name, this.args, this.targetName, this.owner,
      this.methodName, this.line, this.column);
  final AstNode node;
  final String name;
  final ArgumentList? args;
  final String? targetName;
  final _ClassCtx? owner;
  final String? methodName;
  final int line;
  final int column;
}

class _AssignInfo {
  _AssignInfo(this.node, this.target, this.owner);
  final AssignmentExpression node;
  final String target;
  final _ClassCtx? owner;
}

class _AwaitInfo {
  _AwaitInfo(this.line, this.column, this.methodName);
  final int line;
  final int column;
  final String? methodName;
}

/// Version-tolerant token/marker text helpers: the analyzer renamed a few of
/// these getters between majors, and reading the token keeps us independent.
String? _tokenText(Object? tokenOrString) {
  if (tokenOrString == null) return null;
  if (tokenOrString is String) return tokenOrString;
  try {
    final dynamic t = tokenOrString;
    final lexeme = t.lexeme;
    if (lexeme is String) return lexeme;
  } catch (_) {
    // Not a token; fall through.
  }
  return null;
}

class _FileVisitor extends RecursiveAstVisitor<void> {
  _FileVisitor(this.rel, this.source, this.lineInfo);

  final String rel;
  final String source;
  final LineInfo lineInfo;

  final List<_ClassCtx> classes = [];
  final List<_CallInfo> calls = [];
  final List<_AssignInfo> assignments = [];
  final List<_AwaitInfo> awaits = [];

  final List<_ClassCtx> _classStack = [];
  final List<String> _methodStack = [];

  _ClassCtx? get _currentClass => _classStack.isEmpty ? null : _classStack.last;
  String? get _currentMethod => _methodStack.isEmpty ? null : _methodStack.last;

  int _line(int offset) => lineInfo.getLocation(offset).lineNumber;
  int _column(int offset) => lineInfo.getLocation(offset).columnNumber;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final ctx = _ClassCtx(
        node, node.extendsClause?.superclass.toSource(), _line(node.offset));
    for (final member in node.members) {
      if (member is FieldDeclaration) {
        final declaredType = member.fields.type?.toSource();
        for (final variable in member.fields.variables) {
          final init = variable.initializer;
          final typeText = declaredType ??
              (init is InstanceCreationExpression
                  ? init.constructorName.type.toSource()
                  : '');
          ctx.fields.add(_Field(
            _tokenText(variable.name) ?? '',
            typeText,
            init != null,
            _line(variable.offset),
            variable.offset,
          ));
        }
      } else if (member is MethodDeclaration) {
        ctx.methods.add(_MethodInfo(
          _tokenText(member.name) ?? '',
          member.body,
          _line(member.offset),
          member.offset,
        ));
      }
    }
    classes.add(ctx);
    _classStack.add(ctx);
    super.visitClassDeclaration(node);
    _classStack.removeLast();
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _methodStack.add(_tokenText(node.name) ?? '');
    super.visitMethodDeclaration(node);
    _methodStack.removeLast();
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target;
    final method = node.methodName.name;
    final full = target == null ? method : '${target.toSource()}.$method';
    calls.add(_CallInfo(
      node,
      full,
      node.argumentList,
      target is SimpleIdentifier ? target.name : null,
      _currentClass,
      _currentMethod,
      _line(node.offset),
      _column(node.offset),
    ));
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ctor = node.constructorName.name;
    final ctorName = _tokenText(ctor);
    final base = node.constructorName.type.toSource();
    final full = ctorName == null ? base : '$base.$ctorName';
    calls.add(_CallInfo(
      node,
      full,
      node.argumentList,
      null,
      _currentClass,
      _currentMethod,
      _line(node.offset),
      _column(node.offset),
    ));
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    String? target;
    if (left is IndexExpression && left.target is SimpleIdentifier) {
      target = (left.target as SimpleIdentifier).name;
    } else if (left is PropertyAccess && left.target is SimpleIdentifier) {
      target = (left.target as SimpleIdentifier).name;
    } else if (left is PrefixedIdentifier) {
      target = left.prefix.name;
    }
    if (target != null) {
      assignments.add(_AssignInfo(node, target, _currentClass));
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    awaits.add(
        _AwaitInfo(_line(node.offset), _column(node.offset), _currentMethod));
    super.visitAwaitExpression(node);
  }

  // -------------------------------------------------------------------------
  // Rules
  // -------------------------------------------------------------------------

  List<Issue> finish(ScanOptions options) {
    final issues = <Issue>[];
    if (options.allows(Rules.mem001)) issues.addAll(_checkDisposables());
    if (options.allows(Rules.mem002)) issues.addAll(_checkListeners());
    if (options.allows(Rules.mem003)) issues.addAll(_checkImages());
    if (options.allows(Rules.mem004)) issues.addAll(_checkCaches());
    if (options.allows(Rules.perf001)) issues.addAll(_checkSetStateInBuild());
    if (options.allows(Rules.perf002)) issues.addAll(_checkHeavyInBuild());
    if (options.allows(Rules.perf003)) issues.addAll(_checkConst());
    if (options.allows(Rules.perf004)) issues.addAll(_checkMediaQuery());
    if (options.allows(Rules.perf005)) issues.addAll(_checkEagerLists());
    if (options.allows(Rules.perf006)) issues.addAll(_checkShrinkWrap());
    if (options.allows(Rules.perf007)) issues.addAll(_checkOpacity());
    if (options.allows(Rules.perf008)) issues.addAll(_checkSyncIo());
    if (options.allows(Rules.perf009)) issues.addAll(_checkNetworkTimeouts());
    if (options.allows(Rules.perf010)) issues.addAll(_checkInitState());
    if (options.allows(Rules.native001)) issues.addAll(_checkChannelCalls());
    if (options.allows(Rules.native002)) issues.addAll(_checkChannelSurface());
    if (options.allows(Rules.disk001)) issues.addAll(_checkCacheConfig());
    if (options.allows(Rules.disk002)) issues.addAll(_checkDocumentsWrites());
    return issues;
  }

  Issue _issue(Rule rule, int line, int column, String snippet,
      {Fix? fix,
      String? detailEn,
      String? detailAr,
      String? skipEn,
      String? skipAr}) {
    return Issue(
      rule: rule,
      file: rel,
      line: line,
      column: column,
      snippet: snippet,
      fix: fix,
      detailEn: detailEn,
      detailAr: detailAr,
      skipEn: skipEn,
      skipAr: skipAr,
    );
  }

  String _lineText(int line) {
    final lines = source.split('\n');
    if (line - 1 < 0 || line - 1 >= lines.length) return '';
    final t = lines[line - 1].trim();
    return t.length > 140 ? '${t.substring(0, 140)}...' : t;
  }

  String _indentOf(int offset) {
    final start = source.lastIndexOf('\n', offset > 0 ? offset - 1 : 0) + 1;
    var i = start;
    while (i < source.length && (source[i] == ' ' || source[i] == '\t')) {
      i++;
    }
    return source.substring(start, i);
  }

  // A class-level plan for dispose(): what to close, what to detach, and where.
  ({List<String> closers, List<String> removals, _MethodInfo? dispose})
      _disposePlan(_ClassCtx ctx) {
    final closed = <String>{};
    for (final call in calls) {
      if (call.owner != ctx || call.targetName == null) continue;
      final t = call.targetName!;
      if (call.name == '$t.dispose' ||
          call.name == '$t.cancel' ||
          call.name == '$t.close') {
        closed.add(t);
      }
    }
    final assigned = <String>{};
    for (final call in calls) {
      if (call.owner != ctx) continue;
      final parent = call.node.parent;
      if (parent is AssignmentExpression &&
          parent.leftHandSide is SimpleIdentifier) {
        assigned.add((parent.leftHandSide as SimpleIdentifier).name);
      }
    }
    final closers = <String>[];
    for (final field in ctx.fields) {
      final closer = _disposable[field.baseType];
      if (closer == null) continue;
      if (closed.contains(field.name)) continue;
      if (!field.hasInitializer && !assigned.contains(field.name)) continue;
      closers.add('${field.name}${field.isNullable ? '?.' : '.'}$closer();');
    }

    // Listeners whose callback can be named: a bare identifier, which is what
    // removeListener needs to take the same function.
    final removals = <String>[];
    for (final call in calls) {
      if (call.owner != ctx) continue;
      final target = call.targetName;
      if (target == null) continue;
      if (call.name != '$target.addListener') continue;
      final args = call.args;
      if (args == null || args.arguments.isEmpty) continue;
      final callback = args.arguments.first;
      if (callback is! SimpleIdentifier) continue;
      var hasRemoval = false;
      for (final other in calls) {
        if (other.owner != ctx) continue;
        if (other.name == '$target.removeListener' &&
            (other.args?.arguments.isNotEmpty ?? false) &&
            other.args!.arguments.first.toSource() == callback.name) {
          hasRemoval = true;
          break;
        }
      }
      if (hasRemoval) continue;
      removals.add('$target.removeListener(${callback.name});');
    }

    // addObserver(this) without removeObserver(this) is the same leak one level up.
    var observesBinding = false;
    var removesObserver = false;
    for (final call in calls) {
      if (call.owner != ctx) continue;
      if (call.name == 'WidgetsBinding.instance.addObserver') {
        observesBinding = true;
      }
      if (call.name == 'WidgetsBinding.instance.removeObserver') {
        removesObserver = true;
      }
    }
    if (observesBinding && !removesObserver) {
      removals.add('WidgetsBinding.instance.removeObserver(this);');
    }

    _MethodInfo? dispose;
    for (final m in ctx.methods) {
      if (m.name == 'dispose') dispose = m;
    }
    return (closers: closers, removals: removals, dispose: dispose);
  }

  Fix? _disposeFix(
      _ClassCtx ctx, List<String> statements, _MethodInfo? dispose) {
    if (statements.isEmpty) return null;
    if (dispose != null && dispose.body is BlockFunctionBody) {
      final block = (dispose.body as BlockFunctionBody).block;
      final indent = '${_indentOf(dispose.offset)}  ';
      final insert = statements.map((s) => '$indent$s\n').join();
      return Fix(
        edits: [TextEdit(block.rightBracket.offset, 0, insert)],
        summaryEn: 'Added ${statements.length} call(s) to dispose()',
        summaryAr: 'اتضاف ${statements.length} استدعاء في dispose()',
      );
    }
    if (dispose != null) return null;
    final classIndent = _indentOf(ctx.node.offset);
    final member = '$classIndent  ';
    final body = statements.map((s) => '$member  $s\n').join();
    final text = '\n$member@override\n${member}void dispose() {\n'
        '$body$member  super.dispose();\n$member}\n';
    return Fix(
      edits: [TextEdit(ctx.node.endToken.offset, 0, text)],
      summaryEn: 'Added a dispose() override with ${statements.length} call(s)',
      summaryAr: 'اتضافت dispose() فيها ${statements.length} استدعاء',
    );
  }

  // MEM001 ------------------------------------------------------------------
  static const Map<String, String> _disposable = {
    'AnimationController': 'dispose',
    'TextEditingController': 'dispose',
    'ScrollController': 'dispose',
    'PageController': 'dispose',
    'TabController': 'dispose',
    'FixedExtentScrollController': 'dispose',
    'TransformationController': 'dispose',
    'FocusNode': 'dispose',
    'ValueNotifier': 'dispose',
    'ChangeNotifier': 'dispose',
    'StreamController': 'close',
    'Timer': 'cancel',
    'StreamSubscription': 'cancel',
    'VideoPlayerController': 'dispose',
    'RestorableTextEditingController': 'dispose',
    'UndoHistoryController': 'dispose',
    'SearchController': 'dispose',
    'OverlayPortalController': 'dispose',
    'AppLifecycleListener': 'dispose',
    'Ticker': 'dispose',
  };

  List<Issue> _checkDisposables() {
    final out = <Issue>[];
    for (final ctx in classes) {
      if (!ctx.isStateSubclass) continue;
      final plan = _disposePlan(ctx);
      if (plan.closers.isEmpty) continue;

      // One fix closes everything this class owns and detaches what it added,
      // so a second pass is never needed for the same dispose().
      final fix =
          _disposeFix(ctx, [...plan.closers, ...plan.removals], plan.dispose);
      final names =
          plan.closers.map((c) => c.split(RegExp(r'[.?]')).first).join(', ');
      final first = ctx.fields.firstWhere(
        (f) => plan.closers.any((c) => c.startsWith(f.name)),
        orElse: () => ctx.fields.first,
      );
      out.add(_issue(
        Rules.mem001,
        first.line,
        1,
        _lineText(first.line),
        fix: fix,
        detailEn: 'Never closed: $names',
        detailAr: 'مبيتقفلش: $names',
        skipEn: fix == null
            ? 'dispose() has an expression body, so the fixer will not insert into it.'
            : null,
        skipAr: fix == null
            ? 'dispose() مكتوبة بشكل تعبير، فالأداة مش هتحشر جواها.'
            : null,
      ));
    }
    return out;
  }

  // MEM002 ------------------------------------------------------------------
  List<Issue> _checkListeners() {
    final out = <Issue>[];
    for (final ctx in classes) {
      final plan = _disposePlan(ctx);
      // Every addListener without a matching removeListener gets one issue.
      final reported = <String>{};
      for (final call in calls) {
        if (call.owner != ctx) continue;
        final target = call.targetName;
        if (target == null) continue;
        if (call.name != '$target.addListener') continue;
        final args = call.args;
        final callback = (args != null && args.arguments.isNotEmpty)
            ? args.arguments.first
            : null;
        final nameable = callback is SimpleIdentifier;
        final removal =
            nameable ? '$target.removeListener(${callback.name});' : null;
        var alreadyRemoved = false;
        for (final other in calls) {
          if (other.owner != ctx) continue;
          if (other.name != '$target.removeListener') continue;
          final otherArgs = other.args;
          if (otherArgs != null &&
              otherArgs.arguments.isNotEmpty &&
              nameable &&
              otherArgs.arguments.first.toSource() == callback.name) {
            alreadyRemoved = true;
            break;
          }
        }
        if (alreadyRemoved) continue;
        if (!reported.add('$target:${callback?.toSource()}')) continue;

        Fix? fix;
        String? skipEn;
        String? skipAr;
        if (!nameable) {
          skipEn =
              'The listener is an inline closure, so the fixer cannot name it for '
              'removeListener. Assign it to a method or a field and it becomes fixable.';
          skipAr =
              'المستمع كلوزر مكتوبة في المكان، فالأداة مش تقدر تسميه في removeListener. '
              'حطه في ميثود أو حقل ويبقى قابل للإصلاح.';
        } else if (plan.dispose != null &&
            plan.dispose!.body is BlockFunctionBody) {
          fix = _disposeFix(ctx, [removal!], plan.dispose);
        } else if (plan.dispose == null && plan.closers.isNotEmpty) {
          // The MEM001 fix creates dispose() in this same run and carries the
          // removal with it, so this issue must not create a second override.
          skipEn =
              'Added together with the dispose() that MEM001 creates for this class.';
          skipAr = 'اتضاف مع dispose() اللي MEM001 بتعملها للكلاس ده.';
        } else {
          skipEn = 'This class has no dispose() to attach the removal to.';
          skipAr = 'الكلاس ده مفيهاش dispose() نربط بيها الإزالة.';
        }

        out.add(_issue(
          Rules.mem002,
          call.line,
          call.column,
          _lineText(call.line),
          fix: fix,
          detailEn: '$target.addListener has no matching removeListener',
          detailAr: '$target.addListener من غير removeListener مقابل',
          skipEn: skipEn,
          skipAr: skipAr,
        ));
      }
    }
    return out;
  }

  // MEM003 ------------------------------------------------------------------
  static const Set<String> _imageCtors = {
    'Image.asset',
    'Image.file',
    'Image.network',
    'Image.memory',
  };

  List<Issue> _checkImages() {
    final out = <Issue>[];
    for (final call in calls) {
      if (!_imageCtors.contains(call.name)) continue;
      final args = call.args;
      if (args == null) continue;
      if (_named(args, 'cacheWidth') != null ||
          _named(args, 'cacheHeight') != null) {
        continue;
      }
      final width = _literalInt(_named(args, 'width'));
      final height = _literalInt(_named(args, 'height'));
      final added = <String>[];
      if (width != null) added.add('cacheWidth: ${width * 3}');
      if (height != null) added.add('cacheHeight: ${height * 3}');
      Fix? fix;
      String? skipEn;
      String? skipAr;
      if (added.isNotEmpty) {
        final close = args.rightParenthesis.offset;
        fix = Fix(
          edits: [TextEdit(close, 0, ', ${added.join(', ')}')],
          summaryEn: 'Decode at 3x the drawn size: ${added.join(', ')}',
          summaryAr:
              'فك الصورة على 3 أضعاف المقاس المرسوم: ${added.join(', ')}',
        );
      } else {
        skipEn =
            'The drawn width/height are not literals, so the decode size cannot be derived.';
        skipAr =
            'العرض والطول المرسومين مش أرقام ثابتة، فمش ممكن نستنتج مقاس الفك.';
      }
      out.add(_issue(
        Rules.mem003,
        call.line,
        call.column,
        _lineText(call.line),
        fix: fix,
        detailEn: '${call.name} without cacheWidth/cacheHeight',
        detailAr: '${call.name} من غير cacheWidth/cacheHeight',
        skipEn: skipEn,
        skipAr: skipAr,
      ));
    }
    return out;
  }

  // MEM004 ------------------------------------------------------------------
  static const Set<String> _cacheWrites = {
    'add',
    'addAll',
    'putIfAbsent',
    'update',
    'insert',
    'insertAll',
  };
  static const Set<String> _cacheRemovals = {
    'remove',
    'removeAt',
    'removeWhere',
    'removeLast',
    'clear',
    'retainWhere',
    'removeRange',
  };

  List<Issue> _checkCaches() {
    final out = <Issue>[];
    const limit = 500;
    for (final ctx in classes) {
      final candidates = ctx.fields.where((f) {
        final t = f.baseType;
        return t == 'Map' ||
            t == 'List' ||
            t == 'Set' ||
            t == 'HashMap' ||
            t == 'LinkedHashMap';
      });
      for (final field in candidates) {
        var writes = 0;
        var removals = 0;
        final statements = <Statement>[];
        for (final call in calls) {
          if (call.owner != ctx) continue;
          final target = call.targetName;
          if (target != field.name) continue;
          final method = call.name.split('.').last;
          if (_cacheWrites.contains(method)) {
            writes++;
            final statement = _statementOf(call.node);
            if (statement != null) statements.add(statement);
          }
          if (_cacheRemovals.contains(method)) removals++;
        }
        for (final assignment in assignments) {
          if (assignment.owner != ctx) continue;
          if (assignment.target != field.name) continue;
          writes++;
          final statement = _statementOf(assignment.node);
          if (statement != null) statements.add(statement);
        }
        if (writes == 0 || removals > 0) continue;

        final trim = _trimFor(field, limit);
        Fix? fix;
        String? skipEn;
        String? skipAr;
        if (trim != null && statements.isNotEmpty) {
          final edits = <TextEdit>[];
          final seen = <int>{};
          for (final statement in statements) {
            if (!seen.add(statement.end)) continue;
            final indent = _indentOf(statement.offset);
            edits.add(TextEdit(statement.end, 0, '\n$indent$trim'));
          }
          fix = Fix(
            edits: edits,
            summaryEn:
                'Bounded ${field.name} to $limit entries after each write',
            summaryAr: 'اتحط حد ${field.name} بـ$limit مدخل بعد كل كتابة',
          );
        } else {
          skipEn =
              'The writes are not plain statements, so the fixer cannot place a bound safely.';
          skipAr = 'الكتابة مش في جمل مباشرة، فالأداة مش هتحط حد بشكل آمن.';
        }

        out.add(_issue(
          Rules.mem004,
          field.line,
          1,
          _lineText(field.line),
          fix: fix,
          detailEn:
              '${field.name} is written $writes time(s) and never trimmed',
          detailAr: '${field.name} بيتكتب فيها $writes مرة وعمرها ما بتتشال',
          skipEn: skipEn,
          skipAr: skipAr,
        ));
      }
    }
    return out;
  }

  Statement? _statementOf(AstNode node) {
    AstNode? current = node;
    while (current != null) {
      if (current is Statement) return current;
      if (current is FunctionBody) return null;
      current = current.parent;
    }
    return null;
  }

  String? _trimFor(_Field field, int limit) {
    final type = field.baseType;
    if (type == 'List') {
      return 'if (${field.name}.length > $limit) ${field.name}.removeAt(0);';
    }
    if (type == 'Set') {
      return 'if (${field.name}.length > $limit) ${field.name}.remove(${field.name}.first);';
    }
    return 'if (${field.name}.length > $limit) ${field.name}.remove(${field.name}.keys.first);';
  }

  // PERF001 -----------------------------------------------------------------
  List<Issue> _checkSetStateInBuild() {
    final out = <Issue>[];
    for (final call in calls) {
      if (call.methodName != 'build') continue;
      if (call.name != 'setState' && call.name != 'this.setState') continue;
      out.add(_issue(
        Rules.perf001,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: 'setState() called from build()',
        detailAr: 'setState() بتتنادى من build()',
      ));
    }
    return out;
  }

  // PERF002 -----------------------------------------------------------------
  static const Set<String> _heavy = {
    'jsonDecode',
    'jsonEncode',
    'sort',
    'dart:convert.jsonDecode',
    'dart:convert.jsonEncode',
    'File',
    'Directory',
    'RegExp',
    'SharedPreferences.getInstance',
  };
  static const Set<String> _heavySuffixes = {
    '.sort',
    '.readAsString',
    '.readAsBytes',
    '.readAsLines',
    '.getInstance',
    '.jsonDecode',
    '.jsonEncode',
  };

  List<Issue> _checkHeavyInBuild() {
    final out = <Issue>[];
    for (final call in calls) {
      if (call.methodName != 'build') continue;
      final name = call.name;
      final hit = _heavy.contains(name) ||
          _heavySuffixes.any(name.endsWith) ||
          name.startsWith('http.') ||
          name.startsWith('Dio') ||
          name.startsWith('package:http');
      if (!hit) continue;
      out.add(_issue(
        Rules.perf002,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '$name runs on every rebuild',
        detailAr: '$name بتتنفذ مع كل rebuild',
      ));
    }
    for (final a in awaits) {
      if (a.methodName != 'build') continue;
      out.add(_issue(
        Rules.perf002,
        a.line,
        a.column,
        _lineText(a.line),
        detailEn: 'await inside build()',
        detailAr: 'await جوه build()',
      ));
    }
    return out;
  }

  // PERF003 -----------------------------------------------------------------
  // Widgets written without `new`/`const` parse as MethodInvocation, not
  // InstanceCreationExpression, so both node kinds are handled here.
  static const Set<String> _constCapable = {
    // Verified against Flutter 3.35.5 source: every class here declares a const
    // constructor. Container, ConstrainedBox and AppBar do NOT, and are
    // deliberately absent.
    'SizedBox', 'Padding', 'Center', 'Align', 'Text', 'Icon', 'IconTheme',
    'DefaultTextStyle', 'Row', 'Column', 'Stack', 'Expanded', 'Flexible',
    'Spacer',
    'Divider', 'VerticalDivider', 'DecoratedBox', 'Positioned',
    'AspectRatio', 'FractionallySizedBox', 'Offstage', 'Visibility',
    'SafeArea', 'Wrap', 'Card', 'CircleAvatar', 'Material', 'Scaffold',
    'ListTile', 'IconButton', 'TextButton', 'ElevatedButton', 'OutlinedButton',
    'FloatingActionButton', 'SingleChildScrollView', 'Opacity', 'ClipRRect',
    'ClipOval', 'ClipRect', 'Border', 'BorderSide', 'BoxDecoration',
    'BoxConstraints',
    'EdgeInsets.all', 'EdgeInsets.only', 'EdgeInsets.symmetric',
    'EdgeInsets.fromLTRB', 'BorderRadius.circular', 'TextStyle',
    'TextSpan', 'ImageIcon', 'PreferredSize', 'ColoredBox',
    'SliverToBoxAdapter',
  };

  String? _nodeCallName(AstNode node) {
    if (node is InstanceCreationExpression) {
      final ctor = _tokenText(node.constructorName.name);
      final base = node.constructorName.type.toSource();
      return ctor == null ? base : '$base.$ctor';
    }
    if (node is MethodInvocation) {
      final target = node.target;
      if (target == null) return node.methodName.name;
      if (target is SimpleIdentifier) {
        return '${target.name}.${node.methodName.name}';
      }
    }
    return null;
  }

  ArgumentList? _nodeArgs(AstNode node) {
    if (node is InstanceCreationExpression) return node.argumentList;
    if (node is MethodInvocation) return node.argumentList;
    return null;
  }

  List<Issue> _checkConst() {
    final out = <Issue>[];
    for (final call in calls) {
      final node = call.node;
      final isInstanceCreation = node is InstanceCreationExpression;
      final isCall = node is MethodInvocation;
      if (!isInstanceCreation && !isCall) continue;
      if (isInstanceCreation && _isConstExpression(node)) continue;
      if (!_constCapable.contains(call.name)) continue;
      if (_insideConstContext(node)) continue;
      if (_insideConstCapableAncestor(node)) continue;
      if (!_allArgsConstable(_nodeArgs(node))) continue;

      out.add(_issue(
        Rules.perf003,
        call.line,
        call.column,
        _lineText(call.line),
        fix: Fix(
          edits: [TextEdit(node.offset, 0, 'const ')],
          summaryEn: 'Made ${call.name} const',
          summaryAr: '${call.name} بقت const',
        ),
        detailEn: '${call.name} is rebuilt on every build',
        detailAr: '${call.name} بتتبني من جديد مع كل build',
      ));
    }
    return out;
  }

  bool _isConstExpression(InstanceCreationExpression node) {
    final keyword = node.keyword;
    return keyword != null && _tokenText(keyword) == 'const';
  }

  bool _insideConstContext(AstNode node) {
    AstNode? current = node.parent;
    while (current != null) {
      if (current is InstanceCreationExpression &&
          _isConstExpression(current)) {
        return true;
      }
      if (current is TypedLiteral && current.constKeyword != null) return true;
      if (current is MethodDeclaration) return false;
      current = current.parent;
    }
    return false;
  }

  bool _insideConstCapableAncestor(AstNode node) {
    AstNode? current = node.parent;
    while (current != null) {
      final name = _nodeCallName(current);
      if (name != null && _constCapable.contains(name)) {
        final alreadyConst = current is InstanceCreationExpression &&
            _isConstExpression(current);
        if (!alreadyConst && _allArgsConstable(_nodeArgs(current))) return true;
      }
      if (current is MethodDeclaration) return false;
      current = current.parent;
    }
    return false;
  }

  bool _allArgsConstable(ArgumentList? args) {
    if (args == null) return true;
    for (final arg in args.arguments) {
      if (!_isConstable(arg)) return false;
    }
    return true;
  }

  bool _isConstable(AstNode node) {
    if (node is NamedExpression) return _isConstable(node.expression);
    if (node is ParenthesizedExpression) return _isConstable(node.expression);
    if (node is IntegerLiteral ||
        node is DoubleLiteral ||
        node is BooleanLiteral ||
        node is NullLiteral ||
        node is SimpleStringLiteral) {
      return true;
    }
    if (node is AdjacentStrings) {
      return node.strings.every((s) => s is SimpleStringLiteral);
    }
    if (node is ListLiteral || node is SetOrMapLiteral) {
      final dynamic lit = node;
      final elements = lit.elements;
      if (elements is! List<CollectionElement>) return false;
      for (final e in elements) {
        if (e is Expression) {
          if (!_isConstable(e)) return false;
        } else {
          // Spread, if-element, for-element: not provably const.
          return false;
        }
      }
      return true;
    }
    final name = _nodeCallName(node);
    if (name != null) {
      if (!_constCapable.contains(name)) return false;
      if (node is InstanceCreationExpression && _isConstExpression(node)) {
        return true;
      }
      return _allArgsConstable(_nodeArgs(node));
    }
    if (node is PrefixExpression) {
      return node.operator.lexeme == '-' && _isConstable(node.operand);
    }
    // Identifiers may or may not be const; the fixer does not guess.
    return false;
  }

  // PERF004 -----------------------------------------------------------------
  static const Map<String, String> _mediaQueryAccessors = {
    'size': 'sizeOf',
    'padding': 'paddingOf',
    'viewInsets': 'viewInsetsOf',
    'viewPadding': 'viewPaddingOf',
    'platformBrightness': 'platformBrightnessOf',
    'textScaler': 'textScalerOf',
    'devicePixelRatio': 'devicePixelRatioOf',
    'accessibleNavigation': 'accessibleNavigationOf',
    'boldText': 'boldTextOf',
    'highContrast': 'highContrastOf',
    'disableAnimations': 'disableAnimationsOf',
  };

  List<Issue> _checkMediaQuery() {
    final out = <Issue>[];
    for (final call in calls) {
      if (call.name != 'MediaQuery.of') continue;
      final args = call.args;
      if (args == null || args.arguments.length != 1) continue;
      final argSource = args.arguments.first.toSource();
      final parent = call.node.parent;
      Fix? fix;
      String? skipEn;
      String? skipAr;
      if (parent is PropertyAccess && parent.target == call.node) {
        final accessor = _mediaQueryAccessors[parent.propertyName.name];
        if (accessor != null) {
          fix = Fix(
            edits: [
              TextEdit(call.node.offset, parent.end - call.node.offset,
                  'MediaQuery.$accessor($argSource)')
            ],
            summaryEn:
                'Replaced MediaQuery.of().${parent.propertyName.name} with MediaQuery.$accessor()',
            summaryAr:
                'اتغيرت MediaQuery.of().${parent.propertyName.name} لـMediaQuery.$accessor()',
          );
        } else {
          skipEn =
              'No specific accessor exists for .${parent.propertyName.name}.';
          skipAr = 'مفيش دالة مخصصة للحقل .${parent.propertyName.name}.';
        }
      } else {
        skipEn = 'The whole MediaQuery object is used, not one field.';
        skipAr = 'الكود بيستخدم كائن MediaQuery كله، مش حقل واحد.';
      }
      out.add(_issue(
        Rules.perf004,
        call.line,
        call.column,
        _lineText(call.line),
        fix: fix,
        detailEn: 'MediaQuery.of() subscribes to every field',
        detailAr: 'MediaQuery.of() بتربط بكل الحقول',
        skipEn: skipEn,
        skipAr: skipAr,
      ));
    }
    return out;
  }

  // PERF005 -----------------------------------------------------------------
  List<Issue> _checkEagerLists() {
    final out = <Issue>[];
    for (final call in calls) {
      final threshold = switch (call.name) {
        'ListView' => 10,
        'Column' => 20,
        _ => 0,
      };
      if (threshold == 0) continue;
      final children = _named(call.args, 'children');
      if (children is! ListLiteral) continue;
      if (children.elements.length < threshold) continue;
      out.add(_issue(
        Rules.perf005,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn:
            '${call.name} builds ${children.elements.length} children eagerly',
        detailAr:
            '${call.name} بتبني ${children.elements.length} عنصر من الأول',
      ));
    }
    return out;
  }

  // PERF006 -----------------------------------------------------------------
  static const Set<String> _scrollables = {
    'ListView',
    'GridView',
    'PageView',
    'SingleChildScrollView',
    'CustomScrollView',
  };

  List<Issue> _checkShrinkWrap() {
    final out = <Issue>[];
    for (final call in calls) {
      if (!_scrollables.contains(call.name)) continue;
      final shrink = _named(call.args, 'shrinkWrap');
      if (shrink == null || shrink.toSource() != 'true') continue;

      // Removing shrinkWrap is only safe when something above already bounds
      // the height; otherwise the list would be unbounded and throw.
      final parentCall = _enclosingCall(call.node);
      final parentName = parentCall == null ? null : _nodeCallName(parentCall);
      final bounded = parentName == 'Expanded' ||
          parentName == 'Flexible' ||
          parentName == 'ConstrainedBox' ||
          (parentName == 'SizedBox' &&
              _named(_nodeArgs(parentCall!), 'height') != null);

      Fix? fix;
      if (bounded) {
        final argNode = _namedArgNode(call.args, 'shrinkWrap');
        final edit =
            argNode == null ? null : _removeArgument(call.args!, argNode);
        if (edit != null) {
          fix = Fix(
            edits: [edit],
            summaryEn:
                'Removed shrinkWrap: true from ${call.name} inside $parentName',
            summaryAr: 'اتشال shrinkWrap: true من ${call.name} جوه $parentName',
          );
        }
      }

      out.add(_issue(
        Rules.perf006,
        call.line,
        call.column,
        _lineText(call.line),
        fix: fix,
        detailEn: '${call.name}(shrinkWrap: true)',
        detailAr: '${call.name}(shrinkWrap: true) بيبني كل العناصر مرة واحدة',
        skipEn: fix == null
            ? 'Nothing above this list bounds its height, so removing shrinkWrap would make it '
                'unbounded. Give it an Expanded, a SizedBox with a height, or a sliver first.'
            : null,
        skipAr: fix == null
            ? 'مفيش حاجة فوق القائمة بتحدد ارتفاعها، فشيل shrinkWrap هيخليها مفتوحة. '
                'حطها في Expanded أو SizedBox بارتفاع أو sliver الأول.'
            : null,
      ));
    }
    return out;
  }

  /// The widget call whose argument list contains [node], if any.
  AstNode? _enclosingCall(AstNode node) {
    AstNode? current = node.parent;
    while (current != null) {
      if (current is ArgumentList) {
        final holder = current.parent;
        if (holder is InstanceCreationExpression ||
            holder is MethodInvocation) {
          return holder;
        }
      }
      if (current is Statement) return null;
      current = current.parent;
    }
    return null;
  }

  // PERF007 -----------------------------------------------------------------
  List<Issue> _checkOpacity() {
    final out = <Issue>[];
    for (final call in calls) {
      if (call.name != 'Opacity') continue;
      final args = call.args;
      final opacity = _named(args, 'opacity');
      final child = _named(args, 'child');

      Fix? fix;
      String? skipEn;
      String? skipAr;
      final childExpr = child;
      final opacityText =
          (opacity is DoubleLiteral || opacity is IntegerLiteral)
              ? opacity!.toSource()
              : null;
      if (opacityText != null && childExpr != null) {
        final childName = _nodeCallName(childExpr);
        if (childName == 'Container' || childName == 'ColoredBox') {
          final color = _named(_nodeArgs(childExpr), 'color');
          if (color != null) {
            final childSource = childExpr.toSource();
            final rel = color.offset - childExpr.offset;
            final patched = childSource.replaceRange(
              rel,
              rel + (color.end - color.offset),
              '${color.toSource()}.withValues(alpha: $opacityText)',
            );
            fix = Fix(
              edits: [
                TextEdit(
                    call.node.offset, call.node.end - call.node.offset, patched)
              ],
              summaryEn:
                  'Replaced Opacity with ${color.toSource()}.withValues(alpha: $opacityText)',
              summaryAr:
                  'اتشالت Opacity واستخدم ${color.toSource()}.withValues(alpha: $opacityText)',
            );
          }
        }
      }
      if (fix == null) {
        skipEn =
            'Only an Opacity wrapping a Container or ColoredBox with a plain colour can be '
            'replaced without changing what is drawn.';
        skipAr =
            'بس Opacity اللي بتلف Container أو ColoredBox بلون صريح ينفع تتشال من غير ما الشكل يتغير.';
      }

      out.add(_issue(
        Rules.perf007,
        call.line,
        call.column,
        _lineText(call.line),
        fix: fix,
        detailEn: 'Opacity adds an offscreen layer',
        detailAr: 'Opacity بتضيف طبقة منفصلة',
        skipEn: skipEn,
        skipAr: skipAr,
      ));
    }
    return out;
  }

  // PERF008 -----------------------------------------------------------------
  static const Set<String> _syncIo = {
    'readAsStringSync',
    'readAsBytesSync',
    'readAsLinesSync',
    'writeAsStringSync',
    'writeAsBytesSync',
    'existsSync',
    'listSync',
    'deleteSync',
    'createSync',
    'openSync',
    'lengthSync',
    'statSync',
    'copySync',
    'renameSync',
  };

  List<Issue> _checkSyncIo() {
    final out = <Issue>[];
    for (final call in calls) {
      final method = call.name.split('.').last;
      if (!_syncIo.contains(method)) continue;
      out.add(_issue(
        Rules.perf008,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '${call.name} blocks the isolate that draws frames',
        detailAr: '${call.name} بيقفل الـisolate اللي بيرسم الفريمات',
      ));
    }
    return out;
  }

  // PERF009 -----------------------------------------------------------------
  static const Set<String> _networkCalls = {
    'http.get',
    'http.post',
    'http.put',
    'http.patch',
    'http.delete',
    'http.head',
    'http.read',
  };

  List<Issue> _checkNetworkTimeouts() {
    final out = <Issue>[];
    for (final call in calls) {
      final isNetwork = _networkCalls.contains(call.name) ||
          (call.targetName != null &&
              const {'dio', 'client', 'httpClient', '_dio'}
                  .contains(call.targetName) &&
              const {'get', 'post', 'put', 'delete', 'patch', 'fetch'}
                  .contains(call.name.split('.').last));
      if (!isNetwork) continue;
      // A .timeout(...) anywhere on the same statement counts.
      final statement = _statementOf(call.node);
      final text =
          statement == null ? call.node.toSource() : statement.toSource();
      if (text.contains('.timeout(')) continue;
      out.add(_issue(
        Rules.perf009,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '${call.name} has no timeout',
        detailAr: '${call.name} من غير مهلة',
      ));
    }
    return out;
  }

  // PERF010 -----------------------------------------------------------------
  List<Issue> _checkInitState() {
    final out = <Issue>[];
    final seenLines = <int>{};
    for (final call in calls) {
      if (call.methodName != 'initState') continue;
      final name = call.name;
      final hit = _heavy.contains(name) ||
          _heavySuffixes.any(name.endsWith) ||
          name.startsWith('http.') ||
          name.startsWith('Dio') ||
          _syncIo.contains(name.split('.').last);
      if (!hit) continue;
      if (!seenLines.add(call.line)) continue;
      out.add(_issue(
        Rules.perf010,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '$name runs before the first frame of this screen',
        detailAr: '$name بيتنفذ قبل أول فريم للشاشة',
      ));
    }
    return out;
  }

  // NATIVE001 ---------------------------------------------------------------
  List<Issue> _checkChannelCalls() {
    final out = <Issue>[];
    for (final call in calls) {
      final method = call.name.split('.').last;
      if (method != 'invokeMethod' &&
          method != 'invokeListMethod' &&
          method != 'invokeMapMethod') {
        continue;
      }
      if (call.methodName != 'build' && call.methodName != 'initState') {
        continue;
      }
      out.add(_issue(
        Rules.native001,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '${call.name} is called from ${call.methodName}()',
        detailAr: '${call.name} بتتنادى من ${call.methodName}()',
      ));
    }
    return out;
  }

  // NATIVE002 ---------------------------------------------------------------
  static const Set<String> _channelCtors = {
    'MethodChannel',
    'EventChannel',
    'BasicMessageChannel',
    'OptionalMethodChannel',
    'JSONMethodCodec',
  };

  List<Issue> _checkChannelSurface() {
    final out = <Issue>[];
    final seen = <String>{};
    for (final call in calls) {
      final base = call.name.split('.').first;
      if (!_channelCtors.contains(base)) continue;
      final nameArg = call.args?.arguments.isNotEmpty ?? false
          ? call.args!.arguments.first.toSource()
          : '';
      final key = '${call.name}:$nameArg';
      if (!seen.add(key)) continue;
      out.add(_issue(
        Rules.native002,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn:
            '${call.name}${nameArg.isEmpty ? '' : '($nameArg)'} leaves Dart',
        detailAr:
            '${call.name}${nameArg.isEmpty ? '' : '($nameArg)'} بيخرج بره Dart',
      ));
    }
    return out;
  }

  // DISK001 -----------------------------------------------------------------
  List<Issue> _checkCacheConfig() {
    final out = <Issue>[];
    final seenLines = <int>{};
    for (final call in calls) {
      if (!call.name.startsWith('CacheManager') && call.name != 'Config') {
        continue;
      }
      if (!seenLines.add(call.line)) continue;
      final statement = _statementOf(call.node);
      final text = statement?.toSource() ?? call.node.toSource();
      final compact = text.replaceAll(RegExp(r'\s+'), '');
      final hasObjects = compact.contains('maxNrOfCacheObjects:') &&
          !compact.contains('maxNrOfCacheObjects:null');
      final hasBytes = compact.contains('maxCacheSize:') &&
          !compact.contains('maxCacheSize:null');
      if (hasObjects || hasBytes) continue;
      out.add(_issue(
        Rules.disk001,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '${call.name} has no maxNrOfCacheObjects / maxCacheSize',
        detailAr: '${call.name} من غير maxNrOfCacheObjects / maxCacheSize',
      ));
    }
    return out;
  }

  // DISK002 -----------------------------------------------------------------
  List<Issue> _checkDocumentsWrites() {
    final out = <Issue>[];
    // Names that hold (or are built from) the documents directory. Two passes
    // so `final dir = await getApplicationDocumentsDirectory(); final f =
    // File('${dir.path}/x.json');` is followed all the way.
    final documentsNames = <String>{};
    for (final call in calls) {
      if (call.name != 'getApplicationDocumentsDirectory') continue;
      final statement = _statementOf(call.node);
      final text = statement?.toSource() ?? '';
      final match = RegExp(r'(?:final|var)\s+(\w+)\s*=').firstMatch(text);
      if (match != null) documentsNames.add(match.group(1)!);
    }
    if (documentsNames.isEmpty) return out;

    for (var pass = 0; pass < 2; pass++) {
      for (final call in calls) {
        final statement = _statementOf(call.node);
        if (statement == null) continue;
        final text = statement.toSource();
        final match = RegExp(r'^(?:final|var|late\s+final)?\s*(\w+)\s*=')
            .firstMatch(text.trim());
        if (match == null) continue;
        final name = match.group(1)!;
        if (documentsNames.contains(name)) continue;
        if (documentsNames.any(
            (d) => text.contains(RegExp(r'\b' + RegExp.escape(d) + r'\b')))) {
          documentsNames.add(name);
        }
      }
    }

    for (final call in calls) {
      final method = call.name.split('.').last;
      if (method != 'writeAsString' &&
          method != 'writeAsBytes' &&
          method != 'openWrite') {
        continue;
      }
      final target = call.targetName;
      if (target == null || !documentsNames.contains(target)) continue;
      out.add(_issue(
        Rules.disk002,
        call.line,
        call.column,
        _lineText(call.line),
        detailEn: '$target is built from the documents directory',
        detailAr: '$target مبني من مجلد documents',
      ));
    }
    return out;
  }

  // Helpers -----------------------------------------------------------------
  NamedExpression? _namedArgNode(ArgumentList? args, String name) {
    if (args == null) return null;
    for (final arg in args.arguments) {
      if (arg is! NamedExpression) continue;
      final src = arg.toSource();
      final colon = src.indexOf(':');
      if (colon <= 0) continue;
      if (src.substring(0, colon).trim() == name) return arg;
    }
    return null;
  }

  /// Deletes one named argument, taking the comma with it. When the argument
  /// sits on its own line, the whole line goes, so no blank line is left behind.
  TextEdit? _removeArgument(ArgumentList args, NamedExpression arg) {
    final lineStart =
        source.lastIndexOf('\n', arg.offset > 0 ? arg.offset - 1 : 0) + 1;
    final lineEnd = source.indexOf('\n', arg.end);
    final beforeOnLine = source.substring(lineStart, arg.offset).trim();
    final afterRaw = lineEnd < 0 ? '' : source.substring(arg.end, lineEnd);
    final afterOnLine = afterRaw.replaceAll(RegExp(r'^\s*,?\s*$'), '').trim();
    if (beforeOnLine.isEmpty && afterOnLine.isEmpty) {
      final end = lineEnd < 0 ? source.length : lineEnd + 1;
      return TextEdit(lineStart, end - lineStart, '');
    }
    var start = arg.offset;
    var i = start - 1;
    while (i >= 0 && ' \n\r\t'.contains(source[i])) {
      i--;
    }
    var end = arg.end;
    if (i >= 0 && source[i] == ',') {
      start = i;
    } else {
      var j = end;
      while (j < source.length && ' \n\r\t'.contains(source[j])) {
        j++;
      }
      if (j < source.length && source[j] == ',') end = j + 1;
    }
    return TextEdit(start, end - start, '');
  }

  Expression? _named(ArgumentList? args, String name) {
    if (args == null) return null;
    for (final arg in args.arguments) {
      if (arg is! NamedExpression) continue;
      final src = arg.toSource();
      final colon = src.indexOf(':');
      if (colon <= 0) continue;
      if (src.substring(0, colon).trim() == name) return arg.expression;
    }
    return null;
  }

  int? _literalInt(Expression? e) {
    if (e == null) return null;
    if (e is IntegerLiteral) return e.value;
    if (e is DoubleLiteral) return e.value.round();
    if (e is PrefixExpression && e.operator.lexeme == '-') return null;
    return null;
  }
}
