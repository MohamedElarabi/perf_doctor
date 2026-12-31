import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../model/finding.dart';
import '../report/renderer.dart';
import '../util/localized.dart';

/// Reads the symbol file that `flutter build --split-debug-info` writes.
///
/// The file is an ELF image whose `.symtab` holds the real Dart and Flutter
/// function names with their addresses; an obfuscated build keeps those names
/// here and nowhere else. Without it a release crash report is a list of
/// addresses, which is why this exists.
///
/// Only the symbol table is read. The DWARF sections are ignored on purpose:
/// a name and an address are what a report needs, and DWARF line tables are a
/// much larger job with much less payoff here.
class SymbolTable {
  SymbolTable._(this.path, this.symbols, this.format);

  final String path;

  /// Address -> name, sorted by address.
  final List<SymbolEntry> symbols;

  /// What the file is: `elf64 little-endian` and so on.
  final String format;

  bool get isEmpty => symbols.isEmpty;

  static SymbolTable read(String path) {
    final bytes = File(path).readAsBytesSync();
    if (bytes.length < 64 ||
        bytes[0] != 0x7f ||
        bytes[1] != 0x45 ||
        bytes[2] != 0x4c ||
        bytes[3] != 0x46) {
      throw FormatException(
          '$path is not an ELF symbol file. Flutter writes app.android-arm64.symbols '
          'and similar files; pass one of those.');
    }
    final is64 = bytes[4] == 2;
    final little = bytes[5] == 1;
    final data = ByteData.sublistView(bytes);
    int u16(int o) => little
        ? data.getUint16(o, Endian.little)
        : data.getUint16(o, Endian.big);
    int u32(int o) => little
        ? data.getUint32(o, Endian.little)
        : data.getUint32(o, Endian.big);
    int u64(int o) => little
        ? data.getUint64(o, Endian.little)
        : data.getUint64(o, Endian.big);

    final shoff = is64 ? u64(0x28) : u32(0x20);
    final shentsize = u16(is64 ? 0x3a : 0x2e);
    final shnum = u16(is64 ? 0x3c : 0x30);
    final shstrndx = u16(is64 ? 0x3e : 0x32);

    List<({int name, int type, int offset, int size, int link, int entsize})>
        sections() {
      final out = <({
        int name,
        int type,
        int offset,
        int size,
        int link,
        int entsize
      })>[];
      for (var i = 0; i < shnum; i++) {
        final o = shoff + i * shentsize;
        if (is64) {
          out.add((
            name: u32(o),
            type: u32(o + 4),
            offset: u64(o + 0x18),
            size: u64(o + 0x20),
            link: u32(o + 0x28),
            entsize: u64(o + 0x38),
          ));
        } else {
          out.add((
            name: u32(o),
            type: u32(o + 4),
            offset: u32(o + 0x10),
            size: u32(o + 0x14),
            link: u32(o + 0x18),
            entsize: u32(o + 0x24),
          ));
        }
      }
      return out;
    }

    final secs = sections();
    String cstr(int base, int offset) {
      var end = base + offset;
      while (end < bytes.length && bytes[end] != 0) {
        end++;
      }
      return utf8.decode(bytes.sublist(base + offset, end),
          allowMalformed: true);
    }

    final shstr = secs[shstrndx];
    var symtab = -1;
    for (var i = 0; i < secs.length; i++) {
      final name = cstr(shstr.offset, secs[i].name);
      if (name == '.symtab') symtab = i;
    }
    if (symtab < 0) {
      throw FormatException(
          '$path has no .symtab section, so it carries no function names. Was it built '
          'without --split-debug-info?');
    }
    final table = secs[symtab];
    final strtab = secs[table.link];
    final entrySize = table.entsize == 0 ? (is64 ? 24 : 16) : table.entsize;
    final count = table.size ~/ entrySize;
    final symbols = <SymbolEntry>[];
    for (var i = 0; i < count; i++) {
      final o = table.offset + i * entrySize;
      final nameOffset = u32(o);
      final info = bytes[o + (is64 ? 4 : 12)];
      final value = is64 ? u64(o + 8) : u32(o + 4);
      final size = is64 ? u64(o + 16) : u32(o + 8);
      if (nameOffset == 0 || value == 0) continue;
      final type = info & 0xf;
      // 2 = STT_FUNC. Dart AOT functions are functions; data symbols are noise here.
      if (type != 2) continue;
      final name = cstr(strtab.offset, nameOffset);
      if (name.isEmpty) continue;
      symbols.add(SymbolEntry(address: value, size: size, name: name));
    }
    symbols.sort((a, b) => a.address.compareTo(b.address));
    return SymbolTable._(path, symbols,
        'elf${is64 ? 64 : 32} ${little ? 'little' : 'big'}-endian');
  }

