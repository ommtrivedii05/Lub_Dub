import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cardio_guard/data/models/band_status.dart';
import 'package:cardio_guard/data/models/motion_data.dart';
import 'package:cardio_guard/data/models/risk_assessment.dart';
import 'package:cardio_guard/data/models/vitals_packet.dart';
import 'package:cardio_guard/services/classifier/ecg_ml_classifier.dart';
import 'package:cardio_guard/services/classifier/ecg_model.dart';
import 'package:cardio_guard/services/classifier/ecg_preprocessing.dart';
import 'package:cardio_guard/services/classifier/fused_classifier.dart';
import 'package:cardio_guard/services/classifier/risk_classifier.dart';
import 'package:cardio_guard/services/classifier/rule_based_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeModel implements EcgModel {
  FakeModel(this.c);
  final EcgClass c;
  @override
  List<double> logits(Float32List window) => [for (final k in EcgClass.values) k == c ? 6.0 : 0.0];
  @override
  void dispose() {}
}

final _t0 = DateTime.utc(2026, 12, 10, 9);

/// A realistic normal ECG (the ML team's normal test vector), repeated as needed.
final List<double> _normalEcg = [
  for (final v in (jsonDecode(File('test/fixtures/ecg_test_vectors.json').readAsStringSync()) as List<dynamic>)
      .firstWhere((v) => (v as Map<String, dynamic>)['kind'] == 'normal')['raw_input_250hz_10s'] as List<dynamic>)
    (v as num).toDouble(),
];

VitalsPacket packet(int s,
    {int hr = 72,
    int spo2 = 98,
    double activity = 0.1,
    MotionData? motion,
    bool flat = false,
    BandStatus chest = const BandStatus(),
    BandStatus wrist = const BandStatus()}) {
  final ecg = flat
      ? List.filled(250, 0.5)
      : [for (var i = 0; i < 250; i++) _normalEcg[(s * 250 + i) % _normalEcg.length]];
  return VitalsPacket(
    timestamp: _t0.add(Duration(seconds: s)),
    heartRate: hr,
    spo2: spo2,
    ecgSamples: ecg,
    motion: motion ?? MotionData(activityLevel: activity),
    chestBand: chest,
    wristBand: wrist,
  );
}

