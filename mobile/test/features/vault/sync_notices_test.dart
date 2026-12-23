// What the vault page says about sync when nothing else on it would.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';

void main() {
  testWidgets('the vault page says that sync stopped, and that a space that was left kept items here', (tester) async {
    final app = TestApp();
    await tester.runAsync(() => app.createVault('pw'));
    await app.pump(tester);
    await app.unlock(tester, 'pw');
    expect(find.text(t('sync.stopped')), findsNothing);
    expect(find.text(t('sync.leftSpace')), findsNothing);

    final sync = app.container.read(syncProvider.notifier);
    sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.kemlockOlder));
    sync.setLeftSpaces({'5a5a5a5a-0000-4000-8000-000000000001'});
    await tester.pumpAndSettle();

    expect(find.text(t('sync.stopped')), findsOneWidget);
    expect(find.text(t('sync.leftSpace')), findsOneWidget);
  });
}
