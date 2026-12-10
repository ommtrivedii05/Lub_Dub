# ECG model (ONNX) in the app

The ML team's package (`ecg_model.onnx`, `model_settings.json`, `test_vectors.json`,
`reference_inference.py`) is wired in as Settings > Classifier source > **ECG model (ONNX, on the phone)**.

## Pipeline

```
ESP32 ECG frames (raw 250 Hz, mV)  ->  Esp32WsSource (attaches each second's ECG to the vitals packet,
                                       fills gaps up to 100 ms, breaks the signal on longer gaps)
  -> EcgMlClassifier (every 1 s call)
       1. rolling buffer of the last 2500 samples (10 s)
       2. every 2 s once the buffer is full:
            sosfiltfilt 0.5-40 Hz Butterworth (order 3)   EcgPreprocessor
            z-score of the window, clip to [-10, 10]
            ONNX Runtime, input "ecg" float32 [1,1,2500], output 3 logits   OnnxEcgModel
            softmax -> normal / warning / emergency
       3. confirmation: EMERGENCY after 3 emergency results in a row,
          WARNING after 2 results of warning-or-worse in a row, otherwise NORMAL
       4. lead-off, weak signal quality or a flat line -> "Check electrodes" instead of a class
  -> RiskNotifier -> AlertEngine (its own debounce still applies on top)
```

Until the buffer holds 10 s of ECG (and whenever the model cannot be loaded) the rule-based classifier
decides and the reason line says so. After an ECG gap or a lead-off, the window and the confirmation
counters start again.

Code: `lib/services/classifier/ecg_preprocessing.dart`, `ecg_model.dart`, `ecg_ml_classifier.dart`;
loading in `lib/providers/ml_providers.dart`; live numbers in Settings (ECG model diagnostics card).

## Combined mode: ECG model + vitals (recommended)

Settings > Classifier source offers two ECG options:

* **ECG model + vitals** (`FusedClassifier`): the ML team's alert logic (`final_status` in the updated
  `reference_inference.py`), ported exactly: the model's confirmed ECG verdict combined with SpO2, heart rate,
  motion and falls.
* **ECG model only**: the model decides alone (the rules are used only while it warms up or is missing).

The team's rules, with their thresholds:

| Situation | Result |
|---|---|
| ECG emergency (3 in a row), or a fall | **Emergency** |
| Flat ECG with the leads on ("check the person") | **Emergency**, immediately |
| SpO2 <= 91 together with a bad heart rate or an ECG warning | **Emergency** |
| SpO2 <= 91, or heart rate <= 40, or heart rate >= 131 | **Warning** |
| Electrodes off (lead-off) | "Check electrodes" (normal level), unless the rows above apply |
| ECG warning (2 in a row) | **Warning**, unless the person is moving heavily |
| Otherwise | Normal |

Details of the port:

* **Heavy motion** = the last 5 vitals packets in a row each have activity 0.6 or more. It cancels an ECG
  *warning* and the *high* heart-rate limit (131), nothing else. An ECG emergency is never lowered.
* **Flat line** = the standard deviation of the whole 10 s window is below 0.0037 mV. The team's limit is 5 raw
  ADC counts; the ESP32 sends millivolts (1 count = 0.000733 mV). It is checked every 2 s once the buffer is full.
* **SpO2 and heart rate** are used only when the wrist sensor has a usable signal (finger on). The thresholds are the
  team's fixed numbers, not the ones in Settings.
* **Falls** come from the chest unit's own detector (impact above 3 g, then lying and still). The team's script detects
  a fall in the app from the raw acceleration (impact above 2.5 g, still 12 s later); the app does not receive raw
  acceleration, so that variant is not ported. The Settings option to switch fall handling off still works.
* While the model is not running (loading, first 10 s, no ECG) the rule-based classifier decides alone.

## Checked against the Python reference

* `reference_inference.py` run on `test_vectors.json`: normal, warning, emergency, matching the expected probabilities.
* The Dart band-pass equals `scipy.signal.sosfiltfilt` (`expected_filtered`) to within 1e-3 on all 3 vectors
  (`test/ecg_preprocessing_test.dart`).
* Dart + ONNX Runtime 1.15.1 reproduce the expected probabilities within 0.01 and the expected class on
  all 3 vectors, directly and through the classifier fed with 1 s packets (`test/ecg_model_test.dart`).

The model tests need the native library the plugin ships for Linux:

```bash
export LD_LIBRARY_PATH=$(dirname $(find ~/.pub-cache -name 'libonnxruntime.so.1.15.1' | head -1))
flutter test
```

Without it those tests are skipped, not failed. GitHub Actions sets the variable itself.

## Trying the whole pipeline without hardware

```bash
LIVE_PIPELINE=1 LIVE_SCENARIO=fullEmergency LIVE_SECONDS=28 LIVE_DROP=0 \
  flutter test test/live_pipeline_check_test.dart
```

Mock ESP32 -> WebSocket -> app -> real model; prints the level per second, inference time and link
statistics. The mock ECG is synthetic, so this checks plumbing and timing, **not** accuracy on real electrodes.

## Limits that matter (from the ML team, and found while integrating)

* Trained on public PhysioNet data plus synthetic pad-like ECG, **not yet on our own pads**. On held-out
  test patients 22 % of normal windows were called warning and 3.1 % emergency; warning recall is 68 %.
  Expect false warnings on real pad data until it is retrained or recalibrated.
* "ECG model only" ignores heart rate, SpO2, motion and falls; "ECG model + vitals" adds them with the team's rules.
* It takes about 10 s of clean ECG before the first result and 6 more seconds to confirm an emergency
  (3 results, 2 s apart), so the first alert is at best ~15 s after the stream starts.
* Heavy packet loss keeps resetting the window, so the model never runs (rules decide). Tested: 5 % of ECG
  frames lost is fully recovered by interpolation; 30 % is not.
* The Android build of the `onnxruntime` plugin has not been exercised yet (CI builds the APK; install it
  on a phone to confirm the model loads: the diagnostics card says "Model not loaded" if not).
* Student prototype, not a medical device.
