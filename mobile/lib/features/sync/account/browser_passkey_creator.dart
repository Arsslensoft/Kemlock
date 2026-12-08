/// Makes a security key or account passkey on the server's own connector page (`km_webauthn_create.dart`), in the system's auth
/// session: an `ASWebAuthenticationSession` on iOS and a Custom Tab on Android, the same sheet single sign-on uses
/// (`platform/browser_auth.dart`, callback `kemlock://sso`). WebAuthn binds a new credential to the origin of the page that
/// makes it, so the app, which is no page of the server, can't make one itself.
///
/// The page answers the callback in the query, with this request's `state`, which the native side checks before it hands the
/// callback over, and which is checked again here. The app never sees the page.
///
/// The answer is sealed. Any app on Android can claim the `kemlock` scheme and so read the callback, and the answer holds the
/// attestation and the PRF output that opens the vault: so each request makes a one-time P-256 key pair ([KmConnectorKey]),
/// sends its public half in the address (`rk`), and only the sealed answer the page made for it comes back. The private half
/// never leaves this object, and is wiped when the request ends.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../crypto/account/encoding.dart';
import '../../../crypto/bytes.dart' show randomBytes;
import '../../../platform/browser_auth.dart';
import '../../settings/auto_lock.dart';
import '../kemlock/km_sso.dart';
import '../kemlock/km_webauthn_create.dart';

/// [KmPasskeyCreator] over the system's browser sheet.
class BrowserPasskeyCreator implements KmPasskeyCreator {
  BrowserPasskeyCreator(this.browser, {Uint8List Function(int length) random = randomBytes, this.holds, KmConnectorKey Function()? makeKey})
    : _random = random,
      _makeKey = makeKey ?? KmConnectorKey.new;

  final KmBrowserAuth browser;

  /// The auto-lock holds: the browser sheet hides the app, and the vault must not lock behind it while a key is being made.
  final AutoLockHolds? holds;
  final Uint8List Function(int length) _random;
  final KmConnectorKey Function() _makeKey;

  @override
  Future<KmNewCredential?> create(Map<String, Object?> options, Uri server, {required bool prf}) async {
    final state = b64urlEncode(_random(24));
    final key = _makeKey();
    try {
      final address = kmCreationAddress(server, options, state, prf: prf, key: key);
      final Uri? redirect;
      try {
        // The sheet hides the app: the vault must not lock behind it (and lose what the account sheet is doing)
        final held = holds;
        redirect = held == null
            ? await browser.authenticate(address, state: state)
            : await held.withHeld(() => browser.authenticate(address, state: state));
      } on KmBrowserFailure catch (e) {
        throw KmWebauthnError(KmWebauthnIssue.unavailable, e.message);
      }
      if (redirect == null) return null;
      return await kmReadCreationAnswer(redirect, state, key);
    } finally {
      key.wipeKey();
    }
  }

  /// Closes the sheet and ends the wait as a cancel.
  Future<void> cancel() => browser.cancel();
}

/// The creator the account sheets use. Tests put a fake browser in [browserAuthProvider].
final kemlockPasskeyCreatorProvider = Provider<BrowserPasskeyCreator>(
  (ref) => BrowserPasskeyCreator(ref.watch(browserAuthProvider), holds: ref.watch(autoLockHoldsProvider)),
);
