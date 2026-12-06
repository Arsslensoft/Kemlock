import 'dart:convert';

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/list_hits.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/vault/vault_providers.dart' show vaultStoreProvider;
import 'package:kemlock/vault/vault_store.dart' show VaultSession, VaultStore;
import 'package:kemlock_core/features/reports/report_lists.dart';
import 'package:kemlock_core/features/reports/report_lists_refresh.dart';
import 'package:kemlock_core/features/reports/report_types.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../../vault/fast_kdf.dart';
import '../breaches/breach_list_test.dart' show hibpFixture;
import '../breaches/fake_hibp.dart';

// The phone ships with the fixture's breaches but Canva's, a breach of passwords on 2019-05-24 (Canva's has none, so it is no finding).
final _withoutCanva = [
  for (final breach in hibpFixture())
    if ((breach! as Map<String, Object?>)['Name'] != 'Canva') breach,
];
final _canva = hibpFixture().firstWhere((breach) => (breach! as Map<String, Object?>)['Name'] == 'Canva');
final _shippedLists = ReportLists(
  breaches: BreachesFile.fromHibp(_withoutCanva, generated: '2026-10-01'),
  twoFactor: testReportLists.twoFactor,
  passkeys: testReportLists.passkeys,
);

/// A login whose password dates from before the Canva breach, with names no notification may carry.
final _login = Login(
  id: 'canva-login',
  name: 'Secret Canva Login',
  username: 'ada@example.org',
  password: 'Hq4#wZ9-rLm2!vT8x',
  websites: const ['canva.com'],
  passwordChangedAt: DateTime.utc(2019).millisecondsSinceEpoch,
  addedAt: DateTime.utc(2019).millisecondsSinceEpoch,
);

/// The vault, open. With [stored] the breach list on the phone already has Canva's breach, as one an earlier refresh took;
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
    final file = BreachesFile.fromHibp([..._withoutCanva, _canva], generated: '2026-10-14');
    app.store.setItem(keyReportBreaches, jsonEncode(file.toJson()));
  }
  await app.pump(tester, overrides: FakeHibp([..._withoutCanva, _canva]).overrides);
  await app.unlock(tester, 'pw');
  await tester.pumpAndSettle();
  await tester.pump(const Duration(seconds: 1));
  return app;
}

/// A store whose list-hit record opens only once the test says, so a report can be held in the middle of its work.
class _GatedStore extends VaultStore {
  _GatedStore(TestApp app) : super(app.store, app.vaults, deriveKey: fastKdf, unlockKeys: app.unlockKeys);

  Completer<void>? gate;

  @override
  Future<Object?> loadEncryptedValue(String base, VaultSession session) async {
    if (base == keyListHits) await gate?.future;
    return super.loadEncryptedValue(base, session);
  }
}

final _trackerProvider = Provider<ListHitTracker>(ListHitTracker.new);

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
      for (final secret in ['secret', 'canva', 'ada@', 'example.org', 'breach of', '2019']) {
        expect(said, isNot(contains(secret)), reason: secret);
      }
      // The report is remembered, so the next one doesn't say it again
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('itemIds', ['canva-login']));
    });

    testWidgets('says nothing the first time a vault has a report, and stores what it found', (tester) async {
      final app = await _open(tester, stored: true);

      expect(app.reminders.shown, isEmpty);
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('context', '2019-05-24'));
    });

    testWidgets('says nothing while the notifications are off, and still remembers the hit', (tester) async {
      final app = await _open(tester, refresh: true, notifications: false, lastReport: const []);

      expect(app.reminders.shown, isEmpty);
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('itemIds', ['canva-login']));
    });

    testWidgets('says nothing about a hit the vault’s last report already had', (tester) async {
      // The phone has had Canva's breach since an earlier refresh, as the last report's hit says
      final app = await _open(
        tester,
        stored: true,
        refresh: true,
        lastReport: const [
          {
            'kind': 'compromisedSite',
            'itemIds': ['canva-login'],
            'context': '2019-05-24',
          },
        ],
      );

      expect(app.reminders.shown, isEmpty);
    });

    testWidgets('keeps what it found sealed to the vault, with no login in the clear', (tester) async {
      final app = await _open(tester, refresh: true, lastReport: const []);

      final raw = app.store.getItem(app.vaults.vaultKey(keyListHits))!;
      expect((jsonDecode(raw) as Map<String, Object?>).keys.toSet(), {'kemCT', 'nonce', 'ct'});
      expect(raw, isNot(contains('canva-login')));
    });
  });

  group('a report that waits for its record', () {
    final hit = ReportResult(
      findings: [Finding(kind: FindingKind.compromisedSite, itemIds: const ['trello-login'], context: '2024-01-16')],
    );

    /// The tracker, told the lists were refreshed, with the record's load held at [gate].
    Future<(TestApp, ListHitTracker, Completer<void>)> hold(WidgetTester tester) async {
      final app = TestApp();
      await tester.runAsync(() async {
        final session = await app.createVault('pw');
        await app.vaultStore.saveLogins([_login], session);
        await app.vaultStore.saveEncryptedValue(keyListHits, const <Object?>[], session);
      });
      app.store.setItem(prefsKey, jsonEncode({'keyReminders': true}));
      final store = _GatedStore(app);
      await app.pump(tester, overrides: [vaultStoreProvider.overrideWithValue(store)]);
      await app.unlock(tester, 'pw');
      await tester.pumpAndSettle();
      final tracker = app.container.read(_trackerProvider);
      tracker.listsInUse(
        ReportLists(breaches: _shippedLists.breaches, twoFactor: _shippedLists.twoFactor, passkeys: _shippedLists.passkeys),
      );
      final gate = store.gate = Completer<void>();
      return (app, tracker, gate);
    }

    testWidgets('is dropped when the vault locked and opened again meanwhile, and nothing is said for the new session', (tester) async {
      final (app, tracker, gate) = await hold(tester);

      final done = tracker.seen(hit);
      await tester.pump();
      app.controller.lock();
      await tester.pumpAndSettle();
      await app.unlock(tester, 'pw');
      gate.complete();
      await done;
      await tester.pumpAndSettle();

      expect(app.reminders.shown, isEmpty);
      expect(await _recorded(tester, app), isEmpty);
    });

    testWidgets('is dropped when the vault was hidden meanwhile', (tester) async {
      final (app, tracker, gate) = await hold(tester);

      final done = tracker.seen(hit);
      await tester.pump();
      app.vaults.setListed(app.vaults.active, false);
      gate.complete();
      await done;

      expect(app.reminders.shown, isEmpty);
      expect(await _recorded(tester, app), isEmpty);
    });

    testWidgets('is recorded and announced when the vault is still the one open', (tester) async {
      final (app, tracker, gate) = await hold(tester);

      final done = tracker.seen(hit);
      await tester.pump();
      gate.complete();
      await done;

      expect(app.reminders.shown, hasLength(1));
      expect(((await _recorded(tester, app))! as List<Object?>).single, containsPair('itemIds', ['trello-login']));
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
