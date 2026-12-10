import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/constants/sensor_config.dart';
import '../local/local_store.dart';
import '../models/health_log_entry.dart';
import '../models/risk_assessment.dart';
import '../models/vitals_packet.dart';

/// Fixed-size ring of ECG samples. Listeners are notified after each write,
/// so a CustomPainter can repaint without any widget rebuild.
class EcgRingBuffer extends ChangeNotifier {
  EcgRingBuffer([this.capacity = SensorConfig.ecgBufferSamples])
      : _data = List<double>.filled(capacity, 0);

  final int capacity;
  final List<double> _data;
  int _head = 0;
  int _count = 0;

  int get length => _count;

  void write(List<double> samples) {
    for (final s in samples) {
      _data[_head] = s;
      _head = (_head + 1) % capacity;
    }
    _count = min(capacity, _count + samples.length);
    notifyListeners();
  }

  /// Sample [i] counted from the oldest (0) to the newest (length - 1).
  double at(int i) => _data[(_head - _count + i + capacity * 2) % capacity];

  /// The last [n] samples (or fewer), oldest first.
  List<double> last(int n) {
    final take = min(n, _count);
    return [for (var i = _count - take; i < _count; i++) at(i)];
  }

  void clear() {
    _head = 0;
    _count = 0;
    notifyListeners();
  }
}

abstract class VitalsRepository {
  EcgRingBuffer get ecgBuffer;
  VitalsPacket? get latest;
  void addPacket(VitalsPacket packet);

  /// Recent packets, oldest first.
  List<VitalsPacket> window(int seconds);

  List<HealthLogEntry> get log;
  void addLog(HealthLogEntry entry);
  void prune(DateTime cutoff);
}

class InMemoryVitalsRepository implements VitalsRepository {
  @override
  final EcgRingBuffer ecgBuffer = EcgRingBuffer();

  /// Without a [store] the log lives only in memory. Saved entries older than
  /// [keep] are dropped on load.
  InMemoryVitalsRepository({LocalStore? store, bool demo = true, Duration? keep})
      : _store = store,
        _demo = demo {
    if (store == null) return;
    for (final mode in [true, false]) {
      final saved = store.readLines(_fileFor(mode), HealthLogEntry.fromJson);
      if (keep != null) {
        final cutoff = DateTime.now().subtract(keep);
        saved.removeWhere((e) => e.time.isBefore(cutoff));
        // Also clears out old and damaged lines on disk.
        store.writeLines(_fileFor(mode), saved.map((e) => e.toJson()));
      }
      _recorded[mode]!.addAll(saved);
    }
  }

  final LocalStore? _store;
  bool _demo;
  final List<VitalsPacket> _packets = [];

  /// Readings recorded by the app, kept apart so simulated ones never show up
  /// as real history. Keyed by "is demo".
  final Map<bool, List<HealthLogEntry>> _recorded = {true: [], false: []};

  /// Made-up history, shown in demo mode only and never saved.
  final List<HealthLogEntry> _sample = [];

  static String _fileFor(bool demo) =>
      demo ? 'history_demo.jsonl' : 'history.jsonl';

  void setDemo(bool demo) {
    if (demo == _demo) return;
    _demo = demo;
    _packets.clear();
    ecgBuffer.clear();
  }

  @override
  VitalsPacket? get latest => _packets.isEmpty ? null : _packets.last;

  @override
  void addPacket(VitalsPacket packet) {
    _packets.add(packet);
    if (_packets.length > 120) _packets.removeRange(0, _packets.length - 120);
  }

  @override
  List<VitalsPacket> window(int seconds) => _packets.length <= seconds
      ? List.unmodifiable(_packets)
      : List.unmodifiable(_packets.sublist(_packets.length - seconds));

  @override
  List<HealthLogEntry> get log {
    if (!_demo) return List.unmodifiable(_recorded[false]!);
    return List.unmodifiable(
        [..._sample, ..._recorded[true]!]..sort((a, b) => a.time.compareTo(b.time)));
  }

  @override
  void addLog(HealthLogEntry entry) {
    _recorded[_demo]!.add(entry);
    _store?.appendLine(_fileFor(_demo), entry.toJson());
  }

  @override
  void prune(DateTime cutoff) {
    for (final list in [_sample, ..._recorded.values]) {
      list.removeWhere((e) => e.time.isBefore(cutoff));
    }
  }

  /// Fills the log with 30 days of plausible demo history: 5-minute
  /// resolution for the last two days and 30-minute before that.
  void seedDemoHistory(DateTime now, {int days = 30, int seed = 42}) {
    final rng = Random(seed);
    final start = now.subtract(Duration(days: days));
    final fine = now.subtract(const Duration(days: 2));
    var t = start;
    while (t.isBefore(now)) {
      final hour = t.hour + t.minute / 60;
      // Circadian rhythm: lower overnight, higher in the afternoon.
      final base = 68 + 8 * sin((hour - 9) / 24 * 2 * pi);
      final active = hour > 8 && hour < 20 && rng.nextDouble() < 0.18;
      double hr = base + (active ? 25 + rng.nextInt(20) : 0) + rng.nextInt(5) - 2;
      var spo2 = 97 + rng.nextInt(3) - (rng.nextDouble() < 0.03 ? 6 : 0);
      var level = RiskLevel.normal;
      if (rng.nextDouble() < 0.004) {
        hr = 128.0 + rng.nextInt(12);
        level = RiskLevel.warning;
      }
      if (spo2 < 92) level = RiskLevel.warning;
      // One emergency blip nine days ago.
      if (now.difference(t).inDays == 9 && t.hour == 15 && t.minute == 0) {
        hr = 34.0;
        spo2 = 84;
        level = RiskLevel.emergency;
      }
      _sample.add(HealthLogEntry(
        time: t,
        heartRate: hr.round(),
        spo2: spo2,
        level: level,
        activityLevel: active ? 0.7 : 0.1,
        note: level == RiskLevel.emergency ? 'Alert dispatched' : '',
      ));
      t = t.add(t.isBefore(fine) ? const Duration(minutes: 30) : const Duration(minutes: 5));
    }
  }
}