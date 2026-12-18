import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/breaches/breach_providers.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show FakeLinks;
import 'breach_kit.dart';

/// The card of the breach Have I Been Pwned calls [name], on the Security hub.
Finder _card(String name) => find.byKey(ValueKey('breach-$name'));

Finder _in(Finder card, String text) => find.descendant(of: card, matching: find.text(text));

/// The breached services of the vault, on the Security hub: the route the old Breaches sheet's cards moved to.
const _hub = '/vault/security';

void main() {
  testWidgets('lists each new breach with its facts, the entries it concerns and what to do', (tester) async {
    await openVaultWith(
      tester,
      accounts: [
        breachAccount('a1', 'Canva', label: 'me@work.example'),
        breachAccount('a2', 'canva.com', label: ''),
        breachAccount('a3', 'GitHub'),
      ],
      services: [breachCodes('s1', 'Canva')],
      route: _hub,
    );

    expect(find.byKey(const ValueKey('report:services')), findsOneWidget);
    expect(find.text(t('security.report.services')), findsOneWidget);
    final canva = _card('Canva');
    expect(canva, findsOneWidget);
    expect(_in(canva, 'Canva'), findsOneWidget);
    expect(_in(canva, 'May 24, 2019 · 137,272,116 accounts · canva.com'), findsOneWidget);
    expect(_in(canva, t('breaches.passwords')), findsOneWidget);
    expect(_in(canva, 'Canva · me@work.example'), findsOneWidget);
    expect(_in(canva, 'canva.com'), findsOneWidget);
    expect(_in(canva, t('breaches.entry.codes', {'name': 'Canva'})), findsOneWidget);
    expect(_in(canva, t('breaches.advice')), findsOneWidget);
    expect(find.descendant(of: canva, matching: find.widgetWithText(TextButton, t('breaches.dealtWith'))), findsOneWidget);
    // A service with no breach is not on the hub
    expect(find.textContaining('GitHub'), findsNothing);
  });

  testWidgets('does not say passwords were taken for a breach that took none', (tester) async {
    await openVaultWith(tester, accounts: [breachAccount('a1', 'Trello')], route: _hub);

    expect(_in(_card('Trello'), 'Jan 16, 2024 · 15,111,945 accounts · trello.com'), findsOneWidget);
    expect(find.text(t('breaches.passwords')), findsNothing);
    expect(_in(_card('Trello'), t('breaches.advice')), findsOneWidget);
  });

  testWidgets('shows the latest listed breach first, and both breaches of one service', (tester) async {
    await openVaultWith(tester, accounts: [breachAccount('a1', 'Twitter'), breachAccount('a2', 'Trello')], route: _hub);

    final tops = [
      for (final name in ['Trello', 'Twitter200M', 'Twitter']) tester.getTopLeft(_card(name)).dy,
    ];
    expect(tops, orderedEquals([...tops]..sort()));
  });

  testWidgets('"Dealt with" takes the breach off the hub for every entry of the service, and the report goes', (tester) async {
    final app = await openVaultWith(
      tester,
      accounts: [breachAccount('a1', 'Trello'), breachAccount('a2', 'Trello')],
      services: [breachCodes('s1', 'Trello')],
      route: _hub,
    );
    expect(find.byKey(const ValueKey('report:services')), findsOneWidget);

    await tester.tap(find.descendant(of: _card('Trello'), matching: find.text(t('breaches.dealtWith'))));
    await tester.pumpAndSettle();

    expect(_card('Trello'), findsNothing);
    expect(find.byKey(const ValueKey('report:services')), findsNothing);
    expect(
      [for (final account in app.state.accounts) account.breachesDismissed],
      [
        ['Trello'],
        ['Trello'],
      ],
    );
    expect(app.state.backupServices.single.breachesDismissed, ['Trello']);
    expect(find.text(t('breaches.snack.dealtWith')), findsOneWidget);
  });

  testWidgets('credits Have I Been Pwned and 2FA Directory, each with a link to its site', (tester) async {
    final links = FakeLinks();
    await openVaultWith(tester, accounts: [breachAccount('a1', 'Trello')], route: _hub, overrides: [links.asOverride]);

    expect(find.text(t('security.credit.hibp')), findsOneWidget);
    await tester.tap(find.text(t('security.credit.hibp')));
    await tester.pump();
    await tester.tap(find.text(t('security.credit.twoFactor')));
    await tester.pump();

    expect(links.opened, [Uri.parse('https://haveibeenpwned.com'), Uri.parse('https://2fa.directory')]);
  });

  testWidgets('links to the service\'s 2FA page from the 2FA Directory list', (tester) async {
    final links = FakeLinks();
    await openVaultWith(tester, accounts: [breachAccount('a1', 'Trello')], route: _hub, overrides: [links.asOverride]);

    await tester.tap(find.text(t('breaches.twoFactorPage')));
    await tester.pump();

    expect(links.opened.single.scheme, 'https');
    expect(links.opened.single.host, 'support.atlassian.com');
  });

  testWidgets('finds the breach of an account in a shared space', (tester) async {
    final app = await openVaultWith(
      tester,
      accounts: [breachAccount('a1', 'Trello').copyWith(spaceId: 'space-1')],
      route: _hub,
    );

    expect(app.container.read(breachFindingsProvider).serviceCount, 1);
    expect(_card('Trello'), findsOneWidget);
  });
}
