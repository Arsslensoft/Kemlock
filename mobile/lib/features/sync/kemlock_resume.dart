/// Signing in again to the Kemlock Server account a vault syncs with, after its session ended: the vault, the address,
/// the settings and what sync knows of the entries stay.
library;

import 'kemlock/km_models.dart' show KemlockTarget;
import 'sync.dart' show SyncProblem;

/// Whether sync stopped because this phone's session is over, which only a new sign-in mends.
bool needsSignIn(SyncProblem? problem) => switch (problem) {
  SyncProblem.sessionEnded || SyncProblem.sessionReused => true,
  _ => false,
};

/// [before] after [signedIn], a new sign-in to the same account: its settings and its list of servers, with the new
/// device and the home as it was just reached. Null when another account or server signed in, which starts over.
KemlockTarget? resumedTarget(KemlockTarget before, KemlockTarget signedIn) {
  if (before.accountId != signedIn.accountId || before.home.url != signedIn.home.url) return null;
  return before.copyWith(
    email: signedIn.email,
    deviceId: signedIn.deviceId,
    servers: [for (final server in before.servers) server.url == signedIn.home.url ? signedIn.home : server],
  );
}
