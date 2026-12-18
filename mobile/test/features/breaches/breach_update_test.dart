import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/features/breaches/breach_providers.dart';
import 'package:kemlock/features/security/report_settings.dart';
import 'package:kemlock/platform/network.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock_core/features/reports/report_lists.dart';
import 'package:kemlock_core/features/reports/report_lists_refresh.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import 'breach_kit.dart';
import 'breach_list_test.dart' show hibpFixture;
import 'fake_hibp.dart';

// The phone ships with the fixture's breaches but Trello's; Have I Been Pwned has since
// listed Trello's, last.
final _withoutTrello = [
  for (final breach in hibpFixture())
    if ((breach! as Map<String, Object?>)['Name'] != 'Trello') breach,
];
final _trello = hibpFixture().firstWhere((breach) => (breach! as Map<String, Object?>)['Name'] == 'Trello');
final _shippedLists = ReportLists(
  breaches: BreachesFile.fromHibp(_withoutTrello, generated: '2026-10-01'),
  twoFactor: testReportLists.twoFactor,
  passkeys: testReportLists.passkeys,
);

/// The four requests of a refresh that is due: the newest breach, the breaches, and 2FA Directory's two lists.
const _allFour = ['haveibeenpwned.com', 'haveibeenpwned.com', 'api.2fa.directory', 'passkeys-api.2fa.directory'];

FakeHibp _service() => FakeHibp([..._withoutTrello, _trello]);

/// How many services have a new breach. Nothing on these screens watches the breach list, so it is read once first: a list that
/// is still loading counts for none.
Future<int> _breached(TestApp app) async {
  await app.container.read(breachListProvider.future);
  return app.container.read(breachFindingsProvider).serviceCount;
}

/// What a request holds, to compare two of them.
String _sent(http.Request request) => '${request.method} ${request.url} ${request.headers} ${request.body}';

Finder _switchOf(String primary) => find.descendant(of: find.widgetWithText(GroupRow, primary), matching: find.byType(Switch));

