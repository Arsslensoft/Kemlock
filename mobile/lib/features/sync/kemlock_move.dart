/// Move from Vaultwarden, and the move off WebDAV sync, as the open vault runs them: the sealed record's state for the
/// screens and the scheduler, and the move itself over the Kemlock host's session. The Vaultwarden home is only read.
///
/// [kemlockMoveProvider] holds the record as the vault has it. The scheduler asks it whether the vault's own
/// entries wait ([KmMoveState.pausesSync]): they do while the record isn't loaded and while a move is
/// unfinished. Confirming the move saves the record first and the Kemlock target second, so no sync of the
/// vault's own entries can run in between. The run is held here, not by a sheet, so leaving the screen
/// doesn't stop it; a move that stopped resumes at the next opening of the vault ([KemlockMove.resume]) or
/// at Try again.
///
/// [kemlockMoveRunProvider] is the one place that reaches the network and the vault; tests of the screens
/// override it with a fake run.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/public_suffixes.dart';
import '../../models/json.dart';
import '../../platform/network.dart';
import '../../vault/attachment_store.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_store.dart' show VaultSession;
import '../duplicates/duplicate_sites.dart';
import 'attachment_sync.dart';
import 'kemlock/km_api.dart';
import 'kemlock/km_cache.dart' show KmCacheStore;
import 'kemlock/km_dedup.dart';
import 'kemlock/km_models.dart';
import 'kemlock/km_move.dart';
import 'kemlock/km_move_end.dart';
import 'kemlock/km_move_old_store.dart';
import 'kemlock/km_move_record.dart';
import 'kemlock/km_move_server.dart';
import 'kemlock/km_move_source.dart';
import 'kemlock/km_session.dart' show keyKemlockCache;
import 'kemlock_host_factory.dart';
import 'kemlock_matching.dart' show kemlockVaultOwner;
import 'removal_guard.dart';
import 'sync.dart';
import 'sync_merge.dart';
import 'sync_store.dart';
import 'vaultwarden/vw_access.dart';
import 'vaultwarden/vw_downloads.dart';

/// The move as the screens and the scheduler see it.
class KmMoveState {
  const KmMoveState({this.loaded = false, this.record, this.running = false, this.step, this.done = 0, this.total = 0, this.error});

  /// Whether the record was read from the vault.
  final bool loaded;

  /// The vault's record, or null when no move was ever started.
  final KmMoveRecord? record;

  /// Whether the move runs now, and the step it is on with how many of its items are done out of how many.
  final bool running;
  final KmMoveStep? step;
  final int done;
  final int total;

  /// Why the last run stopped: what the old engine, the Kemlock API or the move itself threw.
  final Object? error;

  /// Whether a move has begun and isn't finished.
  bool get unfinished => kmMoveUnfinished(record);

  /// Whether the vault's own entries wait: before the record is read, and during a move.
  bool get pausesSync => !loaded || unfinished;

  KmMoveState copyWith({
    bool? loaded,
    Object? record = keep,
    bool? running,
    Object? step = keep,
    int? done,
    int? total,
    Object? error = keep,
  }) => KmMoveState(
    loaded: loaded ?? this.loaded,
    record: pick(record, this.record),
    running: running ?? this.running,
    step: pick(step, this.step),
    done: done ?? this.done,
    total: total ?? this.total,
    error: pick(error, this.error),
  );
}

/// The vault's own entries changed while the old store was read, more often than the move tries again.
class KmMoveEdited implements Exception {
  const KmMoveEdited();

  @override
  String toString() => 'The vault changed while the old store was read.';
}

/// Runs [step] again while the vault's own entries change under it, three times in all.
Future<T> kmAgainWhenEdited<T>(Future<T> Function() step) async {
  for (var attempt = 1; ; attempt++) {
    try {
      return await step();
    } on KmMoveEdited {
      if (attempt >= 3) rethrow;
    }
  }
}

/// The vault as a move reads and writes it: the one it started in, and no other. The move goes on while the person
/// does other things, so the vault may lock meanwhile, or another one open, and entries may be added or edited.
class KmMoveVault {
  KmMoveVault({required this.session, required this.controller, required this.read});

  final VaultSession session;
  final VaultController controller;
  final VaultState Function() read;

  Lists? _handed;

  /// Throws once the vault the move started in isn't the open one.
  void check() {
    if (!controller.stillOpen(session)) throw StateError('The vault the move started in is no longer open.');
  }

  /// The vault's own entries now.
  Lists lists() {
    check();
    return _handed = scopeLists(read().lists, null);
  }

