import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/constants/sensor_config.dart';
import '../models/vitals_packet.dart';
import 'device_source.dart';
import 'esp32_frames.dart';

/// Opens the WebSocket and completes once it is connected. Replaced in tests.
typedef WsConnector = Future<WebSocketChannel> Function(Uri uri);

Future<WebSocketChannel> _defaultConnector(Uri uri) async {
  final channel = WebSocketChannel.connect(uri);
  await channel.ready;
  return channel;
}

/// Live link to the ESP32 over WebSocket (`ws://host:port`).
///
/// Frames are described in docs/ESP32_PROTOCOL.md:
/// `{"type":"vitals",...}` about once a second and `{"type":"ecg","samples":[...]}`
/// in small chunks. ECG samples received between two vitals frames are attached
/// to the next vitals packet when the device did not include any, so the
/// classifier and the alert strips always get the ECG of that second.
///
/// A link that was working and then drops is retried with exponential backoff.
/// A first attempt that fails is reported once, so the Connect Device screen can
/// show the error.
class Esp32WsSource implements DeviceSource {
  Esp32WsSource({
    required this.host,
    this.port = SensorConfig.defaultPort,
    WsConnector? connector,
    this.connectTimeout = const Duration(seconds: 5),
    this.silenceTimeout = const Duration(seconds: 5),
    this.backoff = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
    ],
    DateTime Function()? clock,
  })  : _connector = connector ?? _defaultConnector,
        _clock = clock ?? DateTime.now;

  final String host;
  final int port;
  final Duration connectTimeout;

  /// No frame for this long marks the link as failed.
  final Duration silenceTimeout;

  /// Delays between reconnect attempts; the last one repeats.
  final List<Duration> backoff;

  final WsConnector _connector;
  final DateTime Function() _clock;
  final _decoder = const Esp32FrameDecoder();

  final _packets = StreamController<VitalsPacket>.broadcast();
  final _chunks = StreamController<List<double>>.broadcast();
  final _states = StreamController<DeviceConnectionState>.broadcast();

  DeviceConnectionState _state = DeviceConnectionState.disconnected;
  String? _error;

  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _sub;
  Timer? _watchdog;
  Timer? _retryTimer;

  /// ECG received since the last vitals frame (at most two seconds).
  final List<double> _ecgBuffer = [];
  bool _userStopped = true;
  bool _everConnected = false;
  int _attempt = 0;
  bool _disposed = false;

  // Link diagnostics.
  int _frames = 0;
  int _badFrames = 0;
  int _dropped = 0;
  int _interpolated = 0;
  int _breaks = 0;
  DateTime? _lastFrameAt;

  /// Next expected ECG `seq`, when the device numbers its ECG frames.
  int? _nextSeq;
  double? _lastSample;

  /// A gap too long to fill happened in this second: its ECG is not trusted.
  bool _ecgBroken = false;

  /// Frames that could not be decoded since connecting (for diagnostics).
  int get badFrameCount => _badFrames;

  @override
  LinkStats get stats => LinkStats(
        frames: _frames,
        badFrames: _badFrames,
        droppedEcgSamples: _dropped,
        interpolatedEcgSamples: _interpolated,
        ecgBreaks: _breaks,
        lastFrameAt: _lastFrameAt,
      );

  /// Longest ECG gap (samples) that is filled by interpolation: 100 ms.
  static const int maxInterpolatedGap = 25;

  @override
  Stream<VitalsPacket> get packets => _packets.stream;
  @override
  Stream<List<double>> get ecgChunks => _chunks.stream;
  @override
  Stream<DeviceConnectionState> get connectionStates => _states.stream;
  @override
  DeviceConnectionState get connectionState => _state;
  @override
  String? get lastError => _error;

  void _set(DeviceConnectionState s) {
    if (_disposed) return;
    _state = s;
    _states.add(s);
  }

  Uri get _uri => Uri(scheme: 'ws', host: host, port: port);

  @override
  Future<void> connect() async {
    if (_disposed) return;
    if (_state == DeviceConnectionState.connected) return;
    _userStopped = false;
    _retryTimer?.cancel();
    await _open();
  }

  Future<void> _open() async {
    await _closeChannel();
    _error = null;
    _set(DeviceConnectionState.connecting);
    try {
      final channel = await _connector(_uri).timeout(connectTimeout);
      if (_userStopped || _disposed) {
        await channel.sink.close();
        return;
      }
      _channel = channel;
      _everConnected = true;
      _attempt = 0;
      _ecgBuffer.clear();
      _nextSeq = null;
      _lastSample = null;
      _ecgBroken = false;
      _frames = _badFrames = _dropped = _interpolated = _breaks = 0;
      _sub = channel.stream.listen(
        _onData,
        onError: (Object e) => _onLinkLost('Connection error: $e'),
        onDone: () => _onLinkLost('The ESP32 closed the connection.'),
        cancelOnError: true,
      );
      _armWatchdog();
      _set(DeviceConnectionState.connected);
    } on TimeoutException {
      _onLinkLost('Could not reach $host:$port within ${connectTimeout.inSeconds} s. '
          'Is the phone on the ESP32 Wi-Fi?');
    } catch (e) {
      _onLinkLost('Could not connect to $host:$port ($e).');
    }
  }

  void _onData(Object? data) {
    if (data is! String) return; // binary frames are not part of the protocol
    _armWatchdog();
    final Esp32Frame frame;
    try {
      frame = _decoder.decode(data, receivedAt: _clock());
    } on FrameFormatException {
      _badFrames++;
      return;
    }
    _frames++;
    _lastFrameAt = _clock();
    switch (frame) {
      case EcgFrame(:final samples, :final seq):
        if (samples.isEmpty) return;
        _trackSequence(samples, seq);
        _ecgBuffer.addAll(samples);
        _lastSample = samples.last;
        const cap = SensorConfig.ecgSampleRate * 2;
        if (_ecgBuffer.length > cap) _ecgBuffer.removeRange(0, _ecgBuffer.length - cap);
        if (!_chunks.isClosed) _chunks.add(samples);
      case VitalsFrame(:final packet):
        // After an unfillable gap this second's ECG is dropped on purpose: the
        // classifier restarts its window when a packet carries no ECG.
        final withEcg = _ecgBroken
            ? packet.copyWith(ecgSamples: const [])
            : packet.ecgSamples.isEmpty && _ecgBuffer.isNotEmpty
                ? packet.copyWith(ecgSamples: List<double>.of(_ecgBuffer))
                : packet;
        _ecgBuffer.clear();
        _ecgBroken = false;
        if (!_packets.isClosed) _packets.add(withEcg);
      case IgnoredFrame():
        break;
    }
  }

  /// Uses the frame's `seq` (index of its first sample) to find lost samples.
  /// A short gap is filled by linear interpolation so the 250 Hz timing of the
  /// buffer stays right; a long one (or a counter reset) breaks the signal.
  void _trackSequence(List<double> samples, int? seq) {
    if (seq == null) return;
    final expected = _nextSeq;
    _nextSeq = seq + samples.length;
    if (expected == null || seq == expected) return;
    final gap = seq - expected;
    if (gap < 0) {
      // Counter went backwards: the device restarted or repeated a frame.
      _breaks++;
      _ecgBroken = true;
      _ecgBuffer.clear();
      return;
    }
    _dropped += gap;
    final from = _lastSample;
    if (gap <= maxInterpolatedGap && from != null) {
      final to = samples.first;
      for (var i = 1; i <= gap; i++) {
        _ecgBuffer.add(from + (to - from) * i / (gap + 1));
      }
      _interpolated += gap;
    } else {
      _breaks++;
      _ecgBroken = true;
      _ecgBuffer.clear();
    }
  }

  void _armWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer(silenceTimeout, () {
      _onLinkLost('No data from the ESP32 for ${silenceTimeout.inSeconds} s.');
    });
  }

  void _onLinkLost(String message) {
    if (_userStopped || _disposed) return;
    _error = message;
    unawaited(_closeChannel());
    _set(DeviceConnectionState.failed);
    // Only a link that worked is retried; a first failure is reported to the user.
    if (_everConnected) _scheduleRetry();
  }

  void _scheduleRetry() {
    _retryTimer?.cancel();
    final delay = backoff[_attempt < backoff.length ? _attempt : backoff.length - 1];
    _attempt++;
    _retryTimer = Timer(delay, () {
      if (!_userStopped && !_disposed) unawaited(_open());
    });
  }

  Future<void> _closeChannel() async {
    _watchdog?.cancel();
    _watchdog = null;
    final sub = _sub;
    final channel = _channel;
    _sub = null;
    _channel = null;
    await sub?.cancel();
    try {
      await channel?.sink.close();
    } catch (_) {
      // Already closed.
    }
  }

  @override
  Future<void> disconnect() async {
    _userStopped = true;
    _retryTimer?.cancel();
    await _closeChannel();
    _error = null;
    _set(DeviceConnectionState.disconnected);
  }

  @override
  Future<void> dispose() async {
    await disconnect();
    _disposed = true;
    await _packets.close();
    await _chunks.close();
    await _states.close();
  }
}
