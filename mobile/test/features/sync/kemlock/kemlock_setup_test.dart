// The setup sheet of Klavidor Server sync (add-kemlock-server-sync, task 5.2):
// the ways in as the server lists them, the password through OPAQUE against the
// fake server, the second step, what a refused address or downgrade says, and
// that nothing is sent while offline mode is on.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/crypto/account/sealed_box.dart';
import 'package:kemlock/features/generator/word_list.dart';
import 'package:kemlock/features/settings/auto_lock.dart';
import 'package:kemlock/features/spaces/space_policies.dart';
import 'package:kemlock/features/spaces/space_policies_provider.dart';
import 'package:kemlock/features/spaces/space_state.dart';
import 'package:kemlock/features/sync/kemlock/km_approvals.dart';
import 'package:kemlock/features/sync/kemlock/km_platform_passkey.dart';
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:kemlock/features/sync/kemlock/km_signin.dart';
import 'package:kemlock/features/sync/kemlock/km_sso.dart';
import 'package:kemlock/features/sync/kemlock/km_trust.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/platform/browser_auth.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/platform_passkeys.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/platform/security_keys.dart';
import 'package:kemlock/ui/ui.dart' show AlertSeverity, AppAlert;
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart' show ChoiceChip, Navigator, Text, ValueKey;

import '../../../fakes/fake_device_keys.dart';
import '../../../fakes/fake_push_tokens.dart';
import '../../../fakes/fake_security_keys.dart';
import '../../../helpers/test_app.dart';
import '../../../security_key/soft_key.dart';
import '../../spaces/chain_kit.dart';
import '../sync_screen_kit.dart';
import 'fake_kemlock_accounts.dart';
import 'fake_kemlock_server.dart';

const _password = 'correct horse battery staple';
const _email = 'me@example.com';
const _address = 'https://kem.example.com';

late KmTestAccount _account;

final _words = parseWordList(File('assets/data/eff_large_wordlist.txt').readAsStringSync());

/// A browser sheet where the person signs in at once.
class _Browser implements KmBrowserAuth {
  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async => Uri.parse('kemlock://sso?code=code-1&state=$state');

  @override
  Future<void> cancel() async {}
}

/// Signs in with SSO on a phone with no trusted copy and asks the other devices. The sheet is left waiting.
Future<({SyncSheetKit kit, FakeKemlockAccountServer server})> _asking(WidgetTester tester, {String? signedInAs}) async {
  final server = await _opaqueServer();
  if (signedInAs != null) server.profileEmail = signedInAs;
  server
    ..approvalWords = _words
    ..methods = {
      'methods': ['sso'],
      'sso': {'providerName': 'Example Co'},
    };
  final kit = await _open(
    tester,
    server,
    overrides: [browserAuthProvider.overrideWithValue(_Browser()), wordListProvider.overrideWith((ref) => _words)],
  );
  await _connect(tester);
  await tapButton(tester, t('kemlock.ways.sso', {'provider': 'Example Co'}));
  await tester.tap(find.text(t('kemlock.open.approval')));
  await tester.pump(const Duration(seconds: 1));
  return (kit: kit, server: server);
}

/// [_asking], and another device approves. The sheet is left on whatever follows the answer.
Future<({SyncSheetKit kit, FakeKemlockAccountServer server})> _approved(WidgetTester tester, {String? signedInAs}) async {
  final (:kit, :server) = await _asking(tester, signedInAs: signedInAs);
  final request = server.approvals.values.single;
  final sealed = await tester.runAsync(
    () => sealBox(request.publicKey, _account.root, context: SealContext.deviceApproval, aad: approvalAad(_account.userId, request.id)),
  );
  request
    ..status = 'approved'
    ..sealedKey = sealed;
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(seconds: 1));
  }
  return (kit: kit, server: server);
}

/// The numbers, from 1, of the groups the sheet asks for: the ones it hides.
List<int> _asked(WidgetTester tester) => [
  for (var number = 1; number <= 12; number++)
    if (tester.widget<Text>(find.byKey(ValueKey('kemlock-compare-shown-$number'))).data == '•••••') number,
];

String _listed(List<int> numbers) =>
    t('kemlock.compare.list', {'head': numbers.sublist(0, numbers.length - 1).join(', '), 'last': numbers.last});

/// Types [groups] into the asked inputs, in order, and continues.
Future<void> _typeGroups(WidgetTester tester, List<String> groups) async {
  for (final (index, group) in groups.indexed) {
    await tester.enterText(find.byKey(ValueKey('kemlock-compare-group-$index')), group);
  }
  await tester.pump();
  await tapButton(tester, t('kemlock.continue'));
}

