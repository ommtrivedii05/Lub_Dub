import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants/sensor_config.dart';
import '../../providers/device_providers.dart';
import '../../providers/ml_providers.dart';
import '../../providers/vitals_providers.dart';
import '../../services/classifier/ecg_ml_classifier.dart';
import '../../services/classifier/ecg_model.dart';

/// Live view of the ECG model: status, buffer fill, probabilities, timing and
/// the quality of the ESP32 link. Meant for testing the pipeline.
class MlDiagnosticsCard extends ConsumerWidget {
  const MlDiagnosticsCard({super.key});

  static String _status(MlStatus s) => switch (s) {
        MlStatus.modelNotLoaded => 'Model not loaded - rules are used',
        MlStatus.collecting => 'Collecting 10 s of ECG',
        MlStatus.running => 'Running (every 2 s)',
        MlStatus.checkElectrodes => 'Check electrodes',
        MlStatus.checkThePerson => 'No ECG signal - check the person',
      };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final diag = ref.watch(mlDiagnosticsProvider);
    // Rebuild with the 1 Hz packets so the link counters stay current.
    ref.watch(vitalsProvider.select((v) => v.latest?.timestamp));
    final link = ref.read(deviceControllerProvider.notifier).linkStats;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ValueListenableBuilder<MlSnapshot>(
          valueListenable: diag,
          builder: (context, snap, _) {
            final probs = snap.probabilities;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('ECG model diagnostics', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(_status(snap.status)),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: (snap.bufferSamples / SensorConfig.modelWindowSamples).clamp(0.0, 1.0),
                ),
                Text('Buffer ${snap.bufferSamples} / ${SensorConfig.modelWindowSamples} samples',
                    style: theme.textTheme.bodySmall),
                if (probs != null) ...[
                  const SizedBox(height: 12),
                  for (final c in EcgClass.values)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(children: [
                        SizedBox(width: 92, child: Text(c.name)),
                        Expanded(child: LinearProgressIndicator(value: probs[c.index])),
                        SizedBox(
                          width: 52,
                          child: Text('${(probs[c.index] * 100).toStringAsFixed(1)}%',
                              textAlign: TextAlign.end),
                        ),
                      ]),
                    ),
                  const SizedBox(height: 8),
                  Text('Predicted ${snap.predicted?.name}, shown ${snap.shown.name} '
                      '(after 2 / 3 confirmations)'),
                  Text('Inference ${snap.inferenceMs?.toStringAsFixed(1)} ms, ${snap.runs} runs',
                      style: theme.textTheme.bodySmall),
                ],
                const Divider(height: 24),
                Text('ESP32 link', style: theme.textTheme.titleSmall),
                Text('${link.frames} frames, ${link.badFrames} bad, '
                    '${link.droppedEcgSamples} ECG samples dropped '
                    '(${link.interpolatedEcgSamples} filled, ${link.ecgBreaks} breaks)',
                    style: theme.textTheme.bodySmall),
              ],
            );
          },
        ),
      ),
    );
  }
}
