import 'dart:typed_data';

import '../core/storage/key_value_store.dart';
import '../crypto/bytes.dart';
import '../platform/unlock_keys_interface.dart';
import 'vault_registry.dart';
import 'vault_store.dart';

/// Thrown when a change asks to seal or wrap with the key of a vault that
/// locked: a lock overwrites the key with zeros, and what would be written
/// with it could never be opened again.
class SessionWipedError extends StateError {
  SessionWipedError() : super('The vault locked: nothing is written with its wiped key.');
}

/// Whether a lock overwrote [session]'s private key.
bool sessionWiped(VaultSession session) => session.secretKey.every((byte) => byte == 0);

/// The app's [VaultStore], with the two rules a lock asks for. The lock
/// overwrites the session's key in place, while a change that was started
/// before it still holds that very array and finishes after it.
///
/// - What wraps the private key (a new password, another unlock mode,
///   biometric unlock, a Recovery Kit) works on a copy of the key, taken
///   before the first wait and overwritten once the change is made, so a lock
///   meanwhile can't turn it into a wrap of zeros.
/// - Nothing is sealed with a key that was already overwritten: the save
///   fails instead.
class LockSafeVaultStore extends VaultStore {
  LockSafeVaultStore(
    KeyValueStore store,
    VaultRegistry vaults, {
    DeriveKey deriveKey = deriveVaultKey,
    UnlockKeys unlockKeys = const NoUnlockKeys(),
    DateTime Function() clock = DateTime.now,
  }) : super(store, vaults, deriveKey: deriveKey, unlockKeys: unlockKeys, clock: clock);

  /// The public keys of the key pairs replaced while the app ran. A save
  /// given such a session, wiped since, is sealed to the new pair with a key
  /// the store kept, so it is let through.
  final _replaced = <String>{};

  /// A copy of [session] no lock reaches, which the caller overwrites.
  VaultSession _copyOf(VaultSession session) {
    if (sessionWiped(session)) throw SessionWipedError();
    return VaultSession(
      publicKey: session.publicKey,
      secretKey: Uint8List.fromList(session.secretKey),
      authenticated: session.authenticated,
    );
  }

  Future<T> _withCopy<T>(VaultSession session, Future<T> Function(VaultSession copy) change) async {
    final copy = _copyOf(session);
    try {
      return await change(copy);
    } finally {
      copy.wipe();
    }
  }

  /// Runs a change that gives back the session it was given. [session] is
  /// handed back where it can be, so what holds it goes on; the copy takes its
  /// place only when the change moved the vault to authenticated values,
  /// which [session] does not know.
  Future<VaultSession> _rewrap(VaultSession session, Future<VaultSession> Function(VaultSession copy) change) async {
    final copy = _copyOf(session);
    var handedOn = false;
    try {
      final changed = await change(copy);
      if (!identical(changed, copy)) return changed;
      if (sessionWiped(session) || session.authenticated == copy.authenticated) return session;
      handedOn = true;
      return copy;
    } finally {
      if (!handedOn) copy.wipe();
    }
  }

  @override
  Future<VaultSession> changePassword(VaultSession session, String newPassword, {OwnerProof? proof}) =>
      _rewrap(session, (copy) => super.changePassword(copy, newPassword, proof: proof));

  @override
  Future<VaultSession> resetToPassword(VaultSession session, String newPassword) =>
      _rewrap(session, (copy) => super.resetToPassword(copy, newPassword));

  @override
  Future<OwnerProof> setUnlockMode(VaultSession session, OwnerProof proof, UnlockMode mode, {String? newPassword}) =>
      _withCopy(session, (copy) => super.setUnlockMode(copy, proof, mode, newPassword: newPassword));

  @override
  Future<void> enableBiometricUnlock(VaultSession session, String reason) =>
      _withCopy(session, (copy) => super.enableBiometricUnlock(copy, reason));

  @override
  Future<void> setRecoveryKey(VaultSession session, RecoveryKey kit) =>
      _withCopy(session, (copy) => super.setRecoveryKey(copy, kit));

  @override
  Future<void> saveEncryptedValue(String base, Object? value, VaultSession session) async {
    if (sessionWiped(session) && !_replaced.contains(b64(session.publicKey))) throw SessionWipedError();
    await super.saveEncryptedValue(base, value, session);
  }

  @override
  Future<VaultSession> replaceKeyPair(
    VaultSession session,
    String password, {
    RecoveryKey? kit,
    bool dropKit = false,
    OwnerProof? proof,
  }) async {
    final old = b64(session.publicKey);
    try {
      final next = await super.replaceKeyPair(session, password, kit: kit, dropKit: dropKit, proof: proof);
      _replaced.add(old);
      return next;
    } on KeyReplacementIncomplete {
      _replaced.add(old);
      rethrow;
    }
  }

  @override
  void clearSuccessors() {
    _replaced.clear();
    super.clearSuccessors();
  }
}
