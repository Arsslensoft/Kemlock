import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/security_local.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock_core/models/health_ignore.dart';

import '../../helpers/app_harness.dart';

// A card of a shared space the account may not edit: its expiry is dismissed on this phone alone, which the reminders must follow
const _shared = PaymentCard(id: 'c1', name: 'Shared Visa', expMonth: 11, expYear: 2026, spaceId: 'fam', addedAt: 0);
const _dismissed = HealthIgnoreEntry(at: 1, context: '2026-11-30');

Future<TestApp> _open(WidgetTester tester, {bool dismissedBefore = false}) async {
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    await app.vaultStore.saveCards(const [_shared], session);
    if (dismissedBefore) {
      await app.vaultStore.saveEncryptedValue(keyLocalHealthIgnore, {
        'c1': {'expiring': _dismissed.toJson()},
      }, session);
    }
  });
  app.store.setItem(prefsKey, jsonEncode({'keyReminders': true}));
  await app.pump(tester);
  await app.unlock(tester, 'pw');
  await tester.pumpAndSettle();
  return app;
}

void main() {
  testWidgets('follow this phone’s dismissal of a shared card’s expiry, when it is made and when it is brought back', (tester) async {
    final app = await _open(tester);
    expect(app.reminders.scheduled, isNotEmpty);

    // In the test's own time, as the hub's Dismiss runs: the resync it starts is pumped with the rest
    await app.container.read(localHealthIgnoreProvider.notifier).dismiss('c1', 'expiring', _dismissed);
    await tester.pumpAndSettle();
    expect(app.reminders.scheduled, isEmpty);

    await app.container.read(localHealthIgnoreProvider.notifier).restore('c1', 'expiring');
    await tester.pumpAndSettle();
    expect(app.reminders.scheduled, isNotEmpty);
  });

  testWidgets('wait for the dismissals this phone kept, when the vault opens: none is scheduled for a dismissed expiry', (tester) async {
    final app = await _open(tester, dismissedBefore: true);

    expect(app.container.read(localHealthIgnoreProvider), contains('c1'));
    expect(app.reminders.scheduled, isEmpty);
    expect(app.reminders.calls.where((call) => call.startsWith('schedule')), isEmpty, reason: 'not scheduled and cancelled again either');
  });
}
