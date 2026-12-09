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

## Combined mode: ECG model + rules (recommended)

Settings > Classifier source offers two ECG options:

* **ECG model + rules** (`FusedClassifier`): the model judges the ECG, the rule classifier judges heart rate,
  SpO2, motion, falls and electrode state, and the shown level is the **worse of the two**.
* **ECG model only**: the model decides alone; heart rate, SpO2, motion and falls are ignored (the rules are used
  only while the model warms up or is missing).

Fusion rules:

| Situation | Result |
|---|---|
| Model not running (loading, first 10 s, no ECG) | Rules decide alone |
| Model alert and strong movement (activity >= 0.6) | Model alert is lowered one step (warning -> normal, emergency -> warning), reason "possible motion artifact" |
| Low SpO2 / abnormal heart rate / fall from the rules | Never lowered by movement of the model; they stay in the result |
| Recent fall (within 60 s) and an abnormal ECG result | Emergency |
| Fall alone | Warning (rules) |

Note that the rules also analyse the ECG themselves (flatline, chaotic, irregular), so in this mode a rule-based
ECG finding can raise the level even when the model says normal. The reasons list says which source found what.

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
* The model sees ECG only. In this mode heart rate, SpO2, motion and fall detection no longer influence the
  level (the rule classifier is used only while warming up or without the model).
* It takes about 10 s of clean ECG before the first result and 6 more seconds to confirm an emergency
  (3 results, 2 s apart), so the first alert is at best ~16 s after the stream starts.
* Heavy packet loss keeps resetting the window, so the model never runs (rules decide). Tested: 5 % of ECG
  frames lost is fully recovered by interpolation; 30 % is not.
* The Android build of the `onnxruntime` plugin has not been exercised yet (CI builds the APK; install it
  on a phone to confirm the model loads: the diagnostics card says "Model not loaded" if not).
* Student prototype, not a medical device.
