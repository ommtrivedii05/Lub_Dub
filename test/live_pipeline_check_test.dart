// On-demand check of the whole pipeline with the REAL ECG model:
//
//   LD_LIBRARY_PATH=$(dirname $(find ~/.pub-cache -name 'libonnxruntime.so.1.15.1')) \
//   LIVE_PIPELINE=1 LIVE_SCENARIO=normal LIVE_SECONDS=26 LIVE_DROP=0 \
//   flutter test test/live_pipeline_check_test.dart
//
// mock ESP32 (WebSocket) -> Esp32WsSource -> rolling buffer -> preprocessing ->
// ONNX model -> confirmation rules. Prints latency, dropped samples and the
// level shown over time. The mock ECG is synthetic: it checks the plumbing and
// timing, not how the model does on real electrodes.
import 'dart:convert';
import 'dart:io';

import 'package:cardio_guard/data/models/vitals_packet.dart';
import 'package:cardio_guard/data/sources/esp32_ws_source.dart';
import 'package:cardio_guard/data/sources/mock_device_source.dart';
import 'package:cardio_guard/services/classifier/ecg_ml_classifier.dart';
import 'package:cardio_guard/services/classifier/onnx_ecg_model.dart';
import 'package:cardio_guard/services/classifier/ecg_preprocessing.dart';
import 'package:cardio_guard/services/classifier/risk_classifier.dart';
import 'package:cardio_guard/services/classifier/rule_based_classifier.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/mock_esp32_server.dart';

void main() {
  final env = Platform.environment;
  final enabled = env['LIVE_PIPELINE'] == '1';

  test('live pipeline: mock ESP32 -> app -> ONNX model', () async {
    final scenario = SimScenario.values.firstWhere(
      (s) => s.name == (env['LIVE_SCENARIO'] ?? 'normal'),
    );
    final seconds = int.parse(env['LIVE_SECONDS'] ?? '26');
    final drop = double.parse(env['LIVE_DROP'] ?? '0');

    final settings =
        jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
    final model = OnnxEcgModel.fromBytes(File('assets/models/ecg_model.onnx').readAsBytesSync());
    final clf = EcgMlClassifier(
      model: model,
      preprocessor: EcgPreprocessor.fromSettings(settings),
      fallback: const RuleBasedClassifier(),
    );
    final server = MockEsp32Server(port: 0, scenario: scenario, dropPercent: drop, seed: 3);
    await server.start();
    final src = Esp32WsSource(host: '127.0.0.1', port: server.boundPort);
    await src.connect();

    final window = <VitalsPacket>[];
    final rows = <String>[];
    var packets = 0;
    var emptyEcg = 0;
    final done = src.packets.take(seconds).forEach((p) {
      packets++;
      if (p.ecgSamples.isEmpty) emptyEcg++;
      window.add(p);
      if (window.length > 12) window.removeAt(0);
      final a = clf.assess(VitalsWindow(List.of(window)));
      rows.add('t=${packets.toString().padLeft(2)} s  ecg=${p.ecgSamples.length.toString().padLeft(3)}  '
          'level=${a.level.name.padRight(9)} ${a.reasons.isEmpty ? '' : a.reasons.first}');
    });
    await done.timeout(Duration(seconds: seconds + 15));
    await Future<void>.delayed(Duration.zero);
    final snap = clf.diagnostics.value;
    final st = src.stats;
    final report = StringBuffer()
      ..writeln('\n=== live pipeline: scenario ${scenario.name}, $seconds s, drop $drop% ===')
      ..writeAll(rows.map((r) => '$r\n'))
      ..writeln('model runs: ${snap.runs}, last inference ${snap.inferenceMs?.toStringAsFixed(1)} ms')
      ..writeln('last probabilities (normal/warning/emergency): '
          '${snap.probabilities?.map((p) => (p * 100).toStringAsFixed(1)).join(' / ')}')
      ..writeln('link: ${st.frames} frames, ${st.badFrames} bad, ${st.droppedEcgSamples} ECG samples dropped '
          '(${st.interpolatedEcgSamples} interpolated, ${st.ecgBreaks} breaks); '
          'server withheld ${server.framesDropped} ECG frames; $emptyEcg packets without ECG');
    // ignore: avoid_print
    print(report);

    expect(packets, seconds);
    await src.dispose();
    await server.stop();
    model.dispose();
  }, skip: enabled ? false : 'set LIVE_PIPELINE=1 to run (about 30 s, needs the ONNX library)');
}
