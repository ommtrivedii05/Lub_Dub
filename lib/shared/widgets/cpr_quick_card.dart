import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';

/// The CPR steps, shown straight on the emergency screen so nobody has to find
/// them, with a button to the full guide (metronome and timer).
class CprQuickCard extends StatelessWidget {
  const CprQuickCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
                onPressed: () => context.push('/cpr'),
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
