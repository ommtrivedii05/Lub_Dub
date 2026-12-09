import '../../core/constants/thresholds.dart';
import '../../data/models/risk_assessment.dart';
import 'ecg_ml_classifier.dart';
import 'risk_classifier.dart';
import 'rule_based_classifier.dart';

/// The ECG model combined with the rule-based classifier, so one picture of the
/// patient uses everything the hardware measures.
///
/// The model sees only the ECG. The rules see heart rate, SpO2, motion, falls and
/// the electrode state. Combining them:
///  * the shown level is the **worse** of the two;
///  * during high motion an ECG model alert is lowered one step (warning becomes
///    normal, emergency becomes warning) and says "possible motion artifact",
///    because movement noise looks like an arrhythmia. Heart rate, SpO2 and fall
///    findings from the rules are never lowered;
///  * a recent fall together with an abnormal ECG result is an emergency;
///  * while the model is not running (loading, warming up, no ECG) the rules
///    decide alone.
class FusedClassifier implements RiskClassifier {
  FusedClassifier({required this.ml, required this.rules});

  final EcgMlClassifier ml;
  final RuleBasedClassifier rules;

  @override
  String get id => 'ml+rules';

  @override
  RiskAssessment assess(VitalsWindow window) {
    final mlResult = ml.assess(window);
    if (window.isEmpty || ml.status != MlStatus.running) {
      // The ML classifier already fell back to the rules (and says why).
      return mlResult;
    }
    final ruleResult = rules.assess(window);

    final reasons = <String>[];
    var mlLevel = mlResult.level;
    final highMotion = window.recentActivity() >= Thresholds.highMotion;
    if (highMotion && mlLevel != RiskLevel.normal) {
      mlLevel = RiskLevel.values[mlLevel.index - 1];
      reasons.add('ECG model alert lowered: strong movement, possible motion artifact');
    }

    final p = window.latest;
    final fall = rules.thresholds.fallSensitivity >= 0.1 &&
        p.motion.fallDetected &&
        (p.motion.fallAgeSeconds ?? 0) <= Thresholds.fallRelevantSeconds;

    var level = mlLevel > ruleResult.level ? mlLevel : ruleResult.level;
    if (fall && mlLevel != RiskLevel.normal) {
      level = RiskLevel.emergency;
      reasons.add('Fall together with an abnormal ECG');
    }

    // Confidence comes from whichever source decided the level.
    final fromMl = !(ruleResult.level > mlLevel);
    final confidence = fromMl ? mlResult.confidence : ruleResult.confidence;

    final seen = <String>{};
    final merged = [
      ...reasons,
      ...mlResult.reasons,
      ...ruleResult.reasons,
    ].where(seen.add).toList();
    return RiskAssessment(level: level, confidence: confidence, reasons: merged);
  }
}
