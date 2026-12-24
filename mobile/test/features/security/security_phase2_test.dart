import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kemlock/features/cards/card_sheet.dart';
import 'package:kemlock/features/security/report_settings.dart';
import 'package:kemlock/features/security/security_actions.dart' show restoreFinding;
import 'package:kemlock/features/security/security_local.dart';
import 'package:kemlock/features/security/security_page.dart';
import 'package:kemlock/features/security/security_report.dart' show securityReportProvider;
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock/router.dart';
import 'package:kemlock_core/features/reports/report_types.dart' show Finding, FindingKind;
import 'package:kemlock_core/models/health_ignore.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart' show tapOn;
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../backup/backup_test_kit.dart' show FakeLinks;

/// The test clock's now, so a login added then is not an old password.
const _fresh = 1792141200000;

const _strong = 'Hq4#wZ9-rLm2!vT8x';
const _other = 'Pj7!xK3#nQ8-wD5z';

final _jan2024 = DateTime.utc(2024).millisecondsSinceEpoch;

/// A login whose password is a year and more old, with a site that has a public host.
final _dusty = Login(
  id: 'o1',
  name: 'Dusty Forum',
  username: 'ada',
  password: _strong,
  websites: const ['dusty.example'],
  passwordChangedAt: _jan2024,
  addedAt: _fresh,
);

const _weak = Login(id: 'w1', name: 'Weak Blog', username: 'ada', password: 'summer2024', websites: ['weak.example'], addedAt: _fresh);

/// An old card, one that expires in a few weeks, a passport, and an old SSH key, as of 16 October 2026.
const _expiredCard = PaymentCard(id: 'c1', name: 'Old Visa', expMonth: 1, expYear: 2026, addedAt: _fresh);
const _soonCard = PaymentCard(id: 'c2', name: 'Soon Mastercard', expMonth: 11, expYear: 2026, addedAt: _fresh);
const _passport = Identity(
  id: 'i1',
  name: 'Me',
  addedAt: _fresh,
  documents: [IdentityDocument(id: 'd1', type: 'passport', number: 'P1234567', expiresOn: '2027-03-01')],
);
const _sshKey = VaultKey(
  id: 'k1',
  name: 'Deploy key',
  kind: KeyKind.ssh,
  algorithm: 'ed25519',
  privateKey: 'AA==',
  origin: KeyOrigin.imported,
  addedAt: _fresh,
  expiresOn: '2026-01-15',
);

Future<TestApp> _open(
  WidgetTester tester, {
  List<Login> logins = const [],
  List<PaymentCard> cards = const [],
  List<Identity> identities = const [],
  List<VaultKey> keys = const [],
  List<Override> overrides = const [],
  String route = securityPath,
}) async {
  tester.view.physicalSize = const Size(800, 5200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    await app.vaultStore.saveLogins(logins, session);
    await app.vaultStore.saveCards(cards, session);
    await app.vaultStore.saveIdentities(identities, session);
    await app.vaultStore.saveKeys(keys, session);
  });
  await app.pump(tester, overrides: overrides);
  await app.unlock(tester, 'pw');
  app.container.read(routerProvider).go(route);
  await tester.pumpAndSettle();
  return app;
}

Finder _report(String kind) => find.byKey(ValueKey('report:$kind'));

Finder _in(Finder card, String text) => find.descendant(of: card, matching: find.text(text));

Finder _finding(String id) => find.byKey(ValueKey('finding:$id'));

String _day(int year, int month, int day) => DateFormat.yMMMd('en').format(DateTime.utc(year, month, day));

