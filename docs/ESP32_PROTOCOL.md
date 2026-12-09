# ESP32 <-> app protocol

The app is a WebSocket **client**. The ESP32 runs the **server** (access point mode:
`ws://192.168.4.1:81`, or any LAN address entered on the Connect Device screen).
Frames are JSON text, one object per WebSocket message. Binary messages are ignored.

Implemented by `lib/data/sources/esp32_ws_source.dart` and decoded by
`lib/data/sources/esp32_frames.dart`.

## Rates

| Frame | Rate | Content |
| --- | --- | --- |
| `ecg` | 25 per second | 10 ECG samples each (250 Hz sampling, so 40 ms per frame) |
| `vitals` | 1 per second | heart rate, SpO2, motion, band status |

If no frame of any kind arrives for 5 seconds, the app marks the link as failed. If the
link had been working it then reconnects by itself (1, 2, 4, 8, then every 15 s).
Send `vitals` at least once a second and the link stays up.

## `ecg` frame

```json
{"type":"ecg","seq":1250,"samples":[0.02,0.05,0.11,0.31,0.62,0.18,-0.12,-0.04,0.00,0.01]}
```

* `samples`: ECG in **millivolts**, **raw 250 Hz** (the ECG model needs the undecimated stream, not the
  one used for the plotter). Sample at a steady 250 Hz from a hardware timer; any chunk length works, 10 keeps
  the trace smooth.
* `seq`: index of the first sample of this frame, counting every sample since boot (`0, 10, 20, ...`).
  Optional but strongly recommended: it lets the app see lost frames.
  * A gap of up to 25 samples (100 ms) is filled by linear interpolation and counted.
  * A longer gap (or `seq` going backwards after a restart) breaks the signal: the app drops that second's
    ECG and the model waits for 10 new seconds before it classifies again.
* With an AD8232 convert the ADC reading first: `mV = (adc / 4095.0 * 3.3 - 1.65) / 1.1`
  (3.3 V reference, 1.65 V mid-rail output, gain 1100 V/V). Adjust to your board.

## `vitals` frame

Required: `heartRate` (bpm), `spo2` (%). Everything else is optional and defaults as shown.

```json
{
  "type": "vitals",
  "heartRate": 76,
  "spo2": 97,
  "motion": {
    "accelX": 0.02, "accelY": -0.01, "accelZ": 1.0,
    "gyroX": 1.5, "gyroY": 0.3, "gyroZ": -0.8,
    "activityLevel": 0.1,
    "posture": "upright",
    "fallDetected": false,
    "fallAgeSeconds": null
  },
  "chestBand": {"connected": true, "leadOff": false, "batteryPercent": 82, "signalQuality": 0.93},
  "wristBand": {"connected": true, "fingerOff": false, "batteryPercent": 76, "signalQuality": 0.88},
  "deviceRisk": {"level": "normal", "confidence": 0.8, "reasons": []}
}
```

| Field | Meaning |
| --- | --- |
| `timestamp` | Optional. ISO-8601 string or epoch milliseconds. Left out (or `millis()` since boot) means the app uses the time it received the frame. |
| `heartRate` | bpm. `0` when there is no reading. |
| `spo2` | Percent. `0` when the finger is off or the wrist band is disconnected. |
| `ecgSamples` | Optional. Leave it out: the app attaches the `ecg` samples it received since the previous `vitals` frame. |
| `motion.accel*` | g. `accelZ` is about 1.0 when the chest band is upright and still. |
| `motion.gyro*` | degrees per second. |
| `motion.activityLevel` | 0 (still) to 1 (vigorous). High values stop the classifier raising a motion-artifact false alarm. |
| `motion.posture` | `upright`, `lying` or `unknown`. |
| `motion.fallDetected` / `fallAgeSeconds` | Set by the ESP32 fall detector; `fallAgeSeconds` counts up while it stays true. |
| `chestBand.leadOff` | An ECG electrode is not touching the skin (AD8232 `LO+`/`LO-`). |
| `wristBand.fingerOff` | The MAX30102 has lost contact (e.g. IR value below its threshold). |
| `signalQuality` | 0..1. The classifier ignores the ECG below 0.3. |
| `deviceRisk` | Optional label from a classifier running on the ESP32. Used when Settings > Classifier is set to "Device". |

Unknown fields and unknown frame types (e.g. a `hello` frame at connect) are ignored. A
frame that is not valid JSON, or a `vitals` frame without `heartRate`/`spo2`, is dropped
and counted; it never stops the stream.

## Trying the app without the hardware

```bash
dart run tool/mock_esp32.dart                # normal scenario on port 81
dart run tool/mock_esp32.dart tachycardia    # or any scenario name from the simulator
dart run tool/mock_esp32.dart --port 8081 fullEmergency
dart run tool/mock_esp32.dart --drop 5       # leave out 5 percent of the ECG frames
```

Then in the app: Connect Device, mode "Wi-Fi network", enter the computer's address and
the port. On an Android emulator use `10.0.2.2`. The phone and the computer must be on
the same Wi-Fi network, and the computer's firewall must allow the port.
