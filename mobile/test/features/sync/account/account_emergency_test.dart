// Emergency access: the contacts the account trusts and the accounts that trust it, with the step each can take.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/encoding.dart' show b64urlEncode;
import 'package:kemlock/features/sync/account/account_emergency_access.dart';
import 'package:kemlock/features/sync/kemlock/km_host.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/platform/push.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../fakes/fake_push_tokens.dart';
import '../../../helpers/test_app.dart';
import '../kemlock/fake_kemlock_accounts.dart';
import '../kemlock/km_phone_kit.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

/// The test's own host, which the sync host would otherwise replace with one over the vault's saved session.
class _KeptHost extends KmHostHolder {
  _KeptHost(super.host);

  @override
  void set(KmHost? host) {}
}

const _contactId = '00000000-0000-4000-8000-000000000002';

Map<String, Object?> _grant(String id, String state, {String kind = 'view', int wait = 7, String? due, bool? told}) => {
  'id': id,
  'grantorId': accountUserId,
  'granteeEmail': 'friend@example.com',
  'kind': kind,
  'waitDays': wait,
  'state': state,
  'dueAt': due,
  'ownerTold': ?told,
};

Map<String, Object?> _view(Map<String, Object?> grant, {String? grantorEmail}) => {'grant': grant, 'grantorEmail': ?grantorEmail};

AccountRoutes _routes({List<Map<String, Object?>> trusted = const [], List<Map<String, Object?>> grantors = const [], bool? mail}) =>
    AccountRoutes()..on('GET /emergency', {'trustedContacts': trusted, 'grantors': grantors, 'mailConfigured': ?mail});

/// The vault page's notice of requests, over a phone that has read them.
Future<SyncSheetKit> _openNotice(WidgetTester tester, AccountRoutes routes) async {
  final kit = await openAccountWidget(tester, routes, () => const EmergencyRequestsNotice());
  await kit.container.read(emergencyRequestsProvider.notifier).refresh();
  await tester.pumpAndSettle();
  return kit;
}

