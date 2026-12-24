// What the widget tests of the Klavidor Server account sheets share: a signed-in phone over a table of routes, the sheet
// under test opened over it, and the account the routes belong to.
import 'dart:convert';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/account/argon2id.dart';
import 'package:kemlock/crypto/account/encoding.dart';
import 'package:kemlock/crypto/aes_gcm.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/crypto/hkdf.dart';
import 'package:kemlock/crypto/p256.dart';
import 'package:kemlock/features/sync/account/browser_passkey_creator.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock/km_platform_passkey.dart';
import 'package:kemlock/features/sync/kemlock/km_sso.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/platform/platform_passkeys.dart';
import 'package:kemlock/platform/security_keys.dart' show SecurityKeyCancelled;
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../fakes/fake_clipboard.dart';
import '../kemlock/fake_kemlock_accounts.dart';
import '../kemlock/fake_kemlock_server.dart';
import '../kemlock/km_phone_kit.dart';
import '../sync_screen_kit.dart';

const accountUserId = '00000000-0000-4000-8000-000000000001';
const accountEmail = 'me@example.com';

const accountTarget = KemlockTarget(
  accountId: accountUserId,
  email: accountEmail,
  servers: [KemlockServer(url: 'https://kem.example.com')],
  deviceId: FakeKemlockServer.deviceId,
);

/// A table of the server's routes, keyed `METHOD /route` (without `/kem/v1`): each answers JSON, or a response, and the table
/// remembers the requests it got.
class AccountRoutes {
  final _handlers = <String, Object? Function(http.Request request)>{};

  /// The keys of the requests, in order, and the last JSON body each carried.
  final calls = <String>[];
  final bodies = <String, Object?>{};

  /// Answers `[key]` with [answer]: JSON to send, an [http.Response], or a function of the request returning either.
  void on(String key, Object? answer) => _handlers[key] = answer is Object? Function(http.Request) ? answer : (_) => answer;

  int count(String key) => calls.where((call) => call == key).length;

  Future<http.Response> respond(http.Request request) async {
    final key = '${request.method} ${request.url.path.replaceFirst('/kem/v1', '')}';
    calls.add(key);
    if (request.body.isNotEmpty) bodies[key] = jsonDecode(request.body);
    final handler = _handlers[key];
    if (handler == null) {
      return http.Response(
        jsonEncode({'type': 'urn:kemlock:problem:not-found', 'title': 'not-found', 'status': 404}),
        404,
        headers: {'content-type': 'application/problem+json'},
      );
    }
    final out = handler(request);
    if (out is http.Response) return out;
    return http.Response(jsonEncode(out ?? <String, Object?>{}), 200, headers: {'content-type': 'application/json'});
  }
}

http.Response problemResponse(int status, String slug) => http.Response(
  jsonEncode({'type': 'urn:kemlock:problem:$slug', 'title': slug, 'status': status}),
  status,
  headers: {'content-type': 'application/problem+json'},
);

/// What `GET /account/profile` answers, with [overrides] over a password account with no second step.
Map<String, Object?> profileJson([Map<String, Object?> overrides = const {}]) => {
  'userId': accountUserId,
  'email': accountEmail,
  'name': 'Me',
  'sso': false,
  'hasPassword': true,
  'twoStep': false,
  'mail': true,
  'secretKeyVersion': 0,
  'opaqueEpoch': 1,
  'authProtocolVersion': 1,
  ...overrides,
};

late KmTestAccount accountOwner;

Future<void> makeAccountOwner() async => accountOwner = await KmTestAccount.create(accountUserId);

/// Opens [sheet] over a signed-in phone whose server is [routes], as a bottom sheet of a page with a button.
Future<SyncSheetKit> openAccountWidget(
  WidgetTester tester,
  AccountRoutes routes,
  Widget Function() sheet, {
  List<Override> overrides = const [],
  FakeSensitiveClipboard? clipboard,
  bool signedIn = true,
  Future<void> Function(SyncSheetKit kit)? before,
  KmPlatformPasskeys? passkeys,
  SyncSheetKit? kit,
}) {
  return openAccountPage(
    tester,
    routes,
    (context) => showAppBottomSheet<void>(context, label: 'account', builder: (_) => sheet()),
    overrides: overrides,
    clipboard: clipboard,
    signedIn: signedIn,
    before: before,
    passkeys: passkeys,
    kit: kit,
  );
}

