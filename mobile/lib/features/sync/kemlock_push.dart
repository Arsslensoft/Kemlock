/// How this phone's push token reaches Klavidor Server (add-kemlock-server-sync, design 13; plan add-unifiedpush). The token
/// is not part of the device body of a sign-in, which the server refuses with an unknown field; it goes to
/// `POST /kem/v1/devices/push-token` once signed in, at each sync run while the push switch is on, and is taken back
/// with `DELETE` when the person turns the switch off or the distributor ends the registration.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../platform/network.dart';
import '../../platform/push.dart';
import '../../platform/reminders.dart';
import '../../vault/vault_registry.dart' show VaultRegistry;
import 'kemlock/km_auth_api.dart' show KmPushToken;
import 'kemlock/km_models.dart';
import 'sync_store.dart';

/// The phone's push token as the server takes it, with the kind the phone's push service gives: `apns` on iOS, and the
/// UnifiedPush endpoint's URL as `unifiedpush` on Android. Null when there is none (no push in this build, notifications
/// refused, no distributor chosen, offline mode, a channel that fails). A phone that gives a token is asked, once, to
/// show the notification a sign-in request raises (Android 13 and iOS show nothing without it); the answer changes
/// nothing here. Nothing waits on the answer, and the caller never waits on this: a channel that never answers only
/// leaves the token unregistered. Tests override it.
final kemlockPushTokenProvider = Provider<Future<KmPushToken?> Function()>((ref) {
  var asked = false;
  return () async {
    try {
      // Asking the push service for a token is a request: offline mode makes none (add-offline-mode)
      if (ref.read(networkGateProvider).offline) {
        return null;
      }
      final token = await ref.read(pushTokensProvider).pushToken();
      if (token == null) {
        return null;
      }
      if (!asked) {
        asked = true;
        try {
          unawaited(ref.read(approvalNoticeProvider).requestPermission().then<void>((_) {}, onError: (Object _) {}));
        } on Object {
          // No notification service: the request shows at the next open
        }
      }
      return (kind: token.kind, token: token.token, keys: token.keys);
    } on Object {
      return null;
    }
  };
});

/// [token], given only while push is [on]: a run that ends after push or sync was turned off still has the settings it began
/// with, and a token can be slow to come, so [on] is asked before and after. The phone isn't registered again then.
Future<KmPushToken?> pushTokenWhile(bool Function() on, Future<KmPushToken?> Function() token) async {
  if (!on()) return null;
  final given = await token();
  return on() ? given : null;
}

/// Takes the phone's push token back from the server, when the push switch is turned off or the distributor ended the
/// registration. Throws what the request throws; the caller lets it go. Does nothing while no host runs (no open vault). Tests
/// override it.
final kemlockPushOffProvider = Provider<Future<void> Function(KemlockTarget target)>(
  (ref) => (target) async {
    final host = ref.read(kemlockHostProvider);
    if (host != null) {
      await host.unregisterPush(target);
    }
  },
);

/// Gives this phone's push address back when its only vault signs out or turns push off. A server that couldn't be told would otherwise go on
/// waking the phone, and raise a notice for an account it has left. With several vaults the address stays: another one may be
/// using it, which can't be read while that one is locked.
///
/// Takes what it uses as it was read before the sign-out: the sheet that signs out may be gone by the time this runs.
Future<void> stopPushOfLastAccount(VaultRegistry vaults, PushTokens push) async {
  try {
    if (vaults.allVaultIds().length > 1) return;
    await push.stop();
  } on Object {
    // Best effort: the server drops an address that no longer answers
  }
}
