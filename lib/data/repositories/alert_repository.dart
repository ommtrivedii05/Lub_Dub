import '../local/local_store.dart';
import '../models/alert_event.dart';
import '../models/risk_assessment.dart';
import '../sources/ecg_synthesizer.dart';

abstract class AlertRepository {
  /// Newest first.
  List<AlertEvent> all();
  void add(AlertEvent event);
  AlertEvent? byId(String id);
}

class InMemoryAlertRepository implements AlertRepository {
  /// Without a [store] alerts live only in memory.
  InMemoryAlertRepository({LocalStore? store, bool demo = true})
      : _store = store,
        _demo = demo {
    if (store == null) return;
    for (final mode in [true, false]) {
      _recorded[mode]!.addAll(store.readLines(_fileFor(mode), AlertEvent.fromJson));
    }
  }

  /// Oldest alerts are dropped beyond this; each carries 10 s of ECG.
  static const maxSaved = 200;

  final LocalStore? _store;
  bool _demo;

  /// Newest first, keyed by "is demo".
  final Map<bool, List<AlertEvent>> _recorded = {true: [], false: []};

  /// Made-up incidents, shown in demo mode only and never saved.
  final List<AlertEvent> _sample = [];

  static String _fileFor(bool demo) => demo ? 'alerts_demo.jsonl' : 'alerts.jsonl';

  void setDemo(bool demo) => _demo = demo;

  @override
  List<AlertEvent> all() => List.unmodifiable(_demo
      ? ([..._recorded[true]!, ..._sample]..sort((a, b) => b.time.compareTo(a.time)))
      : _recorded[false]!);

  @override
  void add(AlertEvent event) {
    final list = _recorded[_demo]!..insert(0, event);
    if (list.length > maxSaved) list.removeRange(maxSaved, list.length);
    _store?.writeLines(_fileFor(_demo), list.map((e) => e.toJson()));
  }

  @override
  AlertEvent? byId(String id) {
    for (final e in all()) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// A few past incidents so the Alerts screens have content in demo mode.
  void seedDemo(DateTime now) {
    List<double> strip(EcgRhythm r, int hr, int seed) {
      final s = EcgSynthesizer(seed: seed)
        ..rhythm = r
        ..heartRate = hr;
      return s.nextChunk(2500);
    }

    const home = GeoPoint(12.9716, 77.5946);
    final seeded = <AlertEvent>[
      AlertEvent(
        id: 'seed-3',
        time: now.subtract(const Duration(days: 9, hours: 2)),
        level: RiskLevel.emergency,
        stage: AlertStage.resolved,
        reasons: const ['HR 34 bpm, severe bradycardia', 'SpO2 84%, low', 'Fall detected 3 s ago'],
        ecgStrip: strip(EcgRhythm.bradycardia, 34, 3),
        location: home,
        notified: const ['Asha (daughter)', 'Dr. Rao'],
        outcome: AlertOutcome.resolved,
      ),
      AlertEvent(
        id: 'seed-2',
        time: now.subtract(const Duration(days: 9, hours: 2, minutes: 1)),
        level: RiskLevel.emergency,
        stage: AlertStage.dispatched,
        reasons: const ['HR 34 bpm, severe bradycardia', 'SpO2 84%, low', 'Fall detected 3 s ago'],
        ecgStrip: strip(EcgRhythm.bradycardia, 34, 3),
        location: home,
        notified: const ['Asha (daughter)', 'Dr. Rao'],
        outcome: AlertOutcome.dispatched,
      ),
      AlertEvent(
        id: 'seed-1',
        time: now.subtract(const Duration(days: 2, hours: 5)),
        level: RiskLevel.warning,
        stage: AlertStage.resolved,
        reasons: const ['HR 138 bpm, tachycardia'],
        ecgStrip: strip(EcgRhythm.tachycardia, 138, 1),
        location: home,
        outcome: AlertOutcome.cancelledByUser,
      ),
    ];
    _sample
      ..clear()
      ..addAll(seeded);
  }
}