/// Like [openAccountWidget], with the page's button calling [show].
Future<SyncSheetKit> openAccountPage(
  WidgetTester tester,
  AccountRoutes routes,
  Future<void> Function(BuildContext context) show, {
  List<Override> overrides = const [],
  FakeSensitiveClipboard? clipboard,
  bool signedIn = true,
  Future<void> Function(SyncSheetKit kit)? before,
  KmPlatformPasskeys? passkeys,
  SyncSheetKit? kit,
}) async {
  final server = FakeKemlockAccountServer(userId: accountUserId)..respond = routes.respond;
  final host = await signedInHost(server, accountOwner);
  kit ??= SyncSheetKit(clipboard: clipboard);
  await kit.pump(
    tester,
    show,
    clock: DateTime.now,
    overrides: [
      kemlockHostProvider.overrideWith(() => KmHostHolder(host)),
      kemlockClientFactoryProvider.overrideWithValue((pin) => server.client),
      // Android's, with passkeys of its own, unless the test says otherwise: the phone's channel answers nothing here
      platformPasskeysProvider.overrideWithValue(passkeys ?? FakePlatformPasskeys()),
      kemlockSetupPartsProvider.overrideWithValue(
        KmSetupParts(opaque: FakeKmOpaque(), deviceName: 'Klavidor on Pixel 9', deviceKind: 'kemlock-android', argon2: cheapArgon2),
      ),
      ...overrides,
    ],
  );
  if (signedIn) await kit.save(const SyncSettings(kemlock: accountTarget));
  await before?.call(kit);
  await kit.open(tester);
  return kit;
}

/// What the connector page sends the app's callback: [body] sealed to the one-time key `rk` of the request, as the page does
/// (`docs/self-hosting.md` of the server): ECDH P-256 of a one-time key and `rk`, HKDF-SHA-256 with salt `epk || rk` and info
/// `kemlock-webauthn-result-v1`, AES-256-GCM with [state] as additional data.
Future<Uri> sealedConnectorAnswer(String rk, String state, Map<String, Object?> body) async {
  final recipient = b64urlDecode(rk);
  final page = newP256KeyPair();
  final key = hkdfSha256(
    p256SharedSecret(page.d, recipient),
    salt: concatBytes([page.point, recipient]),
    info: utf8.encode('kemlock-webauthn-result-v1'),
  );
  final box = await aesGcmEncrypt(key, utf8.encode(jsonEncode(body)), aad: utf8.encode(state));
  return Uri.parse('kemlock://sso?epk=${b64urlEncode(page.point)}&result=${b64urlEncode(concatBytes([box.nonce, box.ct]))}&state=$state');
}

/// The system's browser sheet, as the connector page would answer it: [answer] gets the page's address and the request's own state,
/// and returns the body the page sends back (`{credential, prf?}` or `{error}`), or null to close the sheet without one. The answer
/// is sealed to the request's `rk`, as the page does. [lastRk] is the key the address carried.
class FakeConnectorBrowser implements KmBrowserAuth {
  FakeConnectorBrowser(this.answer);

  final Map<String, Object?>? Function(Uri page) answer;

  /// The one-time public key the last request named, base64url.
  String? lastRk;

  /// The pages opened, in order, and how many times the sheet was cancelled.
  final opened = <Uri>[];
  var cancels = 0;

  /// The `state` the last request carried.
  String? lastState;

  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async {
    opened.add(url);
    lastState = state;
    lastRk = Uri.splitQueryString(url.fragment)['rk'];
    final body = answer(url);
    if (body == null) return null;
    return sealedConnectorAnswer(lastRk!, state, {'state': state, ...body});
  }

  @override
  Future<void> cancel() async => cancels++;

  Override get asOverride => kemlockPasskeyCreatorProvider.overrideWithValue(BrowserPasskeyCreator(this));
}

