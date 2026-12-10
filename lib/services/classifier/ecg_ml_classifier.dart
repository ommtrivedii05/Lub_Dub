import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../core/constants/sensor_config.dart';
import '../../data/models/risk_assessment.dart';
import 'ecg_model.dart';
import 'ecg_preprocessing.dart';
import 'risk_classifier.dart';

/// What the model is doing right now, for the diagnostics card.
enum MlStatus { modelNotLoaded, collecting, running, checkElectrodes, checkThePerson }

class MlSnapshot {
  const MlSnapshot({
    this.status = MlStatus.modelNotLoaded,
    this.bufferSamples = 0,
    this.probabilities,
    this.predicted,
    this.shown = RiskLevel.normal,
    this.inferenceMs,
    this.runs = 0,
    this.lastRun,
  });

  final MlStatus status;

  /// Samples in the rolling buffer (the model needs 2500).
  final int bufferSamples;

  /// Softmax output of the last run: normal, warning, emergency.
  final List<double>? probabilities;
  final EcgClass? predicted;

  /// Level after the confirmation rules.
  final RiskLevel shown;

  /// Preprocessing plus inference time of the last run.
  final double? inferenceMs;
  final int runs;
  final DateTime? lastRun;
}

/// Where the classifier reports what it does.
class MlDiagnostics extends ValueNotifier<MlSnapshot> {
  MlDiagnostics() : super(const MlSnapshot());
}

/// The ECG classifier from the ML team (docs/ML_MODEL.md).
///
/// Every second it is handed the latest vitals window. It appends the newest
/// packet's raw ECG to a rolling 2500-sample buffer and, once the buffer is full,
/// runs the model every 2 s. A verdict is only shown after it repeats:
/// EMERGENCY after 3 results in a row, WARNING after 2 (an emergency result also
/// counts towards warning). A disconnected ECG shows "check electrodes"; a flat
/// ECG with the leads on is "check the person" (emergency), as the ML team specifies. Until the model can run (not loaded, buffer filling) the
/// [fallback] classifier decides.
class EcgMlClassifier implements RiskClassifier {
  EcgMlClassifier({
    required this.model,
    this.preprocessor,
    required this.fallback,
    MlDiagnostics? diagnostics,
  }) : diagnostics = diagnostics ?? MlDiagnostics();

  /// Null while the model is still loading or failed to load.
  final EcgModel? model;
  final EcgPreprocessor? preprocessor;
  final RiskClassifier fallback;
  final MlDiagnostics diagnostics;

  static const int _windowSamples = SensorConfig.modelWindowSamples;

  final ListQueue<double> _buffer = ListQueue<double>();
  final List<EcgClass> _recent = [];
  DateTime? _lastPacket;
  DateTime? _lastRun;
  int _runs = 0;
  RiskAssessment _current = const RiskAssessment.normal();
  MlSnapshot _snap = const MlSnapshot();

  @override
  String get id => 'ml';

  /// What the model is doing now (current as of the last [assess] call).
  MlStatus get status => _snap.status;

  @override
  RiskAssessment assess(VitalsWindow window) {
    if (window.isEmpty) return const RiskAssessment.normal();
    final latest = window.latest;
    _ingest(window);

    final chest = latest.chestBand;
    final badLead = !chest.connected || chest.leadOff || chest.signalQuality < 0.3;
    if (badLead) {
      _resetResults();
      _publish(status: MlStatus.checkElectrodes);
      return const RiskAssessment(
        level: RiskLevel.normal,
        confidence: 0.5,
        reasons: ['Check electrodes - no usable ECG signal'],
      );
    }

    final m = model;
    final pre = preprocessor;
    if (m == null || pre == null) {
      _publish(status: MlStatus.modelNotLoaded);
      return _withNote(fallback.assess(window), 'ECG model not loaded - using rule-based fallback');
    }
    if (_buffer.length < _windowSamples) {
      _publish(status: MlStatus.collecting);
      final secs = (_buffer.length / SensorConfig.ecgSampleRate).floor();
      return _withNote(fallback.assess(window),
          'Collecting ECG for the model ($secs/${_windowSamples ~/ SensorConfig.ecgSampleRate} s) - using rules');
    }

    // Packets arrive about once a second with a little jitter; without a margin a packet a few
    // milliseconds early would push the next run to 3 s.
    final due = _lastRun == null ||
        latest.timestamp.difference(_lastRun!) >= SensorConfig.modelInterval - const Duration(milliseconds: 200);
    if (due) {
      _lastRun = latest.timestamp;
      if (_bufferStd() < SensorConfig.flatStdMv) {
        _flatLine(latest.timestamp);
      } else {
        _run(m, pre, latest.timestamp);
      }
    }
    return _current;
  }

