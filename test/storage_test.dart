import 'dart:io';

import 'package:cardio_guard/core/constants/thresholds.dart';
import 'package:cardio_guard/data/local/local_store.dart';
import 'package:cardio_guard/data/models/alert_event.dart';
import 'package:cardio_guard/data/models/emergency_contact.dart';
import 'package:cardio_guard/data/models/health_log_entry.dart';
import 'package:cardio_guard/data/models/risk_assessment.dart';
import 'package:cardio_guard/data/models/user_profile.dart';
import 'package:cardio_guard/providers/alert_providers.dart';
import 'package:cardio_guard/providers/profile_providers.dart';
import 'package:cardio_guard/providers/settings_providers.dart';
import 'package:cardio_guard/providers/vitals_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('lubdub_store'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// A fresh container on the same folder stands for an app restart.
  ProviderContainer launch() {
    final c = ProviderContainer(
        overrides: [localStoreProvider.overrideWithValue(LocalStore(dir))]);
    addTearDown(c.dispose);
    return c;
  }

  void setDemo(ProviderContainer c, bool demo) =>
      c.read(settingsProvider.notifier).update((s) => s.copyWith(demoMode: demo));

  HealthLogEntry reading(int hr, [Duration age = Duration.zero]) => HealthLogEntry(
        time: DateTime.now().subtract(age),
        heartRate: hr,
        spo2: 97,
        level: RiskLevel.normal,
      );

  AlertEvent alert(String id) => AlertEvent(
        id: id,
        time: DateTime.now(),
        level: RiskLevel.warning,
        stage: AlertStage.warning,
        ecgStrip: const [0.1, -0.2],
      );

  test('profile, contacts, settings and onboarding survive a restart', () {
    final first = launch();
    first.read(profileProvider.notifier).save(const UserProfile(name: 'Test', age: 40));
    first.read(contactsProvider.notifier).upsert(const EmergencyContact(
        id: 'c1', name: 'A', relationship: 'friend', phone: '100'));
    first.read(settingsProvider.notifier).update((s) => s.copyWith(
        countdownSeconds: 15,
        voiceGuidance: false,
        thresholds: const Thresholds(hrHigh: 130)));
    first.read(onboardingCompleteProvider.notifier).state = true;

    final second = launch();
    expect(second.read(profileProvider).name, 'Test');
    expect(second.read(contactsProvider).single.phone, '100');
    expect(second.read(settingsProvider).countdownSeconds, 15);
    expect(second.read(settingsProvider).voiceGuidance, isFalse);
    expect(second.read(settingsProvider).thresholds.hrHigh, 130);
    expect(second.read(onboardingCompleteProvider), isTrue);
  });

  test('real history and alerts survive a restart without sample data', () {
    final first = launch();
    setDemo(first, false);
    expect(first.read(alertHistoryProvider), isEmpty);
    first.read(vitalsRepositoryProvider).addLog(reading(71));
    first.read(alertHistoryProvider.notifier).add(alert('real'));

    final second = launch();
    expect(second.read(vitalsRepositoryProvider).log.single.heartRate, 71);
    expect(second.read(alertHistoryProvider).single.id, 'real');
    expect(second.read(alertHistoryProvider).single.ecgStrip, [0.1, -0.2]);
  });

  test('demo data never appears as real data', () {
    final c = launch();
    final samples = c.read(alertHistoryProvider).length;
    expect(samples, greaterThan(0));
    c.read(alertHistoryProvider.notifier).add(alert('demo'));
    c.read(vitalsRepositoryProvider).addLog(reading(180));

    setDemo(c, false);
    expect(c.read(alertHistoryProvider), isEmpty);
    expect(c.read(vitalsRepositoryProvider).log, isEmpty);

    setDemo(c, true);
    expect(c.read(alertHistoryProvider).length, samples + 1);
  });

  test('old readings are dropped and a damaged line is skipped', () {
    final store = LocalStore(dir);
    store.appendLine('history.jsonl', reading(60, const Duration(days: 40)).toJson());
    store.appendLine('history.jsonl', reading(70).toJson());
    File('${dir.path}/history.jsonl').writeAsStringSync('{"time":', mode: FileMode.append);
    File('${dir.path}/settings.json').writeAsStringSync('not json');

    final c = launch();
    setDemo(c, false);
    expect(c.read(vitalsRepositoryProvider).log.single.heartRate, 70);
  });
}
