import 'dart:async';
import 'dart:convert' show base64Encode;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../../platform/device_keys.dart';
import '../../vault/attachment_store.dart';
import '../../vault/lock_safe_vault_store.dart';
import '../../vault/vault_store.dart';
import '../duplicates/duplicate_normalise.dart' show SiteResolver;
import '../spaces/space_head_store.dart';
import 'kemlock/km_api.dart';
import 'kemlock/km_auth_api.dart' show KmPushToken;
import 'kemlock/km_dedup_api.dart' show KmHints;
import 'kemlock/km_failover.dart' show KmAway;
import 'kemlock/km_files.dart';
import 'kemlock/km_host.dart';
import 'kemlock/km_models.dart' show KemlockTarget;
import 'kemlock/km_reads.dart';
import 'kemlock/km_session.dart';
import 'kemlock/km_sync.dart' show KmAnchors;
import 'kemlock_nonces.dart';
import 'one_renewal_client.dart';

/// The open vault's sealed values, as [KmHost] reads and writes them: the session, the account and the cache.
class VaultKmValues implements KmFlushedValues {
  VaultKmValues(this.vault, this.session, {this.sameVault, this.earlier});

  /// Completes once no earlier host of this vault is renewing the session ([makeKmHost]).
  final Future<void> Function()? earlier;

  final VaultStore vault;
  final VaultSession session;

  /// Whether the vault [session] opened is still the one the store reads and writes; null for values no lock waits for.
  final bool Function()? sameVault;

  VaultSession? _kept;

  /// A lock is about to wipe [session] while [renewals] may still be out. Until they end, the renewed Klavidor Server
  /// session is read and sealed with a copy of the key: the server has taken the old token by then, and one that isn't
  /// saved signs this phone out. Nothing else is read or written with the copy.
  void keepForRenewal(Future<void> renewals) {
    if (sameVault == null || sessionWiped(session)) return;
    final copy = VaultSession(
      publicKey: session.publicKey,
      secretKey: Uint8List.fromList(session.secretKey),
      authenticated: session.authenticated,
    );
    _kept = copy;
    unawaited(
      renewals.whenComplete(() {
        if (identical(_kept, copy)) _kept = null;
        copy.wipe();
      }),
    );
  }

  VaultSession _for(String key) {
    final kept = _kept;
    return kept != null && key == keyKemlockSession && sessionWiped(session) && sameVault!() ? kept : session;
  }

  @override
  Future<Object?> load(String key) async {
    // What an earlier host is renewing is read once it is saved, rather than renewed a second time
    if (key == keyKemlockSession) await earlier?.call();
    return vault.loadEncryptedValue(key, _for(key));
  }

  @override
  Future<void> flush() => vault.flush();

  @override
  Future<void> save(String key, Object? value) => vault.saveEncryptedValue(key, value, _for(key));

  /// Removes nothing once [session] was wiped: the lock that did it may have been followed by another vault, and it
  /// is the open one that the storage removes from.
  @override
  void remove(String key) {
    if (!sessionWiped(session)) vault.removeEncryptedValue(key);
  }
}

/// The proofs a session's device key signs, found again by its reference (a hardware key's tag, or the software key
/// sealed with the session). Null when the phone lost the key.
Future<KmProofs?> kmProofsFor(DeviceKeys keys, KmSession session) async {
  final choice = await openDeviceKey(keys, session.deviceKey);
  return choice == null ? null : kmServerNonces.proofs(choice.key);
}

/// The hosts of each vault that are in use or still renewing, oldest first, by the vault's public key, which a lock and
/// unlock keep. A vault signs in to one account on one server, so this is that account's renewal. A host holds its
/// account's tokens in memory: [kmRetire] lets it go.
final _hosts = <String, List<KmHost>>{};

/// Completes once none of [earlier] is renewing a session; never throws.
Future<void> kmSettled(List<KmHost> earlier) => Future.wait([for (final host in earlier) host.settle()]);

/// Lets go of [host], which nothing uses any more, once a renewal it has under way is saved. Until then a host made for
/// the same vault waits for it.
void kmRetire(KmHost host) {
  unawaited(
    host.settle().whenComplete(() {
      for (final made in _hosts.values) {
        made.remove(host);
      }
    }),
  );
}

/// The hosts of the vault [session] opened that are still held, for tests.
@visibleForTesting
List<KmHost> kmHostsOf(VaultSession session) => [...?_hosts[base64Encode(session.publicKey)]];

/// Makes the Klavidor Server sync of the open vault: the host the scheduler runs and "Turn off" signs out through. A host
/// that replaces another (a lock and unlock, offline mode) reads the session only once the other's renewal is saved.
KmHost makeKmHost({
  required VaultStore vault,
  required VaultSession session,
  required http.Client Function(String? pin) clientFor,
  required DeviceKeys deviceKeys,
  KmFileStore? files,
  KmAnchors? anchors,
  DateTime Function() clock = DateTime.now,
  void Function(KmAway? away)? onAway,
  Future<KmPushToken?> Function()? pushToken,
  void Function(KemlockTarget next)? onList,
  Future<SiteResolver> Function()? dedupSites,
  void Function(KmHints hints)? onHints,
  void Function(bool enabled)? onMatching,
  bool Function()? sameVault,
  Future<void> Function()? flush,
  KmReads? reads,
}) {
  final made = _hosts.putIfAbsent(base64Encode(session.publicKey), () => []);
  late final KmHost host;
  // Only those made before this one are waited for, so that two never wait for each other. They are looked up each
  // time rather than kept, so that a retired one is held by nothing here
  Future<void> earlier() async {
    final at = made.indexOf(host);
    if (at > 0) await kmSettled(made.sublist(0, at));
  }

  host = KmHost(
    values: VaultKmValues(vault, session, sameVault: sameVault, earlier: earlier),
    flush: flush,
    clientFor: (pin) => OneRenewalClient(clientFor(pin)),
    proofsFor: (stored) => kmProofsFor(deviceKeys, stored),
    fileStore: files,
    anchors: anchors,
    clock: clock,
    onAway: onAway,
    pushToken: pushToken,
    onList: onList,
    dedupSites: dedupSites,
    onHints: onHints,
    onMatching: onMatching,
    reads: reads,
  );
  made.add(host);
  return host;
}

/// [KmFileStore] over the app's attachment store, for one vault.
class VaultKmFiles implements KmFileStore {
  VaultKmFiles(this.store, this.vaultId);

  final AttachmentStore store;
  final String vaultId;

  @override
  Future<bool> exists(String id) => store.exists(vaultId, id);

  @override
  Future<Uint8List?> readSealed(String id) => store.readSealed(vaultId, id);

  @override
  Future<void> writeSealed(String id, Uint8List sealed) => store.writeSealed(vaultId, id, sealed);
}

/// The anchors of the account's server spaces in [store], as a Klavidor Server run carries them: none when the vault
/// holds none, so a run with nothing to carry writes nothing.
KmAnchors kmAnchorsOf(SpaceAnchorStorage store, VaultSession session) => KmAnchors(
  load: () async {
    final anchors = await store.load(session);
    return anchors.isEmpty ? null : anchors.toJson();
  },
  save: (anchors) => store.save(SpaceAnchors.fromJson(anchors), session),
);
