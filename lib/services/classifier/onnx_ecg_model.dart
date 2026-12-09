import 'dart:typed_data';

import 'package:onnxruntime/onnxruntime.dart';

import 'ecg_model.dart';

/// `ecg_model.onnx` run with ONNX Runtime: input `ecg` [1,1,2500] float32,
/// output `logits` [1,3].
class OnnxEcgModel implements EcgModel {
  OnnxEcgModel._(this._session, this._options);

  /// Throws if the native ONNX Runtime library cannot be loaded or the model is invalid.
  factory OnnxEcgModel.fromBytes(Uint8List bytes) {
    OrtEnv.instance.init();
    final options = OrtSessionOptions()
      ..setIntraOpNumThreads(1)
      ..setInterOpNumThreads(1);
    try {
      return OnnxEcgModel._(OrtSession.fromBuffer(bytes, options), options);
    } catch (_) {
      options.release();
      rethrow;
    }
  }

  final OrtSession _session;
  final OrtSessionOptions _options;

  @override
  List<double> logits(Float32List window) {
    if (window.length != EcgModel.windowSamples) {
      throw ArgumentError('expected ${EcgModel.windowSamples} samples, got ${window.length}');
    }
    final input = OrtValueTensor.createTensorWithDataList(window, [1, 1, EcgModel.windowSamples]);
    final runOptions = OrtRunOptions();
    List<OrtValue?>? outputs;
    try {
      outputs = _session.run(runOptions, {'ecg': input});
      final value = outputs.first?.value;
      if (value is! List || value.isEmpty || value.first is! List) {
        throw StateError('unexpected model output: $value');
      }
      return [for (final v in value.first as List) (v as num).toDouble()];
    } finally {
      input.release();
      runOptions.release();
      outputs?.forEach((o) => o?.release());
    }
  }

  @override
  void dispose() {
    _session.release();
    _options.release();
  }
}
