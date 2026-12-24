// A move from a Vaultwarden home to the fake Klavidor Server, end to end: the home is read and never written, whether it
// keeps its entries sealed or plain; what another app changed in it comes along; and the vault's logins, which the home
// never held, move as well.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/bitwarden.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/features/sync/kemlock/km_move.dart';
import 'package:kemlock/features/sync/kemlock/km_move_old_store.dart';
import 'package:kemlock/features/sync/kemlock/km_move_record.dart';
import 'package:kemlock/features/sync/kemlock/km_move_source.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_api.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_models.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_move_read.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock_core/features/sync/vaultwarden/vw_codec.dart';

import '../vaultwarden/fake_vaultwarden.dart';
import '../vaultwarden/vw_kit.dart';
import '../vaultwarden/vw_writer.dart';
import 'km_move_kit.dart';
import 'km_phone_kit.dart';
import 'km_sync_kit.dart';

/// One phone whose vault was kept in a Vaultwarden home, and that moves to Klavidor Server.
class _Phone {
  _Phone(this.vw, this.target, this.rig, {required this.lists});

  final FakeVaultwarden vw;
  final VaultwardenTarget target;
  final MoveRig rig;
  Lists lists;
  ScopeState vwState = const ScopeState(known: []);
  final values = KmMemoryValues();

  VwConnection get connection =>
      VwConnection(api: VwApi(vw.client), server: FakeVaultwarden.url, credentials: vw.credentials(), onCredentials: (_) async {});

  /// What the old sync left in the home for [entry].
  Future<Map<String, Object?>> put(Object entry) async => vw.put(
    await VwWriter(userKey: vw.userKey, userId: FakeVaultwarden.userId).create(
      entry,
      form: target.mode,
      home: target.home,
      folderId: vw.folders.keys.first,
      sealKey: target.seal == null ? null : unb64(target.seal!.key),
    ),
  );

  KmMoveRunner runner() => KmMoveRunner(
    store: KmMoveStore(values),
    source: VaultwardenMoveSource(
      target: target,
      run: (local, state, {required now, choice}) => VaultwardenMoveRead(
        connection: connection,
        reader: VwReader(vw.userKey),
        target: target,
      ).read(local, state, now: now, choice: choice),
    ),
    server: rig.moveServer,
    files: FakeFileStore(),
    oldStore: const VaultwardenOldStore(),
    lists: () => lists,
    oldState: () async => vwState,
    applyNewIds: (_) async {},
    copyKey: Uint8List(32),
    applySynced: (synced) async {
      lists = synced.doc;
      vwState = ScopeState(known: synced.known, lastSyncAt: moveNow, extra: synced.state);
    },
    clock: () => DateTime.fromMillisecondsSinceEpoch(moveNow),
  );
}

Future<_Phone> _phone(VaultwardenMode mode, {Lists lists = const Lists()}) async {
  final vw = FakeVaultwarden();
  return _Phone(vw, await makeHome(vw, mode), MoveRig(), lists: lists);
}

/// What a Bitwarden app does to an item's name.
Future<void> _rename(FakeVaultwarden vw, String id, String name) async =>
    vw.put({...vw.ciphers[id]!, 'name': await bwEncryptString(name, vw.userKey)}, id: id);

void main() {
  for (final mode in VaultwardenMode.values) {
    test('a ${mode.name} home is read, its entries move, and nothing in it is written, trashed or deleted', () async {
      final phone = await _phone(mode, lists: Lists(accounts: [for (var i = 1; i <= 3; i++) account(uuidN(i))]));
      for (final entry in phone.lists.accounts) {
        await phone.put(entry);
      }
      final before = jsonEncode(phone.vw.ciphers);
      final requests = phone.vw.requests.length;

      final outcome = await phone.runner().run();

      expect(outcome.record.isDone, isTrue);
      expect(outcome.oldStore!.outcome, KmOldStore.homeLeft);
      expect(outcome.record.result!['oldStore'], 'homeLeft');
      expect(phone.rig.server.items, hasLength(3));
      expect(jsonEncode(phone.vw.ciphers), before, reason: 'the home is as it was');
      expect(phone.vw.requests.skip(requests).map((request) => request.method).toSet(), {'GET'}, reason: 'the move only reads the home');
    });
  }

  test('an entry the home holds and this phone lacks comes along, and a login the home never held moves too', () async {
    final phone = await _phone(
      VaultwardenMode.sealed,
      lists: Lists(
        logins: [Login(id: uuidN(5), name: 'Site', username: 'me', password: 'pw', addedAt: 1)],
      ),
    );
    await phone.put(account(uuidN(1), issuer: 'GitHub'));

    final outcome = await phone.runner().run();

    expect(phone.lists.accounts.map((a) => a.id), [uuidN(1)]);
    expect(outcome.record.sent.keys, unorderedEquals([uuidN(1), uuidN(5)]));
    expect(phone.rig.server.items, hasLength(2), reason: 'the account and the login are kem1 items');
    expect(phone.vw.ciphers, hasLength(2), reason: 'the home note and the account: the login made no item there');
  });

  test('what another app changed in a plain item is taken in, and moves with it', () async {
    final phone = await _phone(
      VaultwardenMode.plain,
      lists: Lists(accounts: [account(uuidN(1), issuer: 'GitHub')]),
    );
    final item = await phone.put(phone.lists.accounts.single);
    await _rename(phone.vw, item['id']! as String, 'GitHub (work)');

    await phone.runner().run();

    expect(phone.lists.accounts.single.issuer, 'GitHub (work)');
    final stored = (await phone.rig.read()).items[phone.rig.itemUuidOf(uuidN(1))]!;
    expect(stored.entry!['issuer'], 'GitHub (work)');
    expect(phone.vw.ciphers.values.where((cipher) => cipher['deletedDate'] != null), isEmpty, reason: 'nothing is trashed');
  });
}