/// A new credential as the page's `PublicKeyCredential.toJSON()` writes it.
Map<String, Object?> newCredentialJson([String id = 'cred-1']) => {
  'id': id,
  'rawId': b64urlEncode(List.generate(16, (i) => i)),
  'type': 'public-key',
  'response': {
    'attestationObject': 'YXR0',
    'clientDataJSON': 'Y2xp',
    'transports': ['usb'],
  },
  'clientExtensionResults': <String, Object?>{},
};

/// A platform passkey provider for tests: answers assertions with a valid WebAuthn assertion JSON, throws
/// [SecurityKeyCancelled] when [cancelled] is true, or [error] when there is one.
class FakePlatformPasskeys implements KmPlatformPasskeys {
  FakePlatformPasskeys({this.supported = true, this.cancelled = false, this.error, String? rawId})
    : _rawId = rawId ?? b64urlEncode([1, 2, 3]);

  final bool supported;
  final bool cancelled;
  final KmPlatformPasskeyError? error;

  /// Runs while the prompt would be up.
  void Function()? onGet;
  final String _rawId;
  final requests = <String>[];

  static final _clientData = b64urlEncode(utf8.encode('{"type":"webauthn.get"}'));
  static final _authData = b64urlEncode(List.filled(37, 7));
  static final _signature = b64urlEncode(List.filled(70, 9));
  static final _userHandle = b64urlEncode([7, 8]);

  /// The credential map sent inside `{"webauthn": ...}` on the wire.
  Map<String, Object?> get expectedCredential => {
    'id': _rawId,
    'rawId': _rawId,
    'type': 'public-key',
    'response': {'authenticatorData': _authData, 'clientDataJSON': _clientData, 'signature': _signature, 'userHandle': _userHandle},
    'clientExtensionResults': <String, Object?>{},
  };

  @override
  Future<KmPlatformPasskeyInfo> info() async => KmPlatformPasskeyInfo(supported: supported, package: 'com.arsslensoft.klavidor');

  @override
  Future<String> get(String requestJson) async {
    requests.add(requestJson);
    onGet?.call();
    if (cancelled) throw const SecurityKeyCancelled();
    if (error case final error?) throw error;
    return jsonEncode({
      'id': _rawId,
      'rawId': _rawId,
      'type': 'public-key',
      'response': {'authenticatorData': _authData, 'clientDataJSON': _clientData, 'signature': _signature, 'userHandle': _userHandle},
      'clientExtensionResults': <String, Object?>{},
    });
  }
}

/// Makes [routes] answer `POST /account/two-factor/proof/webauthn/options` for `kem.example.com`, whose asset links name
/// the app.
void answerPasskeyProofOptions(AccountRoutes routes) {
  routes.on('GET /.well-known/assetlinks.json', [
    {
      'relation': ['delegate_permission/common.get_login_creds'],
      'target': {'namespace': 'android_app', 'package_name': 'com.arsslensoft.klavidor'},
    },
  ]);
  routes.on('POST /account/two-factor/proof/webauthn/options', {
    'options': {
      'challenge': b64urlEncode(List.generate(32, (i) => i)),
      'rpId': 'kem.example.com',
      'allowCredentials': [
        {
          'type': 'public-key',
          'id': b64urlEncode([1, 2, 3]),
        },
      ],
      'userVerification': 'required',
    },
  });
}

/// Makes [routes] answer the fresh OPAQUE login of a password account (`profile`, `prelogin`, `opaque/start`), the way a master
/// password is proved again. Returns the `finalization` the proof sends for [password], base64url.
Future<String> answerPasswordProof(
  AccountRoutes routes, {
  String password = 'the password',
  Map<String, Object?> profile = const {},
}) async {
  final record = FakeKmOpaque.record(await deriveMasterKey(password, fakeSalt, runner: cheapArgon2));
  routes
    ..on('GET /account/profile', profileJson(profile))
    ..on('POST /auth/prelogin', {
      'kdf': {'memoryKib': 65536, 'iterations': 3, 'parallelism': 4, 'salt': b64urlEncode(fakeSalt)},
      'secretKeyVersion': 0,
      'authProtocolVersion': 1,
    })
    ..on('POST /auth/opaque/start', {'response': b64urlEncode(FakeKmOpaque.response(record)), 'loginState': 'LS'});
  return b64urlEncode(FakeKmOpaque.finalization(record));
}
