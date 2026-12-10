import 'dart:async';

import 'package:cardio_guard/core/constants/app_strings.dart';
import 'package:cardio_guard/providers/alert_providers.dart';
import 'package:cardio_guard/providers/settings_providers.dart';
import 'package:cardio_guard/services/cpr_voice_service.dart';
import 'package:cardio_guard/shared/widgets/cpr_quick_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

/// Records what would be spoken. Each phrase "takes" [speakFor] to finish.
class FakeTts implements TtsEngine {
  FakeTts({this.speakFor = Duration.zero, this.failSetup = false, this.failSpeak = false});

  final Duration speakFor;
  final bool failSetup;
  final bool failSpeak;
  final spoken = <String>[];
  int stops = 0;
  Completer<void>? _current;

  @override
  Future<void> setup() async {
    if (failSetup) throw StateError('no tts voice');
  }

  @override
  Future<void> speak(String text) async {
    if (failSpeak) throw StateError('speak failed');
    spoken.add(text);
    _current = Completer<void>();
    final timer = Timer(speakFor, () {
      if (!_current!.isCompleted) _current!.complete();
    });
    await _current!.future;
    timer.cancel();
  }

  @override
  Future<void> stop() async {
    stops++;
    if (_current != null && !_current!.isCompleted) _current!.complete();
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  group('CprVoiceService', () {
    test('speaks every line in order', () async {
      final tts = FakeTts();
      final voice = CprVoiceService(engine: tts);
      await voice.read(['a', 'b', 'c'], gap: Duration.zero);
      expect(tts.spoken, ['a', 'b', 'c']);
    });

    test('stop ends the reading before the later lines', () async {
      final tts = FakeTts(speakFor: const Duration(milliseconds: 80));
      final voice = CprVoiceService(engine: tts);
      final done = voice.read(['a', 'b', 'c'], gap: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await voice.stop();
      await done;
      expect(tts.spoken, ['a']);
    });

    test('a new reading replaces the one in progress', () async {
      final tts = FakeTts(speakFor: const Duration(milliseconds: 80));
      final voice = CprVoiceService(engine: tts);
      final first = voice.read(['a', 'b'], gap: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final second = voice.read(['x'], gap: Duration.zero);
      await Future.wait([first, second]);
      expect(tts.spoken, ['a', 'x']);
    });

    test('a missing TTS voice never throws', () async {
      final voice = CprVoiceService(engine: FakeTts(failSetup: true));
      await voice.read(['a']);
      await voice.say('b');
      await voice.stop();
      expect(voice.unavailable, isTrue);
    });

    test('a failing speak call never throws', () async {
      final voice = CprVoiceService(engine: FakeTts(failSpeak: true));
      await voice.read(['a', 'b']);
    });

    test('the spoken script has every key fact and nothing a voice would garble', () {
      final script = AppStrings.cprVoiceScript.join(' ');
      expect(script, contains('one one two'));
      expect(script, contains('hundred and ten'));
      expect(script, contains('five to six centimetres'));
      expect(script, contains('defibrillator'));
      expect(script, isNot(contains(RegExp(r'[0-9]'))), reason: 'digits are read badly');
      expect(script, isNot(contains('CPR')), reason: 'spelled out as C P R');
      expect(AppStrings.cprVoiceScript.length, greaterThanOrEqualTo(AppStrings.cprQuickSteps.length));
    });
  });

  group('CPR card voice', () {
    Future<ProviderContainer> pumpCard(WidgetTester tester, FakeTts tts,
        {bool voiceOn = true}) async {
      final container = ProviderContainer(overrides: [
        cprVoiceServiceProvider.overrideWithValue(CprVoiceService(engine: tts)),
      ]);
      addTearDown(container.dispose);
      container
          .read(settingsProvider.notifier)
          .update((s) => s.copyWith(voiceGuidance: voiceOn));
      final router = GoRouter(routes: [
        GoRoute(
          path: '/',
          builder: (c, s) =>
              const Scaffold(body: SingleChildScrollView(child: CprQuickCard())),
        ),
        GoRoute(path: '/cpr', builder: (c, s) => const Scaffold(body: Text('GUIDE OPENED'))),
      ]);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(routerConfig: router),
      ));
      return container;
    }

    testWidgets('reads the steps aloud as soon as it opens', (tester) async {
      final tts = FakeTts();
      await pumpCard(tester, tts);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(tts.spoken, AppStrings.cprVoiceScript);
    });

    testWidgets('stays silent when voice guidance is off, but the button still reads',
        (tester) async {
      final tts = FakeTts();
      await pumpCard(tester, tts, voiceOn: false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(tts.spoken, isEmpty);

      await tester.tap(find.byIcon(Icons.volume_up));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(tts.spoken, AppStrings.cprVoiceScript);
    });

    testWidgets('the speaker button stops it, and opening the guide stops it',
        (tester) async {
      final tts = FakeTts(speakFor: const Duration(seconds: 2));
      await pumpCard(tester, tts);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.volume_off), findsOneWidget); // speaking now

      await tester.tap(find.byIcon(Icons.volume_off));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.volume_up), findsOneWidget);
      final afterStop = tts.spoken.length;
      await tester.pump(const Duration(seconds: 10));
      expect(tts.spoken.length, afterStop);

      await tester.tap(find.text(AppStrings.cprNowButton));
      await tester.pumpAndSettle();
      expect(find.text('GUIDE OPENED'), findsOneWidget);
    });
  });
}
