import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../providers/alert_providers.dart';

/// The CPR steps, shown straight on the emergency screen so nobody has to find
/// them, read aloud when the screen opens, with a button to the full guide
/// (metronome and timer).
class CprQuickCard extends ConsumerStatefulWidget {
  const CprQuickCard({super.key});

  @override
  ConsumerState<CprQuickCard> createState() => _CprQuickCardState();
}

class _CprQuickCardState extends ConsumerState<CprQuickCard> {
  late final CprVoiceController _voice;

  @override
  void initState() {
    super.initState();
    _voice = ref.read(cprVoiceProvider.notifier);
    // Speak once the screen is up. Does nothing if voice guidance is off.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _voice.readSteps();
    });
  }

  @override
  void dispose() {
    _voice.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final speaking = ref.watch(cprVoiceProvider);
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.emergency, width: 2),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.favorite, color: AppColors.emergency, size: 30),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(AppStrings.cprNowTitle,
                      style: theme.textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w800, color: AppColors.emergency)),
                ),
                IconButton(
                  tooltip: speaking ? AppStrings.cprStopReading : AppStrings.cprReadAloud,
                  iconSize: 32,
                  icon: Icon(speaking ? Icons.volume_off : Icons.volume_up,
                      color: AppColors.emergency),
                  onPressed: () => speaking
                      ? _voice.stop()
                      : _voice.readSteps(force: true),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(AppStrings.cprNowSubtitle, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 10),
            for (var i = 0; i < AppStrings.cprQuickSteps.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 13,
                      backgroundColor: AppColors.emergency,
                      child: Text('${i + 1}',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(AppStrings.cprQuickSteps[i],
                          style: theme.textTheme.bodyLarge?.copyWith(height: 1.3)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 4),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF00695C), foregroundColor: Colors.white),
                onPressed: () {
                  // The guide has its own beat; do not talk over it.
                  _voice.stop();
                  context.push('/cpr');
                },
                icon: const Icon(Icons.play_arrow, size: 28),
                label: const Text(AppStrings.cprNowButton, style: TextStyle(fontSize: 17)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
