import 'dart:math' as math;
import 'dart:typed_data';

/// Preprocessing the ECG model was trained with (assets/models/model_settings.json):
/// zero-phase Butterworth band-pass (`sosfiltfilt`), z-score of the whole window, clip.
///
/// The filter is a port of `scipy.signal.sosfiltfilt`: odd edge extension of
/// `padlen` samples, initial state from `sosfilt_zi`, one forward and one backward pass.
class EcgPreprocessor {
  EcgPreprocessor(List<List<double>> sos, {this.clip = 10.0})
      : _sos = [for (final s in sos) List<double>.unmodifiable(s)] {
    for (final s in _sos) {
      if (s.length != 6) throw ArgumentError('each SOS section needs 6 coefficients');
      if (s[3] != 1.0) throw ArgumentError('SOS a0 must be 1');
    }
    _zi = _sosfiltZi();
    var zeros = math.min(
      _sos.where((s) => s[2] == 0).length,
      _sos.where((s) => s[5] == 0).length,
    );
    _padlen = 3 * (2 * _sos.length + 1 - zeros);
  }

  factory EcgPreprocessor.fromSettings(Map<String, dynamic> settings) {
    final sos = [
      for (final row in settings['bandpass_sos'] as List<dynamic>)
        [for (final v in row as List<dynamic>) (v as num).toDouble()],
    ];
    return EcgPreprocessor(sos);
  }

  final List<List<double>> _sos;
  final double clip;
  late final List<List<double>> _zi;
  late final int _padlen;

  /// Band-pass, z-score and clip [raw]; returns the model input.
  Float32List process(List<double> raw) {
    final f = sosfiltfilt(raw);
    final n = f.length;
    var mean = 0.0;
    for (final v in f) {
      mean += v;
    }
    mean /= n;
    var varSum = 0.0;
    for (final v in f) {
      varSum += (v - mean) * (v - mean);
    }
    final std = math.sqrt(varSum / n); // population std, like numpy
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = ((f[i] - mean) / (std + 1e-8)).clamp(-clip, clip).toDouble();
    }
    return out;
  }

  /// Zero-phase filtering, equivalent to `scipy.signal.sosfiltfilt(sos, x)`.
  List<double> sosfiltfilt(List<double> x) {
    if (x.length <= _padlen) {
      throw ArgumentError('need more than $_padlen samples, got ${x.length}');
    }
    final n = x.length;
    // Odd extension at both ends.
    final ext = List<double>.filled(n + 2 * _padlen, 0);
    for (var i = 0; i < _padlen; i++) {
      ext[i] = 2 * x[0] - x[_padlen - i];
      ext[_padlen + n + i] = 2 * x[n - 1] - x[n - 2 - i];
    }
    for (var i = 0; i < n; i++) {
      ext[_padlen + i] = x[i];
    }
    final forward = _sosfilt(ext, scale: ext.first);
    final reversed = forward.reversed.toList();
    final back = _sosfilt(reversed, scale: forward.last).reversed.toList();
    return back.sublist(_padlen, _padlen + n);
  }

  /// Cascade of second-order sections, direct form II transposed, with the
  /// steady-state initial conditions scaled by [scale] (scipy `zi * x0`).
  List<double> _sosfilt(List<double> x, {required double scale}) {
    var data = x;
    for (var s = 0; s < _sos.length; s++) {
      final b0 = _sos[s][0], b1 = _sos[s][1], b2 = _sos[s][2];
      final a1 = _sos[s][4], a2 = _sos[s][5];
      var z0 = _zi[s][0] * scale;
      var z1 = _zi[s][1] * scale;
      final y = List<double>.filled(data.length, 0);
      for (var i = 0; i < data.length; i++) {
        final xi = data[i];
        final yi = b0 * xi + z0;
        z0 = b1 * xi - a1 * yi + z1;
        z1 = b2 * xi - a2 * yi;
        y[i] = yi;
      }
      data = y;
    }
    return data;
  }

  /// `scipy.signal.sosfilt_zi`: steady-state response to a unit step, per section.
  List<List<double>> _sosfiltZi() {
    final zi = <List<double>>[];
    var scale = 1.0;
    for (final s in _sos) {
      final b0 = s[0], b1 = s[1], b2 = s[2], a1 = s[4], a2 = s[5];
      // lfilter_zi for a 2nd-order section (a0 = 1).
      final bb0 = b1 - a1 * b0;
      final bb1 = b2 - a2 * b0;
      final z0 = (bb0 + bb1) / (1 + a1 + a2);
      final z1 = (1 + a1) * z0 - bb0;
      zi.add([scale * z0, scale * z1]);
      scale *= (b0 + b1 + b2) / (1 + a1 + a2);
    }
    return zi;
  }
}
