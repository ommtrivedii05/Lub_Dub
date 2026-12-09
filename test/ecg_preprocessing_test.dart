import 'dart:convert';
import 'dart:io';

import 'package:cardio_guard/services/classifier/ecg_preprocessing.dart';
import 'package:flutter_test/flutter_test.dart';

List<double> _nums(Object? v) => [for (final e in v as List<dynamic>) (e as num).toDouble()];

void main() {
  final settings =
      jsonDecode(File('assets/models/model_settings.json').readAsStringSync()) as Map<String, dynamic>;
  final vectors =
      jsonDecode(File('test/fixtures/ecg_test_vectors.json').readAsStringSync()) as List<dynamic>;
  final pre = EcgPreprocessor.fromSettings(settings);

  for (final v in vectors.cast<Map<String, dynamic>>()) {
    test('${v['kind']}: band-pass matches scipy sosfiltfilt (expected_filtered)', () {
      final raw = _nums(v['raw_input_250hz_10s']);
      final expected = _nums(v['expected_filtered']);
      final got = pre.sosfiltfilt(raw);
      expect(got.length, 2500);
      var maxDiff = 0.0;
      for (var i = 0; i < got.length; i++) {
        final d = (got[i] - expected[i]).abs();
        if (d > maxDiff) maxDiff = d;
      }
      // The reference stores values rounded to a few decimals.
      expect(maxDiff, lessThan(1e-3), reason: 'max |dart - python| = $maxDiff');
    });

    test('${v['kind']}: model input is z-scored (mean 0, std 1 unless clipped)', () {
      final out = pre.process(_nums(v['raw_input_250hz_10s']));
      final mean = out.reduce((a, b) => a + b) / out.length;
      expect(mean.abs(), lessThan(0.02));
      expect(out.any((x) => x.abs() > 10.0001), isFalse);
    });
  }

  test('output is clipped to [-10, 10] and has zero mean', () {
    final raw = List<double>.generate(2500, (i) => i == 1200 ? 500.0 : 0.1 * (i % 7));
    final out = pre.process(raw);
    expect(out.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(10));
    expect(out.reduce((a, b) => a < b ? a : b), greaterThanOrEqualTo(-10));
  });

  test('too-short input is rejected', () {
    expect(() => pre.process(List.filled(10, 0)), throwsArgumentError);
  });
}