  /// Puts what the old store's run merged in place of the vault's own entries. Throws [KmMoveEdited], and changes
  /// nothing, when they are no longer the ones the run was given: what was added or edited meanwhile isn't in [doc].
  Future<void> apply(SyncDoc doc) async {
    check();
    final current = read().lists;
    final handed = _handed;
    if (handed != null && !sameLists(scopeLists(current, null), handed)) throw const KmMoveEdited();
    // A sync under way read the lists as they were before this, so it is dropped
    controller.markChanged();
    final applied = await controller.applySynced(applyScope(current, null, doc), current);
    check();
    if (!applied) throw const KmMoveEdited();
  }
}

/// Runs the move for [target] from where its record stands, calling [onProgress] as steps go. Throws what the
/// run throws. Tests of the screens override [kemlockMoveRunProvider] with one that doesn't reach a server.
typedef KmMoveRun = Future<KmMoveOutcome> Function(
  KemlockTarget target, {
  void Function(KmMoveStep step, int done, int total)? onProgress,
  RemovalChoice? choice,
});

/// Runs the real move. Tests override it.
final kemlockMoveRunProvider = Provider<KmMoveRun>(
  (ref) =>
      (target, {onProgress, choice}) => runKmMove(ref, target, onProgress: onProgress, choice: choice),
);

/// The open vault's move record and run.
final kemlockMoveProvider = NotifierProvider<KemlockMove, KmMoveState>(KemlockMove.new);

class KemlockMove extends Notifier<KmMoveState> {
  var _generation = 0;
  Future<void> _loading = Future.value();

  @override
  KmMoveState build() {
    final session = ref.watch(vaultControllerProvider.select((s) => s.session));
    final generation = ++_generation;
    if (session != null) {
      _loading = Future(() => _load(session, generation));
    }
    return const KmMoveState();
  }

  /// Completes once the record was read from the vault.
  Future<void> get ready => _loading;

  KmMoveStore _store(VaultSession session) => KmMoveStore(VaultKmValues(ref.read(vaultStoreProvider), session));

  Future<void> _load(VaultSession session, int generation) async {
    KmMoveRecord? record;
    try {
      record = await _store(session).load();
    } on Object {
      // A record that can't be read is no move: the vault's own sync runs as it did
    }
    if (!ref.mounted || generation != _generation) {
      return;
    }
    state = KmMoveState(loaded: true, record: record);
    ref.read(syncProvider.notifier).requestSync();
  }

  /// Begins the move to [target], once the person confirmed it: the record first, so nothing of the vault's own
  /// entries syncs, then the Kemlock target, then the run. Does nothing while a run is going.
  Future<void> start(KemlockTarget target) async {
    await _loading;
    final session = ref.read(vaultControllerProvider).session;
    final sync = ref.read(syncProvider.notifier);
    final settings = sync.snapshot.settings;
    if (session == null || settings == null || state.running) {
      return;
    }
    if (state.unfinished) {
      // The settings may have lost the target since the move began: without it there is nothing to resume towards
      if (settings.kemlock == null) await sync.saveSettings(settings.copyWith(kemlock: target), session);
      return resume();
    }
    final source = kmMoveSourceOf(settings);
    if (source == null) {
      return;
    }
    final record = KmMoveRecord(
      source: source.name,
      server: source.server,
      home: source.home,
      mode: source.mode,
      startedAt: ref.read(clockProvider)().millisecondsSinceEpoch,
    );
    await _store(session).save(record);
    if (!ref.mounted || !ref.read(vaultControllerProvider.notifier).stillOpen(session)) {
      return;
    }
    state = state.copyWith(loaded: true, record: record, error: null);
    await sync.saveSettings(settings.copyWith(kemlock: target), session);
    await _run(target);
  }

  /// Runs a move that stopped again, at the next opening of the vault and at Try again. [choice] is the
  /// answer to the removal guard's question when the old store's run asked one.
  Future<void> resume({RemovalChoice? choice}) async {
    await _loading;
    await _forgetFinishedHome();
    final target = ref.read(syncProvider).settings?.kemlock;
    if (!state.loaded || !state.unfinished || state.running || target == null || ref.read(offlineProvider)) {
      return;
    }
    await _run(target, choice: choice);
  }

  /// A finished move whose Vaultwarden home is still in the settings (the phone stopped before the end of the move saved
  /// them): the home is no longer used, so its settings, scope and session are dropped.
  Future<void> _forgetFinishedHome() async {
    final session = ref.read(vaultControllerProvider).session;
    final sync = ref.read(syncProvider.notifier);
    final settings = sync.snapshot.settings;
    final record = state.record;
    if (session == null || settings == null || record == null || !record.isDone) {
      return;
    }
    if (settings.kemlock == null || settings.vaultwarden == null) {
      return;
    }
    await sync.saveSettings(settings.copyWith(vaultwarden: null), session);
    await sync.forgetScope(vaultwardenScope, session);
    if (ref.mounted && ref.read(vaultControllerProvider.notifier).stillOpen(session)) {
      ref.read(vaultStoreProvider).removeEncryptedValue(keyVaultwardenSession);
    }
  }

