import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/list_hits.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock_core/features/reports/report_lists.dart';
import 'package:kemlock_core/features/reports/report_lists_refresh.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../breaches/breach_list_test.dart' show hibpFixture;
import '../breaches/fake_hibp.dart';

// The phone ships with the fixture's breaches but Trello's, which Have I Been Pwned listed on 2024-01-16.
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

/// A login whose password dates from before the Trello breach, with names no notification may carry.
final _login = Login(
  id: 'trello-login',
  name: 'Secret Trello Login',
  username: 'ada@example.org',
  password: 'Hq4#wZ9-rLm2!vT8x',
  websites: const ['trello.com'],
  passwordChangedAt: DateTime.utc(2023).millisecondsSinceEpoch,
  addedAt: DateTime.utc(2023).millisecondsSinceEpoch,
);

/// The vault, open. With [stored] the breach list on the phone already has Trello's breach, as one an earlier refresh took;
/// otherwise a refresh (when [refresh] is on) brings it. [lastReport] is what the vault's last report is recorded to have found.
Future<TestApp> _open(
  WidgetTester tester, {
  bool stored = false,
  bool refresh = false,
  bool notifications = true,
  List<Object?>? lastReport,
}) async {
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    await app.vaultStore.saveLogins([_login], session);
    if (lastReport != null) await app.vaultStore.saveEncryptedValue(keyListHits, lastReport, session);
  });
  app.store.setItem(prefsKey, jsonEncode({if (notifications) 'keyReminders': true, if (refresh) 'breachRefresh': true}));
  if (stored) {
    final file = BreachesFile.fromHibp([..._withoutTrello, _trello], generated: '2026-10-14');
    app.store.setItem(keyReportBreaches, jsonEncode(file.toJson()));
  }
  await app.pump(tester, overrides: FakeHibp([..._withoutTrello, _trello]).overrides);
  await app.unlock(tester, 'pw');
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 1));
  return app;
}

/// What the vault's last report is recorded to have found, opened.
Future<Object?> _recorded(WidgetTester tester, TestApp app) async =>
    await tester.runAsync<Object?>(() => app.vaultStore.loadEncryptedValue(keyListHits, app.state.session!));

// docs/security-reports.md, section 4, "Notifications for a refreshed list"
void main() {
  setUp(() => testBundledListsOverride = _shippedLists);
  tearDown(() => testBundledListsOverride = null);

  group('a refreshed breach list that hits a login', () {
    testWidgets('notifies with a count and no name, when the vault’s last report had no such hit', (tester) async {
      final app = await _open(tester, refresh: true, lastReport: const []);

      final notice = app.reminders.shown.single;
      expect(notice.id, listHitNotificationId(app.vaults.active));
      expect(notice.title, t('reminders.hits.title'));
      expect(notice.body, t('reminders.hits.body', {'count': 1}));
      expect(notice.body, '1 of your logins appears in a new breach');
      // Content-free: nothing of the login, its site or the breach
      final said = '${notice.title} ${notice.body}'.toLowerCase();
      for (final secret in ['secret', 'trello', 'ada@', 'example.org', 'breach of', '2024']) {
        expect(said, isNot(contains(secret)), reason: secret);
      }
      // The report is remembered, so the next one doesn't say it again
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('itemIds', ['trello-login']));
    });

    testWidgets('says nothing the first time a vault has a report, and stores what it found', (tester) async {
      final app = await _open(tester, stored: true);

      expect(app.reminders.shown, isEmpty);
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('context', '2024-01-16'));
    });

    testWidgets('says nothing while the notifications are off, and still remembers the hit', (tester) async {
      final app = await _open(tester, refresh: true, notifications: false, lastReport: const []);

      expect(app.reminders.shown, isEmpty);
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('itemIds', ['trello-login']));
    });

    testWidgets('says nothing about a hit the vault’s last report already had', (tester) async {
      final app = await _open(
        tester,
        refresh: true,
        lastReport: const [
          {
            'kind': 'compromisedSite',
            'itemIds': ['trello-login'],
            'context': '2024-01-16',
          },
        ],
      );

      expect(app.reminders.shown, isEmpty);
    });

    testWidgets('keeps what it found sealed to the vault, with no login in the clear', (tester) async {
      final app = await _open(tester, refresh: true, lastReport: const []);

      final raw = app.store.getItem(app.vaults.vaultKey(keyListHits))!;
      expect((jsonDecode(raw) as Map<String, Object?>).keys.toSet(), {'kemCT', 'nonce', 'ct'});
      expect(raw, isNot(contains('trello-login')));
    });
  });

  group('what is kept of a report', () {
    test('is the compromised sites of it, with their logins and breach dates, and reads back', () {
      final findings = [
        Finding(
          kind: FindingKind.compromisedSite,
          itemIds: const ['b', 'a'],
          context: '2024-01-16',
          detail: const {
            'breaches': ['Trello'],
          },
        ),
        Finding(kind: FindingKind.weak, itemIds: const ['a']),
      ];

      final json = listHitsToJson(findings);

      expect(json, [
        {
          'kind': 'compromisedSite',
          'itemIds': ['a', 'b'],
          'context': '2024-01-16',
        },
      ]);
      expect(listHitsFromJson(json)!.single.id, 'compromisedSite:a,b@2024-01-16');
    });

    test('reads as nothing from what is not a list', () {
      expect(listHitsFromJson(null), isNull);
      expect(listHitsFromJson('x'), isNull);
      expect(listHitsFromJson(const <Object?>[]), isEmpty);
    });

    test('has a notification id for each vault, the same each time', () {
      expect(listHitNotificationId('main'), listHitNotificationId('main'));
      expect(listHitNotificationId('main'), isNot(listHitNotificationId('work')));
      expect(listHitNotificationId('main'), inInclusiveRange(0, 0x7fffffff));
    });
  });
}
