import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cardio_guard/data/sources/device_source.dart';
import 'package:cardio_guard/data/sources/esp32_ws_source.dart';
import 'package:flutter_test/flutter_test.dart';

/// A throw-away WebSocket server standing in for the ESP32.
class FakeEsp32 {
  late HttpServer _server;
  final sockets = <WebSocket>[];
  final _connected = StreamController<WebSocket>.broadcast();

  int get port => _server.port;
  Stream<WebSocket> get onClient => _connected.stream;

  Future<void> start([int port = 0]) async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server.listen((req) async {
      final ws = await WebSocketTransformer.upgrade(req);
      sockets.add(ws);
      _connected.add(ws);
    });
  }

  Future<void> stop() async {
    for (final s in sockets) {
      await s.close();
    }
    await _server.close(force: true);
  }

  Future<void> killClients() async {
    for (final s in sockets) {
      await s.close();
    }
    sockets.clear();
  }
}

String vitals({int hr = 72, int spo2 = 98, Map<String, Object?> extra = const {}}) =>
    jsonEncode({'type': 'vitals', 'heartRate': hr, 'spo2': spo2, ...extra});
String ecg(List<num> s) => jsonEncode({'type': 'ecg', 'samples': s});

Future<T> within<T>(Future<T> f) => f.timeout(const Duration(seconds: 5));

