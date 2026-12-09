import 'dart:convert';

import '../models/vitals_packet.dart';

/// One decoded WebSocket text frame from the ESP32.
sealed class Esp32Frame {
  const Esp32Frame();
}

/// `{"type":"vitals", ...}`: about once a second.
class VitalsFrame extends Esp32Frame {
  const VitalsFrame(this.packet);
  final VitalsPacket packet;
}

/// `{"type":"ecg","samples":[...]}`: small chunks for the live trace.
class EcgFrame extends Esp32Frame {
  const EcgFrame(this.samples, {this.seq});
  final List<double> samples;

  /// Optional running index of the first sample in this frame. Lets the app
  /// notice dropped frames.
  final int? seq;
}

/// Anything that is valid JSON but not a frame the app uses (hello, pong, ...).
class IgnoredFrame extends Esp32Frame {
  const IgnoredFrame(this.type);
  final String type;
}

/// Why a frame could not be used. The source counts these and keeps going.
class FrameFormatException implements Exception {
  const FrameFormatException(this.message);
  final String message;
  @override
  String toString() => 'FrameFormatException: $message';
}

/// Turns ESP32 text frames into [Esp32Frame]s. Pure, so it is easy to test.
///
/// The frame format is described in docs/ESP32_PROTOCOL.md. The decoder is
/// deliberately forgiving about what a small microcontroller can send:
/// * `timestamp` may be missing (the ESP32 may have no clock): the receive time
///   is used. It may also be an ISO-8601 string or epoch milliseconds.
/// * `ecgSamples` in a vitals frame may be missing or empty.
class Esp32FrameDecoder {
  const Esp32FrameDecoder();

  Esp32Frame decode(String text, {required DateTime receivedAt}) {
    final Object? raw;
    try {
      raw = jsonDecode(text);
    } on FormatException catch (e) {
      throw FrameFormatException('not JSON: ${e.message}');
    }
    if (raw is! Map<String, dynamic>) {
      throw const FrameFormatException('frame is not a JSON object');
    }
    final type = raw['type'];
    switch (type) {
      case 'vitals':
        return VitalsFrame(_vitals(raw, receivedAt));
      case 'ecg':
        final samples = raw['samples'];
        if (samples is! List) {
          throw const FrameFormatException('ecg frame without a samples list');
        }
        final seq = raw['seq'];
        if (seq != null && seq is! num) throw const FrameFormatException('seq is not a number');
        return EcgFrame([for (final s in samples) _num(s, 'ecg sample').toDouble()],
            seq: (seq as num?)?.toInt());
      case String():
        return IgnoredFrame(type);
      default:
        throw const FrameFormatException('frame has no "type"');
    }
  }

  VitalsPacket _vitals(Map<String, dynamic> raw, DateTime receivedAt) {
    final json = Map<String, dynamic>.of(raw);
    json['timestamp'] = _timestamp(json['timestamp'], receivedAt).toIso8601String();
    for (final key in const ['heartRate', 'spo2']) {
      if (json[key] == null) throw FrameFormatException('vitals frame without "$key"');
      _num(json[key], key);
    }
    try {
      return VitalsPacket.fromJson(json);
    } on TypeError catch (e) {
      throw FrameFormatException('bad vitals field: $e');
    }
  }

  DateTime _timestamp(Object? v, DateTime fallback) {
    if (v is String) return DateTime.tryParse(v) ?? fallback;
    // Epoch milliseconds only; a number like millis()-since-boot is not a date.
    if (v is num && v > 1e12) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    return fallback;
  }

  num _num(Object? v, String what) {
    if (v is num) return v;
    throw FrameFormatException('$what is not a number');
  }
}
