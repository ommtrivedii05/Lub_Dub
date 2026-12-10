import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cardio_guard/core/constants/sensor_config.dart';
import 'package:cardio_guard/data/models/band_status.dart';
import 'package:cardio_guard/data/models/risk_assessment.dart';
import 'package:cardio_guard/data/models/vitals_packet.dart';
import 'package:cardio_guard/services/classifier/ecg_ml_classifier.dart';
import 'package:cardio_guard/services/classifier/ecg_model.dart';
import 'package:cardio_guard/services/classifier/ecg_preprocessing.dart';
import 'package:cardio_guard/services/classifier/risk_classifier.dart';
import 'package:cardio_guard/services/classifier/rule_based_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Returns scripted classes, one per run, and remembers the inputs it was given.
class FakeModel implements EcgModel {
  FakeModel(this.script);
  final List<EcgClass> script;
  final inputs = <Float32List>[];
  int get runs => inputs.length;

  @override
  List<double> logits(Float32List window) {
    inputs.add(window);
    final c = script[math.min(inputs.length - 1, script.length - 1)];
    return [for (final k in EcgClass.values) k == c ? 6.0 : 0.0];
  }

  @override
  void dispose() {}
}

final _t0 = DateTime.utc(2026, 12, 10, 9);

/// 250 samples of a spiky 72 bpm-like signal.
List<double> ecgSecond(int second, {double amp = 1.0}) => List.generate(250, (i) {
      final n = second * 250 + i;
      return amp * (math.sin(2 * math.pi * n / 200) + (n % 200 == 0 ? 3 : 0)) + 0.01 * (n % 3);
    });

VitalsPacket packet(int second, {List<double>? ecg, BandStatus chest = const BandStatus()}) => VitalsPacket(
      timestamp: _t0.add(Duration(seconds: second)),
      heartRate: 72,
      spo2: 98,
      ecgSamples: ecg ?? ecgSecond(second),
      chestBand: chest,
    );

