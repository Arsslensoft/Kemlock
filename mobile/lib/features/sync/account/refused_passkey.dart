/// A passkey made on the server's page that the server then didn't take. It opens nothing: the person is told, and it is
/// taken out of the vault where Kemlock holds it and signalled as unknown to the phone's other password managers.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../platform/platform_passkeys.dart';
import '../../../vault/vault_controller.dart';
import '../kemlock/km_account_changes.dart' show KmAccountError;
import '../kemlock/km_api.dart';
import '../kemlock/km_webauthn_create.dart';

/// A passkey the page made, by where it is for and its credential id.
typedef MadePasskey = ({String rpId, String credentialId});

/// The server didn't add the passkey just made; [cause] says why.
class KmPasskeyNotAdded implements Exception {
  const KmPasskeyNotAdded(this.cause);

  final Object cause;

  @override
  String toString() => 'KmPasskeyNotAdded($cause)';
}

/// [KmPasskeyCreator] that keeps what [inner] last made, so a refusal can be followed by taking it back.
class RecordingPasskeyCreator implements KmPasskeyCreator {
  RecordingPasskeyCreator(this.inner);

  final KmPasskeyCreator inner;
  MadePasskey? made;

  @override
  Future<KmNewCredential?> create(Map<String, Object?> options, Uri server, {required bool prf}) async {
    made = null;
    final answer = await inner.create(options, server, prf: prf);
    final id = answer?.credential['rawId'];
    final wrapped = options['publicKey'];
    final rp = (wrapped is Map<String, Object?> ? wrapped : options)['rp'];
    final rpId = rp is Map<String, Object?> ? rp['id'] : null;
    if (id is String) made = (rpId: rpId is String ? rpId : server.host, credentialId: id);
    return answer;
  }
}

/// What to show after [error] stopped adding a passkey with [creator], having taken back one that is certainly of no use.
///
/// Only a refusal the server answered, or a step that failed before anything was sent, proves it wasn't stored. After a
/// lost connection or a server fault it may have been, so nothing is removed and [error] stands as it is. A 408 and a 409
/// prove nothing either way.
Future<Object> afterRefusedPasskey(WidgetRef ref, RecordingPasskeyCreator creator, Object error) async {
  // The page stopped with an error of its own, and may or may not have made one first
  if (error case KmWebauthnError(issue: KmWebauthnIssue.invalid || KmWebauthnIssue.failed)) return KmPasskeyNotAdded(error);
  final made = creator.made;
  final refused = switch (error) {
    KmAccountError() => true,
    KmError(:final status) => status >= 400 && status < 500 && status != 408 && status != 409,
    _ => false,
  };
  if (made == null || !refused) return error;
  final signal = ref.read(passkeySignalProvider);
  await ref.read(vaultControllerProvider.notifier).refusePasskey(made.rpId, made.credentialId);
  await signal(made.rpId, made.credentialId);
  return KmPasskeyNotAdded(error);
}
