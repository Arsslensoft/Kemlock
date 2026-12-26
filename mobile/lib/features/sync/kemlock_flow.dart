/// What the Klavidor Server setup sheet drives: one sign-in attempt, from the
/// typed address to a sealed session and the target the settings keep
/// (add-kemlock-server-sync, task 5.2). It makes the device key and the
/// proofs it signs, [KmSignIn] over them, and keeps the finished sign-in
/// sealed in the open vault. The sheet is a plain view of its steps.
///
/// The master password and the keys derived from it live in [KmSignIn] and
/// are wiped when its sign-in ends; nothing here keeps either.
library;

import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../crypto/account/argon2id.dart';
import '../../crypto/account/prf_wrap.dart' show prfEvalInput;
import '../../platform/device_keys.dart';
import 'account/kemlock_secret_keys.dart';
import 'kemlock/km_account.dart';
import 'kemlock/km_api.dart';
import 'kemlock/km_approvals.dart';
import 'kemlock/km_auth_api.dart';
import 'kemlock/km_dpop.dart';
import 'kemlock/km_host.dart';
import 'kemlock/km_models.dart';
import 'kemlock/km_passkey.dart';
import 'kemlock/km_platform_passkey.dart';
import 'kemlock/km_secret_key_entry.dart';
import 'kemlock/km_session.dart';
import 'kemlock/km_signin.dart';
import 'kemlock/km_sso.dart';
import 'kemlock/km_trust.dart';

/// What setup needs beside the vault: OPAQUE and the key derivations (tests give cheap ones), and how this
/// phone names itself to the server.
class KmSetupParts {
  const KmSetupParts({
    required this.opaque,
    required this.deviceName,
    required this.deviceKind,
    this.opaque2 = const Opaque2KmOpaque2(),
    this.argon2 = isolateArgon2id,
  });

  final KmOpaque opaque;

  /// The post-quantum exchange of an account with `authProtocolVersion` 2.
  final KmOpaque2 opaque2;

  /// "Klavidor on Android": the phone's model isn't read, as no plugin gives it.
  final String deviceName;

  /// `kemlock-ios` or `kemlock-android`.
  final String deviceKind;
  final Argon2idRunner argon2;
}

/// What setup uses beside the vault; tests put cheap key derivations and a fake OPAQUE in its place.
final kemlockSetupPartsProvider = Provider<KmSetupParts>(
  (ref) => KmSetupParts(
    opaque: OpaqueKmOpaque(),
    deviceName: Platform.isIOS ? 'Klavidor on iPhone' : 'Klavidor on Android',
    deviceKind: Platform.isIOS ? 'kemlock-ios' : 'kemlock-android',
  ),
);

/// "Trust this phone" over the phone's hardware keys; tests put a fake wrapper in its place.
final kemlockTrustProvider = Provider<KmTrust>((ref) => KmTrust(wrapper: DeviceKeysWrapper.forPlatform(ref.watch(deviceKeysProvider))));

/// The tag of the vault's device key. Keys are tagged by vault; the account isn't known before the first
/// sign-in, so a later sign-in of the same vault replaces the key of the one before.
String kmDeviceKeyTag(String vaultId) => 'dpop.$vaultId';

/// One sign-in attempt for the open vault.
class KmSetupFlow {
  KmSetupFlow({
    required this.vaultId,
    required this.values,
    required this.clientFor,
    required this.deviceKeys,
    required this.trust,
    required this.parts,
    required this.browser,
    this.secretKeys,
    this.clock = DateTime.now,
  });

  final String vaultId;
  final KmVaultValues values;
  final http.Client Function(String? pin) clientFor;
  final DeviceKeys deviceKeys;
  final KmTrust trust;
  final KmSetupParts parts;
  final KmBrowserAuth browser;

  /// Where an account's Secret Key and the downgrade pins are kept, when the vault has somewhere to keep them.
  final VaultKmSecretKeyStore? secretKeys;

  final DateTime Function() clock;

  http.Client? _client;
  KmSignIn? _signIn;
  DeviceKeyChoice? _choice;
  Uri? _server;
  String? _pin;
  var _email = '';

  /// Whether SSO or a passkey said who signs in, which may be another account than the address typed.
  var _namedByServer = false;
  KmSecretKeyEntry? _entry;

  /// The sign-in attempt, once [connect] ran.
  KmSignIn get signIn => _signIn!;
  Uri get server => _server!;
  String get email => _email;

  /// The certificate the person trusted for [address], when the last [connect] was to that server: what a sign-up to it goes over too,
  /// or a server with a certificate of its own would be reached by the system's trust, which it fails.
  String? pinFor(String address) {
    final known = _server;
    if (known == null) return null;
    try {
      return kmServerUrl(address) == known ? _pin : null;
    } on KmError {
      return null;
    }
  }

  /// Whether a software key, sealed in the vault, binds the tokens because the phone has no hardware key: the
  /// sheet says so.
  bool get softwareKey => _choice?.software ?? false;

