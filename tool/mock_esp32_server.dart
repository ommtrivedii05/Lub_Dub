import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cardio_guard/data/sources/mock_device_source.dart';

/// A stand-in for the ESP32: serves the frames in docs/ESP32_PROTOCOL.md over a
/// WebSocket, driven by the app's own simulator. Used by tool/mock_esp32.dart and
/// by test/live_pipeline_check_test.dart.
class MockEsp32Server {
  MockEsp32Server({
    this.port = 81,
    SimScenario scenario = SimScenario.normal,
    this.dropPercent = 0,
    int? seed,
  })  : _sim = MockDeviceSource(seed: seed)..setScenario(scenario),
        _rng = Random(seed);

  final int port;

  /// Percentage of ECG frames not sent (their `seq` numbers are skipped), to
  /// exercise the app's gap handling.
  final double dropPercent;

  final MockDeviceSource _sim;
  final Random _rng;
  final _clients = <WebSocket>[];
  HttpServer? _server;
  int _seq = 0;
  int framesDropped = 0;

  int get boundPort => _server!.port;

  void setScenario(SimScenario s) => _sim.setScenario(s);

  Future<void> start({void Function(String)? log}) async {
    await _sim.connect();
    _sim.ecgChunks.listen((samples) {
      final seq = _seq;
      _seq += samples.length;
      if (dropPercent > 0 && _rng.nextDouble() * 100 < dropPercent) {
        framesDropped++;
        return;
      }
      _send(jsonEncode({'type': 'ecg', 'seq': seq, 'samples': samples}));
    });
    _sim.packets.listen((p) {
      // The ESP32 does not send ECG inside vitals frames or a clock time.
      final json = p.toJson()
        ..remove('ecgSamples')
        ..remove('timestamp')
        ..['type'] = 'vitals';
      _send(jsonEncode(json));
    });
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server = server;
    unawaited(() async {
      await for (final req in server) {
        if (!WebSocketTransformer.isUpgradeRequest(req)) {
          req.response
            ..statusCode = HttpStatus.upgradeRequired
            ..write('WebSocket only');
          await req.response.close();
          continue;
        }
        final ws = await WebSocketTransformer.upgrade(req);
        _clients.add(ws);
        log?.call('client connected (${_clients.length})');
        ws.add(jsonEncode({'type': 'hello', 'fw': 'mock'}));
        unawaited(ws.done.then((_) {
          _clients.remove(ws);
          log?.call('client left (${_clients.length})');
        }));
      }
    }());
  }

  void _send(String text) {
    for (final c in List.of(_clients)) {
      if (c.readyState == WebSocket.open) c.add(text);
    }
  }

  Future<void> stop() async {
    await _sim.dispose();
    for (final c in List.of(_clients)) {
      await c.close();
    }
    await _server?.close(force: true);
  }
}
