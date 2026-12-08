import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/features/vault/vault_organise.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/vault_controller.dart';

const _state = VaultState(
  phase: VaultPhase.unlocked,
  vault: VaultInfo(id: 'main'),
  logins: [
    Login(id: 'l-bank', name: 'Bank', tags: ['money', 'work'], addedAt: 10, updatedAt: 50),
    Login(id: 'l-mail', name: 'mail', tags: ['work'], spaceId: 'team', addedAt: 30, updatedAt: 30),
    Login(id: 'l-zoo', name: 'Zoo', pinned: true, addedAt: 20, updatedAt: 90),
  ],
  cards: [PaymentCard(id: 'c-visa', name: 'Visa', tags: ['money'], addedAt: 5)],
  notes: [SecureNote(id: 'n-wifi', title: 'Wi-Fi', spaceId: 'team', addedAt: 40, updatedAt: 70)],
);

List<String> _titles(List<VaultListItem> items) => [for (final item in items) item.title];

({List<String> pinned, List<String> rest}) _list({
  Set<String> tags = const {},
  String? space,
  VaultSort sort = VaultSort.name,
  Map<String, int> lastUsed = const {},
}) {
  final items = vaultListItems(
    _state,
    tags: tags,
    space: space,
    sort: sort,
    meta: vaultItemMeta(_state),
    lastUsed: lastUsed,
  );
  return (pinned: _titles(items.pinned), rest: _titles(items.rest));
}

void main() {
  group('the tags and spaces of the Vault tab', () {
    test('lists every tag once, whatever the case, and every space with an item', () {
      final meta = vaultItemMeta(_state);

      expect(vaultTags(meta), ['money', 'work']);
      expect(vaultSpaces(meta), ['team']);
    });

    test('reads the tags, space and change time of every kind the same way', () {
      final meta = vaultItemMeta(_state);

      expect(meta['l-bank']!.tags, {'money', 'work'});
      expect(meta['l-mail']!.spaceId, 'team');
      expect(meta['n-wifi']!.changedAt, 70);
      expect(meta['c-visa']!.changedAt, 5, reason: 'never changed: when it was added');
    });
  });

  group('the tag filter', () {
    test('shows everything with no tag chosen', () {
      expect(_list().rest, ['Bank', 'mail', 'Visa', 'Wi-Fi']);
    });

    test('shows the items that have the tag, of any kind', () {
      expect(_list(tags: {'money'}).rest, ['Bank', 'Visa']);
    });

    test('several tags show the items that have any of them', () {
      expect(_list(tags: {'money', 'work'}).rest, ['Bank', 'mail', 'Visa']);
    });

    test('a pinned item without the tag is hidden too', () {
      expect(_list(tags: {'work'}).pinned, isEmpty);
    });

    test('combines with the search', () {
      final items = vaultListItems(_state, tags: {'money'}, query: 'visa', meta: vaultItemMeta(_state));

      expect(_titles(items.rest), ['Visa']);
    });
  });

  group('the space filter', () {
    test('shows the items of one space', () {
      expect(_list(space: 'team').rest, ['mail', 'Wi-Fi']);
    });

    test("shows the vault's own items", () {
      final own = _list(space: vaultOwnSpace);

      expect(own.pinned, ['Zoo']);
      expect(own.rest, ['Bank', 'Visa']);
    });

    test('combines with a tag', () {
      expect(_list(space: 'team', tags: {'work'}).rest, ['mail']);
    });
  });

  group('the sort orders', () {
    test('name A to Z, without regard to case', () {
      expect(_list().rest, ['Bank', 'mail', 'Visa', 'Wi-Fi']);
    });

    test('name Z to A', () {
      expect(_list(sort: VaultSort.nameDesc).rest, ['Wi-Fi', 'Visa', 'mail', 'Bank']);
    });

    test('last modified, newest first, an item never changed by when it was added', () {
      expect(_list(sort: VaultSort.modified).rest, ['Wi-Fi', 'Bank', 'mail', 'Visa']);
    });

    test('date added, newest first', () {
      expect(_list(sort: VaultSort.added).rest, ['Wi-Fi', 'mail', 'Bank', 'Visa']);
    });

    test('last used, the most recent first and the never used by name', () {
      final order = _list(sort: VaultSort.lastUsed, lastUsed: {'c-visa': 200, 'l-mail': 100});

      expect(order.rest, ['Visa', 'mail', 'Bank', 'Wi-Fi']);
    });

    for (final sort in VaultSort.values) {
      test('${sort.name} keeps the pinned items first and apart', () {
        final order = _list(sort: sort, lastUsed: {'l-bank': 999});

        expect(order.pinned, ['Zoo']);
        expect(order.rest, isNot(contains('Zoo')));
      });
    }

    test('equal items go by name, so the order is stable', () {
      final compare = vaultComparator(VaultSort.added);
      VaultListItem item(String id, String title) => VaultListItem(kind: VaultItemKind.note, id: id, title: title, addedAt: 1);

      expect(compare(item('a', 'Alpha'), item('b', 'beta')), lessThan(0));
      expect(compare(item('b', 'beta'), item('a', 'Alpha')), greaterThan(0));
    });
  });
}
