// An item taken home from a space the server stopped listing, when the space is listed again: the other members still have
// it and this phone keeps the copy it took home. Against the fake server with real keys, through the real space source.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/encoding.dart' show uuidBytes;
import 'package:kemlock/crypto/account/manifest_compare.dart' show DeletedItems;
import 'package:kemlock/features/spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import 'package:kemlock/features/sync/kemlock/km_account.dart';
import 'package:kemlock/features/sync/kemlock/km_cache.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/features/sync/sync_store.dart' show syncProvider;
import 'package:kemlock/models/otp_account.dart';

import 'space_bridge_kit.dart';
import 'space_scheduler_kit.dart';

void main() {
  late KmAccount sam;

  setUpAll(() async => sam = await realAccount(1));

  const timeout = Timeout(Duration(minutes: 3));

  test('is never written as deleted there, and nothing is lost on either side', () async {
    final family = await MovedFamily.make(sam);
    final phone = await openRig(
      settings: const SyncSettings(kemlock: rigTarget),
      source: sourceOn(family.server, sam, comparedStore(family.server)),
      webDav: family.webDav,
    );
    expect(phone.account('acc-3').spaceId, familyUuid);
    int live() => family.server.items.values.where((item) => item.ciphertext != null).length;
    final before = live();

    // The server leaves the space out of one answer
    phone.spaces.confirmedOverride = const [];
    await phone.sync();
    expect((await phone.store.loadScopeStates(phone.session))[familyUuid]?.known, isEmpty);
    expect(phone.container.read(syncProvider).leftSpaces, {familyUuid}, reason: 'the offer to remove its entries stays');

    // The person takes one item home, and the space is listed again
    phone.lists = Lists(
      accounts: [
        for (final account in phone.lists.accounts)
          account.id == 'acc-3' ? OtpAccount.fromJson(account.toJson()..remove('spaceId')) : account,
      ],
      logins: phone.lists.logins,
    );
    phone.spaces.confirmedOverride = null;
    await phone.sync();
    await phone.sync();

    expect(phone.status[familyUuid]?.problem, isNull);
    expect(live(), before, reason: 'no deletion was written');
    expect(phone.account('acc-3').spaceId, isNull, reason: 'the copy taken home stays');
    final other = family.serverPhone();
    await other.run(now: phone.clock + 1000);
    expect(other.lists.accounts.map((account) => account.id), contains('acc-3'), reason: 'the other members keep it');
  }, timeout: timeout);

  test('starting a space over drops what its cache held, keeping what it knows was deleted', () async {
    final family = await MovedFamily.make(sam);
    final phone = await openRig(
      settings: const SyncSettings(kemlock: rigTarget),
      source: sourceOn(family.server, sam, comparedStore(family.server)),
      webDav: family.webDav,
    );
    final key = kmSpaceCacheKey(familyUuid);
    const live = '00000000-0000-4000-8000-0000000000aa';
    const gone = '00000000-0000-4000-8000-0000000000bb';
    final cache = KmCache(
      cursor: '7',
      items: {live: const KmCachedItem(revision: 2, kind: 'otp', keyVersion: 1, hash: 'h')},
      // Both were deleted once, and one was made again since
      deleted: DeletedItems().recording(uuidBytes(live), 1, DateTime(2026)).recording(uuidBytes(gone), 4, DateTime(2026)),
    );
    await phone.vault.saveEncryptedValue(key, cache.toJson(), phone.session);

    await phone.store.restartScope(familyUuid, phone.session);

    final kept = KmCache.fromJson(await phone.vault.loadEncryptedValue(key, phone.session));
    expect(kept.items, isEmpty);
    expect(kept.cursor, isNull);
    expect(kept.deleted.revisionOf(uuidBytes(gone)), 4);
    expect(kept.deleted.revisionOf(uuidBytes(live)), isNull);
    expect((await phone.store.loadScopeStates(phone.session))[familyUuid]?.known, isEmpty);
  }, timeout: timeout);
}
