import 'dart:convert';
import 'dart:io';

import 'package:cardio_guard/data/models/vitals_packet.dart';
import 'package:cardio_guard/services/classifier/ecg_ml_classifier.dart';
import 'package:cardio_guard/services/classifier/ecg_model.dart';
import 'package:cardio_guard/services/classifier/onnx_ecg_model.dart';
import 'package:cardio_guard/services/classifier/ecg_preprocessing.dart';
import 'package:cardio_guard/services/classifier/risk_classifier.dart';
import 'package:cardio_guard/services/classifier/rule_based_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Runs the real model on the ML team's test vectors. It needs the native
/// ONNX Runtime library (the plugin ships it in linux/); when it cannot be
/// loaded (for example no LD_LIBRARY_PATH) the test is skipped, not failed.
///
///   LD_LIBRARY_PATH=$(dirname $(find ~/.pub-cache -name 'libonnxruntime.so.1.15.1')) flutter test
void main() {
  final settings =
      jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
  final vectors =
      (jsonDecode(File('test/fixtures/ecg_test_vectors.json').readAsStringSync()) as List<dynamic>)
          .cast<Map<String, dynamic>>();
  final pre = EcgPreprocessor.fromSettings(settings);

  OnnxEcgModel? model;
  String? skipReason;
  setUpAll(() {
    try {
      model = OnnxEcgModel.fromBytes(File('assets/models/ecg_model.onnx').readAsBytesSync());
    } catch (e) {
      skipReason = 'ONNX Runtime native library not available: $e';
    }
  });
  tearDownAll(() => model?.dispose());

  for (final v in vectors) {
    test('${v['kind']}: probabilities match the Python reference', () {
      if (model == null) {
        markTestSkipped(skipReason!);
        return;
      }
      final raw = [for (final x in v['raw_input_250hz_10s'] as List<dynamic>) (x as num).toDouble()];
      final probs = softmax(model!.logits(pre.process(raw)));
      final expected = [
        for (final x in v['expected_probs_normal_warning_emergency'] as List<dynamic>) (x as num).toDouble(),
      ];
      for (var i = 0; i < 3; i++) {
        expect(probs[i], closeTo(expected[i], 0.01), reason: '${v['kind']} class $i: $probs vs $expected');
      }
      final predicted = EcgClass.values[probs.indexOf(probs.reduce((a, b) => a > b ? a : b))];
      expect(predicted.name, v['expected_class']);
    });
  }

  test('rejects a window of the wrong length', () {
    if (model == null) {
      markTestSkipped(skipReason!);
      return;
    }
    expect(() => model!.logits(pre.process(List.filled(2500, 0.0)).sublist(0, 100)), throwsArgumentError);
  });

  // The whole app path: ten 1 s packets of the test signal -> rolling buffer ->
  // preprocessing -> ONNX model, compared with the Python probabilities.
  for (final v in vectors) {
    test('${v['kind']}: classifier fed by 1 s packets reproduces the Python probabilities', () async {
      if (model == null) {
        markTestSkipped(skipReason!);
        return;
      }
      final raw = [for (final x in v['raw_input_250hz_10s'] as List<dynamic>) (x as num).toDouble()];
      final clf = EcgMlClassifier(model: model, preprocessor: pre, fallback: const RuleBasedClassifier());
      final t0 = DateTime.utc(2026, 12, 10, 9);
      final packets = <VitalsPacket>[];
      for (var s = 0; s < 10; s++) {
        packets.add(VitalsPacket(
          timestamp: t0.add(Duration(seconds: s)),
          heartRate: 72,
          spo2: 98,
          ecgSamples: raw.sublist(s * 250, (s + 1) * 250),
        ));
        clf.assess(VitalsWindow(List.of(packets)));
      }
      await Future<void>.delayed(Duration.zero);
      final snap = clf.diagnostics.value;
      expect(snap.status, MlStatus.running);
      final expected = [
        for (final x in v['expected_probs_normal_warning_emergency'] as List<dynamic>) (x as num).toDouble(),
      ];
      for (var i = 0; i < 3; i++) {
        expect(snap.probabilities![i], closeTo(expected[i], 0.01));
      }
      expect(snap.predicted!.name, v['expected_class']);
      // Real-time budget: preprocessing + inference must be far below the 2 s interval.
      expect(snap.inferenceMs!, lessThan(500));
    });
  }
}
