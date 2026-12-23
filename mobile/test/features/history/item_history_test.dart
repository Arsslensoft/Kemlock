import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/history/item_history_section.dart';
import 'package:kemlock/features/lock/gate_widgets.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/features/sync/sync_merge.dart' show Lists;
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock_core/models/item_history.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_clipboard.dart';
import '../../fakes/fake_owner_check.dart';
import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../spaces/chain_kit.dart';

const _larkspur = Login(
  id: 'l1',
  name: 'Larkspur Mail',
  username: 'ada@example.org',
  password: 'kT9#vq2L-wPz8!mR4x',
  websites: ['larkspur.example'],
  addedAt: 0,
);

/// What a run of a space reports for a member who may write it.
SpaceHold _writes() {
  final everyone = uuid(0xe0);
  final alice = Person(1);
  final bob = Person(2);
  final chain = ChainBuilder(uuid(0x5a))
    ..create(alice, collection: everyone)
    ..invite(alice, bob, grants: {everyone: CollectionPermission.edit});
  return SpaceHold(chain: chain.state, account: bob.id);
}

void main() {
  Future<TestApp> openLogin(WidgetTester tester, {Login login = _larkspur, List<Override> overrides = const []}) async {
    final app = TestApp();
    await startApp(tester, app, overrides: overrides);
    await createVault(tester);
    await app.container.read(vaultControllerProvider.notifier).addLogin(login);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await tapOn(tester, find.byKey(const ValueKey(VaultFilter.logins)));
    return app;
  }

  Login held(TestApp app) => app.container.read(vaultControllerProvider).logins.single;
  Finder inHistory(Finder finder) => find.descendant(of: find.byType(ItemHistorySheet), matching: finder);
  final row = find.byKey(const ValueKey('item-history-row'));

  testWidgets('shows no History row for a login that was never changed', (tester) async {
    await openLogin(tester);
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(find.byType(LoginSheet), findsOneWidget);
    expect(row, findsNothing);
  });

  testWidgets('lists what a change replaced, masks the old password until shown, and restores the version', (tester) async {
    final copies = <String>[];
    answerSensitiveCopies(copies.add);
    final check = FakeOwnerCheck();
    final app = await openLogin(tester, overrides: [check.asOverride]);
    app.container.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(askBeforeSecret: true));
    await app.container
        .read(vaultControllerProvider.notifier)
        .updateLogin(held(app).copyWith(username: 'ada@work.example', password: 'new-Larkspur-2026!'));
    await tester.pump(const Duration(seconds: 10));
    expect(versionsOf(held(app)), hasLength(1));

    await tapOn(tester, find.text('Larkspur Mail'));
    expect(row, findsOneWidget);
    await tapOn(tester, row);
    expect(find.byType(ItemHistorySheet), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('history-version:0')));

    // What differs: the username in the clear, the password masked
    expect(inHistory(find.text('ada@example.org')), findsOneWidget);
    expect(inHistory(find.text('ada@work.example')), findsOneWidget);
    expect(inHistory(find.text(_larkspur.password!)), findsNothing);
    // Refused, it is neither copied nor shown
    check.passes = false;
    await tapOn(tester, inHistory(find.byTooltip(t('history.copy'))));
    expect(copies, isEmpty);
    expect(check.reasons, [t('history.reveal.confirm')]);
    check
      ..passes = true
      ..reasons.clear();
    await tapOn(tester, inHistory(find.byType(RevealPasswordButton)));
    expect(check.reasons, [t('history.reveal.confirm')]);
    expect(inHistory(find.text(_larkspur.password!)), findsOneWidget);
    await tapOn(tester, inHistory(find.byTooltip(t('history.copy'))));
    expect(copies, contains(_larkspur.password));

    await tapOn(tester, find.byKey(const ValueKey('history-restore:0')));
    expect(find.text(t('history.restore.title')), findsOneWidget);
    await tapOn(tester, find.text(t('history.restore.confirm')));

    final restored = held(app);
    expect((restored.username, restored.password), ('ada@example.org', _larkspur.password));
    expect(restored.previousPasswords!.map((previous) => previous.password), contains('new-Larkspur-2026!'));
    expect(versionsOf(restored).first.data['username'], 'ada@work.example', reason: 'what it replaced is kept');
    expect(find.byType(ItemHistorySheet), findsNothing);
    expect(find.text(t('history.restored')), findsOneWidget);
  });

  testWidgets('cancelling the confirmation leaves the login as it is', (tester) async {
    final app = await openLogin(tester);
    await app.container.read(vaultControllerProvider.notifier).updateLogin(held(app).copyWith(name: 'Larkspur'));
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, find.text('Larkspur'));
    await tapOn(tester, row);
    await tapOn(tester, find.byKey(const ValueKey('history-version:0')));
    await tapOn(tester, find.byKey(const ValueKey('history-restore:0')));

    await tapOn(tester, find.text(t('history.cancel')));

    expect(held(app).name, 'Larkspur');
    expect(find.byType(ItemHistorySheet), findsOneWidget);
  });

  testWidgets('says a version that lost a sync was changed on two devices at once', (tester) async {
    final lost = Login.fromJson({
      ..._larkspur.toJson(),
      'history': [
        {
          'at': '2026-10-01T08:30:00.000Z',
          'conflict': true,
          'data': {'name': 'Larkspur Mail (other phone)', 'username': 'ada@other.example'},
        },
      ],
    });
    await openLogin(tester, login: lost);
    await tapOn(tester, find.text('Larkspur Mail'));

    expect(find.text(t('history.conflict.tag').toUpperCase()), findsOneWidget);
    await tapOn(tester, row);

    expect(inHistory(find.text(t('history.conflict'))), findsOneWidget);
  });

  testWidgets('refuses a version that is not there', (tester) async {
    final app = await openLogin(tester);

    expect(await app.container.read(vaultControllerProvider.notifier).restoreItemVersion(held(app), 0), isFalse);
    expect(versionsOf(held(app)), isEmpty);
  });

  testWidgets('a save from a sheet opened before a sync keeps the versions the sync brought (TH-H2)', (tester) async {
    final app = await openLogin(tester);
    final controller = app.container.read(vaultControllerProvider.notifier);
    final stale = held(app);
    // Another device's edit arrives by sync after the sheet opened: the vault now holds a conflict version the sheet's copy lacks
    final brought = withVersions(held(app), [
      ItemVersion(at: 5, data: const {'name': 'Larkspur Mail (other phone)'}, conflict: true),
    ]);
    final settings = app.container.read(vaultControllerProvider).lists.settings;
    await controller.applySynced(Lists(logins: [brought.stamped(100)], settings: settings));

    await controller.updateLogin(stale.copyWith(name: 'Larkspur'));
    await tester.pump(const Duration(seconds: 10));

    final names = versionsOf(held(app)).map((v) => v.data['name']).toList();
    expect(names, contains('Larkspur Mail (other phone)'), reason: 'the sync’s version is not lost');
    expect(names, contains('Larkspur Mail'), reason: 'and what the save replaced is recorded');
  });

  testWidgets('an item put into a shared space goes without its earlier versions (TH-H3)', (tester) async {
    final app = await openLogin(tester);
    final controller = app.container.read(vaultControllerProvider.notifier);
    await controller.updateLogin(held(app).copyWith(username: 'ada@work.example'));
    await tester.pump(const Duration(seconds: 10));
    expect(versionsOf(held(app)), hasLength(1));

    // The space has said the account may write it: nothing is moved into one that hasn't
    app.container.read(hiddenPasswordsProvider.notifier).remember('space-1', _writes());
    await controller.updateLogin(held(app).copyWith(spaceId: 'space-1'));
    await tester.pump(const Duration(seconds: 10));

    expect(app.container.read(vaultControllerProvider).allLogins.single.spaceId, 'space-1');
    expect(versionsOf(app.container.read(vaultControllerProvider).allLogins.single), isEmpty);
  });
}