  /// Reads the server's config and the ways [email] has in. Throws an `insecure` [KmError] for a plain http
  /// address and an `address` one for a server that isn't a Klavidor Server, before anything else is sent.
  /// [pin] is the certificate the person compared and trusted, when the system doesn't.
  Future<KmMethods> connect(String address, String email, {String? pin}) async {
    close();
    final url = kmServerUrl(address);
    final client = _client = clientFor(pin);
    final choice = _choice = await createDeviceKey(deviceKeys, kmDeviceKeyTag(vaultId));
    _server = url;
    _pin = pin;
    _email = email.trim();
    _namedByServer = false;
    final keys = secretKeys;
    final pinnedIdentity = keys == null ? null : await keys.opaque2ServerKey(url);
    final signIn = _signIn = KmSignIn(
      api: KmApi(
        client,
        proofs: KmDpop(choice.key, clock: clock),
        clock: clock,
      ),
      server: url,
      device: KmDeviceInfo(name: parts.deviceName, kind: parts.deviceKind),
      opaque: parts.opaque,
      opaque2: parts.opaque2,
      deviceKey: choice.reference,
      minSecretKeyVersion: keys == null ? 0 : await keys.minSecretKeyVersion(url, _email),
      rememberSecretKeyVersion: keys == null ? null : (version) => keys.pinSecretKeyVersion(url, email, version),
      minAuthProtocolVersion: keys == null ? 1 : await keys.minAuthProtocolVersion(url, _email),
      rememberAuthProtocolVersion: keys == null ? null : (version) => keys.pinAuthProtocolVersion(url, email, version),
      pinnedOpaque2ServerKey: pinnedIdentity,
      rememberOpaque2ServerKey: keys == null ? null : (key) => keys.pinOpaque2ServerKey(url, key),
      argon2: parts.argon2,
      clock: clock,
    );
    return signIn.ways(_email);
  }

  /// The master password through OPAQUE. An account that uses 2SKD also needs its Secret Key: [secretKey] is what the person
  /// typed or scanned, kept for the rest of this attempt, and stored on this phone once the sign-in finishes.
  Future<KmSignInStep> password(String password, {KmSecretKeyEntry? secretKey}) async {
    // The address came from the server: what this phone remembers of that account's sign-ins is read for it first
    if (_namedByServer) await connect(server.toString(), _email, pin: _pin);
    if (secretKey != null) {
      _entry?.wipeKey();
      _entry = secretKey;
    }
    return signIn.password(_email, password, secretKey: _entry?.v1, secretKeyV2: _entry?.v2);
  }

  /// The Secret Key the account asks for, from the version the server named; refuses a key of the other version.
  KmSecretKeyEntry readSecretKey(String text, {int? version}) => parseKmSecretKeyEntry(text, expectedVersion: version);

  /// A code for the second step the server owes: an authenticator code, an emailed code or the recovery code.
  Future<KmSignInStep> secondStep(String method, String code) => signIn.secondStep(method, code);

  /// Has the server mail the code of the email second step; a second request mails a new one.
  Future<void> sendEmailCode() => signIn.sendEmailCode();

  /// The second step answered by a security key, with no PRF asked of it.
  Future<KmSignInStep> securityKeyStep(KmPasskeyAsserter asserter) => kmSecurityKeySecondStep(signIn, asserter, prfEvalInput);

  /// SSO in the system's browser sheet.
  Future<KmSignInStep> sso() {
    _namedByServer = true;
    return kmSsoSignIn(signIn, browser);
  }

  /// Ends the browser sheet the person cancelled from this sheet.
  Future<void> cancelSso() => browser.cancel();

  /// A passkey or security key, with its PRF when it has one.
  Future<KmSignInStep> passkey(KmPasskeyAsserter asserter) {
    _namedByServer = true;
    return kmPasskeySignIn(signIn, asserter, _email, prfEvalInput);
  }

  /// Takes the address of the account [session] is for, when SSO or a passkey signed it in: a request for approval has to
  /// reach that account's devices, and the settings name it. What was typed stands when the server doesn't say.
  Future<void> settleEmail(KmSession session) async {
    if (_namedByServer) _email = await emailOf(session) ?? _email;
  }

  /// Whether to offer the phone's own passkey: the phone's credential provider can be asked (Android 14 and later)
  /// and the server's `assetlinks.json` names this app, which Credential Manager checks itself, so a way in that
  /// can't work isn't shown. Whether the account has a passkey isn't known: the server answers the same for every
  /// email, so [KmMethods.passkey] is always true.
  Future<bool> platformPasskeyOffered(KmMethods methods, KmPlatformPasskeys passkeys) async {
    if (!methods.passkey) return false;
    // A credential provider that doesn't answer within three seconds is taken as none, so it can't hold up
    // signing in
    final info = await passkeys.info().timeout(const Duration(seconds: 3), onTimeout: () => KmPlatformPasskeyInfo.unsupported);
    final package = info.package;
    if (!info.supported || package == null) return false;
    try {
      return assetLinksNameApp(await signIn.api.assetLinks(server, host: _domainHost(signIn.domain)), package);
    } on KmError {
      return false;
    }
  }