  void _run(EcgModel m, EcgPreprocessor pre, DateTime now) {
    final sw = Stopwatch()..start();
    final input = pre.process(_buffer.toList(growable: false));
    final probs = softmax(m.logits(input));
    sw.stop();
    var best = 0;
    for (var i = 1; i < probs.length; i++) {
      if (probs[i] > probs[best]) best = i;
    }
    final predicted = EcgClass.values[best];
    _recent.add(predicted);
    if (_recent.length > SensorConfig.modelConfirmEmergency) _recent.removeAt(0);
    _runs++;

    final shown = _confirmed();
    final pct = (probs[best] * 100).round();
    _current = RiskAssessment(
      level: shown,
      confidence: probs[best],
      reasons: [
        'ECG model: ${predicted.name} $pct%',
        if (shown != _levelOf(predicted))
          'not yet confirmed (${_streak()} in a row)'
        else if (shown != RiskLevel.normal)
          'confirmed by ${_streak()} consecutive results',
      ],
    );
    _publish(
      status: MlStatus.running,
      probabilities: probs,
      predicted: predicted,
      shown: shown,
      inferenceMs: sw.elapsedMicroseconds / 1000,
      lastRun: now,
    );
  }

  /// The leads are attached but the ECG has no signal at all: the ML team's
  /// rule is "check the person", shown as an emergency straight away.
  void _flatLine(DateTime now) {
    _recent.clear();
    _current = const RiskAssessment(
      level: RiskLevel.emergency,
      confidence: 0.9,
      reasons: ['No heartbeat signal on the ECG - check the person'],
    );
    _publish(status: MlStatus.checkThePerson, shown: RiskLevel.emergency, lastRun: now);
  }

  /// EMERGENCY after 3 emergency results in a row, WARNING after 2 results of
  /// warning or worse, otherwise NORMAL.
  RiskLevel _confirmed() {
    bool lastAll(int n, bool Function(EcgClass) test) =>
        _recent.length >= n && _recent.sublist(_recent.length - n).every(test);
    if (lastAll(SensorConfig.modelConfirmEmergency, (c) => c == EcgClass.emergency)) {
      return RiskLevel.emergency;
    }
    if (lastAll(SensorConfig.modelConfirmWarning, (c) => c != EcgClass.normal)) {
      return RiskLevel.warning;
    }
    return RiskLevel.normal;
  }

  int _streak() {
    if (_recent.isEmpty) return 0;
    final last = _recent.last;
    var n = 0;
    for (var i = _recent.length - 1; i >= 0 && _recent[i] == last; i--) {
      n++;
    }
    return n;
  }

  static RiskLevel _levelOf(EcgClass c) => RiskLevel.values[c.index];

  /// Appends the newest packet's ECG to the rolling buffer. A packet without ECG
  /// (a gap in the stream) breaks the signal, so the buffer starts again.
  void _ingest(VitalsWindow window) {
    final p = window.latest;
    if (_lastPacket != null && !p.timestamp.isAfter(_lastPacket!)) return;
    _lastPacket = p.timestamp;
    if (p.ecgSamples.isEmpty) {
      _buffer.clear();
      _resetResults();
      return;
    }
    _buffer.addAll(p.ecgSamples);
    while (_buffer.length > _windowSamples) {
      _buffer.removeFirst();
    }
  }

  /// Standard deviation of the whole 10 s buffer, in mV.
  double _bufferStd() {
    if (_buffer.isEmpty) return double.infinity;
    var sum = 0.0;
    for (final v in _buffer) {
      sum += v;
    }
    final mean = sum / _buffer.length;
    var sq = 0.0;
    for (final v in _buffer) {
      sq += (v - mean) * (v - mean);
    }
    return math.sqrt(sq / _buffer.length);
  }

  void _resetResults() {
    _recent.clear();
    _lastRun = null;
    _current = const RiskAssessment.normal();
  }

  RiskAssessment _withNote(RiskAssessment a, String note) =>
      a.copyWith(reasons: [note, ...a.reasons]);

  void _publish({
    required MlStatus status,
    List<double>? probabilities,
    EcgClass? predicted,
    RiskLevel? shown,
    double? inferenceMs,
    DateTime? lastRun,
  }) {
    _snap = MlSnapshot(
      status: status,
      bufferSamples: _buffer.length,
      probabilities: probabilities ?? _snap.probabilities,
      predicted: predicted ?? _snap.predicted,
      shown: shown ?? _snap.shown,
      inferenceMs: inferenceMs ?? _snap.inferenceMs,
      runs: _runs,
      lastRun: lastRun ?? _snap.lastRun,
    );
    // Publishing runs inside a provider callback; defer so listeners never
    // rebuild while the provider graph is updating.
    final snap = _snap;
    Future.microtask(() => diagnostics.value = snap);
  }
}