// The refresh itself (what it keeps, what it refuses) is core's, with its own tests; these are about when the app runs it.
void main() {
  // The phone ships with fewer breaches than Have I Been Pwned lists now, so a refresh has something to add
  setUp(() => testBundledListsOverride = _shippedLists);
  tearDown(() => testBundledListsOverride = null);

  testWidgets('makes no request when the account has updates off', (tester) async {
    final hibp = _service();
    final app = await openVaultWith(tester, accounts: [breachAccount('a', 'Trello')], useFixtureList: false, overrides: hibp.overrides);

    expect(hibp.requests, isEmpty);
    expect(await _breached(app), 0);
  });

  testWidgets('moves a vault’s old update preference into the synced settings, checks once, and not again that day', (tester) async {
    final hibp = _service();
    var app = await openVaultWith(
      tester,
      accounts: [breachAccount('a', 'Trello')],
      prefs: {'breachRefresh': true},
      useFixtureList: false,
      overrides: hibp.overrides,
    );

    expect(app.container.read(listRefreshProvider), isTrue);
    expect(app.container.read(reportSettingsProvider).listRefresh.changedAt, testNow.millisecondsSinceEpoch);
    expect(app.store.getItem('backmycodes_prefs'), isNot(contains('breachRefresh')));
    expect(hibp.hosts, _allFour);
    expect(hibp.asked, ['/api/v3/latestbreach', '/api/v3/breaches']);
    expect(app.store.getItem(keyReportBreaches), contains('"Trello"'));
    // The breach is new for the account, without the app starting again
    expect(await _breached(app), 1);

    // The app starts again the same day: the synced setting is still on, the stored list is in use, and nothing is asked
    hibp.requests.clear();
    app = await app.restart(tester);
    await app.unlock(tester, 'pw');
    await tester.pumpAndSettle();
    expect(app.container.read(listRefreshProvider), isTrue);
    expect(hibp.requests, isEmpty);
    expect(await _breached(app), 1);
  });

  testWidgets('turning the synced switch on in Settings checks at once, and the breaches follow', (tester) async {
    final hibp = _service();
    final app = await openVaultWith(tester, accounts: [breachAccount('a', 'Trello')], useFixtureList: false, overrides: hibp.overrides);
    expect(find.text(t('settings.listRefresh.detail')), findsOneWidget);
    expect(tester.widget<Switch>(_switchOf(t('settings.listRefresh'))).value, isFalse);

    await tester.tap(_switchOf(t('settings.listRefresh')));
    await tester.pumpAndSettle();

    expect(app.container.read(listRefreshProvider), isTrue);
    expect(hibp.hosts, _allFour);
    expect(await _breached(app), 1);

    // Off again: the list already on the phone stays in use, and nothing more is asked
    hibp.requests.clear();
    await tester.tap(_switchOf(t('settings.listRefresh')));
    await tester.pumpAndSettle();
    expect(app.container.read(listRefreshProvider), isFalse);
    expect(hibp.requests, isEmpty);
    expect(await _breached(app), 1);
  });

  testWidgets('sends the same requests whatever the vault holds', (tester) async {
    final first = _service();
    await openVaultWith(
      tester,
      accounts: [breachAccount('a', 'Trello'), breachAccount('b', 'Adobe')],
      services: [breachCodes('s', 'Canva')],
      prefs: {'breachRefresh': true},
      useFixtureList: false,
      overrides: first.overrides,
    );
    final second = _service();
    await openVaultWith(
      tester,
      accounts: [breachAccount('z', 'GitHub')],
      prefs: {'breachRefresh': true},
      useFixtureList: false,
      overrides: second.overrides,
    );

    expect(first.requests, hasLength(4));
    expect([for (final request in second.requests) _sent(request)], [for (final request in first.requests) _sent(request)]);
    final sent = first.requests.map(_sent).join(' ');
    for (final secret in ['Trello', 'Adobe', 'Canva', 'example.com', 'JBSWY3DPEHPK3PXP']) {
      expect(sent, isNot(contains(secret)));
    }
  });

  testWidgets('a check that fails shows nothing and leaves the breaches as they were', (tester) async {
    final hibp = _service()..offline = true;
    final app = await openVaultWith(
      tester,
      accounts: [breachAccount('a', 'Trello')],
      prefs: {'breachRefresh': true},
      useFixtureList: false,
      overrides: hibp.overrides,
    );

    expect(hibp.requests, isNotEmpty);
    expect(app.store.getItem(keyReportBreaches), isNull);
    // A failed check counts as an attempt, so the lists are asked for again a day later, not at every start (contract section 8)
    final check = jsonDecode(app.store.getItem(keyReportListsCheck)!) as Map<String, Object?>;
    expect(check['at'], isNull, reason: 'no list came');
    expect(check['attemptedAt'], isNotNull);
    expect(await _breached(app), 0);
    expect(find.byType(AppAlert), findsNothing);
  });

  // openspec: add-offline-mode, "Breach checks are paused"
  group('while offline mode is on', () {
    final twoDaysAgo = '{"at":${testNow.subtract(const Duration(days: 2)).millisecondsSinceEpoch},"latest":"Adobe"}';

    /// [stored] puts the list an earlier update fetched, with Trello's breach, on the phone.
    Future<TestApp> openOffline(
      WidgetTester tester,
      FakeHibp hibp, {
      Map<String, Object?> prefs = const {'breachRefresh': true},
      bool stored = false,
    }) => openVaultWith(
      tester,
      accounts: [breachAccount('a', 'Trello'), breachAccount('b', 'Adobe')],
      prefs: prefs,
      useFixtureList: false,
      overrides: hibp.overrides,
      before: (app) {
        app.store
          ..setItem(keyOffline, '{"on":true}')
          ..setItem(keyReportListsCheck, twoDaysAgo);
        if (stored) {
          final file = BreachesFile.fromHibp([..._withoutTrello, _trello], generated: '2026-10-14');
          app.store.setItem(keyReportBreaches, jsonEncode(file.toJson()));
        }
      },
    );

    testWidgets('a check that is due makes no request and leaves the time of the last one', (tester) async {
      final hibp = _service();
      final app = await openOffline(tester, hibp);
      await tester.pump(const Duration(hours: 1));

      expect(hibp.requests, isEmpty);
      expect(app.store.getItem(keyReportListsCheck), twoDaysAgo);
      expect(app.store.getItem(keyReportBreaches), isNull);
    });

    testWidgets('alerts still come from the list on the phone', (tester) async {
      final hibp = _service();
      final app = await openOffline(tester, hibp, stored: true);

      expect(hibp.requests, isEmpty);
      expect(await _breached(app), 1);
    });

    testWidgets('the two synced settings keep their switches and values, and are tagged paused', (tester) async {
      final hibp = _service();
      final app = await openOffline(tester, hibp, prefs: {'breachRefresh': true, 'leakCheck': true});

      for (final id in ['settings.listRefresh', 'settings.leakCheck']) {
        final row = find.widgetWithText(GroupRow, t(id));
        expect(tester.widget<Switch>(_switchOf(t(id))).value, isTrue, reason: id);
        expect(
          find.descendant(of: row, matching: find.widgetWithText(StatusTag, t('settings.offline.paused').toUpperCase())),
          findsOneWidget,
        );
      }

      // Turning the update off and on again asks nothing either
      await tester.tap(_switchOf(t('settings.listRefresh')));
      await tester.pumpAndSettle();
      await tester.tap(_switchOf(t('settings.listRefresh')));
      await tester.pumpAndSettle();
      expect(app.container.read(listRefreshProvider), isTrue);
      expect(hibp.requests, isEmpty);
    });

    testWidgets('the check that was due runs when offline mode is turned off', (tester) async {
      final hibp = _service();
      final app = await openOffline(tester, hibp);

      app.container.read(offlineProvider.notifier).set(false);
      await tester.pumpAndSettle();

      expect(hibp.hosts, _allFour);
      expect(app.store.getItem(keyReportListsCheck), isNot(twoDaysAgo));
      expect(await _breached(app), 1);
      expect(find.byType(StatusTag), findsNothing);
    });

    testWidgets('turning offline mode off asks nothing when the account has updates off', (tester) async {
      final hibp = _service();
      final app = await openOffline(tester, hibp, prefs: const {});

      app.container.read(offlineProvider.notifier).set(false);
      await tester.pumpAndSettle();

      expect(hibp.requests, isEmpty);
    });
  });
}
