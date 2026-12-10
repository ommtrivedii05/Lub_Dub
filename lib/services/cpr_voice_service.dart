import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';

/// The text-to-speech engine, behind an interface so tests can use a fake.
abstract class TtsEngine {
  Future<void> setup();

  /// Completes when the phrase has been spoken (or was stopped).
  Future<void> speak(String text);
  Future<void> stop();
  Future<void> dispose();
}

class FlutterTtsEngine implements TtsEngine {
  FlutterTts? _tts;

  @override
  Future<void> setup() async {
    final tts = _tts ??= FlutterTts();
    await tts.awaitSpeakCompletion(true);
    // Indian English first, the phone's default voice if that is not installed.
    try {
      final ok = await tts.isLanguageAvailable('en-IN');
      await tts.setLanguage(ok == true ? 'en-IN' : 'en-US');
    } catch (_) {}
    await tts.setSpeechRate(0.45); // slower than normal: clear under stress
    await tts.setVolume(1.0);
    await tts.setPitch(1.0);
  }

  @override
  Future<void> speak(String text) async {
    await _tts?.speak(text);
  }

  @override
  Future<void> stop() async {
    await _tts?.stop();
  }

  @override
  Future<void> dispose() async {
    await _tts?.stop();
  }
}

/// Reads the CPR instructions aloud. Every engine call is guarded so a missing
/// or broken text-to-speech voice never throws into the emergency screens.
class CprVoiceService {
  CprVoiceService({TtsEngine? engine}) : _engine = engine ?? FlutterTtsEngine();

  final TtsEngine _engine;
  bool _ready = false;
  bool _failed = false;
  int _run = 0;

  /// True when the voice engine could not start (no TTS voice installed).
  bool get unavailable => _failed;

  Future<bool> _init() async {
    if (_ready) return true;
    if (_failed) return false;
    try {
      await _engine.setup();
      _ready = true;
    } catch (_) {
      _failed = true;
    }
    return _ready;
  }

  /// Speaks [lines] one after the other, with a short pause between them.
  /// Starting a new read, or calling [stop], ends this one at once.
  Future<void> read(
    List<String> lines, {
    Duration gap = const Duration(milliseconds: 500),
  }) async {
    final run = ++_run;
    try {
      await _engine.stop();
    } catch (_) {}
    if (!await _init() || run != _run) return;
    for (var i = 0; i < lines.length; i++) {
      if (run != _run) return;
      try {
        await _engine.speak(lines[i]);
      } catch (_) {
        return;
      }
      if (run != _run) return;
      if (i < lines.length - 1 && gap > Duration.zero) await Future<void>.delayed(gap);
    }
  }

  Future<void> say(String line) => read([line], gap: Duration.zero);

  Future<void> stop() async {
    _run++;
    try {
      await _engine.stop();
    } catch (_) {}
  }

  Future<void> dispose() async {
    _run++;
    try {
      await _engine.dispose();
    } catch (_) {}
  }
}