void main() {
  final settings =
      jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
  final pre = EcgPreprocessor.fromSettings(settings);
  const rules = RuleBasedClassifier();

  late FakeModel model;
  late EcgMlClassifier clf;
  final packets = <VitalsPacket>[];

  RiskAssessment feed(VitalsPacket p) {
    packets.add(p);
    return clf.assess(VitalsWindow(packets.length > 12 ? packets.sublist(packets.length - 12) : packets));
  }

  /// Feeds seconds [from] .. [to] inclusive and returns the last assessment.
  RiskAssessment feedSeconds(int from, int to) {
    late RiskAssessment a;
    for (var s = from; s <= to; s++) {
      a = feed(packet(s));
    }
    return a;
  }

  void make(List<EcgClass> script) {
    packets.clear();
    model = FakeModel(script);
    clf = EcgMlClassifier(model: model, preprocessor: pre, fallback: rules);
  }

  group('warm-up and scheduling', () {
    test('uses the rules and does not run the model until 10 s of ECG are collected', () {
      make([EcgClass.emergency]);
      final a = feedSeconds(0, 8); // 9 s = 2250 samples
      expect(model.runs, 0);
      expect(a.reasons.first, contains('Collecting ECG'));
      expect(a.reasons.first, contains('9/10'));
    });

    test('first run at 10 s, then one run every 2 s (not every second)', () {
      make([EcgClass.normal]);
      feedSeconds(0, 9);
      expect(model.runs, 1);
      feed(packet(10));
      expect(model.runs, 1);
      feed(packet(11));
      expect(model.runs, 2);
      feedSeconds(12, 15);
      expect(model.runs, 4);
    });

    test('the model gets exactly the last 2500 samples, band-passed and z-scored', () {
      make([EcgClass.normal]);
      feedSeconds(0, 11); // 12 s of data; the window is seconds 2..11
      final expected = pre.process([for (var s = 2; s <= 11; s++) ...ecgSecond(s)]);
      // The model ran at second 9 (first full window = seconds 0..9).
      final first = pre.process([for (var s = 0; s <= 9; s++) ...ecgSecond(s)]);
      expect(model.inputs.first.length, 2500);
      for (var i = 0; i < 2500; i += 97) {
        expect(model.inputs.first[i], closeTo(first[i], 1e-6));
      }
      // Second run at second 11 uses the rolling window 2..11.
      expect(model.inputs.length, 2);
      for (var i = 0; i < 2500; i += 97) {
        expect(model.inputs[1][i], closeTo(expected[i], 1e-6));
      }
    });
  });

  group('confirmation rules', () {
    test('WARNING only after 2 warning results in a row', () {
      make([EcgClass.warning]);
      var a = feedSeconds(0, 9); // run 1
      expect(a.level, RiskLevel.normal);
      expect(a.reasons.join(' '), contains('not yet confirmed'));
      a = feedSeconds(10, 11); // run 2
      expect(a.level, RiskLevel.warning);
      expect(a.reasons.join(' '), contains('confirmed'));
    });

    test('EMERGENCY only after 3 emergency results in a row', () {
      make([EcgClass.emergency]);
      var a = feedSeconds(0, 9); // run 1
      expect(a.level, RiskLevel.normal);
      a = feedSeconds(10, 11); // run 2: two emergencies already count as a warning
      expect(a.level, RiskLevel.warning);
      a = feedSeconds(12, 13); // run 3
      expect(a.level, RiskLevel.emergency);
    });

    test('a single odd result does not interrupt, a normal result clears the level', () {
      make([EcgClass.warning, EcgClass.warning, EcgClass.normal, EcgClass.warning, EcgClass.warning]);
      expect(feedSeconds(0, 9).level, RiskLevel.normal); // W
      expect(feedSeconds(10, 11).level, RiskLevel.warning); // W W
      expect(feedSeconds(12, 13).level, RiskLevel.normal); // W W N
      expect(feedSeconds(14, 15).level, RiskLevel.normal); // N W
      expect(feedSeconds(16, 17).level, RiskLevel.warning); // W W
    });

    test('confidence is the probability of the predicted class', () {
      make([EcgClass.warning]);
      final a = feedSeconds(0, 9);
      expect(a.confidence, greaterThan(0.9));
      expect(a.reasons.first, startsWith('ECG model: warning'));
    });
  });

  group('electrodes', () {
    test('lead-off shows check electrodes and the model is not used', () {
      make([EcgClass.emergency]);
      feedSeconds(0, 11);
      final runsBefore = model.runs;
      final a = feed(packet(12, chest: const BandStatus(leadOff: true)));
      expect(a.level, RiskLevel.normal);
      expect(a.reasons.single, contains('Check electrodes'));
      expect(model.runs, runsBefore);
    });

    test('a flat ECG with the leads on is "check the person", an emergency, once the window is full', () {
      make([EcgClass.normal]);
      late RiskAssessment a;
      for (var s = 0; s < 10; s++) {
        a = feed(packet(s, ecg: List.filled(250, 0.5)));
      }
      expect(a.level, RiskLevel.emergency);
      expect(a.reasons.single, contains('check the person'));
      expect(model.runs, 0);
    });

    test('the flat-line alarm clears when a real signal returns', () {
      make([EcgClass.normal]);
      for (var s = 0; s < 10; s++) {
        feed(packet(s, ecg: List.filled(250, 0.5)));
      }
      late RiskAssessment a;
      for (var s = 10; s < 22; s++) {
        a = feed(packet(s));
      }
      expect(a.level, RiskLevel.normal);
    });

    test('a weak chest-band signal quality shows check electrodes', () {
      make([EcgClass.normal]);
      final a = feed(packet(0, chest: const BandStatus(signalQuality: 0.1)));
      expect(a.reasons.single, contains('Check electrodes'));
    });

    test('after a lead-off the confirmation counters start again', () {
      make([EcgClass.warning]);
      feedSeconds(0, 9);
      feed(packet(10, chest: const BandStatus(leadOff: true)));
      // Back on: the very next run alone must not show a warning.
      final a = feed(packet(11));
      expect(a.level, RiskLevel.normal);
    });
  });

  group('stream gaps and missing model', () {
    test('a packet without ECG restarts the window', () {
      make([EcgClass.normal]);
      feedSeconds(0, 9);
      expect(model.runs, 1);
      final a = feed(packet(10, ecg: const []));
      expect(a.reasons.first, contains('Collecting ECG'));
      feedSeconds(11, 19); // only 9 s since the gap
      expect(model.runs, 1);
      feed(packet(20));
      expect(model.runs, 2);
    });

    test('no model: rules decide and the reason says so', () {
      packets.clear();
      clf = EcgMlClassifier(model: null, preprocessor: null, fallback: rules);
      final a = feed(packet(0));
      expect(a.reasons.first, contains('not loaded'));
    });

    test('the same packet is not appended twice', () {
      make([EcgClass.normal]);
      final p = packet(0);
      clf.assess(VitalsWindow([p]));
      clf.assess(VitalsWindow([p]));
      expect(clf.diagnostics.value.bufferSamples, 0); // published asynchronously
      return Future<void>.delayed(Duration.zero).then((_) {
        expect(clf.diagnostics.value.bufferSamples, 250);
      });
    });
  });

  test('diagnostics report probabilities, timing and run count', () async {
    make([EcgClass.warning]);
    feedSeconds(0, 9);
    await Future<void>.delayed(Duration.zero);
    final d = clf.diagnostics.value;
    expect(d.status, MlStatus.running);
    expect(d.runs, 1);
    expect(d.predicted, EcgClass.warning);
    expect(d.probabilities!.reduce((a, b) => a + b), closeTo(1, 1e-9));
    expect(d.inferenceMs, isNotNull);
    expect(d.bufferSamples, SensorConfig.modelWindowSamples);
  });
}
