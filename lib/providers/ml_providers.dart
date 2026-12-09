import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/classifier/ecg_ml_classifier.dart';
import '../services/classifier/ecg_model.dart';
import '../services/classifier/onnx_model_loader.dart';
import '../services/classifier/ecg_preprocessing.dart';

const _modelAsset = 'assets/models/ecg_model.onnx';
const _settingsAsset = 'assets/models/model_settings.json';

/// The loaded ECG model and its preprocessing. [model] is null when the native
/// ONNX Runtime or the model file could not be loaded; the classifier then
/// falls back to the rules and says so.
class EcgMlRuntime {
  const EcgMlRuntime({this.model, this.preprocessor});
  final EcgModel? model;
  final EcgPreprocessor? preprocessor;
}

final ecgMlRuntimeProvider = FutureProvider<EcgMlRuntime>((ref) async {
  EcgPreprocessor? pre;
  EcgModel? model;
  try {
    final settings = jsonDecode(await rootBundle.loadString(_settingsAsset)) as Map<String, dynamic>;
    pre = EcgPreprocessor.fromSettings(settings);
    final bytes = (await rootBundle.load(_modelAsset)).buffer.asUint8List();
    model = loadOnnxEcgModel(bytes);
    ref.onDispose(model.dispose);
  } catch (e, st) {
    debugPrint('ECG model could not be loaded: $e\n$st');
  }
  return EcgMlRuntime(model: model, preprocessor: pre);
});

/// What the ECG classifier is doing; shown in Settings.
final mlDiagnosticsProvider = Provider<MlDiagnostics>((ref) {
  final d = MlDiagnostics();
  ref.onDispose(d.dispose);
  return d;
});