  /// What a run of the move to [accountId] asks before it writes: throws once the move was dropped ("Turn off", the
  /// account's deletion), or the settings name another account, as after a new sign-in that follows one of those.
  void Function() stillWanted(String accountId) {
    final generation = _generation;
    final sync = ref.read(syncProvider.notifier);
    return () {
      if (generation != _generation || sync.snapshot.settings?.kemlock?.accountId != accountId) {
        throw StateError('The move was stopped.');
      }
    };
  }

  /// Drops the move, as "Turn off" and the account's deletion do: the record goes, so the vault's own entries no
  /// longer wait for it, and a run still going changes nothing more.
  void forget() {
    _generation++;
    ref.read(vaultStoreProvider).removeEncryptedValue(keyKemlockMove);
    state = const KmMoveState(loaded: true);
  }

  Future<void> _run(KemlockTarget target, {RemovalChoice? choice}) async {
    final session = ref.read(vaultControllerProvider).session;
    // A lock, another vault or "Turn off" ends this run's say in what is shown
    final generation = _generation;
    bool gone() => !ref.mounted || generation != _generation;
    state = state.copyWith(running: true, error: null, step: state.record?.step, done: 0, total: 0);
    try {
      final outcome = await ref.read(kemlockMoveRunProvider)(
        target,
        choice: choice ?? ref.read(syncProvider.notifier).removalChoice,
        onProgress: (step, done, total) {
          if (!gone()) {
            state = state.copyWith(step: step, done: done, total: total);
          }
        },
      );
      if (gone()) {
        return;
      }
      ref.read(syncProvider.notifier).clearRemovalChoice();
      state = state.copyWith(record: outcome.record, running: false, step: KmMoveStep.done);
      ref.read(syncProvider.notifier).requestSync();
    } on Object catch (e) {
      if (gone()) {
        return;
      }
      // The record says where the next run resumes
      KmMoveRecord? stored;
      try {
        stored = session == null ? null : await _store(session).load();
      } on Object {
        stored = null;
      }
      if (!gone()) {
        state = state.copyWith(running: false, error: e, record: stored ?? state.record);
      }
    }
  }
}

/// The old store of a move that isn't there any more, for a move resumed after its settings were
/// dropped: its first step is past, so it is never run.
class _GoneSource implements KmMoveSource {
  const _GoneSource(this.record);

  final KmMoveRecord record;

  @override
  String get name => record.source;

  @override
  String get server => record.server;

  @override
  String? get home => record.home;

  @override
  String? get mode => record.mode;

  @override
  Future<KmMoveSynced> sync(Lists local, ScopeState state, {required int now, RemovalChoice? choice}) =>
      throw StateError('the old store is no longer set up');
}

/// The vault's sealed values as a move writes them, which [check] stops once the move was dropped.
class _MoveValues extends VaultKmValues {
  _MoveValues(super.vault, super.session, this.check);

  final void Function() check;

  @override
  Future<void> save(String key, Object? value) {
    check();
    return super.save(key, value);
  }
}

