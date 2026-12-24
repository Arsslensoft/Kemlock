import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/providers.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/features/keys/key_reminders.dart';
import 'package:kemlock/features/keys/key_standing.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock_core/models/health_ignore.dart';

import '../../fakes/fake_reminders.dart';
import '../../helpers/test_app.dart';

// docs/security-reports.md, section 4 ("expiring"): the lead times, 2 months for a card, 6 months for a document, 9 for a passport and
// 60 days for a key; the notification says how many items, never which
void main() {
  final end = DateTime.utc(2095, 1, 31, 23, 59, 59, 999);

  group('the reminders items call for', () {
    test('a card gives one when its alert window opens, then 30, 7 and 1 days before and the day, at 09:00', () {
      final now = DateTime.utc(2094, 10, 1, 12);

      expect(wantedItemReminders([(expires: end, lead: 61)], now), [
        (when: DateTime.utc(2094, 12, 1, 9), daysLeft: 61, count: 1),
        (when: DateTime.utc(2095, 1, 1, 9), daysLeft: 30, count: 1),
        (when: DateTime.utc(2095, 1, 24, 9), daysLeft: 7, count: 1),
        (when: DateTime.utc(2095, 1, 30, 9), daysLeft: 1, count: 1),
        (when: DateTime.utc(2095, 1, 31, 9), daysLeft: 0, count: 1),
      ]);
    });

    test('an item whose window opened already gives the ones still ahead', () {
      final now = DateTime.utc(2095, 1, 20, 12);

      expect(wantedItemReminders([(expires: end, lead: 183)], now), [
        (when: DateTime.utc(2095, 1, 24, 9), daysLeft: 7, count: 1),
        (when: DateTime.utc(2095, 1, 30, 9), daysLeft: 1, count: 1),
        (when: DateTime.utc(2095, 1, 31, 9), daysLeft: 0, count: 1),
      ]);
    });

    test('an item that expired gives none, and two on one morning give one notification that counts them', () {
      final now = DateTime.utc(2095, 1, 20, 12);

      expect(wantedItemReminders([(expires: DateTime.utc(2095, 1, 10), lead: 61)], now), isEmpty);
      expect(wantedItemReminders([(expires: end, lead: 61), (expires: end, lead: 183)], now), [
        (when: DateTime.utc(2095, 1, 24, 9), daysLeft: 7, count: 2),
        (when: DateTime.utc(2095, 1, 30, 9), daysLeft: 1, count: 2),
        (when: DateTime.utc(2095, 1, 31, 9), daysLeft: 0, count: 2),
      ]);
    });

    // An expiry is the last millisecond of a UTC day: 31 January 23:59:59.999 UTC is 1 February 04:59 at +05:00
    DateTime east(DateTime instant) => instant.add(const Duration(hours: 5));

    test('count an item’s last day by its UTC date, also on a calendar east of Greenwich', () {
      final now = DateTime(2095, 1, 20, 12);

      expect(wantedItemReminders([(expires: end, lead: 61)], now, localOf: east), [
        (when: DateTime(2095, 1, 24, 9), daysLeft: 7, count: 1),
        (when: DateTime(2095, 1, 30, 9), daysLeft: 1, count: 1),
        (when: DateTime(2095, 1, 31, 9), daysLeft: 0, count: 1),
      ], reason: '"expires today" is shown on the day it expires, not the day after');
    });

    test('count a key’s last day, a real instant, on the phone’s own calendar', () {
      final now = DateTime(2095, 1, 20, 12);

      expect(
        wantedReminders(
          [KeyStanding(standing: Standing.ok, expires: end)],
          now,
          localOf: east,
        ),
        [
          (when: DateTime(2095, 1, 25, 9), daysLeft: 7, count: 1),
          (when: DateTime(2095, 1, 31, 9), daysLeft: 1, count: 1),
          (when: DateTime(2095, 2, 1, 9), daysLeft: 0, count: 1),
        ],
      );
    });

    test('more than 60 are cut to the 60 soonest', () {
      final now = DateTime.utc(2094, 1, 1, 12);
      final items = [for (var i = 0; i < 30; i++) (expires: DateTime.utc(2094, 3, 1 + i, 23, 59), lead: 61)];

      expect(wantedItemReminders(items, now), hasLength(60));
    });
  });

  group('the items that have an expiry', () {
    test('are the cards, identity documents and other keys the reports read, with the lead time of each type', () {
      final expiries = itemExpiries(
        const [
          PaymentCard(id: 'c', name: 'Visa', expMonth: 12, expYear: 2026, addedAt: 0),
          PaymentCard(id: 'n', name: 'Undated', addedAt: 0),
        ],
        const [
          Identity(
            id: 'p',
            name: 'Passport',
            addedAt: 0,
            documents: [IdentityDocument(id: 'd', type: 'passport', number: '1', expiresOn: '2027-03-01')],
          ),
          Identity(
            id: 'i',
            name: 'Licence',
            addedAt: 0,
            documents: [IdentityDocument(id: 'e', type: 'driversLicense', number: '2', expiresOn: '2027-04-02')],
          ),
        ],
        const [
          VaultKey(
            id: 'k',
            name: 'Deploy',
            kind: KeyKind.ssh,
            algorithm: 'ed25519',
            privateKey: 'AA==',
            origin: KeyOrigin.imported,
            addedAt: 0,
            expiresOn: '2027-01-15',
          ),
          VaultKey(
            id: 'pgp',
            name: 'Mail',
            kind: KeyKind.pgp,
            algorithm: 'pgp',
            privateKey: 'AA==',
            origin: KeyOrigin.imported,
            addedAt: 0,
            expiresOn: '2027-01-15',
          ),
        ],
      );

      expect(expiries, [
        (expires: DateTime.utc(2026, 12, 31, 23, 59, 59, 999), lead: 61),
        (expires: DateTime.utc(2027, 3, 1, 23, 59, 59, 999), lead: 274),
        (expires: DateTime.utc(2027, 4, 2, 23, 59, 59, 999), lead: 183),
        (expires: DateTime.utc(2027, 1, 15, 23, 59, 59, 999), lead: 60),
      ], reason: 'a PGP key has its own reminders, from its key material');
    });

    test('leave out one whose expiry was dismissed on this phone alone, for a shared item, until the date changes', () {
      const card = PaymentCard(id: 'c', name: 'Visa', expMonth: 12, expYear: 2026, addedAt: 0);
      Map<String, Map<String, HealthIgnoreEntry>> ignores(String kind, String date) => {
        'c': {kind: HealthIgnoreEntry(at: 1, context: date)},
      };

      expect(itemExpiries(const [card], const [], const [], deviceIgnores: ignores('expiring', '2026-12-31')), isEmpty);
      expect(itemExpiries(const [card], const [], const [], deviceIgnores: ignores('expired', '2026-12-31')), isEmpty);
      expect(itemExpiries(const [card], const [], const [], deviceIgnores: ignores('expiring', '2026-11-30')), hasLength(1));
      final another = {'other': ignores('expiring', '2026-12-31')['c']!};
      expect(itemExpiries(const [card], const [], const [], deviceIgnores: another), hasLength(1), reason: 'by the item’s own id');
    });

    test('leave out one whose expiry was dismissed in the hub, until the date changes', () {
      PaymentCard card(int month, {String? dismissedFor}) => PaymentCard(
        id: 'c',
        name: 'Visa',
        expMonth: month,
        expYear: 2026,
        addedAt: 0,
        extra: dismissedFor == null ? const {} : withHealthIgnore(const {}, 'expiring', HealthIgnoreEntry(at: 1, context: dismissedFor)),
      );

      expect(itemExpiries([card(12, dismissedFor: '2026-12-31')], const [], const []), isEmpty);
      expect(itemExpiries([card(12, dismissedFor: '2026-11-30')], const [], const []), hasLength(1));
      expect(itemExpiries([card(12)], const [], const []), hasLength(1));
    });
  });

  group('the notification of items', () {
    late FakeReminders fake;
    late ProviderContainer container;
    const main = VaultInfo(id: mainVault);
    final now = DateTime.utc(2094, 11, 20, 12);

    setUp(() {
      final store = KeyValueStore.memory()
        ..setItem(keyConfig, '{}')
        ..setItem('backmycodes_vaults', '{"listed":["main"]}')
        ..setItem('backmycodes_prefs', '{"keyReminders":true}');
      fake = FakeReminders();
      container = ProviderContainer(
        overrides: [
          messageCatalogProvider.overrideWithValue(testCatalog),
          keyValueStoreProvider.overrideWithValue(store),
          clockProvider.overrideWithValue(() => now),
          fake.asOverride,
        ],
      );
      addTearDown(container.dispose);
    });

    KeyReminders reminders() => container.read(keyRemindersProvider);

    const card = PaymentCard(id: 'c', name: 'Secret Platinum Visa', cardholder: 'Ada Lovelace', expMonth: 1, expYear: 2095, addedAt: 0);

    test('schedules a card’s, and says how many items and when, with no name', () async {
      await reminders().sync(main, const [], cards: const [card]);

      expect(
        [for (final reminder in fake.inOrder) reminder.body],
        [
          '1 item expires in 61 days',
          '1 item expires in 30 days',
          '1 item expires in 7 days',
          '1 item expires tomorrow',
          '1 item expires today',
        ],
      );
      for (final reminder in fake.inOrder) {
        expect(reminder.title, 'Something in Klavidor expires soon');
        expect(reminder.when.hour, 9);
        final said = '${reminder.title} ${reminder.body}'.toLowerCase();
        for (final secret in ['secret', 'platinum', 'visa', 'ada', 'lovelace', 'card']) {
          expect(said, isNot(contains(secret)), reason: secret);
        }
      }
    });

    test('are apart from the key reminders of the same morning, and a second run changes nothing', () async {
      await reminders().sync(main, const [], cards: const [card]);
      final ids = fake.scheduled.keys.toSet();
      fake.calls.clear();

      await reminders().sync(main, const [], cards: const [card]);

      expect(fake.calls, isEmpty);
      final morning = DateTime.utc(2095, 1, 31, 9);
      expect(ids, contains(itemReminderId(mainVault, morning)));
      expect(itemReminderId(mainVault, morning), isNot(reminderId(mainVault, morning)));
    });

    test('are not made for a shared card whose expiry this phone dismissed', () async {
      await reminders().sync(
        main,
        const [],
        cards: const [card],
        deviceIgnores: {
          'c': {'expiring': const HealthIgnoreEntry(at: 1, context: '2095-01-31')},
        },
      );

      expect(fake.scheduled, isEmpty);
    });

    test('are taken back when the card goes, and none is made while the switch is off', () async {
      await reminders().sync(main, const [], cards: const [card]);
      expect(fake.scheduled, hasLength(5));

      await reminders().sync(main, const []);
      expect(fake.scheduled, isEmpty);

      container.read(keyValueStoreProvider).setItem('backmycodes_prefs', '{}');
      await reminders().sync(main, const [], cards: const [card]);
      expect(fake.scheduled, isEmpty);
    });

    test('are made for a non-PGP key with an expiry, and an identity document, as well', () async {
      const key = VaultKey(
        id: 'k',
        name: 'Deploy key',
        kind: KeyKind.ssh,
        algorithm: 'ed25519',
        privateKey: 'AA==',
        origin: KeyOrigin.imported,
        addedAt: 0,
        expiresOn: '2095-01-31',
      );
      const identity = Identity(
        id: 'i',
        name: 'Me',
        addedAt: 0,
        documents: [IdentityDocument(id: 'd', type: 'passport', number: '1', expiresOn: '2095-01-31')],
      );

      await reminders().sync(main, const [key], identities: const [identity]);

      // The key's window opens first, 60 days before; the passport's, 274 days before, opened long ago. Both end on one day
      expect(
        [for (final reminder in fake.inOrder) reminder.body],
        [
          '1 item expires in 60 days',
          '2 items expire in 30 days',
          '2 items expire in 7 days',
          '2 items expire tomorrow',
          '2 items expire today',
        ],
      );
    });
  });
}