Future<FakeKemlockAccountServer> _opaqueServer() async {
  final server = FakeKemlockAccountServer(userId: _account.userId);
  await server.registerOpaque(_password, _account);
  return server;
}

/// The sync sheet of a vault with sync off, over [server], on the Klavidor Server choice.
Future<SyncSheetKit> _open(
  WidgetTester tester,
  FakeKemlockAccountServer server, {
  FakeSecurityKeys? phone,
  bool hardware = false,
  PushTokens? push,
  List<Override> overrides = const [],
  Future<void> Function(SyncSheetKit kit)? before,
}) async {
  final kit = SyncSheetKit(phone: phone);
  await kit.pump(
    tester,
    showSyncSheet,
    // The fake server checks each proof's time against the real clock
    clock: DateTime.now,
    overrides: [
      pushTokensProvider.overrideWithValue(push ?? FakePushTokens.none()),
      ...overrides,
      kemlockClientFactoryProvider.overrideWithValue((pin) => server.client),
      deviceKeysProvider.overrideWithValue(FakeDeviceKeys(hasHardware: hardware)),
      kemlockSetupPartsProvider.overrideWithValue(
        KmSetupParts(opaque: FakeKmOpaque(), deviceName: 'Klavidor on Pixel 9', deviceKind: 'kemlock-android', argon2: cheapArgon2),
      ),
    ],
  );
  await before?.call(kit);
  await kit.open(tester);
  await tester.tap(find.text(t('sync.where.kemlock')));
  await tester.pumpAndSettle();
  return kit;
}

/// Types the address and email and goes on to the ways in.
Future<void> _connect(WidgetTester tester, {String address = _address}) async {
  await tester.enterText(field(t('kemlock.field.server')), address);
  await tester.enterText(field(t('kemlock.field.email')), _email);
  await tester.pump();
  await tapButton(tester, t('kemlock.continue'));
}