/// Runs the move of the open vault to [target] with the real stores: the old store's read, the copy, the
/// files, the check and the old store, over the Kemlock host's session. See [KmMoveRunner].
Future<KmMoveOutcome> runKmMove(
  Ref ref,
  KemlockTarget target, {
  void Function(KmMoveStep step, int done, int total)? onProgress,
  RemovalChoice? choice,
}) async {
  final host = ref.read(kemlockHostProvider);
  if (host == null) {
    throw const KmError(KmProblem.network);
  }
  final vault = ref.read(vaultStoreProvider);
  final open = ref.read(vaultControllerProvider);
  final session = open.session!;
  final vaultId = open.vault.id;
  final attachments = ref.read(attachmentStoreProvider);
  final sync = ref.read(syncProvider.notifier);
  final clock = ref.read(clockProvider);
  final moving = KmMoveVault(
    session: session,
    controller: ref.read(vaultControllerProvider.notifier),
    read: () => ref.read(vaultControllerProvider),
  );
  // Nothing of the move is written once it was dropped, whatever was signed in to since
  final stillWanted = ref.read(kemlockMoveProvider.notifier).stillWanted(target.accountId);
  final values = _MoveValues(vault, session, stillWanted);
  final store = KmMoveStore(values);
  final settings = sync.snapshot.settings!;
  final record = await store.load();
  if (record == null) {
    throw StateError('the move has no record');
  }
  final scope = record.source == vaultwardenSource ? vaultwardenScope : personalScope;
  final vaultwarden = settings.vaultwarden;
  VaultwardenAccess? access;
  final KmMoveSource source;
  final KmMoveOldStore oldStore;
  if (record.source == vaultwardenSource && vaultwarden != null) {
    final used = access = VaultwardenAccess(
      vault: vault,
      session: session,
      clientFor: ref.read(pinnedClientFactoryProvider),
      info: ref.read(vwClientInfoProvider),
      files: VwDownloads(store: attachments, vaultId: vaultId),
      clock: clock,
    );
    source = VaultwardenMoveSource(
      target: vaultwarden,
      run: (local, state, {required now, choice}) => used.read(vaultwarden, local, state, now: now, choice: choice),
    );
    oldStore = const VaultwardenOldStore();
  } else if (record.source == webdavSource && settings.personal != null) {
    final webDav = ref.read(webDavProvider);
    source = WebDavMoveSource(
      webDav: webDav,
      target: settings.personal!,
      files: AttachmentSync(webDav: webDav, store: attachments, vaultId: vaultId),
    );
    oldStore = const WebDavOldStore();
  } else {
    source = _GoneSource(record);
    oldStore = record.source == webdavSource ? const WebDavOldStore() : const VaultwardenOldStore();
  }
  try {
    return await host.withAccount(target, (connection, account) async {
      final accountSession = account.openSession();
      KmMatching? matching;
      // Makes the id of a copy of a refused item that is kept apart
      final copyKey = kmCopyKey(account.rootKey);
      try {
        final crypto = account.itemCrypto(accountSession);
        if (target.matching) {
          // The move's batches carry the logins' `cred` tags when the person turned server matching on, as a sync's do
          final sites = siteResolver(suffixes: await ref.read(publicSuffixListProvider.future));
          matching = await KmMatching.open(connection, connection.server, KmDedup(keys: crypto, sites: sites), kemlockVaultOwner(target));
        }
        final runner = KmMoveRunner(
          store: store,
          source: source,
          server: KmMoveServer(connection: connection, server: connection.server, crypto: crypto, tags: matching?.tags),
          files: VaultKmFiles(attachments, vaultId),
          oldStore: oldStore,
          copyKey: copyKey,
          lists: moving.lists,
          // For the new id of one the server refuses: a space's entry may hold the one it would get
          wholeVault: () => ref.read(vaultControllerProvider).lists,
          oldState: () async => (await sync.loadScopeStates(session))[scope] ?? const ScopeState(known: []),
          applySynced: (synced) async {
            stillWanted();
            await moving.apply(synced.doc);
            final ran = ScopeState(known: synced.known, lastSyncAt: clock().millisecondsSinceEpoch, extra: synced.state);
            await sync.changeScopeStates((states) => states..[scope] = ran, session);
          },
          applyNewIds: (newIds) async {
            moving.check();
            stillWanted();
            // Not saved: the step stops and runs again, with the same ids
            if (!await ref.read(vaultControllerProvider.notifier).renameIds(newIds)) throw const KmMoveEdited();
          },
          onOldStore: (result) async {
            moving.check();
            stillWanted();
            final confirmed = (await store.load())?.sent.keys ?? const <String>[];
            late SyncSettings left;
            await sync.changeScopeStates((states) {
              final end = kmEndOfMove(
                settings: sync.snapshot.settings ?? settings,
                states: states,
                result: result,
                confirmed: confirmed,
                now: clock().millisecondsSinceEpoch,
              );
              left = end.settings;
              return end.states;
            }, session);
            await sync.saveSettings(left, session);
            // The Vaultwarden session is of no use once the home is left: the move was its only reader
            if (result.outcome == KmOldStore.homeLeft) access?.forgetCredentials();
          },
          onProgress: onProgress,
          clock: clock,
        );
        // An edit made while the old store was read isn't in what was merged: the step runs again with it
        final outcome = await kmAgainWhenEdited(() => runner.run(choice: choice));
        // The first Kemlock sync starts from what the check read back, instead of reading everything again
        if (outcome.cache case final cache?) {
          await KmCacheStore(keyKemlockCache, load: values.load, save: values.save).write(cache);
        }
        return outcome;
      } finally {
        copyKey.fillRange(0, copyKey.length, 0);
        matching?.dispose();
        accountSession.dispose();
      }
    });
  } finally {
    access?.dispose();
  }
}
