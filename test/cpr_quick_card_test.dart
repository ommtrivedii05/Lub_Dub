import 'package:cardio_guard/core/constants/app_strings.dart';
import 'package:cardio_guard/shared/widgets/cpr_quick_card.dart';
import 'package:cardio_guard/providers/alert_providers.dart';
import 'package:cardio_guard/services/cpr_voice_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('the CPR card shows every step and opens the full guide', (tester) async {
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (c, s) => const Scaffold(body: SingleChildScrollView(child: CprQuickCard())),
      ),
      GoRoute(path: '/cpr', builder: (c, s) => const Scaffold(body: Text('GUIDE OPENED'))),
    ]);
    await tester.pumpWidget(ProviderScope(
      overrides: [cprVoiceServiceProvider.overrideWithValue(CprVoiceService(engine: _Silent()))],
      child: MaterialApp.router(routerConfig: router),
    ));

    expect(find.text(AppStrings.cprNowTitle), findsOneWidget);
    for (final step in AppStrings.cprQuickSteps) {
      expect(find.text(step), findsOneWidget);
    }
    // The key facts a bystander needs.
    final all = AppStrings.cprQuickSteps.join(' ');
    expect(all, contains('112'));
    expect(all, contains('5-6 cm'));
    expect(all, contains('110'));

    await tester.tap(find.text(AppStrings.cprNowButton));
    await tester.pumpAndSettle();
    expect(find.text('GUIDE OPENED'), findsOneWidget);
  });
}

class _Silent implements TtsEngine {
  @override
  Future<void> setup() async {}
  @override
  Future<void> speak(String text) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}