void main() {
  setUpAll(() async {
    _account = await KmTestAccount.create('00000000-0000-4000-8000-000000000001');
  });

  testWidgets('an approved phone keeps nothing until the digits of the fingerprint are typed', (tester) async {
    final (:kit, server: _) = await _approved(tester);

    final own = _account.bundle.fingerprintDigits.split(' ');
    final asked = _asked(tester);
    expect(asked, hasLength(kmApprovalGroups));
    expect(find.text(t('kemlock.compare.body', {'groups': _listed(asked)})), findsOneWidget);
    // Every asked group has its own field, the other groups are shown and the asked ones are not
    expect(find.byKey(ValueKey('kemlock-compare-group-${asked.length - 1}')), findsOneWidget);
    expect(find.byKey(ValueKey('kemlock-compare-group-${asked.length}')), findsNothing);
    for (var number = 1; number <= 12; number++) {
      final shown = tester.widget<Text>(find.byKey(ValueKey('kemlock-compare-shown-$number'))).data;
      expect(shown, asked.contains(number) ? '•••••' : own[number - 1]);
    }
    expect(kit.settings?.kemlock, isNull);
    expect(await kit.vaultStore.loadEncryptedValue(keyKemlockAccount, kit.session), isNull);

    await _typeGroups(tester, [for (final number in asked) own[number - 1]]);

    expect(kit.settings?.kemlock, isNotNull);
    expect(await kit.vaultStore.loadEncryptedValue(keyKemlockAccount, kit.session), isNotNull);
  });

  testWidgets('signing in with the phone’s trusted copy leaves that copy and its key as they are', (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['sso'],
      'sso': {'providerName': 'Example Co'},
    };
    final keys = FakeDeviceKeys();
    final trust = KmTrust(wrapper: DeviceKeysWrapper(keys, protection: 'secure-enclave'));
    final kit = await _open(
      tester,
      server,
      overrides: [browserAuthProvider.overrideWithValue(_Browser()), kemlockTrustProvider.overrideWithValue(trust)],
    );
    final blob = await tester.runAsync(
      () => trust.seal(
        tag: kmTrustTag(kit.container.read(vaultControllerProvider).vault.id, _account.userId),
        rootKey: _account.root,
        accountId: uuidBytes(_account.userId),
        deviceId: uuidBytes(FakeKemlockServer.deviceId),
        keyVersion: 1,
      ),
    );
    server.keyCopy = {'wrappedKey': b64urlEncode(blob!), 'protection': 'secure-enclave'};
    keys.calls.clear();

    await _connect(tester);
    await tapButton(tester, t('kemlock.ways.sso', {'provider': 'Example Co'}));

    expect(kit.settings?.kemlock, isNotNull);
    expect(keys.calls.where((call) => call.startsWith('create')), isEmpty);
  });

  testWidgets('the account the browser signed in is asked and kept, not the address that was typed', (tester) async {
    final (:kit, :server) = await _approved(tester, signedInAs: 'ada@example.com');
    expect(server.approvals.values.single.email, 'ada@example.com');

    final own = _account.bundle.fingerprintDigits.split(' ');
    await _typeGroups(tester, [for (final number in _asked(tester)) own[number - 1]]);
    expect(kit.settings?.kemlock?.email, 'ada@example.com');
  });

  testWidgets('one wrong group ends the sign-in and saves nothing', (tester) async {
    final (:kit, :server) = await _approved(tester);
    final own = _account.bundle.fingerprintDigits.split(' ');
    final asked = _asked(tester);
    final wrong = own[asked.last - 1] == '00000' ? '00001' : '00000';

    await _typeGroups(tester, [for (final number in asked.take(asked.length - 1)) own[number - 1], wrong]);

    expect(find.text(t('kemlock.approval.problem.fingerprintMismatch')), findsOneWidget);
    expect(server.signedOut, hasLength(1));
    expect(kit.settings?.kemlock, isNull);
    expect(await kit.vaultStore.loadEncryptedValue(keyKemlockAccount, kit.session), isNull);
  });

  testWidgets('closing the sheet while waiting for an approval stops asking for it', (tester) async {
    final (kit: _, :server) = await _asking(tester);

    Navigator.of(tester.element(find.text(t('kemlock.open.approval')))).pop();
    // The wait ends at its next turn
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    final polled = server.polls;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(server.polls, polled);
  });

  testWidgets('an approval that matched but can’t be kept ends its session', (tester) async {
    final (:kit, :server) = await _approved(tester);
    final own = _account.bundle.fingerprintDigits.split(' ');
    final asked = _asked(tester);
    // The vault's key is gone, as once it locked: nothing can be sealed with it
    kit.session.secretKey.fillRange(0, kit.session.secretKey.length, 0);

    await _typeGroups(tester, [for (final number in asked) own[number - 1]]);

    expect(server.signedOut, hasLength(1));
    expect(kit.settings?.kemlock, isNull);
  });

  testWidgets('an approval whose fingerprint does not match is dropped and its session ended', (tester) async {
    final (:kit, :server) = await _approved(tester);

    await tapButton(tester, t('kemlock.compare.differ'));

    expect(find.text(t('kemlock.compare.rejected')), findsOneWidget);
    expect(server.signedOut, hasLength(1));
    expect(kit.settings?.kemlock, isNull);
    expect(await kit.vaultStore.loadEncryptedValue(keyKemlockAccount, kit.session), isNull);
  });

  testWidgets('signs in with the master password, seals the session and turns sync on', (tester) async {
    final server = await _opaqueServer();
    final kit = await _open(tester, server);

    await _connect(tester);
    expect(find.text(t('kemlock.ways.title')), findsOneWidget);
    await tester.enterText(field(t('kemlock.field.password')), _password);
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));

    final target = kit.settings?.kemlock;
    expect(target, isNotNull);
    expect(target!.email, _email);
    expect(target.accountId, _account.userId);
    expect(target.home.url, _address);
    final session = await kit.vaultStore.loadEncryptedValue(keyKemlockSession, kit.session);
    expect(session, isA<Map<String, Object?>>());
    final account = await kit.vaultStore.loadEncryptedValue(keyKemlockAccount, kit.session);
    expect((account! as Map<String, Object?>)['opaqueEnrolled'], isTrue);
    expect(find.text(t('kemlock.on.body', {'host': 'kem.example.com', 'email': _email})), findsOneWidget);
    for (final request in server.requests) {
      expect(request.body, isNot(contains(_password)));
    }
  });

  testWidgets('a push channel that never gives its token holds nothing up', (tester) async {
    await _open(tester, await _opaqueServer(), push: FakePushTokens(silent: true));

    await _connect(tester);
    expect(find.text(t('kemlock.ways.title')), findsOneWidget);
  });

  testWidgets('a wrong password says "wrong email or password" and turns nothing on', (tester) async {
    final kit = await _open(tester, await _opaqueServer());

    await _connect(tester);
    await tester.enterText(field(t('kemlock.field.password')), 'not the password');
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));

    expect(find.text(t('kemlock.signin.wrongPassword')), findsOneWidget);
    expect(kit.settings?.kemlock, isNull);
  });

  testWidgets('a second step answered too late says so and goes back to the password', (tester) async {
    final server = await _opaqueServer();
    server.secondStep = ['totp'];
    final kit = await _open(tester, server);
    await _connect(tester);
    await tester.enterText(field(t('kemlock.field.password')), _password);
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));
    server.respond = (request) async =>
        request.url.path.endsWith('/auth/two-factor') ? server.problem(400, 'challenge-expired') : server.handle(request);

    await tester.enterText(field(t('kemlock.step.code')), server.totpCode);
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    expect(find.text(t('kemlock.signin.challengeExpired')), findsOneWidget);
    expect(field(t('kemlock.field.password')), findsOneWidget);
    expect(kit.settings?.kemlock, isNull);
  });

  testWidgets('a second step is a code, and the sign-in finishes with it', (tester) async {
    final server = await _opaqueServer();
    server.secondStep = ['totp'];
    final kit = await _open(tester, server);

    await _connect(tester);
    await tester.enterText(field(t('kemlock.field.password')), _password);
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));
    expect(find.text(t('kemlock.step.title')), findsOneWidget);

    await tester.enterText(field(t('kemlock.step.code')), server.totpCode);
    await tester.pump();
    await tapButton(tester, t('kemlock.continue'));

    expect(kit.settings?.kemlock, isNotNull);
  });

  group('a second step', () {
    /// Signs in with the password against [server], which then owes its second step.
    Future<SyncSheetKit> toSecondStep(WidgetTester tester, FakeKemlockAccountServer server, {FakeSecurityKeys? phone}) async {
      final kit = await _open(
        tester,
        server,
        phone: phone,
        overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: false))],
      );
      await _connect(tester);
      await tester.enterText(field(t('kemlock.field.password')), _password);
      await tester.pump();
      await tapButton(tester, t('kemlock.signIn'));
      return kit;
    }

    Finder chip(String label) => find.widgetWithText(ChoiceChip, label);

    testWidgets('an emailed code is asked of the server once, when email is the only method, and can be asked again', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['email'];
      final kit = await toSecondStep(tester, server);

      expect(find.text(t('kemlock.step.title')), findsOneWidget);
      expect(server.emailsSent, 1);
      expect(find.text(t('kemlock.step.emailSent')), findsOneWidget);
      await tapButton(tester, t('kemlock.step.sendAgain'));
      expect(server.emailsSent, 2);

      await tester.enterText(field(t('kemlock.step.code')), server.emailCode);
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('choosing email among other methods asks for the code then, and only then', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp', 'email'];
      final kit = await toSecondStep(tester, server);

      expect(server.emailsSent, 0, reason: 'the authenticator comes first, and nothing is mailed for it');
      expect(chip(t('kemlock.step.totp')), findsOneWidget);
      await tester.tap(chip(t('kemlock.step.email')));
      await tester.pumpAndSettle();
      expect(server.emailsSent, 1);
      // Going away and back doesn't mail a second code on its own
      await tester.tap(chip(t('kemlock.step.totp')));
      await tester.pumpAndSettle();
      await tester.tap(chip(t('kemlock.step.email')));
      await tester.pumpAndSettle();
      expect(server.emailsSent, 1);

      await tester.enterText(field(t('kemlock.step.code')), server.emailCode);
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('a mail the server refuses is said, and Send the code tries again', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['email'];
      server.emailsRefused = 1;
      await toSecondStep(tester, server);

      expect(server.emailsSent, 0);
      expect(find.text(t('kemlock.step.emailSent')), findsNothing);
      expect(find.byType(AppAlert), findsOneWidget);
      await tapButton(tester, t('kemlock.step.send'));
      expect(server.emailsSent, 1);
      expect(find.text(t('kemlock.step.emailSent')), findsOneWidget);
    });

    testWidgets('"Use the recovery code" is always there, and its code signs the account in', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp'];
      final kit = await toSecondStep(tester, server);

      await tapButton(tester, t('kemlock.step.useRecovery'));
      expect(find.text(t('kemlock.step.recoveryTitle')), findsOneWidget);
      expect(find.text(t('kemlock.step.recoveryBody')), findsOneWidget);
      await tester.enterText(field(t('kemlock.step.recoveryCode')), ' ${server.recoveryCode} ');
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('the recovery code can be left for the other methods', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp'];
      await toSecondStep(tester, server);

      await tapButton(tester, t('kemlock.step.useRecovery'));
      await tapButton(tester, t('kemlock.step.otherMethod'));
      expect(field(t('kemlock.step.code')), findsOneWidget);
      expect(find.text(t('kemlock.step.useRecovery')), findsOneWidget);
    });

    testWidgets('a wrong recovery code is refused and nothing is turned on', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp'];
      final kit = await toSecondStep(tester, server);

      await tapButton(tester, t('kemlock.step.useRecovery'));
      await tester.enterText(field(t('kemlock.step.recoveryCode')), 'not the code');
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNull);
      expect(find.byType(AppAlert), findsOneWidget);
      // Not "wrong email or password": both were taken
      expect(find.text(t('kemlock.step.notAccepted')), findsOneWidget);
    });

    testWidgets('an account that offers only methods the phone can\'t answer still gets the recovery code', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['duo'];
      final kit = await toSecondStep(tester, server);

      expect(find.text(t('kemlock.step.recoveryTitle')), findsOneWidget);
      expect(find.text(t('kemlock.step.unsupported', {'methods': 'duo'})), findsOneWidget);
      expect(find.text(t('kemlock.step.otherMethod')), findsNothing, reason: 'there is no other method to go back to');
      await tester.enterText(field(t('kemlock.step.recoveryCode')), server.recoveryCode);
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('a server that lists no method at all (mail off) shows the recovery code', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = [];
      final kit = await toSecondStep(tester, server);

      expect(find.text(t('kemlock.step.noMethods')), findsOneWidget);
      await tester.enterText(field(t('kemlock.step.recoveryCode')), server.recoveryCode);
      await tester.pump();
      await tapButton(tester, t('kemlock.continue'));
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('a security key is a choice where the phone reaches keys, with its own button', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp', 'webauthn'];
      await toSecondStep(tester, server, phone: FakeSecurityKeys());

      await tester.tap(chip(t('kemlock.step.securityKey')));
      await tester.pumpAndSettle();
      expect(find.text(t('kemlock.key.use')), findsOneWidget);
      expect(find.text(t('kemlock.continue')), findsNothing, reason: 'a key has no code to type');
      expect(find.text(t('kemlock.step.useRecovery')), findsOneWidget);
    });

    testWidgets('the security key button signs the answer with the key alone and signs in', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp', 'webauthn'];
      final phone = FakeSecurityKeys();
      // A key with no PIN, holding the credential the server lists, for the server's own name
      final soft = SoftKey()
        ..made.add(
          SoftCredential(
            id: b64urlDecode(FakeKemlockAccountServer.securityKeyId),
            rpId: 'kem.example.com',
            withUv: Uint8List.fromList(List.generate(32, (i) => i + 1)),
            withoutUv: Uint8List.fromList(List.generate(32, (i) => i + 90)),
            hmacSecret: true,
          ),
        );
      final kit = await toSecondStep(tester, server, phone: phone);

      await tester.tap(chip(t('kemlock.step.securityKey')));
      await tester.pumpAndSettle();
      phone.arrive(FakeKey(productName: 'Example Key', ctap: soft).device(kinds: {SecurityKeyLinkKind.nfc}));
      await tapButton(tester, t('kemlock.key.use'));

      expect(server.securityKeyAnswers.single['id'], FakeKemlockAccountServer.securityKeyId);
      expect(soft.assertRequests, isNotEmpty);
      expect(soft.assertRequests.every((request) => !request.containsKey(4)), isTrue, reason: 'a second step asks for no PRF');
      expect(kit.settings?.kemlock, isNotNull);
    });

    testWidgets('a security key a phone can\'t read is named as unanswered, with the other methods still on', (tester) async {
      final server = await _opaqueServer();
      server.secondStep = ['totp', 'webauthn'];
      await toSecondStep(tester, server);

      expect(chip(t('kemlock.step.securityKey')), findsNothing);
      expect(find.text(t('kemlock.step.unsupported', {'methods': 'webauthn'})), findsOneWidget);
      expect(field(t('kemlock.step.code')), findsOneWidget);
    });
  });

  testWidgets('SSO comes first with the provider\'s name, and the password is still below it', (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['sso', 'password'],
      'sso': {'providerName': 'Example Co'},
    };
    await _open(tester, server);

    await _connect(tester);

    final sso = find.text(t('kemlock.ways.sso', {'provider': 'Example Co'}));
    expect(sso, findsOneWidget);
    expect(field(t('kemlock.field.password')), findsOneWidget);
    expect(tester.getTopLeft(sso).dy, lessThan(tester.getTopLeft(field(t('kemlock.field.password'))).dy));
  });

  testWidgets('SSO holds auto-lock while the browser is up, and lets go when it closes', (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['sso', 'password'],
      'sso': {'providerName': 'Example Co'},
    };
    final browser = _ClosingBrowser();
    final kit = await _open(tester, server, overrides: [browserAuthProvider.overrideWithValue(browser)]);
    final holds = kit.container.read(autoLockHoldsProvider);
    bool? held;
    browser.onOpen = () => held = holds.isHeld;

    await _connect(tester);
    await tapButton(tester, t('kemlock.ways.sso', {'provider': 'Example Co'}));

    expect(held, isTrue);
    expect(holds.isHeld, isFalse);
    // Closing the browser is the person's own choice, not a fault
    final said = tester.widget<AppAlert>(find.widgetWithText(AppAlert, t('kemlock.signin.cancelled')));
    expect(said.severity, AlertSeverity.info);
    expect(find.text(t('kemlock.ways.ssoWaiting')), findsNothing);
  });

  /// What the phone holds of one verified space where Sam is Owner, Ana an Admin and Theo a Member, with Require SSO on:
  /// [who]'s own place in it, read for the account that signed in with [email].
  SpacePolicies requiringSso(Person who, {String email = _email}) {
    final sam = Person(1);
    final ana = Person(2);
    final theo = Person(3);
    final chain = ChainBuilder(uuid(0x5a))
      ..create(sam, collection: uuid(0xe0))
      ..invite(sam, ana, role: SpaceRole.admin)
      ..confirm(sam, ana)
      ..invite(sam, theo)
      ..confirm(sam, theo)
      ..policies(sam, {'requireSso': true});
    return const SpacePolicies().remembering(uuid(0x5a), who.id, chain.state, email: email);
  }

  /// A server that lists SSO for the email, with the policies the phone holds, on the ways in.
  Future<void> openWith(WidgetTester tester, SpacePolicies held, {bool serverFlag = false}) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['sso', 'password', 'passkey'],
      'sso': {'providerName': 'Example Co'},
      if (serverFlag) 'ssoRequired': true,
    };
    await _open(
      tester,
      server,
      phone: FakeSecurityKeys(),
      overrides: [
        platformPasskeysProvider.overrideWithValue(_Passkeys(supported: false)),
        spacePoliciesProvider.overrideWith(() => _HeldPolicies(held)),
      ],
    );
    await _connect(tester);
  }

  testWidgets('where a space the account is a Member of requires SSO, the chain makes it the only way in, with the reason', (tester) async {
    await openWith(tester, requiringSso(Person(3)));

    expect(find.text(t('kemlock.ways.sso', {'provider': 'Example Co'})), findsOneWidget);
    expect(find.text(t('kemlock.ways.ssoRequired')), findsOneWidget);
    expect(field(t('kemlock.field.password')), findsNothing);
    expect(find.text(t('kemlock.ways.key')), findsNothing);
  });

  testWidgets('a space held for another account’s email forces nothing on a person who signs in with theirs', (tester) async {
    await openWith(tester, requiringSso(Person(3), email: 'someone.else@example.com'));

    expect(find.text(t('kemlock.ways.ssoRequired')), findsNothing);
    expect(field(t('kemlock.field.password')), findsOneWidget);
    expect(find.text(t('kemlock.ways.key')), findsOneWidget);
  });

  for (final (role, who) in [('Owner', Person(1)), ('Admin', Person(2))]) {
    testWidgets('the $role of that space keeps every way in', (tester) async {
      await openWith(tester, requiringSso(who));

      expect(find.text(t('kemlock.ways.ssoRequired')), findsNothing);
      expect(field(t('kemlock.field.password')), findsOneWidget);
      expect(find.text(t('kemlock.ways.key')), findsOneWidget);
    });
  }

  testWidgets('a server that says SSO is required, with no chain saying it, is not believed before the sign-in', (tester) async {
    await openWith(tester, const SpacePolicies(), serverFlag: true);

    expect(find.text(t('kemlock.ways.ssoRequired')), findsNothing);
    expect(field(t('kemlock.field.password')), findsOneWidget);
    expect(find.text(t('kemlock.ways.key')), findsOneWidget);
  });

  testWidgets('a disabled account is not told its password is wrong', (tester) async {
    final server = await _opaqueServer()
      ..refusal = 'account-disabled';
    final kit = await _open(tester, server);

    await _connect(tester);
    await tester.enterText(field(t('kemlock.field.password')), _password);
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));

    expect(find.text(t('kemlock.signin.accountDisabled')), findsOneWidget);
    expect(find.text(t('kemlock.signin.wrongPassword')), findsNothing);
    expect(kit.settings?.kemlock, isNull);
  });

  test('both languages have words for whatever stops a sign-in', () {
    for (final language in ['en', 'fr']) {
      final words = jsonDecode(File('assets/i18n/$language.json').readAsStringSync()) as Map<String, Object?>;
      for (final issue in KmSignInIssue.values) {
        expect(words, contains('kemlock.signin.${issue.name}'), reason: language);
      }
    }
  });

  testWidgets("a password the server accepts but a space's Require SSO refuses says so, and offers SSO only", (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['sso', 'password', 'passkey'],
      'sso': {'providerName': 'Example Co'},
    };
    server.ssoRequiredSpace = '5c9d0e1f-1111-4222-8333-444455556666';
    final kit = await _open(tester, server, phone: FakeSecurityKeys());

    await _connect(tester);
    expect(field(t('kemlock.field.password')), findsOneWidget);
    await tester.enterText(field(t('kemlock.field.password')), _password);
    await tester.pump();
    await tapButton(tester, t('kemlock.signIn'));

    expect(find.text(t('kemlock.signin.ssoRequired')), findsOneWidget);
    expect(find.text(t('kemlock.signin.wrongPassword')), findsNothing);
    expect(find.text(t('kemlock.ways.sso', {'provider': 'Example Co'})), findsOneWidget);
    expect(field(t('kemlock.field.password')), findsNothing);
    expect(find.text(t('kemlock.ways.key')), findsNothing);
    expect(kit.settings?.kemlock, isNull);
  });

  testWidgets('a security key is offered on every server when the phone reaches keys', (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['passkey', 'password'],
    };
    await _open(
      tester,
      server,
      phone: FakeSecurityKeys(),
      overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: false))],
    );
    await _connect(tester);
    expect(find.text(t('kemlock.ways.key')), findsOneWidget);
  });

  testWidgets('no security key is offered to a phone that reaches none', (tester) async {
    final server = await _opaqueServer();
    server.methods = {
      'methods': ['passkey', 'password'],
    };
    await _open(tester, server, overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: false))]);
    await _connect(tester);
    expect(find.text(t('kemlock.ways.key')), findsNothing);
    expect(field(t('kemlock.field.password')), findsOneWidget);
  });

  testWidgets('a phone with no hardware key says its tokens are bound to a software one', (tester) async {
    await _open(tester, await _opaqueServer());
    await _connect(tester);
    expect(find.text(t('kemlock.deviceKey.software')), findsOneWidget);
  });

  testWidgets('a phone with a hardware key says nothing of the kind', (tester) async {
    await _open(tester, await _opaqueServer(), hardware: true);
    await _connect(tester);
    expect(find.text(t('kemlock.deviceKey.software')), findsNothing);
  });

  testWidgets('"Trust this phone" is not offered to a phone with no hardware key', (tester) async {
    await _open(tester, await _opaqueServer());
    await _connect(tester);
    expect(find.text(t('kemlock.ways.trust')), findsNothing);
  });

  testWidgets('"Trust this phone" is on by default, and explains what it keeps', (tester) async {
    await _open(tester, await _opaqueServer(), hardware: true);
    await _connect(tester);
    expect(find.text(t('kemlock.ways.trust')), findsOneWidget);
    expect(find.text(t('kemlock.ways.trustHint')), findsOneWidget);
    expect(find.text(t('kemlock.push.hint')), findsOneWidget);
  });

  testWidgets('plain http is refused and nothing is sent', (tester) async {
    final server = await _opaqueServer();
    await _open(tester, server);

    await _connect(tester, address: 'http://kem.example.com');

    expect(find.text(t('sync.problem.insecure')), findsOneWidget);
    expect(server.requests, isEmpty);
  });

  testWidgets('an address that is not a Klavidor Server is said so, and the email is never sent', (tester) async {
    final server = await _opaqueServer();
    server.respond = (request) async => http.Response('{"hello":"world"}', 200, headers: {'content-type': 'application/json'});
    await _open(tester, server);

    await _connect(tester);

    expect(find.text(t('sync.problem.kemlockAddress')), findsOneWidget);
    expect(server.requests.map((r) => r.url.path), ['/kem/v1/config']);
  });

  testWidgets('offline mode pauses setup: nothing is offered to connect, nothing is sent', (tester) async {
    final server = await _opaqueServer();
    final kit = await _open(tester, server);

    await kit.setOffline(tester, true);

    expect(offlineAlert(t('sync.offline.setup')), findsOneWidget);
    expect(button(tester, t('kemlock.continue')).onPressed, isNull);
    expect(server.requests, isEmpty);
  });

  group('the phone\'s own passkey', () {
    final named = [
      {
        'relation': ['delegate_permission/common.get_login_creds'],
        'target': {'namespace': 'android_app', 'package_name': 'com.arsslensoft.klavidor'},
      },
    ];

    Future<FakeKemlockAccountServer> serverNaming(List<Object?>? links) async {
      final server = await _opaqueServer();
      server.methods = {
        'methods': ['passkey', 'password'],
      };
      server.respond = (request) async => request.url.path == '/.well-known/assetlinks.json'
          ? (links == null ? http.Response('', 404) : http.Response(jsonEncode(links), 200, headers: {'content-type': 'application/json'}))
          : server.handle(request);
      return server;
    }

    testWidgets('is offered when the phone supports it and the server names the app, as it is on every server', (tester) async {
      final server = await serverNaming(named);
      await _open(tester, server, overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: true))]);

      await _connect(tester);

      expect(find.text(t('kemlock.ways.passkey')), findsOneWidget);
    });

    testWidgets('is not offered where the server does not name the app', (tester) async {
      final server = await serverNaming(null);
      await _open(tester, server, overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: true))]);

      await _connect(tester);

      expect(find.text(t('kemlock.ways.passkey')), findsNothing);
      expect(field(t('kemlock.field.password')), findsOneWidget);
    });

    testWidgets('is not offered where the phone has none to give, as on iOS', (tester) async {
      final server = await serverNaming(named);
      await _open(tester, server, overrides: [platformPasskeysProvider.overrideWithValue(_Passkeys(supported: false))]);

      await _connect(tester);

      expect(find.text(t('kemlock.ways.passkey')), findsNothing);
    });

    testWidgets('holds auto-lock while the prompt is up', (tester) async {
      final server = await serverNaming(named);
      final passkeys = _Passkeys(supported: true, error: const KmPlatformPasskeyError('noCredential'));
      final kit = await _open(tester, server, overrides: [platformPasskeysProvider.overrideWithValue(passkeys)]);
      final holds = kit.container.read(autoLockHoldsProvider);
      bool? held;
      passkeys.onGet = () => held = holds.isHeld;

      await _connect(tester);
      await tapButton(tester, t('kemlock.ways.passkey'));

      expect(held, isTrue);
      expect(holds.isHeld, isFalse);
    });

    testWidgets('a phone with no passkey for the account says so and stays signed out', (tester) async {
      final server = await serverNaming(named);
      final kit = await _open(
        tester,
        server,
        overrides: [
          platformPasskeysProvider.overrideWithValue(_Passkeys(supported: true, error: const KmPlatformPasskeyError('noCredential'))),
        ],
      );

      await _connect(tester);
      await tapButton(tester, t('kemlock.ways.passkey'));

      expect(find.text(t('kemlock.passkey.noCredential')), findsOneWidget);
      expect(kit.settings?.kemlock, isNull);
    });
  });
}

/// A browser sheet the person closes without signing in.
class _ClosingBrowser implements KmBrowserAuth {
  /// Runs while the browser would be up.
  void Function()? onOpen;

  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async {
    onOpen?.call();
    return null;
  }

  @override
  Future<void> cancel() async {}
}

class _Passkeys implements KmPlatformPasskeys {
  _Passkeys({required this.supported, this.error});

  final bool supported;
  final KmPlatformPasskeyError? error;

  /// Runs while the prompt would be up.
  void Function()? onGet;

  @override
  Future<KmPlatformPasskeyInfo> info() async => KmPlatformPasskeyInfo(supported: supported, package: 'com.arsslensoft.klavidor');

  @override
  Future<String> get(String requestJson) async {
    onGet?.call();
    throw error ?? const KmPlatformPasskeyError('failed');
  }
}

/// The policies the phone holds of its verified spaces, set in place of the reports a run would make.
class _HeldPolicies extends SpacePoliciesNotifier {
  _HeldPolicies(this._held);

  final SpacePolicies _held;

  @override
  SpacePolicies build() => _held;
}