void main() {
  final settings =
      jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
  final pre = EcgPreprocessor.fromSettings(settings);
  const rules = RuleBasedClassifier();

  final packets = <VitalsPacket>[];

  /// Seconds 0..[to] with the same vitals; returns the last assessment.
  RiskAssessment run(EcgClass c, int to,
      {int hr = 72,
      int spo2 = 98,
      double activity = 0.1,
      MotionData? motion,
      bool flat = false,
      BandStatus chest = const BandStatus(),
      BandStatus wrist = const BandStatus()}) {
    packets.clear();
    final clf = FusedClassifier(
        ml: EcgMlClassifier(model: FakeModel(c), preprocessor: pre, fallback: rules), rules: rules);
    late RiskAssessment a;
    for (var s = 0; s <= to; s++) {
      packets.add(packet(s,
          hr: hr, spo2: spo2, activity: activity, motion: motion, flat: flat, chest: chest, wrist: wrist));
      a = clf.assess(VitalsWindow(packets.length > 12 ? packets.sublist(packets.length - 12) : List.of(packets)));
    }
    return a;
  }

  // The model runs at second 9, 11, 13: a warning is confirmed at 11, an emergency at 13.
  const warnAt = 11, emergAt = 13;

  test('while the model warms up the rules decide', () {
    final a = run(EcgClass.emergency, 5, spo2: 85);
    expect(a.reasons.join(' '), contains('Collecting ECG'));
    expect(a.reasons.join(' '), contains('SpO2 85%'));
  });

  group('ECG model verdicts', () {
    test('normal ECG, normal vitals: normal', () {
      expect(run(EcgClass.normal, warnAt).level, RiskLevel.normal);
    });

    test('a confirmed ECG warning at rest is a warning', () {
      expect(run(EcgClass.warning, warnAt).level, RiskLevel.warning);
    });

    test('a confirmed ECG emergency is an emergency', () {
      final a = run(EcgClass.emergency, emergAt);
      expect(a.level, RiskLevel.emergency);
      expect(a.reasons.first, startsWith('ECG model: emergency'));
    });

    test('an ECG warning during heavy motion is ignored', () {
      final a = run(EcgClass.warning, warnAt, activity: 0.9);
      expect(a.level, RiskLevel.normal);
      expect(a.reasons.join(' '), contains('motion artifact'));
    });

    test('an ECG emergency stays an emergency during heavy motion', () {
      expect(run(EcgClass.emergency, emergAt, activity: 0.9).level, RiskLevel.emergency);
    });

    test('motion is "heavy" only after 5 strong packets in a row', () {
      // At second 11 there are 12 packets; make only the last 3 strong.
      packets.clear();
      final clf = FusedClassifier(
          ml: EcgMlClassifier(model: FakeModel(EcgClass.warning), preprocessor: pre, fallback: rules),
          rules: rules);
      late RiskAssessment a;
      for (var s = 0; s <= warnAt; s++) {
        packets.add(packet(s, activity: s >= warnAt - 2 ? 0.9 : 0.1));
        a = clf.assess(VitalsWindow(List.of(packets)));
      }
      expect(a.level, RiskLevel.warning);
    });
  });

  group('flat line and electrodes', () {
    test('flat ECG with the leads on: emergency, "check the person"', () {
      final a = run(EcgClass.normal, 9, flat: true);
      expect(a.level, RiskLevel.emergency);
      expect(a.reasons.join(' '), contains('check the person'));
    });

    test('lead-off: check electrodes, not an alarm', () {
      final a = run(EcgClass.emergency, warnAt, chest: const BandStatus(leadOff: true));
      expect(a.level, RiskLevel.normal);
      expect(a.reasons.join(' '), contains('Check electrodes'));
    });

    test('lead-off does not hide low SpO2', () {
      final a = run(EcgClass.normal, warnAt, chest: const BandStatus(leadOff: true), spo2: 88);
      expect(a.level, RiskLevel.warning);
    });
  });

  group('SpO2 and heart rate (ML team thresholds)', () {
    test('SpO2 91 or less alone: warning; 92: normal', () {
      expect(run(EcgClass.normal, warnAt, spo2: 91).level, RiskLevel.warning);
      expect(run(EcgClass.normal, warnAt, spo2: 92).level, RiskLevel.normal);
    });

    test('low SpO2 with an ECG warning: emergency', () {
      expect(run(EcgClass.warning, warnAt, spo2: 90).level, RiskLevel.emergency);
    });

    test('low SpO2 with a bad heart rate: emergency', () {
      expect(run(EcgClass.normal, warnAt, spo2: 90, hr: 38).level, RiskLevel.emergency);
    });

    test('heart rate 40 or less: warning; 41: normal', () {
      expect(run(EcgClass.normal, warnAt, hr: 40).level, RiskLevel.warning);
      expect(run(EcgClass.normal, warnAt, hr: 41).level, RiskLevel.normal);
    });

    test('heart rate 131 or more at rest: warning; during heavy motion: ignored', () {
      expect(run(EcgClass.normal, warnAt, hr: 131).level, RiskLevel.warning);
      expect(run(EcgClass.normal, warnAt, hr: 130).level, RiskLevel.normal);
      expect(run(EcgClass.normal, warnAt, hr: 150, activity: 0.9).level, RiskLevel.normal);
    });

    test('a very low heart rate counts even during heavy motion', () {
      expect(run(EcgClass.normal, warnAt, hr: 35, activity: 0.9).level, RiskLevel.warning);
    });

    test('wrist readings are ignored when the finger is off', () {
      final a = run(EcgClass.normal, warnAt, spo2: 80, wrist: const BandStatus(fingerOff: true));
      expect(a.level, RiskLevel.normal);
    });
  });

  group('falls', () {
    test('a fall is an emergency', () {
      final a = run(EcgClass.normal, warnAt, motion: const MotionData(fallDetected: true, fallAgeSeconds: 5));
      expect(a.level, RiskLevel.emergency);
      expect(a.reasons.join(' '), contains('Fall detected'));
    });

    test('an old fall (over 60 s) is ignored', () {
      final a = run(EcgClass.normal, warnAt, motion: const MotionData(fallDetected: true, fallAgeSeconds: 600));
      expect(a.level, RiskLevel.normal);
    });
  });

  test('reasons are not repeated', () {
    final a = run(EcgClass.emergency, emergAt, spo2: 85);
    expect(a.reasons.toSet().length, a.reasons.length);
  });
}
