import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

VitalsPacket packet(int s, {int hr = 72, int spo2 = 98, double activity = 0.1, MotionData? motion}) {
  final ecg = [for (var i = 0; i < 250; i++) _normalEcg[(s * 250 + i) % _normalEcg.length]];
  return VitalsPacket(
    timestamp: _t0.add(Duration(seconds: s)),
    heartRate: hr,
    spo2: spo2,
    ecgSamples: ecg,
    motion: motion ?? MotionData(activityLevel: activity),
  );
}

void main() {
  final settings =
      jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
  final pre = EcgPreprocessor.fromSettings(settings);
  const rules = RuleBasedClassifier();

  late FusedClassifier clf;
  final packets = <VitalsPacket>[];

  /// Seconds 0..[to], all with the same vitals; returns the last assessment.
  RiskAssessment run(EcgClass c, int to,
      {int hr = 72, int spo2 = 98, double activity = 0.1, MotionData? motion}) {
    packets.clear();
    clf = FusedClassifier(ml: EcgMlClassifier(model: FakeModel(c), preprocessor: pre, fallback: rules), rules: rules);
    late RiskAssessment a;
    for (var s = 0; s <= to; s++) {
      packets.add(packet(s, hr: hr, spo2: spo2, activity: activity, motion: motion));
      a = clf.assess(VitalsWindow(packets.length > 12 ? packets.sublist(packets.length - 12) : List.of(packets)));
    }
    return a;
  }

  test('while the model warms up the rules decide', () {
    final a = run(EcgClass.emergency, 5, spo2: 85);
    expect(a.reasons.join(' '), contains('Collecting ECG'));
    expect(a.reasons.join(' '), contains('SpO2 85%'));
    expect(a.level, RiskLevel.warning);
  });

  test('model normal and normal vitals: normal', () {
    expect(run(EcgClass.normal, 13).level, RiskLevel.normal);
  });

  test('a confirmed ECG emergency is shown even when heart rate and SpO2 look fine', () {
    final a = run(EcgClass.emergency, 13);
    expect(a.level, RiskLevel.emergency);
    expect(a.reasons.first, startsWith('ECG model: emergency'));
  });

  test('low SpO2 raises the level although the model says normal', () {
    final a = run(EcgClass.normal, 13, spo2: 85);
    expect(a.level, RiskLevel.warning);
    expect(a.reasons.join(' '), contains('SpO2 85%'));
  });

  test('a confirmed ECG warning during strong movement is lowered to normal', () {
    final a = run(EcgClass.warning, 11, activity: 0.9);
    expect(a.level, RiskLevel.normal);
    expect(a.reasons.join(' '), contains('motion artifact'));
  });

  test('the same warning at rest is shown', () {
    expect(run(EcgClass.warning, 11).level, RiskLevel.warning);
  });

  test('an ECG emergency during strong movement is lowered to a warning, not ignored', () {
    final a = run(EcgClass.emergency, 13, activity: 0.9);
    expect(a.level, RiskLevel.warning);
    expect(a.reasons.join(' '), contains('lowered'));
  });

  test('movement never hides a low SpO2 finding', () {
    final a = run(EcgClass.warning, 11, activity: 0.9, spo2: 85);
    expect(a.level, RiskLevel.warning);
    expect(a.reasons.join(' '), contains('SpO2 85%'));
  });

  test('a fall alone is a warning', () {
    final a = run(EcgClass.normal, 13, motion: const MotionData(fallDetected: true, fallAgeSeconds: 5));
    expect(a.level, RiskLevel.warning);
    expect(a.reasons.join(' '), contains('Fall detected'));
  });

  test('a fall plus an abnormal ECG result is an emergency', () {
    final a = run(EcgClass.warning, 11, motion: const MotionData(fallDetected: true, fallAgeSeconds: 5));
    expect(a.level, RiskLevel.emergency);
    expect(a.reasons.join(' '), contains('Fall together with an abnormal ECG'));
  });

  test('an old fall is ignored', () {
    final a = run(EcgClass.warning, 11, motion: const MotionData(fallDetected: true, fallAgeSeconds: 600));
    expect(a.level, RiskLevel.warning);
  });

  test('reasons are not repeated', () {
    final a = run(EcgClass.emergency, 13, spo2: 85);
    expect(a.reasons.toSet().length, a.reasons.length);
  });
}