  /// The function that owns [address]: the closest symbol at or below it that
  /// still covers the address, falling back to the closest symbol below.
  SymbolEntry? lookup(int address) {
    if (symbols.isEmpty) return null;
    var lo = 0;
    var hi = symbols.length - 1;
    var found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) ~/ 2;
      if (symbols[mid].address <= address) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found < 0) return null;
    final symbol = symbols[found];
    if (symbol.size > 0 && address >= symbol.address + symbol.size) {
      // Between functions: the previous name is the closest thing there is.
      return symbol;
    }
    return symbol;
  }

  /// Rewrites every `0x…` address in a stack trace with the function that owns
  /// it. Lines without an address are passed through untouched.
  String resolveStack(String text) {
    final addressPattern = RegExp(r'0x([0-9a-fA-F]{4,16})');
    return text.split('\n').map((line) {
      return line.replaceAllMapped(addressPattern, (match) {
        final address = int.parse(match.group(1)!, radix: 16);
        final symbol = lookup(address);
        if (symbol == null) return match.group(0)!;
        final offset = address - symbol.address;
        return '${symbol.name}+0x${offset.toRadixString(16)}';
      });
    }).join('\n');
  }

  Map<String, Object?> toJson() => {
        'file': path,
        'format': format,
        'symbols': symbols.length,
      };
}

class SymbolEntry {
  SymbolEntry({required this.address, required this.size, required this.name});

  final int address;
  final int size;
  final String name;

  String get hex => '0x${address.toRadixString(16).padLeft(8, '0')}';
}

/// The report for a symbolication run: what the file holds, and what each
/// address in the input resolved to.
Report symbolsReport({
  required SymbolTable table,
  required List<({int address, String? name})> resolved,
  String? stack,
  String? root,
}) {
  final misses = resolved.where((r) => r.name == null).length;
  return Report(
    command: 'symbols',
    titleEn: 'Symbols resolved',
    titleAr: 'الرموز اتحلّت',
    root: root,
    summary: [
      Loc('Symbol file: `${table.path}` (${table.format}, ${table.symbols.length} functions)',
          'ملف الرموز: `${table.path}` (${table.format}، ${table.symbols.length} دالة)'),
      Loc('Resolved: ${resolved.length - misses} of ${resolved.length} address(es)',
          'اتحلّ: ${resolved.length - misses} من ${resolved.length} عنوان'),
    ],
    findings: [
      for (final r in resolved.where((r) => r.name == null))
        Finding(
          id: 'SYM001',
          type: 'performance',
          severity: 'low',
          confidence: Confidence.proven,
          recommendation: Loc(
            'Address 0x${r.address.toRadixString(16)} is not covered by this symbol file. '
                'Either the build that produced it is not the build that produced the stack, or the '
                'address is in a plugin compiled elsewhere.',
            'العنوان 0x${r.address.toRadixString(16)} مش موجود في ملف الرموز ده. يا البناء اللي '
                'طلعه مش نفس البناء اللي طلع الـstack، يا العنوان في plugin اتبنى في مكان تاني.',
          ),
          evidence: {
            'title': Loc('Unresolved address', 'عنوان ماتحلّش'),
            'detail': Loc('0x${r.address.toRadixString(16)}',
                '0x${r.address.toRadixString(16)}'),
          },
        ),
    ],
    sections: [
      ReportSection(
        titleEn: 'Addresses',
        titleAr: 'العناوين',
        bodyEn: _resolvedTable(resolved, arabic: false),
        bodyAr: _resolvedTable(resolved, arabic: true),
      ),
      if (stack != null)
        ReportSection(
          titleEn: 'Symbolicated stack',
          titleAr: 'الـstack بعد حل الرموز',
          bodyEn: '```\n$stack\n```\n',
          bodyAr: '```\n$stack\n```\n',
        ),
    ],
    facts: {
      'file': table.path,
      'symbols': table.symbols.length,
      'resolved': resolved.length - misses,
      'unresolved': misses,
    },
    showFindingTable: false,
  );
}

String _resolvedTable(List<({int address, String? name})> resolved,
    {required bool arabic}) {
  final b = StringBuffer();
  b.writeln(arabic ? '| العنوان | الدالة |' : '| Address | Function |');
  b.writeln('|---|---|');
  for (final r in resolved) {
    b.writeln('| `0x${r.address.toRadixString(16)}` | '
        '${r.name == null ? (arabic ? 'مش موجود' : 'not in this file') : '`${r.name}`'} |');
  }
  return b.toString();
}