void main() {
  setUpAll(makeAccountOwner);

  test('the fingerprint is read in lines of four groups of five digits', () {
    final digits = List.generate(12, (i) => '${10000 + i}').join();
    expect(fingerprintLines(digits), ['10000 10001 10002 10003', '10004 10005 10006 10007', '10008 10009 10010 10011']);
  });

  testWidgets('says so when nobody is named and nobody names the account', (tester) async {
    await openAccountWidget(tester, _routes(), () => const KemlockEmergencySheet());

    expect(find.text(t('kemlock.acct.emergency.noneTrusted')), findsOneWidget);
    expect(find.text(t('kemlock.acct.emergency.noneGrantors')), findsOneWidget);
  });

  testWidgets('a server that can’t send email is said to tell only the signed-in devices', (tester) async {
    await openAccountWidget(tester, _routes(mail: false), () => const KemlockEmergencySheet());

    expect(find.text(t('kemlock.acct.emergency.noMail')), findsOneWidget);
  });

  testWidgets('nothing is said of email by a server that sends it', (tester) async {
    await openAccountWidget(tester, _routes(mail: true), () => const KemlockEmergencySheet());

    expect(find.text(t('kemlock.acct.emergency.noMail')), findsNothing);
  });

  testWidgets('nothing is said of email by an older server, which doesn’t say', (tester) async {
    await openAccountWidget(tester, _routes(), () => const KemlockEmergencySheet());

    expect(find.text(t('kemlock.acct.emergency.noMail')), findsNothing);
  });

  testWidgets('a request for access is shown outside the sheet, and can be refused there', (tester) async {
    var state = 'recovery-initiated';
    final routes = AccountRoutes()
      ..on(
        'GET /emergency',
        (_) => {
          'trustedContacts': [_view(_grant('g-1', state)), _view(_grant('g-2', 'confirmed'))],
          'grantors': <Object?>[],
        },
      )
      ..on('POST /emergency/grants/g-1/reject', (_) {
        state = 'rejected';
        return _grant('g-1', 'rejected');
      });
    await _openNotice(tester, routes);

    expect(find.text(t('kemlock.acct.emergency.requestNotice', {'email': 'friend@example.com'})), findsOneWidget);
    expect(find.byKey(const ValueKey('emergency-refuse-g-2')), findsNothing, reason: 'it asked for nothing');
    await tester.tap(find.byKey(const ValueKey('emergency-refuse-g-1')));
    await tester.pumpAndSettle();

    expect(routes.count('POST /emergency/grants/g-1/reject'), 1);
    expect(find.text(t('kemlock.acct.emergency.requestNotice', {'email': 'friend@example.com'})), findsNothing);
  });

  testWidgets('a refusal the server didn’t take keeps the request and says so', (tester) async {
    final routes = _routes(trusted: [_view(_grant('g-1', 'recovery-initiated'))])
      ..on('POST /emergency/grants/g-1/reject', problemResponse(500, 'internal'));
    await _openNotice(tester, routes);

    await tester.tap(find.byKey(const ValueKey('emergency-refuse-g-1')));
    await tester.pumpAndSettle();

    expect(find.text(t('kemlock.acct.emergency.refuseFailed')), findsOneWidget);
    expect(button(tester, t('kemlock.acct.emergency.reject')).onPressed, isNotNull);
  });

  testWidgets('a sync nudge reads the requests again, and shows a new one', (tester) async {
    final trusted = <Map<String, Object?>>[];
    final routes = AccountRoutes()..on('GET /emergency', (_) => {'trustedContacts': trusted, 'grantors': <Object?>[]});
    final server = FakeKemlockAccountServer(userId: accountUserId)..respond = routes.respond;
    final host = await signedInHost(server, accountOwner);
    final push = FakePushTokens.apns();
    addTearDown(push.close);
    final kit = SyncSheetKit();
    await kit.pump(
      tester,
      (context) => showAppBottomSheet<void>(context, label: 'account', builder: (_) => const EmergencyRequestsNotice()),
      syncHost: true,
      overrides: [
        kemlockHostProvider.overrideWith(() => _KeptHost(host)),
        kemlockClientFactoryProvider.overrideWithValue((pin) => server.client),
        pushTokensProvider.overrideWithValue(push),
      ],
    );
    await kit.save(const SyncSettings(kemlock: accountTarget));
    await tester.pumpAndSettle();
    await kit.open(tester);
    expect(find.byKey(const ValueKey('emergency-refuse-g-1')), findsNothing);

    trusted.add(_view(_grant('g-1', 'recovery-initiated')));
    push.nudges.add(PushNudge.sync);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('emergency-refuse-g-1')), findsOneWidget);
  });

  testWidgets('an invitation sends the address and the wait, to view only', (tester) async {
    final routes = _routes()..on('POST /emergency/grants', _grant('g-1', 'invited', wait: 14));
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    await tester.enterText(find.byKey(const ValueKey('emergency-email')), 'friend@example.com');
    await tester.pump();
    expect(find.text(t('kemlock.acct.emergency.kind.takeover')), findsNothing, reason: 'nothing can take an account over');
    // The sheet scrolls: a control below the test window's fold is out of reach until it is scrolled into view
    await tester.ensureVisible(find.byKey(const ValueKey('emergency-invite')));
    await tester.tap(find.byKey(const ValueKey('emergency-invite')));
    await tester.pumpAndSettle();

    expect(routes.bodies['POST /emergency/grants'], {'email': 'friend@example.com', 'kind': 'view', 'waitDays': 7});
    expect(find.text(t('kemlock.acct.emergency.invited')), findsOneWidget);
  });

  testWidgets('the invite button waits for an address', (tester) async {
    await openAccountWidget(tester, _routes(), () => const KemlockEmergencySheet());

    expect(button(tester, t('kemlock.acct.emergency.invite')).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('emergency-email')), 'friend@example.com');
    await tester.pump();
    expect(button(tester, t('kemlock.acct.emergency.invite')).onPressed, isNotNull);
  });

  testWidgets('as the contact: an ended wait with no warning delivered says what access still needs', (tester) async {
    final over = DateTime.now().subtract(const Duration(days: 1)).toUtc().toIso8601String();
    final routes = _routes(
      grantors: [_view(_grant('g-1', 'recovery-initiated', due: over, told: false), grantorEmail: 'boss@example.com')],
    );
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    expect(find.textContaining(t('kemlock.acct.emergency.state.awaitingWarning')), findsOneWidget);
    expect(find.textContaining(t('kemlock.acct.emergency.state.waiting', {'days': 0})), findsNothing);
  });

  testWidgets('a request in progress can be approved or refused by the grantor', (tester) async {
    final routes = _routes(
      trusted: [_view(_grant('g-1', 'recovery-initiated', due: DateTime.now().add(const Duration(days: 3)).toUtc().toIso8601String()))],
    )..on('POST /emergency/grants/g-1/reject', _grant('g-1', 'rejected'));
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    expect(find.byKey(const ValueKey('emergency-approve-g-1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('emergency-reject-g-1')));
    await tester.pumpAndSettle();

    expect(routes.count('POST /emergency/grants/g-1/reject'), 1);
    expect(find.text(t('kemlock.acct.emergency.rejected')), findsOneWidget);
  });

  testWidgets('approving before the wait ends asks again and sends a fresh proof', (tester) async {
    final routes =
        _routes(
            trusted: [
              _view(_grant('g-1', 'recovery-initiated', due: DateTime.now().add(const Duration(days: 3)).toUtc().toIso8601String())),
            ],
          )
          ..on('GET /account/two-step', {
            'methods': [
              {'method': 'totp', 'enabled': true},
            ],
          })
          ..on('GET /account/passkeys', {'passkeys': <Object?>[]})
          ..on('GET /account/profile', profileJson({'twoStep': true}))
          ..on('POST /emergency/grants/g-1/approve', _grant('g-1', 'approved'));
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    await tester.tap(find.byKey(const ValueKey('emergency-approve-g-1')));
    await tester.pumpAndSettle();
    expect(routes.count('POST /emergency/grants/g-1/approve'), 0);
    expect(find.text(t('kemlock.acct.emergency.approveNow', {'email': 'friend@example.com'})), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('account-proof')));
    await tester.enterText(find.byKey(const ValueKey('account-proof')), '123456');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('emergency-approve-confirm')));
    await tester.tap(find.byKey(const ValueKey('emergency-approve-confirm')));
    await tester.pumpAndSettle();

    expect(routes.bodies['POST /emergency/grants/g-1/approve'], {'proof': '123456'});
  });

  testWidgets('counts what waits on the person, for the sync sheet to say', (tester) async {
    final routes = _routes(trusted: [_view(_grant('g-1', 'accepted')), _view(_grant('g-2', 'confirmed'))]);
    final kit = await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());
    await kit.save(
      const SyncSettings(
        kemlock: KemlockTarget(
          accountId: accountUserId,
          email: accountEmail,
          servers: [KemlockServer(url: 'https://kem.example.com')],
          deviceId: '00000000-0000-4000-8000-0000000000d1',
        ),
      ),
    );

    final waiting = kit.container.listen(emergencyWaitingProvider.future, (_, _) {});
    await tester.pumpAndSettle();

    expect(await waiting.read(), 1);
  });

  testWidgets('a contact is removed by its grant id', (tester) async {
    final routes = _routes(trusted: [_view(_grant('g-1', 'invited'))])..on('DELETE /emergency/grants/g-1', <String, Object?>{});
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    await tester.tap(find.byKey(const ValueKey('emergency-remove-g-1')));
    await tester.pumpAndSettle();

    expect(routes.count('DELETE /emergency/grants/g-1'), 1);
  });

  testWidgets('as the contact: accepting an invitation, then asking for access once it is confirmed', (tester) async {
    final routes =
        _routes(
            grantors: [
              _view(_grant('g-2', 'invited'), grantorEmail: 'boss@example.com'),
              _view(_grant('g-3', 'confirmed'), grantorEmail: 'other@example.com'),
            ],
          )
          ..on('POST /emergency/grants/g-2/accept', _grant('g-2', 'accepted'))
          ..on('POST /emergency/grants/g-3/initiate', _grant('g-3', 'recovery-initiated'));
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    expect(find.text('boss@example.com'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const ValueKey('emergency-accept-g-2')));
    await tester.tap(find.byKey(const ValueKey('emergency-accept-g-2')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('emergency-initiate-g-3')));
    await tester.tap(find.byKey(const ValueKey('emergency-initiate-g-3')));
    await tester.pumpAndSettle();

    expect(routes.count('POST /emergency/grants/g-2/accept'), 1);
    expect(routes.count('POST /emergency/grants/g-3/initiate'), 1);
  });

  testWidgets('a contact that has not shared keys cannot be confirmed: nothing is sealed', (tester) async {
    final routes = _routes(trusted: [_view(_grant('g-1', 'accepted'))]);
    await openAccountWidget(tester, routes, () => const KemlockEmergencySheet());

    await tester.tap(find.byKey(const ValueKey('emergency-review-g-1')));
    await tester.pumpAndSettle();

    expect(find.text(t('kemlock.acct.emergency.problem.notReady')), findsOneWidget);
    expect(routes.calls.where((call) => call.endsWith('/confirm')), isEmpty);
  });

  testWidgets('while a contact is being checked, the button that opened the check is gone', (tester) async {
    final keys = await tester.runAsync(() => KmTestAccount.create(_contactId));
    final view = {
      'grant': {..._grant('g-1', 'accepted'), 'granteeId': _contactId},
      'contactKeys': {'publicBundle': b64urlEncode(keys!.bundle.bytes), 'bundleSignature': b64urlEncode(keys.signature), 'keyVersion': 1},
    };
    await openAccountWidget(tester, _routes(trusted: [view]), () => const KemlockEmergencySheet());
    final review = find.byKey(const ValueKey('emergency-review-g-1'));

    await tester.tap(review);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('emergency-confirm')), findsOneWidget);
    expect(review, findsNothing);

    await tapButton(tester, t('changePw.cancel'));
    expect(find.byKey(const ValueKey('emergency-confirm')), findsNothing);
    expect(review, findsOneWidget);
  });
}
