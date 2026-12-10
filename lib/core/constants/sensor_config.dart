class SensorConfig {
  SensorConfig._();

  /// ECG sampling rate delivered by the chest band.
  static const int ecgSampleRate = 250;

  /// ECG samples per streamed chunk (10 samples = 40 ms at 250 Hz), so the UI
  /// repaints at ~25 Hz instead of 250 Hz.
  static const int ecgChunkSamples = 10;
  static const Duration ecgChunkInterval = Duration(milliseconds: 40);

  /// Vitals packet cadence.
  static const Duration vitalsInterval = Duration(seconds: 1);

  /// Window the classifier looks at.
  static const int classifierWindowSeconds = 10;

  /// ECG strip stored with each alert event.
  static const int alertStripSeconds = 10;

  /// Ring-buffer length of the live ECG view.
  static const int ecgBufferSeconds = 12;

  /// ECG model window: 10 s of raw 250 Hz ECG, evaluated every 2 s.
  static const int modelWindowSamples = ecgSampleRate * 10;
  static const Duration modelInterval = Duration(seconds: 2);

  /// Results in a row needed before the model's verdict is shown.
  static const int modelConfirmWarning = 2;
  static const int modelConfirmEmergency = 3;

  /// A 10 s ECG window whose standard deviation is below this is a flat line
  /// with the leads still attached: "check the person" (an emergency). The ML
  /// team's limit is 5 raw ADC counts; the ESP32 sends millivolts, and 1 count =
  /// (3.3 V / 4095) / 1100 gain = 0.000733 mV, so 5 counts = 0.0037 mV.
  static const double flatStdMv = 0.0037;

  /// Thresholds of the ML team's alert logic (reference_inference.py).
  static const int teamSpo2Low = 91; // at or below
  static const int teamHrLow = 40; // at or below
  static const int teamHrHigh = 131; // at or above (ignored during heavy motion)

  /// Heavy motion: this many packets in a row, each with activity at or above
  /// Thresholds.highMotion.
  static const int heavyMotionPackets = 5;

  /// Default WebSocket port exposed by the ESP32.
  static const int defaultPort = 81;
  static const String hotspotHost = '192.168.4.1';

  static const int ecgBufferSamples = ecgSampleRate * ecgBufferSeconds;
  static const int alertStripSamples = ecgSampleRate * alertStripSeconds;
}