import '../../core/constants/sensor_config.dart';
import '../../core/constants/thresholds.dart';
import '../../data/models/risk_assessment.dart';
import 'ecg_ml_classifier.dart';
import 'risk_classifier.dart';
import 'rule_based_classifier.dart';

/// The ML team's alert logic (`final_status` in reference_inference.py): the ECG
/// model's confirmed verdict combined with SpO2, heart rate, motion and falls.
///
///  * an ECG emergency, a flat ECG with the leads on ("check the person") or a
///    fall: **emergency**;
///  * SpO2 at or below 91 together with a bad heart rate or an ECG warning:
///    **emergency**;
///  * SpO2 at or below 91, or heart rate at or below 40, or at or above 131
///    (the high limit is ignored during heavy motion): **warning**;
///  * electrodes off: "check electrodes" (normal level);
///  * an ECG warning is shown unless the person is moving heavily;
///  * otherwise normal.
///
/// While the model is not running (loading, first 10 s, no ECG) the rule-based
/// classifier decides alone, and says so.
class FusedClassifier implements RiskClassifier {
  FusedClassifier({required this.ml, required this.rules});

  final EcgMlClassifier ml;
  final RuleBasedClassifier rules;

  @override
  String get id => 'ml+vitals';

  @override
  RiskAssessment assess(VitalsWindow window) {
    final mlResult = ml.assess(window);
    if (window.isEmpty) return mlResult;
    final status = ml.status;
    final ecgReady = status == MlStatus.running ||
        status == MlStatus.checkThePerson ||
        status == MlStatus.checkElectrodes;
    if (!ecgReady) {
      // The ML classifier already fell back to the rules (and says why).
      return mlResult;
    }

    final p = window.latest;
    final reasons = <String>[];

    final checkElectrodes = status == MlStatus.checkElectrodes;
    final ecgLevel = checkElectrodes ? RiskLevel.normal : mlResult.level;
    final ecgEmergency = !checkElectrodes && ecgLevel == RiskLevel.emergency;
    final ecgWarning = !checkElectrodes && ecgLevel == RiskLevel.warning;

    // Heavy motion: several packets in a row of strong movement.
    final ps = window.packets;
    final heavy = ps.length >= SensorConfig.heavyMotionPackets &&
        ps
            .sublist(ps.length - SensorConfig.heavyMotionPackets)
            .every((q) => q.motion.activityLevel >= Thresholds.highMotion);

    // A fall reported by the chest unit (it can be switched off in Settings).
    final m = p.motion;
    final fallAge = m.fallAgeSeconds ?? 0;
    final fall = rules.thresholds.fallSensitivity >= 0.1 &&
        m.fallDetected &&
        fallAge <= Thresholds.fallRelevantSeconds;

    // Wrist readings, only when the wrist sensor has a usable signal.
    final wristOk = p.wristBand.usable;
    final spo2 = (wristOk && p.spo2 > 0) ? p.spo2 : null;
    final hr = (wristOk && p.heartRate > 0) ? p.heartRate : null;
    final lowO2 = spo2 != null && spo2 <= SensorConfig.teamSpo2Low;
    final badHr = hr != null &&
        (hr <= SensorConfig.teamHrLow || (hr >= SensorConfig.teamHrHigh && !heavy));

    if (lowO2) reasons.add('SpO2 $spo2%, low');
    if (hr != null && hr <= SensorConfig.teamHrLow) {
      reasons.add('HR $hr bpm, very low');
    } else if (hr != null && hr >= SensorConfig.teamHrHigh) {
      reasons.add(heavy
          ? 'HR $hr bpm, high but moving heavily (not counted)'
          : 'HR $hr bpm, very high');
    }
    if (fall) reasons.add('Fall detected $fallAge s ago');
    if (ecgWarning && heavy) reasons.add('ECG warning ignored: strong movement, possible motion artifact');

    RiskLevel level;
    if (ecgEmergency || fall) {
      level = RiskLevel.emergency;
    } else if (lowO2 && (badHr || ecgWarning)) {
      level = RiskLevel.emergency;
    } else if (lowO2 || badHr) {
      level = RiskLevel.warning;
    } else if (checkElectrodes) {
      level = RiskLevel.normal;
    } else if (ecgWarning && !heavy) {
      level = RiskLevel.warning;
    } else {
      level = RiskLevel.normal;
    }

    final fromEcg = ecgEmergency || checkElectrodes || (ecgWarning && !heavy);
    final seen = <String>{};
    final merged = [...mlResult.reasons, ...reasons].where(seen.add).toList();
    return RiskAssessment(
      level: level,
      confidence: fromEcg ? mlResult.confidence : 0.9,
      reasons: merged,
    );
  }
}
