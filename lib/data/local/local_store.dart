import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Small JSON files in the app's private folder.
///
/// Every call is guarded: a full disk or a damaged file must never stop
/// monitoring or an alarm, so failures are logged and otherwise ignored.
class LocalStore {
  LocalStore(this.directory);

  final Directory directory;

  File _file(String name) => File('${directory.path}/$name');

  /// The decoded content of [name], or null if missing or unreadable.
  T? read<T>(String name, T Function(dynamic json) decode) {
    try {
      final f = _file(name);
      if (!f.existsSync()) return null;
      return decode(jsonDecode(f.readAsStringSync()));
    } catch (e) {
      debugPrint('Could not read $name: $e');
      return null;
    }
  }

  /// Replaces [name]. Writes a temporary file first, so a crash mid-write
  /// leaves the old content in place.
  void write(String name, Object? value) =>
      _replace(name, () => jsonEncode(value));

  /// One JSON object per line. Damaged lines are skipped.
  List<T> readLines<T>(String name, T Function(Map<String, dynamic> json) decode) {
    final out = <T>[];
    try {
      final f = _file(name);
      if (!f.existsSync()) return out;
      for (final line in f.readAsLinesSync()) {
        if (line.isEmpty) continue;
        try {
          out.add(decode(jsonDecode(line) as Map<String, dynamic>));
        } catch (e) {
          debugPrint('Skipped a damaged line in $name: $e');
        }
      }
    } catch (e) {
      debugPrint('Could not read $name: $e');
    }
    return out;
  }

  void appendLine(String name, Object value) {
    try {
      directory.createSync(recursive: true);
      _file(name).writeAsStringSync('${jsonEncode(value)}\n',
          mode: FileMode.append, flush: true);
    } catch (e) {
      debugPrint('Could not save to $name: $e');
    }
  }

  void writeLines(String name, Iterable<Object> values) =>
      _replace(name, () => values.map((v) => '${jsonEncode(v)}\n').join());

  void _replace(String name, String Function() content) {
    try {
      directory.createSync(recursive: true);
      final tmp = _file('$name.tmp')..writeAsStringSync(content(), flush: true);
      tmp.renameSync(_file(name).path);
    } catch (e) {
      debugPrint('Could not save $name: $e');
    }
  }
}

/// Null keeps everything in memory (tests, or no writable folder).
final localStoreProvider = Provider<LocalStore?>((ref) => null);
