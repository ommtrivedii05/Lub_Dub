// A stand-in for the ESP32 so the app can be tried end to end without hardware.
//
//   dart run tool/mock_esp32.dart [--port 81] [--drop 5] [scenario]
//
// Scenario names are the SimScenario names: normal, exercise, tachycardia,
// bradycardia, lowSpo2, irregular, fallWarning, fullEmergency, chestLeadOff,
// wristDisconnected. --drop N leaves out N percent of the ECG frames.
import 'dart:io';

import 'package:cardio_guard/data/sources/mock_device_source.dart';

import 'mock_esp32_server.dart';

Future<void> main(List<String> args) async {
  var port = 81;
  var drop = 0.0;
  var scenario = SimScenario.normal;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--port' && i + 1 < args.length) {
      port = int.parse(args[++i]);
    } else if (args[i] == '--drop' && i + 1 < args.length) {
      drop = double.parse(args[++i]);
    } else {
      scenario = SimScenario.values.firstWhere(
        (s) => s.name == args[i],
        orElse: () {
          stderr.writeln('Unknown scenario "${args[i]}". Options: '
              '${SimScenario.values.map((s) => s.name).join(', ')}');
          exit(64);
        },
      );
    }
  }
  final server = MockEsp32Server(port: port, scenario: scenario, dropPercent: drop);
  await server.start(log: stdout.writeln);
  stdout.writeln('Mock ESP32 on ws://0.0.0.0:$port  (scenario: ${scenario.name}'
      '${drop > 0 ? ', dropping $drop% of ECG frames' : ''}). Ctrl+C to stop.');
}