  /// A passkey of the phone's credential provider, with its PRF when it has one.
  Future<KmSignInStep> platformPasskey(KmPlatformPasskeys passkeys) => passkey(KmPlatformAsserter(passkeys));

  /// Opens an account that signed in without opening, with this phone's trusted-device key; null when the
  /// phone isn't trusted, or its copy can't be opened, and the person goes on to an approval or the password.
  Future<KmAccount?> openWithTrust(KmSession session) async {
    try {
      return await signIn.openWithTrust(session, trust, kmTrustTag(vaultId, session.userId));
    } on KmTrustUnreadable {
      return null;
    }
  }

  /// Makes the keys of an account that signed in with none (a first single sign-on sign-in made it, or the phone
  /// that did was closed before it enrolled), with this phone's trusted-device copy of the root key, and opens it.
  /// Null when the account has keys, or another device enrolled first: the person goes on with the trusted-device
  /// copy, an approval or the password. The copy is part of the enrolment, so the sheet's "Trust this phone" has
  /// nothing left to do for an account this opens.
  Future<KmAccount?> enrolKeys(KmSignedIn signed) =>
      signIn.enrolKeys(signed.session, trust, kmTrustTag(vaultId, signed.session.userId), newAccount: signed.newAccount);

  /// This phone's own request for approval from another device. [accountId] is the account it signed in as, which
  /// the answer has to be for.
  KmApprovalFlow approval(List<String> words, {String? accountId}) =>
      KmApprovalFlow(signIn, words: words, clock: clock, accountId: accountId);

  /// Seals the sign-in and returns the target the settings keep. With [trustPhone], also keeps a copy of the
  /// root key on the server that only this phone's hardware opens; a phone with no hardware key, or a server
  /// that refuses, is left untrusted and the sign-in stands.
  Future<({KemlockTarget target, bool trusted})> finish(KmSession session, KmAccount account, {required bool trustPhone}) async {
    await kmKeepSignIn(values, KmSignedIn(session: session, account: account));
    await _keepSecretKey(session);
    var trusted = false;
    if (trustPhone) {
      try {
        await signIn.trustThisPhone(session, account, trust, kmTrustTag(vaultId, session.userId));
        trusted = true;
      } on KmTrustUnavailable {
        // No hardware to trust
      } on KmError {
        // Trust is an extra: the sign-in stands without it
      }
    }
    final target = KemlockTarget(
      accountId: session.userId,
      email: _email,
      servers: [KemlockServer(url: server.toString(), role: KemlockServer.home, pin: _pin)],
      deviceId: session.deviceId,
    );
    close();
    return (target: target, trusted: trusted);
  }

  /// Takes [deviceId], the one this phone was before it signed in again, off the account's devices with the new
  /// [session], so dead ones don't pile up. A server that refuses, or no longer knows it, is not an error.
  Future<void> forgetDevice(KmSession session, String deviceId) async {
    final signIn = _signIn;
    if (signIn == null || deviceId.isEmpty || deviceId == session.deviceId) return;
    try {
      await signIn.auth.signOutDevice(signIn.server, session.tokens.access, deviceId);
    } catch (_) {
      // It stays listed until the person removes it
    }
  }

  /// The address [session]'s account signs in with, or null when the server doesn't say. It is asked of the account
  /// rather than taken from what was typed: a browser may have signed someone else in.
  Future<String?> emailOf(KmSession session) async {
    final signIn = _signIn;
    if (signIn == null) return null;
    try {
      final answer = await signIn.api.call('GET', signIn.server, '/account/profile', token: session.tokens.access);
      final email = answer?['email'];
      return email is String && email.isNotEmpty ? email : null;
    } catch (_) {
      return null;
    }
  }

  /// Stores the Secret Key the person gave for the account that just signed in, by its server and id.
  Future<void> _keepSecretKey(KmSession session) async {
    final entry = _entry;
    final keys = secretKeys;
    if (entry == null || keys == null) return;
    final v1 = entry.v1;
    final v2 = entry.v2;
    if (v1 != null) await keys.saveSecretKey(server, session.userId, v1);
    if (v2 != null) await keys.saveSecretKeyV2(server, session.userId, v2);
  }

  /// Ends a sign-in that opened the account and can't be kept: wipes its keys and ends the session on the server.
  /// A server that can't be reached is not an error.
  Future<void> abandon(KmSession session, KmAccount? account) async {
    account?.wipeSecrets();
    final signIn = _signIn;
    if (signIn == null) return;
    try {
      await signIn.auth.signOutDevice(signIn.server, session.tokens.access, session.deviceId);
    } catch (_) {
      // The session is forgotten here either way
    }
  }

  /// Lets go of the attempt: wipes what it holds and closes its client.
  void close() {
    _entry?.wipeKey();
    _entry = null;
    _signIn?.close();
    _signIn = null;
    _client?.close();
    _client = null;
  }
}

/// The host in a config's `domain`, which may be given as a host or as an address.
String? _domainHost(String? domain) {
  if (domain == null || domain.isEmpty) return null;
  final parsed = Uri.tryParse(domain);
  if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) return parsed.host;
  return domain.split('/').first.split(':').first;
}
