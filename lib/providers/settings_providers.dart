import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/constants/sensor_config.dart';
import '../core/constants/thresholds.dart';
import '../data/local/local_store.dart';

enum ClassifierSource { device, rules, ml, mlRules }

enum ConnectionMode { hotspot, network }

class SettingsState {
  const SettingsState({
    this.thresholds = const Thresholds(),
    this.countdownSeconds = 30,
    this.alarmSound = true,
    this.alarmVibration = true,
    this.voiceGuidance = true,
    this.classifier = ClassifierSource.rules,
    this.themeMode = ThemeMode.system,
    this.retentionDays = 30,
    this.demoMode = true,
    this.connectionMode = ConnectionMode.hotspot,
    this.host = SensorConfig.hotspotHost,
    this.port = SensorConfig.defaultPort,
  });

  final Thresholds thresholds;

  /// 10-60 s.
  final int countdownSeconds;
  final bool alarmSound;
  final bool alarmVibration;
  final bool voiceGuidance;
  final ClassifierSource classifier;
  final ThemeMode themeMode;
  final int retentionDays;
  final bool demoMode;
  final ConnectionMode connectionMode;
  final String host;
  final int port;

  /// Missing or unknown values fall back to the defaults.
  factory SettingsState.fromJson(Map<String, dynamic> json) {
    const d = SettingsState();
    T pick<T extends Enum>(List<T> values, String key, T fallback) =>
        values.asNameMap()[json[key]] ?? fallback;
    return SettingsState(
      thresholds: json['thresholds'] == null
          ? d.thresholds
          : Thresholds.fromJson(json['thresholds'] as Map<String, dynamic>),
      countdownSeconds: (json['countdownSeconds'] as num?)?.toInt() ?? d.countdownSeconds,
      alarmSound: json['alarmSound'] as bool? ?? d.alarmSound,
      alarmVibration: json['alarmVibration'] as bool? ?? d.alarmVibration,
      voiceGuidance: json['voiceGuidance'] as bool? ?? d.voiceGuidance,
      classifier: pick(ClassifierSource.values, 'classifier', d.classifier),
      themeMode: pick(ThemeMode.values, 'themeMode', d.themeMode),
      retentionDays: (json['retentionDays'] as num?)?.toInt() ?? d.retentionDays,
      demoMode: json['demoMode'] as bool? ?? d.demoMode,
      connectionMode: pick(ConnectionMode.values, 'connectionMode', d.connectionMode),
      host: json['host'] as String? ?? d.host,
      port: (json['port'] as num?)?.toInt() ?? d.port,
    );
  }

  Map<String, dynamic> toJson() => {
        'thresholds': thresholds.toJson(),
        'countdownSeconds': countdownSeconds,
        'alarmSound': alarmSound,
        'alarmVibration': alarmVibration,
        'voiceGuidance': voiceGuidance,
        'classifier': classifier.name,
        'themeMode': themeMode.name,
        'retentionDays': retentionDays,
        'demoMode': demoMode,
        'connectionMode': connectionMode.name,
        'host': host,
        'port': port,
      };

  SettingsState copyWith({
    Thresholds? thresholds,
    int? countdownSeconds,
    bool? alarmSound,
    bool? alarmVibration,
    bool? voiceGuidance,
    ClassifierSource? classifier,
    ThemeMode? themeMode,
    int? retentionDays,
    bool? demoMode,
    ConnectionMode? connectionMode,
    String? host,
    int? port,
  }) {
    return SettingsState(
      thresholds: thresholds ?? this.thresholds,
      countdownSeconds: countdownSeconds ?? this.countdownSeconds,
      alarmSound: alarmSound ?? this.alarmSound,
      alarmVibration: alarmVibration ?? this.alarmVibration,
      voiceGuidance: voiceGuidance ?? this.voiceGuidance,
      classifier: classifier ?? this.classifier,
      themeMode: themeMode ?? this.themeMode,
      retentionDays: retentionDays ?? this.retentionDays,
      demoMode: demoMode ?? this.demoMode,
      connectionMode: connectionMode ?? this.connectionMode,
      host: host ?? this.host,
      port: port ?? this.port,
    );
  }
}

class SettingsNotifier extends Notifier<SettingsState> {
  static const _file = 'settings.json';

  @override
  SettingsState build() {
    final store = ref.watch(localStoreProvider);
    listenSelf((previous, next) {
      if (previous != null) store?.write(_file, next.toJson());
    });
    return store?.read(
            _file, (j) => SettingsState.fromJson(j as Map<String, dynamic>)) ??
        const SettingsState();
  }

  void update(SettingsState Function(SettingsState s) change) => state = change(state);

  void setThresholds(Thresholds t) => state = state.copyWith(thresholds: t);
  void setCountdown(int seconds) =>
      state = state.copyWith(countdownSeconds: seconds.clamp(10, 60));
  void setClassifier(ClassifierSource c) => state = state.copyWith(classifier: c);
  void setThemeMode(ThemeMode m) => state = state.copyWith(themeMode: m);
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, SettingsState>(SettingsNotifier.new);

/// Axis display preferences of the live ECG, shared with the mini ECG.
final ecgSpeedProvider = StateProvider<double>((ref) => 25);
final ecgGainProvider = StateProvider<double>((ref) => 10);