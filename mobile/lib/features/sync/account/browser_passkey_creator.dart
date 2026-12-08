/// Makes a security key or account passkey on the server's own connector page (`km_webauthn_create.dart`), in the system's auth
/// session: an `ASWebAuthenticationSession` on iOS and a Custom Tab on Android, the same sheet single sign-on uses
/// (`platform/browser_auth.dart`, callback `kemlock://sso`). WebAuthn binds a new credential to the origin of the page that
/// makes it, so the app, which is no page of the server, can't make one itself.
///
/// The page answers the callback in the query, with this request's `state`, which the native side checks before it hands the
/// callback over, and which is checked again here. The app never sees the page.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../crypto/account/encoding.dart';
import '../../../crypto/bytes.dart' show randomBytes;
import '../../../platform/browser_auth.dart';
import '../kemlock/km_sso.dart';
import '../kemlock/km_webauthn_create.dart';

/// [KmPasskeyCreator] over the system's browser sheet.
class BrowserPasskeyCreator implements KmPasskeyCreator {
  BrowserPasskeyCreator(this.browser, {Uint8List Function(int length) random = randomBytes}) : _random = random;

  final KmBrowserAuth browser;
  final Uint8List Function(int length) _random;

  @override
  Future<KmNewCredential?> create(Map<String, Object?> options, Uri server, {required bool prf}) async {
    final state = b64urlEncode(_random(24));
    final address = kmCreationAddress(server, options, state, prf: prf);
    final Uri? redirect;
    try {
      redirect = await browser.authenticate(address, state: state);
    } on KmBrowserFailure catch (e) {
      throw KmWebauthnError(KmWebauthnIssue.unavailable, e.message);
    }
    if (redirect == null) return null;
    return kmReadCreationAnswer(redirect, state);
  }

  /// Closes the sheet and ends the wait as a cancel.
  Future<void> cancel() => browser.cancel();
}

/// The creator the account sheets use. Tests put a fake browser in [browserAuthProvider].
final kemlockPasskeyCreatorProvider = Provider<BrowserPasskeyCreator>((ref) => BrowserPasskeyCreator(ref.watch(browserAuthProvider)));
