import 'dart:math' as math;
import 'dart:typed_data';

/// Order of the model's three outputs (assets/models/model_settings.json).
enum EcgClass { normal, warning, emergency }

/// A model that maps one preprocessed 10 s ECG window to three logits.
abstract class EcgModel {
  /// [window] is float32 with [windowSamples] values.
  List<double> logits(Float32List window);

  void dispose();

  static const int windowSamples = 2500;
}

/// Softmax of [logits] (numerically stable).
List<double> softmax(List<double> logits) {
  final m = logits.reduce(math.max);
  final e = [for (final l in logits) math.exp(l - m)];
  final sum = e.reduce((a, b) => a + b);
  return [for (final v in e) v / sum];
}
