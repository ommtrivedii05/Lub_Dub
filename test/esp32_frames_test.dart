import 'dart:convert';

import 'package:cardio_guard/data/models/motion_data.dart';
import 'package:cardio_guard/data/models/risk_assessment.dart';
import 'package:cardio_guard/data/sources/esp32_frames.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const decoder = Esp32FrameDecoder();
  final now = DateTime.utc(2026, 12, 10, 8, 30);

  Esp32Frame decode(Object json) =>
      decoder.decode(json is String ? json : jsonEncode(json), receivedAt: now);

  group('vitals frames', () {
    test('full frame decodes into a VitalsPacket', () {
      final frame = decode({
        'type': 'vitals',
        'timestamp': '2026-12-10T08:29:59.000Z',
        'heartRate': 76,
        'spo2': 97,
        'motion': {'activityLevel': 0.2, 'posture': 'lying', 'fallDetected': true, 'fallAgeSeconds': 3},
        'chestBand': {'leadOff': true, 'batteryPercent': 55},
        'wristBand': {'fingerOff': true},
        'deviceRisk': {'level': 'warning', 'confidence': 0.7, 'reasons': ['HR high']},
      }) as VitalsFrame;
      final p = frame.packet;
      expect(p.heartRate, 76);
      expect(p.spo2, 97);
      expect(p.timestamp.toUtc(), DateTime.utc(2026, 12, 10, 8, 29, 59));
      expect(p.motion.posture, Posture.lying);
      expect(p.motion.fallDetected, isTrue);
      expect(p.chestBand.leadOff, isTrue);
      expect(p.chestBand.batteryPercent, 55);
      expect(p.wristBand.fingerOff, isTrue);
      expect(p.deviceRisk?.level, RiskLevel.warning);
      expect(p.ecgSamples, isEmpty);
    });

    test('minimal frame works and uses the receive time', () {
      final p = (decode({'type': 'vitals', 'heartRate': 70, 'spo2': 99}) as VitalsFrame).packet;
      expect(p.timestamp.toUtc(), now);
      expect(p.chestBand.connected, isTrue);
      expect(p.deviceRisk, isNull);
    });

    test('millis-since-boot timestamps are not mistaken for dates', () {
      final p = (decode({'type': 'vitals', 'timestamp': 123456, 'heartRate': 70, 'spo2': 99})
              as VitalsFrame)
          .packet;
      expect(p.timestamp.toUtc(), now);
    });

    test('epoch milliseconds are accepted', () {
      final ms = DateTime.utc(2026, 12, 10, 8, 0).millisecondsSinceEpoch;
      final p = (decode({'type': 'vitals', 'timestamp': ms, 'heartRate': 70, 'spo2': 99})
              as VitalsFrame)
          .packet;
      expect(p.timestamp.toUtc(), DateTime.utc(2026, 12, 10, 8, 0));
    });

    test('integers and doubles are both fine for numeric fields', () {
      final p = (decode('{"type":"vitals","heartRate":72.0,"spo2":98,"ecgSamples":[1,0.5,-2]}')
              as VitalsFrame)
          .packet;
      expect(p.heartRate, 72);
      expect(p.ecgSamples, [1.0, 0.5, -2.0]);
    });

    test('missing heartRate or spo2 is rejected', () {
      expect(() => decode({'type': 'vitals', 'spo2': 98}), throwsA(isA<FrameFormatException>()));
      expect(() => decode({'type': 'vitals', 'heartRate': 70}), throwsA(isA<FrameFormatException>()));
    });

    test('wrong field types are rejected, not thrown as TypeError', () {
      expect(() => decode({'type': 'vitals', 'heartRate': 'fast', 'spo2': 98}),
          throwsA(isA<FrameFormatException>()));
      expect(() => decode({'type': 'vitals', 'heartRate': 70, 'spo2': 98, 'motion': 5}),
          throwsA(isA<FrameFormatException>()));
    });
  });

  group('ecg frames', () {
    test('samples are decoded', () {
      final f = decode({'type': 'ecg', 'samples': [0, 1, 2.5]}) as EcgFrame;
      expect(f.samples, [0.0, 1.0, 2.5]);
    });

    test('seq is optional and numeric', () {
      expect((decode({'type': 'ecg', 'samples': [1]}) as EcgFrame).seq, isNull);
      expect((decode({'type': 'ecg', 'seq': 250, 'samples': [1]}) as EcgFrame).seq, 250);
      expect(() => decode({'type': 'ecg', 'seq': 'x', 'samples': [1]}),
          throwsA(isA<FrameFormatException>()));
    });

    test('missing or non-numeric samples are rejected', () {
      expect(() => decode({'type': 'ecg'}), throwsA(isA<FrameFormatException>()));
      expect(() => decode({'type': 'ecg', 'samples': [1, 'x']}),
          throwsA(isA<FrameFormatException>()));
    });
  });

  group('other frames', () {
    test('unknown types are ignored', () {
      expect(decode({'type': 'hello', 'fw': '1.0'}), isA<IgnoredFrame>());
    });

    test('garbage is rejected', () {
      expect(() => decode('not json'), throwsA(isA<FrameFormatException>()));
      expect(() => decode('[1,2]'), throwsA(isA<FrameFormatException>()));
      expect(() => decode({'heartRate': 70}), throwsA(isA<FrameFormatException>()));
    });
  });
}