// docs/security-reports.md, sections 3, 4, 6 and 11, as plans 4 to 6, 12 to 14, 17 and 18 ask for them
void main() {
  group('the phase 2 reports', () {
    testWidgets('are each listed with their severity and count, expired items above the ones expiring soon', (tester) async {
      await _open(
        tester,
        logins: [
          _dusty,
          const Login(
            id: 'p1',
            name: 'Octo',
            username: 'o',
            password: _other,
            websites: ['github.com'],
            codeWarning: false,
            addedAt: _fresh,
          ),
          const Login(id: 'm1', name: 'No site', username: 'x', password: 'Zq8!mW3#rT6-vB1?', addedAt: _fresh),
          const Login(id: 'm2', name: 'Blank', username: 'x', websites: ['blank.example'], addedAt: _fresh),
          const Login(
            id: 'h1',
            name: 'Reborn',
            username: 'x',
            password: 'Vm5#tY2-kLp9!xC4s',
            websites: ['reborn.example'],
            addedAt: _fresh,
          ),
          const Login(
            id: 'h2',
            name: 'Keeper',
            username: 'x',
            password: 'Rn3!bF8#wQz-6hJe',
            websites: ['keeper.example'],
            previousPasswords: [PreviousPassword(password: 'Vm5#tY2-kLp9!xC4s', until: 1)],
            addedAt: _fresh,
          ),
        ],
        cards: const [_expiredCard, _soonCard],
        identities: const [_passport],
        keys: const [_sshKey],
      );

      for (final (kind, severity, count) in [
        ('old', 'medium', 1),
        ('expired', 'medium', 2),
        ('expiring', 'info', 2),
        ('historyReused', 'info', 1),
        ('passkeyAvailable', 'info', 1),
        ('missingFields', 'info', 2),
      ]) {
        expect(_report(kind), findsOneWidget, reason: kind);
        expect(find.text(t('security.report.$kind')), findsOneWidget, reason: kind);
        expect(_in(_report(kind), t('security.severity.$severity').toUpperCase()), findsOneWidget, reason: kind);
        expect(_in(_report(kind), t('security.report.count', {'count': count})), findsOneWidget, reason: kind);
      }
      expect(
        tester.getTopLeft(_report('expired')).dy,
        lessThan(tester.getTopLeft(_report('expiring')).dy),
        reason: 'an expired item ranks above one that is about to expire',
      );

      // What each finding says
      expect(_in(_finding('old:o1'), t('security.detail.old', {'days': 1019})), findsOneWidget);
      expect(
        _in(
          _finding('expired:c1@2026-01-31'),
          t('security.detail.expired', {'type': t('security.dated.type.card'), 'date': _day(2026, 1, 31)}),
        ),
        findsOneWidget,
      );
      expect(
        _in(
          _finding('expired:k1@2026-01-15'),
          t('security.detail.expired', {'type': t('security.dated.type.sshKey'), 'date': _day(2026, 1, 15)}),
        ),
        findsOneWidget,
      );
      expect(
        _in(
          _finding('expiring:i1@2027-03-01'),
          t('security.detail.expiring', {'type': t('security.dated.type.passport'), 'date': _day(2027, 3, 1), 'days': 136}),
        ),
        findsOneWidget,
      );
      expect(_in(_finding('historyReused:h1'), t('security.detail.historyReused', {'count': 1})), findsOneWidget);
      expect(_in(_finding('passkeyAvailable:p1'), t('security.detail.passkeyAvailable', {'domain': 'github.com'})), findsOneWidget);
      expect(_in(_finding('missingFields:m1'), t('security.detail.missing.website')), findsOneWidget);
      expect(_in(_finding('missingFields:m2'), t('security.detail.missing.password')), findsOneWidget);
    });

    testWidgets('open the card, identity or key an expiry names', (tester) async {
      await _open(tester, logins: [_weak], cards: const [_expiredCard]);

      await tapOn(tester, find.descendant(of: _finding('expired:c1@2026-01-31'), matching: find.text('Old Visa')));

      expect(find.byType(CardSheet), findsOneWidget);
    });

    testWidgets('show an expiry in a vault that has no login', (tester) async {
      await _open(tester, cards: const [_expiredCard]);

      expect(_report('expired'), findsOneWidget);
      expect(find.text(t('security.noLogins')), findsNothing);
    });

    testWidgets('leave a card with no year, and an item with an expiry far away, out', (tester) async {
      await _open(
        tester,
        logins: [_weak],
        cards: const [
          PaymentCard(id: 'c3', name: 'Undated', addedAt: _fresh),
          PaymentCard(id: 'c4', name: 'Far card', expMonth: 12, expYear: 2031, addedAt: _fresh),
        ],
      );

      expect(_report('expired'), findsNothing);
      expect(_report('expiring'), findsNothing);
    });
  });

  group('the score ring', () {
    testWidgets('shows the score of the report: 38 for one weak password', (tester) async {
      await _open(tester, logins: [_weak]);

      // T = 1, one high finding on one item weighs 4: floor((1005 + 2 * 4) / (10 + 4 * 4)) = 38
      expect(find.byKey(const ValueKey('security-score')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('security-score')), matching: find.text('38')), findsOneWidget);
      expect(tester.widget<CircularProgressIndicator>(find.byKey(const ValueKey('security-score-ring'))).value, 0.38);
    });

    testWidgets('is 100 when nothing is wrong', (tester) async {
      await _open(
        tester,
        logins: const [
          Login(id: 'g', name: 'Good', password: _strong, websites: ['good.example'], addedAt: _fresh),
        ],
      );

      expect(find.descendant(of: find.byKey(const ValueKey('security-score')), matching: find.text('100')), findsOneWidget);
    });

    testWidgets('says "No score yet" while the vault has no login', (tester) async {
      await _open(tester);

      expect(find.text(t('security.score.none')), findsOneWidget);
      expect(find.byKey(const ValueKey('security-score-value')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('security-score-value'))).data, isNot(matches(RegExp(r'\d'))));
    });

    testWidgets('moves when a finding is dismissed', (tester) async {
      await _open(tester, logins: [_weak]);
      await tapOn(tester, find.byKey(const ValueKey('dismiss:weak:w1')));

      expect(find.descendant(of: find.byKey(const ValueKey('security-score')), matching: find.text('100')), findsOneWidget);
    });
  });

  group('"Change on site" and "Open site"', () {
    Finder changeOnSite(String finding, String host) => find.byKey(ValueKey('change-password:$finding:$host'));
    Finder openSite(String finding, String host) => find.byKey(ValueKey('open-site:$finding:$host'));

    testWidgets('open the well-known change-password page and the site, outside the app', (tester) async {
      final links = FakeLinks();
      await _open(tester, logins: [_weak], overrides: [links.asOverride]);
      expect(find.descendant(of: _finding('weak:w1'), matching: find.text(t('security.action.changeOnSite'))), findsOneWidget);

      await tapOn(tester, changeOnSite('weak:w1', 'weak.example'));
      expect(links.opened, [Uri.parse('https://weak.example/.well-known/change-password')]);

      await tapOn(tester, openSite('weak:w1', 'weak.example'));
      expect(links.opened.last, Uri.parse('https://weak.example/'));
      expect(links.opened, hasLength(2), reason: 'nothing else was opened or asked first');
    });

    testWidgets('are on every password finding: old, reused and compromised sites too', (tester) async {
      await _open(
        tester,
        logins: [
          _dusty,
          const Login(id: 'r1', name: 'First', password: _other, websites: ['first.example'], addedAt: _fresh),
          const Login(id: 'r2', name: 'Second', password: _other, websites: ['second.example'], addedAt: _fresh),
          Login(
            id: 'ad',
            name: 'Adobe ID',
            password: 'Wd6#sN4-yHq7!zB3m',
            websites: const ['adobe.com'],
            passwordChangedAt: DateTime.utc(2010).millisecondsSinceEpoch,
            addedAt: _fresh,
          ),
        ],
      );

      expect(changeOnSite('old:o1', 'dusty.example'), findsOneWidget);
      expect(
        find.byWidgetPredicate((widget) {
          final key = widget.key;
          return key is ValueKey<String> && key.value.startsWith('change-password:compromisedSite:ad@');
        }),
        findsOneWidget,
      );
      // A group on two sites has a pair for each, named by its host
      expect(changeOnSite('reused:r1,r2', 'first.example'), findsOneWidget);
      expect(changeOnSite('reused:r1,r2', 'second.example'), findsOneWidget);
      expect(find.text(t('security.action.changeOn', {'host': 'second.example'})), findsOneWidget);
    });

    testWidgets('are not offered for a login with no public host', (tester) async {
      await _open(
        tester,
        logins: const [
          Login(id: 'ip', name: 'Router', password: 'summer2024', uris: [WebsiteRule('https://192.168.1.1/')], addedAt: _fresh),
          Login(id: 'lh', name: 'Local', password: 'winter2023', uris: [WebsiteRule('https://localhost:8080/')], addedAt: _fresh),
          Login(id: 'ns', name: 'No site', password: 'spring2022', addedAt: _fresh),
        ],
      );

      expect(_finding('weak:ip'), findsOneWidget);
      expect(_finding('weak:lh'), findsOneWidget);
      expect(_finding('weak:ns'), findsOneWidget);
      expect(find.text(t('security.action.changeOnSite')), findsNothing);
      expect(find.text(t('security.action.openSite')), findsNothing);
      expect(find.byKey(const ValueKey('dismiss:weak:ip')), findsOneWidget, reason: 'the other actions stay');
    });

    testWidgets('are not offered on a finding that is not about the password', (tester) async {
      await _open(
        tester,
        logins: const [
          Login(id: 'p1', name: 'Octo', password: _other, websites: ['github.com'], codeWarning: false, addedAt: _fresh),
        ],
      );

      expect(_finding('passkeyAvailable:p1'), findsOneWidget);
      expect(find.text(t('security.action.changeOnSite')), findsNothing);
    });
  });

  group('dismissing an expiry', () {
    testWidgets('writes healthIgnore on the card, takes the finding off the hub, and Undo brings it back', (tester) async {
      final app = await _open(tester, logins: [_weak], cards: const [_expiredCard]);

      await tapOn(tester, find.byKey(const ValueKey('dismiss:expired:c1@2026-01-31')));

      expect(_report('expired'), findsNothing);
      final card = app.state.cards.single;
      expect(readHealthIgnore(card.extra), {'expired': HealthIgnoreEntry(at: testNow.millisecondsSinceEpoch, context: '2026-01-31')});
      expect(find.text(t('security.dismissed')), findsOneWidget);

      await tapOn(tester, find.text(t('app.undo')));

      expect(_report('expired'), findsOneWidget);
      expect(app.state.cards.single.extra, isNot(contains(healthIgnoreKey)));
    });

    testWidgets('does the same for an identity and a key, in one go', (tester) async {
      final app = await _open(
        tester,
        logins: [_weak],
        identities: const [
          Identity(
            id: 'i1',
            name: 'Me',
            addedAt: _fresh,
            documents: [IdentityDocument(id: 'd1', type: 'passport', number: 'P1', expiresOn: '2026-02-01')],
          ),
        ],
        keys: const [_sshKey],
      );

      await tapOn(tester, find.byKey(const ValueKey('dismiss:expired:i1@2026-02-01')));
      await tester.pump(const Duration(seconds: 10));
      await tapOn(tester, find.byKey(const ValueKey('dismiss:expired:k1@2026-01-15')));

      expect(_report('expired'), findsNothing);
      expect(readHealthIgnore(app.state.identities.single.extra), contains('expired'));
      expect(readHealthIgnore(app.state.keys.single.extra)['expired']?.context, '2026-01-15');
    });

    testWidgets('on a shared card the member can’t edit, it stays on this phone and the card is not touched', (tester) async {
      final app = await _open(
        tester,
        logins: [_weak],
        cards: [_expiredCard.copyWith(spaceId: 'fam')],
      );

      await tapOn(tester, find.byKey(const ValueKey('dismiss:expired:c1@2026-01-31')));

      expect(_report('expired'), findsNothing);
      expect(find.text(t('security.dismissed.device')), findsOneWidget);
      expect(app.state.cards.single.extra, isNot(contains(healthIgnoreKey)));
      expect(app.container.read(localHealthIgnoreProvider)['c1'], {
        'expired': HealthIgnoreEntry(at: testNow.millisecondsSinceEpoch, context: '2026-01-31'),
      });
      // Sealed to the vault's key pair, not in the clear
      expect(app.store.getItem(app.vaults.vaultKey(keyLocalHealthIgnore)), isNot(contains('2026-01-31')));

      await tapOn(tester, find.text(t('app.undo')));

      expect(_report('expired'), findsOneWidget);
      expect(app.container.read(localHealthIgnoreProvider), isNot(contains('c1')));
    });

    testWidgets('alerts again when the expiry date changes, as the dismissal was for the old one', (tester) async {
      final app = await _open(tester, logins: [_weak], cards: const [_expiredCard]);
      await tapOn(tester, find.byKey(const ValueKey('dismiss:expired:c1@2026-01-31')));
      expect(_report('expired'), findsNothing);

      await app.controller.updateCard(app.state.cards.single.copyWith(expMonth: 3));
      await tester.pumpAndSettle();

      expect(_finding('expired:c1@2026-03-31'), findsOneWidget);
    });

    testWidgets('restoreFinding writes only the items it was dismissed on and the account may edit', (tester) async {
      const entry = HealthIgnoreEntry(at: 1, context: '2026-01-31');
      final mine = _expiredCard.copyWith(extra: withHealthIgnore(_expiredCard.extra, 'expired', entry));
      final shared = _sshKey.copyWith(spaceId: 'fam', extra: withHealthIgnore(_sshKey.extra, 'expired', entry));
      final app = await _open(tester, logins: [_weak], cards: [mine], keys: [shared]);
      await tester.runAsync(() => app.container.read(localHealthIgnoreProvider.notifier).dismiss('k1', 'expired', entry));
      final finding = Finding(kind: FindingKind.expired, itemIds: const ['c1', 'k1'], context: '2026-01-31');

      final done = await tester.runAsync(() => restoreFinding(app.container, finding, editableIds: const ['c1'], deviceIds: const ['k1']));

      expect(done, isTrue);
      expect(readHealthIgnore(app.state.cards.single.extra), isEmpty);
      expect(readHealthIgnore(app.state.keys.single.extra), {'expired': entry}, reason: 'a shared key the account can’t edit is not saved');
      expect(app.container.read(localHealthIgnoreProvider), isNot(contains('k1')));
    });

    testWidgets('a dismissal the vault locked on writes nothing', (tester) async {
      const entry = HealthIgnoreEntry(at: 1, context: '2026-01-31');
      final app = await _open(tester, logins: [_weak], cards: const [_expiredCard]);
      final key = app.vaults.vaultKey(keyLocalHealthIgnore);
      final before = app.store.getItem(key);

      await tester.runAsync(() async {
        final done = app.container.read(localHealthIgnoreProvider.notifier).dismiss('c1', 'expired', entry);
        app.controller.lock(clearClipboard: false);
        await done;
      });
      await tester.pumpAndSettle();

      expect(app.store.getItem(key), before);
    });
  });

  group('the old-passwords setting', () {
    Finder row() => find.byKey(const ValueKey('old-passwords'));

    testWidgets('is a year by default, and offers 90 days, 180 days, a year, 2 years and off', (tester) async {
      await _open(tester, logins: [_dusty], route: '/settings');

      expect(find.descendant(of: row(), matching: find.text(t('settings.oldPasswords.after365'))), findsOneWidget);
      await tapOn(tester, row());

      for (final days in [90, 180, 365, 730, 0]) {
        expect(find.byKey(ValueKey('old-passwords:$days')), findsOneWidget, reason: '$days');
      }
    });

    testWidgets('turns the report off, and the choice is a synced report setting', (tester) async {
      final app = await _open(tester, logins: [_dusty], route: '/settings');
      expect(app.container.read(oldPasswordDaysProvider), 365);

      await tapOn(tester, row());
      await tapOn(tester, find.byKey(const ValueKey('old-passwords:0')));

      expect(app.container.read(oldPasswordDaysProvider), 0);
      final setting = app.container.read(reportSettingsProvider).oldPasswordDays;
      expect(setting.value, 0);
      expect(setting.changedAt, testNow.millisecondsSinceEpoch);
      expect(app.state.reportSettings, hasLength(1), reason: 'written into the vault’s settings item, which sync carries');
      expect(find.descendant(of: row(), matching: find.text(t('settings.oldPasswords.off'))), findsOneWidget);

      app.container.read(routerProvider).go(securityPath);
      await tester.pumpAndSettle();
      expect(_report('old'), findsNothing);
    });

    testWidgets('90 days finds a password a year-long setting leaves alone, and the hub follows', (tester) async {
      final changedInMay = Login(
        id: 'm',
        name: 'May login',
        password: _strong,
        websites: const ['may.example'],
        passwordChangedAt: DateTime.utc(2026, 5).millisecondsSinceEpoch,
        addedAt: _fresh,
      );
      final app = await _open(tester, logins: [changedInMay], route: '/settings');
      expect(app.container.read(securityReportProvider)!.findings.any((finding) => finding.kind == FindingKind.old), isFalse);

      await tapOn(tester, row());
      await tapOn(tester, find.byKey(const ValueKey('old-passwords:90')));
      app.container.read(routerProvider).go(securityPath);
      await tester.pumpAndSettle();

      expect(app.container.read(oldPasswordDaysProvider), 90);
      expect(_finding('old:m'), findsOneWidget);
    });
  });
}
