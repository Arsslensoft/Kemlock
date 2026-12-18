import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/autofill_host.dart';
import 'package:kemlock/core/storage/key_value_store.dart';
import 'package:kemlock/core/toasts.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/crypto/p256.dart';
import 'package:kemlock/features/autofill/form_inbox.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/platform/autofill.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock/vault/vault_providers.dart';
import 'package:kemlock/vault/vault_registry.dart';
import 'package:kemlock/vault/vault_store.dart';
import 'package:material_ui/material_ui.dart';

import '../fakes/fake_autofill.dart';
import '../fakes/fake_unlock_keys.dart';
import '../features/backup/backup_test_kit.dart' show realDirectory;
import '../helpers/app_harness.dart' show FakeBiometrics;
import '../helpers/test_app.dart';
import '../vault/fast_kdf.dart';

typedef Json = Map<String, Object?>;

const _card = PaymentCard(
  id: 'c1',
  name: 'Visa',
  cardholder: 'Ada Larkspur',
  number: '4111111111111111',
  brand: 'Visa',
  expMonth: 5,
  expYear: 2029,
  code: '737',
  pin: '1234',
  addedAt: 1,
);

const _identity = Identity(id: 'i1', name: 'Home', givenName: 'Ada', familyName: 'Larkspur', email: 'ada@example.org', addedAt: 1);

CardInboxRecord _savedCard({String id = 'c9', String number = '4242424242424242', int at = 1763200000000}) =>
    CardInboxRecord(id: id, name: 'Card •••• ${number.substring(number.length - 4)}', number: number, expMonth: 5, expYear: 2029, at: at);

