import '../models/vitals_packet.dart';

enum DeviceConnectionState { disconnected, connecting, connected, failed }

/// Health of the data link, for diagnostics.
class LinkStats {
  const LinkStats({
    this.frames = 0,
    this.badFrames = 0,
    this.droppedEcgSamples = 0,
    this.interpolatedEcgSamples = 0,
    this.ecgBreaks = 0,
    this.lastFrameAt,
  });

  static const LinkStats empty = LinkStats();

  /// Frames decoded since connecting.
  final int frames;

  /// Frames that were not valid and were skipped.
  final int badFrames;

  /// ECG samples missing according to the frames' `seq` numbers.
  final int droppedEcgSamples;

  /// Of those, the ones filled in by interpolation (short gaps).
  final int interpolatedEcgSamples;

  /// Gaps too long to fill: the ECG window starts again after each.
  final int ecgBreaks;
  final DateTime? lastFrameAt;
}

/// Where vitals come from: the ESP32 over WebSocket, or the simulator.
abstract class DeviceSource {
  /// Fused vitals, about once per second. Each packet carries the ECG
  /// samples of the second it covers (for the classifier and alert strips).
  Stream<VitalsPacket> get packets;

  /// Small ECG chunks (10 samples every 40 ms) for the live trace, so the UI
  /// never updates at the 250 Hz sample rate.
  Stream<List<double>> get ecgChunks;

  Stream<DeviceConnectionState> get connectionStates;
  DeviceConnectionState get connectionState;
  String? get lastError;

  LinkStats get stats;

  Future<void> connect();
  Future<void> disconnect();
  Future<void> dispose();
}