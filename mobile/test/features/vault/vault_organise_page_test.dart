import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/accounts/tag_input.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/ui/ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';

const _logins = [
  Login(id: 'l1', name: 'Bank', tags: ['money'], addedAt: 0),
  Login(id: 'l2', name: 'Mail', tags: ['work'], addedAt: 0),
  Login(id: 'l3', name: 'Zoo', addedAt: 0),
  Login(id: 'l4', name: 'Shared tool', spaceId: 'team', tags: ['work'], addedAt: 0),
];

void main() {
  /// The Vault tab holding [_logins].
  Future<TestApp> open(WidgetTester tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    for (final login in _logins) {
      await app.controller.addLogin(login);
    }
    await tapOn(tester, tab('nav.vault'));
    return app;
  }

  Finder row(String title) => find.ancestor(of: find.text(title), matching: find.byType(GroupRow));
  // The kind filter has an All too, so the tags' is told by being a tag chip
  Finder allTags() => find.widgetWithText(TagChip, t('vault.tag.all'));
  double top(WidgetTester tester, String title) => tester.getTopLeft(find.text(title)).dy;

  testWidgets('the tag chips narrow the list to the items with any chosen tag, and All brings everything back', (tester) async {
    await open(tester);
    expect(allTags(), findsOneWidget);
    for (final name in ['Bank', 'Mail', 'Zoo', 'Shared tool']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }

    await tapOn(tester, find.text('money'));
    expect(find.text('Bank'), findsOneWidget);
    expect(find.text('Mail'), findsNothing);
    expect(find.text('Zoo'), findsNothing);

    await tapOn(tester, find.text('work'));
    expect(find.text('Bank'), findsOneWidget);
    expect(find.text('Mail'), findsOneWidget);
    expect(find.text('Shared tool'), findsOneWidget);
    expect(find.text('Zoo'), findsNothing);

    await tapOn(tester, find.text('money'));
    expect(find.text('Bank'), findsNothing);

    await tapOn(tester, allTags());
    expect(find.text('Zoo'), findsOneWidget);
    expect(find.text('Bank'), findsOneWidget);
  });

  testWidgets('the space chips show a space, or the vault’s own items, and only when a space has items', (tester) async {
    await open(tester);
    expect(find.text(t('vault.space.all')), findsOneWidget);

    await tapOn(tester, find.text(t('vault.space.unnamed')));
    expect(find.text('Shared tool'), findsOneWidget);
    expect(find.text('Bank'), findsNothing);

    await tapOn(tester, find.text(t('vault.space.own')));
    expect(find.text('Shared tool'), findsNothing);
    expect(find.text('Bank'), findsOneWidget);

    await tapOn(tester, find.text(t('vault.space.all')));
    expect(find.text('Shared tool'), findsOneWidget);
  });

  testWidgets('has no space chips when no item is in a space', (tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    await app.controller.addLogin(_logins.first);
    await tapOn(tester, tab('nav.vault'));

    expect(find.text(t('vault.space.all')), findsNothing);
  });

  testWidgets('the sort menu orders the list and the choice is kept in the preferences', (tester) async {
    final app = await open(tester);
    expect(top(tester, 'Bank'), lessThan(top(tester, 'Zoo')));

    await tapOn(tester, find.byTooltip(t('vault.sort')));
    await tapOn(tester, find.text(t('vault.sort.nameDesc')));

    expect(top(tester, 'Zoo'), lessThan(top(tester, 'Bank')));
    expect(app.container.read(prefsProvider).vaultSort, VaultSort.nameDesc);
    expect(row('Zoo'), findsOneWidget);
  });

  testWidgets('a pinned item stays first whichever order is chosen', (tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    await app.controller.addLogin(const Login(id: 'p', name: 'Zoo', pinned: true, addedAt: 0));
    await app.controller.addLogin(const Login(id: 'q', name: 'Bank', addedAt: 0));
    await tapOn(tester, tab('nav.vault'));

    for (final sort in VaultSort.values) {
      app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(vaultSort: sort));
      await tester.pumpAndSettle();
      expect(top(tester, 'Zoo'), lessThan(top(tester, 'Bank')), reason: sort.name);
    }
  });
}