// Cards and identities through the autofill host: what is written, and what the inbox brings in
void main() {
  late KeyValueStore store;
  late FakeAutofill autofill;
  late ProviderContainer container;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    }
  }

  /// The autofill host over an open vault holding a card, an identity and a login linked to a code, with [prefs] as set.
  Future<P256KeyPair> open(WidgetTester tester, Prefs Function(Prefs) prefs) async {
    store = KeyValueStore.memory();
    final vaults = VaultRegistry(store);
    final vaultStore = VaultStore(store, vaults, deriveKey: fastKdf);
    autofill = FakeAutofill();
    container = await pumpScreen(
      tester,
      const AutofillHost(child: Scaffold(body: SizedBox())),
      store: store,
      overrides: [
        vaultRegistryProvider.overrideWithValue(vaults),
        vaultStoreProvider.overrideWithValue(vaultStore),
        biometricsProvider.overrideWithValue(FakeBiometrics(available: false)),
        FakeUnlockKeys(available: false).asOverride,
        autofill.asOverride,
        realDirectory,
      ],
    );
    final session = (await tester.runAsync(() => vaultStore.setupVault('pw')))!;
    await tester.runAsync(() => container.read(vaultControllerProvider.notifier).open(session));
    final controller = container.read(vaultControllerProvider.notifier);
    await tester.runAsync(() async {
      await controller.addAccount(OtpAccount(id: 'a1', issuer: 'GitHub', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1));
      await controller.addCard(_card);
      await controller.addIdentity(_identity);
      // The vault gives an added account an id of its own, which the login names
      final accountId = container.read(vaultControllerProvider).accounts.single.id;
      await controller.addLogin(
        Login(id: 'l1', name: 'GitHub', username: 'ada', password: 'pw', websites: const ['github.com'], accountId: accountId, addedAt: 0),
      );
    });
    final inbox = (await tester.runAsync(() => controller.passkeyInbox(create: true)))!;
    container.read(prefsProvider.notifier).update(prefs);
    await settle(tester);
    return inbox;
  }

  String vaultId() => container.read(vaultControllerProvider).vault.id;
  VaultState state() => container.read(vaultControllerProvider);
  List<Object?> section(Json doc, String key) => (doc[key] as List<Object?>?) ?? const [];

  Future<void> putInbox(WidgetTester tester, P256KeyPair inbox, String name, FormInboxRecord record) async {
    final file = (await tester.runAsync(() => sealFormRecord(record, inbox.point)))!;
    (autofill.inbox[vaultId()] ??= {})[name] = file;
  }

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
  }

  testWidgets('writes the cards and identities into the copy, and only their names into the index', (tester) async {
    await open(tester, (prefs) => prefs.copyWith(autofillCards: true, autofillIdentities: true));

    final copy = autofill.copies[vaultId()]!;
    expect((section(copy, 'cards').single! as Json)['number'], '4111111111111111');
    expect((section(copy, 'cards').single! as Json).containsKey('pin'), isFalse);
    expect((section(copy, 'identities').single! as Json)['email'], 'ada@example.org');
    final index = jsonEncode(autofill.indexes[vaultId()]);
    expect(index, contains('"lastFour":"1111"'));
    for (final secret in ['4111111111111111', '737', 'ada@example.org']) {
      expect(index, isNot(contains(secret)), reason: secret);
    }
    // Cards and identities save, which takes the vault's inbox key
    expect(autofill.takes[vaultId()], const VaultTakes(forms: true));
    expect(autofill.inboxKeys, contains(vaultId()));
  });

  testWidgets('writes neither while they are off, and asks for no saving without them', (tester) async {
    await open(tester, (prefs) => prefs.copyWith(autofill: true));

    final copy = autofill.copies[vaultId()]!;
    expect(copy.containsKey('cards'), isFalse);
    expect(copy.containsKey('identities'), isFalse);
    expect(autofill.takes[vaultId()], const VaultTakes());
  });

  testWidgets('does not save forms while form saving is off', (tester) async {
    await open(tester, (prefs) => prefs.copyWith(autofillCards: true, formSaving: false));

    expect(autofill.takes[vaultId()], const VaultTakes());
    expect(autofill.inboxKeys, isEmpty);
    expect(section(autofill.copies[vaultId()]!, 'cards'), hasLength(1));
  });

  testWidgets('puts the code linked to a login in the copy, with the clear delay and the setting', (tester) async {
    await open(
      tester,
      (prefs) => prefs.copyWith(passwords: true, passwordSaving: false, passwordSuggesting: false, clipboardClearSeconds: 60),
    );

    final login = section(autofill.copies[vaultId()]!, 'logins').single! as Json;
    expect((login['totp']! as Json)['key'], isNotEmpty);
    expect(autofill.takes[vaultId()], const VaultTakes(clearSeconds: 60));
    expect(jsonEncode(autofill.indexes[vaultId()]), isNot(contains('"key"')));
  });

  testWidgets('keeps the linked code out of the copy while copying it is off', (tester) async {
    await open(tester, (prefs) => prefs.copyWith(passwords: true, passwordSaving: false, passwordSuggesting: false, copyLinkedCode: false));

    expect((section(autofill.copies[vaultId()]!, 'logins').single! as Json).containsKey('totp'), isFalse);
    expect(autofill.takes[vaultId()], const VaultTakes(copyCode: false));
  });

  testWidgets('takes a card saved while the vault was locked, writes the copy, then clears the inbox', (tester) async {
    final inbox = await open(tester, (prefs) => prefs.copyWith(autofillCards: true));
    await putInbox(tester, inbox, 'card-a.json', _savedCard());

    await resume(tester);

    final saved = state().cards.firstWhere((card) => card.id == 'c9');
    expect((saved.number, saved.source, saved.expYear), ('4242424242424242', 'autofill', 2029));
    expect(autofill.inbox[vaultId()], isEmpty);
    expect(section(autofill.copies[vaultId()]!, 'cards'), hasLength(2));
    final calls = autofill.calls;
    expect(calls.lastIndexWhere((call) => call.startsWith('write')), lessThan(calls.indexWhere((call) => call.startsWith('clearInbox'))));
    expect(container.read(toastsProvider)?.message, t('forms.inbox.cards', {'count': 1}));
  });

  testWidgets('takes an identity saved while the vault was locked', (tester) async {
    final inbox = await open(tester, (prefs) => prefs.copyWith(autofillIdentities: true));
    await putInbox(
      tester,
      inbox,
      'identity-a.json',
      const IdentityInboxRecord(
        id: 'i9',
        name: 'Grace Hopper',
        givenName: 'Grace',
        familyName: 'Hopper',
        email: 'grace@example.org',
        address: IdentityAddress(city: 'Arlington'),
        at: 5,
      ),
    );

    await resume(tester);

    final saved = state().identities.firstWhere((identity) => identity.id == 'i9');
    expect((saved.fullName, saved.address!.city, saved.source), ('Grace Hopper', 'Arlington', 'autofill'));
    expect(autofill.inbox[vaultId()], isEmpty);
    expect(container.read(toastsProvider)?.message, t('forms.inbox.identities', {'count': 1}));
  });

  testWidgets('a card the vault already holds is not added twice, by id or by number', (tester) async {
    final inbox = await open(tester, (prefs) => prefs.copyWith(autofillCards: true));
    await putInbox(tester, inbox, 'card-a.json', _savedCard(id: 'c1', number: '5555555555554444'));
    await putInbox(tester, inbox, 'card-b.json', _savedCard(id: 'zz', number: '4111 1111 1111 1111'));

    await resume(tester);

    expect(state().cards.map((card) => card.id), ['c1']);
    expect(autofill.inbox[vaultId()], isEmpty, reason: 'both are held, so their files go');
  });

  testWidgets('another key’s card file is left where it is', (tester) async {
    final inbox = await open(tester, (prefs) => prefs.copyWith(autofillCards: true));
    await putInbox(tester, newP256KeyPair(), 'card-x.json', _savedCard(id: 'cx'));
    await putInbox(tester, inbox, 'card-a.json', _savedCard());

    await resume(tester);

    expect(state().cards.map((card) => card.id), containsAll(['c1', 'c9']));
    expect(autofill.inbox[vaultId()]!.keys, ['card-x.json']);
  });

  testWidgets('turning saving off drains first, then takes the inbox key out of the copy', (tester) async {
    final inbox = await open(tester, (prefs) => prefs.copyWith(autofillCards: true));
    expect(autofill.inboxKeys[vaultId()], b64(inbox.point));
    await putInbox(tester, inbox, 'card-late.json', _savedCard(id: 'late'));

    container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(formSaving: false));
    await settle(tester);

    expect(state().cards.map((card) => card.id), contains('late'));
    expect(autofill.inbox[vaultId()] ?? const {}, isEmpty);
    expect(autofill.inboxKeys, isEmpty);
    expect(autofill.takes[vaultId()], const VaultTakes());
  });
}