void main() {
  late FakeEsp32 esp;
  setUp(() async {
    esp = FakeEsp32();
    await esp.start();
  });
  tearDown(() => esp.stop());

  test('connects and streams vitals with the ECG of that second attached', () async {
    final src = Esp32WsSource(host: '127.0.0.1', port: esp.port);
    final client = esp.onClient.first;
    await within(src.connect());
    expect(src.connectionState, DeviceConnectionState.connected);

    final ws = await within(client);
    final chunks = <List<double>>[];
    src.ecgChunks.listen(chunks.add);
    final packet = src.packets.first;

    ws.add(ecg([1, 2, 3]));
    ws.add(ecg([4, 5]));
    ws.add(vitals(hr: 80, spo2: 95));

    final p = await within(packet);
    expect(p.heartRate, 80);
    expect(p.spo2, 95);
    expect(p.ecgSamples, [1, 2, 3, 4, 5]);
    expect(chunks, [
      [1.0, 2.0, 3.0],
      [4.0, 5.0],
    ]);
    await src.dispose();
  });

  test('ECG already inside the vitals frame is kept as is', () async {
    final src = Esp32WsSource(host: '127.0.0.1', port: esp.port);
    final client = esp.onClient.first;
    await within(src.connect());
    final ws = await within(client);
    final packet = src.packets.first;
    ws.add(ecg([9, 9]));
    ws.add(vitals(extra: {'ecgSamples': [7, 8]}));
    expect((await within(packet)).ecgSamples, [7, 8]);
    await src.dispose();
  });

  test('bad frames are counted and do not stop the stream', () async {
    final src = Esp32WsSource(host: '127.0.0.1', port: esp.port);
    final client = esp.onClient.first;
    await within(src.connect());
    final ws = await within(client);
    final packet = src.packets.first;
    ws
      ..add('garbage')
      ..add('{"type":"vitals","heartRate":"x","spo2":1}')
      ..add(vitals(hr: 61));
    expect((await within(packet)).heartRate, 61);
    expect(src.badFrameCount, 2);
    await src.dispose();
  });

  test('a first connection failure is reported once and not retried', () async {
    final dead = FakeEsp32();
    await dead.start();
    final port = dead.port;
    await dead.stop();

    final src = Esp32WsSource(host: '127.0.0.1', port: port, backoff: const [Duration(milliseconds: 50)]);
    final states = <DeviceConnectionState>[];
    src.connectionStates.listen(states.add);
    await within(src.connect());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(src.connectionState, DeviceConnectionState.failed);
    expect(src.lastError, contains('127.0.0.1'));
    expect(states, [DeviceConnectionState.connecting, DeviceConnectionState.failed]);
    await src.dispose();
  });

  test('silence marks the link failed, then it reconnects by itself', () async {
    final src = Esp32WsSource(
      host: '127.0.0.1',
      port: esp.port,
      silenceTimeout: const Duration(milliseconds: 300),
      backoff: const [Duration(milliseconds: 100)],
    );
    await within(src.connect());
    expect(src.connectionState, DeviceConnectionState.connected);

    // Nothing is sent: the watchdog trips.
    await within(src.connectionStates.firstWhere((s) => s == DeviceConnectionState.failed));
    expect(src.lastError, contains('No data'));

    // After the backoff it connects again, and data flows.
    final client = esp.onClient.first;
    await within(src.connectionStates.firstWhere((s) => s == DeviceConnectionState.connected));
    final ws = await within(client);
    final packet = src.packets.first;
    ws.add(vitals(hr: 66));
    expect((await within(packet)).heartRate, 66);
    await src.dispose();
  });

  test('the server dropping the link is detected and retried', () async {
    final src = Esp32WsSource(
      host: '127.0.0.1',
      port: esp.port,
      backoff: const [Duration(milliseconds: 100)],
    );
    await within(src.connect());
    await esp.killClients();
    await within(src.connectionStates.firstWhere((s) => s == DeviceConnectionState.failed));
    await within(src.connectionStates.firstWhere((s) => s == DeviceConnectionState.connected));
    await src.dispose();
  });

  test('disconnect stops everything and does not retry', () async {
    final src = Esp32WsSource(host: '127.0.0.1', port: esp.port, backoff: const [Duration(milliseconds: 50)]);
    await within(src.connect());
    await src.disconnect();
    expect(src.connectionState, DeviceConnectionState.disconnected);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(src.connectionState, DeviceConnectionState.disconnected);
    await src.dispose();
  });

  group('ECG sequence numbers', () {
    String ecgSeq(int seq, List<num> samples) =>
        jsonEncode({'type': 'ecg', 'seq': seq, 'samples': samples});

    Future<(Esp32WsSource, WebSocket)> link() async {
      final src = Esp32WsSource(host: '127.0.0.1', port: esp.port);
      final client = esp.onClient.first;
      await within(src.connect());
      return (src, await within(client));
    }

    test('contiguous frames: nothing dropped', () async {
      final (src, ws) = await link();
      final packet = src.packets.first;
      ws
        ..add(ecgSeq(0, [1, 2, 3]))
        ..add(ecgSeq(3, [4, 5, 6]))
        ..add(vitals());
      expect((await within(packet)).ecgSamples, [1, 2, 3, 4, 5, 6]);
      expect(src.stats.droppedEcgSamples, 0);
      expect(src.stats.ecgBreaks, 0);
      await src.dispose();
    });

    test('a short gap is interpolated so the timing stays right', () async {
      final (src, ws) = await link();
      final packet = src.packets.first;
      ws
        ..add(ecgSeq(0, [0, 0, 0, 0]))
        ..add(ecgSeq(7, [8, 8, 8])) // samples 4..6 lost
        ..add(vitals());
      final p = await within(packet);
      expect(p.ecgSamples.length, 10);
      expect(p.ecgSamples.sublist(4, 7), [2.0, 4.0, 6.0]);
      expect(src.stats.droppedEcgSamples, 3);
      expect(src.stats.interpolatedEcgSamples, 3);
      expect(src.stats.ecgBreaks, 0);
      await src.dispose();
    });

    test('a long gap drops that second\'s ECG; the next second is clean', () async {
      final (src, ws) = await link();
      final packets = src.packets.take(2).toList();
      ws
        ..add(ecgSeq(0, [1, 1]))
        ..add(ecgSeq(500, [2, 2])) // 498 samples lost
        ..add(vitals(hr: 70));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      ws
        ..add(ecgSeq(502, [3, 3]))
        ..add(vitals(hr: 71));
      final got = await within(packets);
      expect(got[0].ecgSamples, isEmpty);
      expect(got[1].ecgSamples, [3, 3]);
      expect(src.stats.droppedEcgSamples, 498);
      expect(src.stats.ecgBreaks, 1);
      await src.dispose();
    });

    test('a counter that goes backwards (device restart) breaks the signal', () async {
      final (src, ws) = await link();
      final packet = src.packets.first;
      ws
        ..add(ecgSeq(1000, [1, 1]))
        ..add(ecgSeq(0, [2, 2]))
        ..add(vitals());
      expect((await within(packet)).ecgSamples, isEmpty);
      expect(src.stats.ecgBreaks, 1);
      expect(src.stats.droppedEcgSamples, 0);
      await src.dispose();
    });

    test('frames without seq behave as before', () async {
      final (src, ws) = await link();
      final packet = src.packets.first;
      ws
        ..add(ecg([1, 2]))
        ..add(ecg([5, 6]))
        ..add(vitals());
      expect((await within(packet)).ecgSamples, [1, 2, 5, 6]);
      expect(src.stats.droppedEcgSamples, 0);
      await src.dispose();
    });
  });
}
