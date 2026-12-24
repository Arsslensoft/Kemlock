import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/duplicates/dedup_tagger.dart';
import 'package:kemlock/features/duplicates/duplicate_merge.dart';
import 'package:kemlock/features/trash/trash_page.dart';
import 'package:kemlock/models/contact.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock_core/models/item_history.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';

const _mail = Login(id: 'l1', name: 'Larkspur Mail', username: 'ada@example.org', password: 'hunter2-first', addedAt: 0);
const _note = SecureNote(id: 'n1', title: 'Wi-Fi codes', text: 'never shown in the Trash', addedAt: 0);

void main() {
  Future<TestApp> open(WidgetTester tester) async {
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    await tester.pump(const Duration(seconds: 10));
    return app;
  }

  VaultController controller(TestApp app) => app.container.read(vaultControllerProvider.notifier);
  VaultState state(TestApp app) => app.container.read(vaultControllerProvider);

  /// A vault with a login and a note, both deleted, on the Trash page.
  Future<TestApp> openTrash(WidgetTester tester) async {
    final app = await open(tester);
    await controller(app).addLogin(_mail);
    await controller(app).addNote(_note);
    await controller(app).deleteLogin(state(app).logins.single);
    await controller(app).deleteNote(state(app).notes.single);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await tapOn(tester, find.text(t('trash.title')));
    return app;
  }

  testWidgets('the Vault tab has a Trash row that opens the page, and the page says when it is empty', (tester) async {
    final app = await open(tester);
    await tapOn(tester, tab('nav.vault'));

    expect(find.byKey(const ValueKey('trash-entry')), findsOneWidget);
    await tapOn(tester, find.text(t('trash.title')));

    expect(location(app), '/vault/trash');
    expect(find.byType(TrashPage), findsOneWidget);
    expect(find.text(t('trash.empty.state.title')), findsOneWidget);
    expect(find.byKey(const ValueKey('trash-empty')), findsNothing);
  });

  testWidgets('lists what was deleted with its kind, date and the day it goes for good, and nothing secret', (tester) async {
    final app = await openTrash(tester);

    expect(find.byKey(const ValueKey('trash:l1')), findsOneWidget);
    expect(find.byKey(const ValueKey('trash:n1')), findsOneWidget);
    expect(find.text('Larkspur Mail'), findsOneWidget);
    expect(find.text('Wi-Fi codes'), findsOneWidget);
    expect(find.textContaining(t('trash.kind.login')), findsOneWidget);
    expect(find.textContaining(t('trash.kind.note')), findsOneWidget);
    // The tag draws its words in capitals
    expect(find.text(t('trash.row.days', {'days': 30}).toUpperCase()), findsNWidgets(2));
    expect(find.textContaining('hunter2'), findsNothing);
    expect(find.textContaining('never shown'), findsNothing);
    expect(state(app).trashCount, 2);
  });

  testWidgets('a deleted item is not on the Vault tab, and Restore puts it back there', (tester) async {
    final app = await openTrash(tester);

    await tapOn(tester, find.byKey(const ValueKey('trash:l1')));
    expect(find.byType(TrashEntrySheet), findsOneWidget);
    await tapOn(tester, find.byKey(const ValueKey('trash-restore')));

    expect(find.byType(TrashEntrySheet), findsNothing);
    expect(find.byKey(const ValueKey('trash:l1')), findsNothing);
    expect(state(app).logins.map((login) => login.id), ['l1']);
    expect(state(app).trashCount, 1);
    expect(find.text(t('trash.snack.restored')), findsOneWidget);
  });

  testWidgets('Delete for good asks first, and leaves the item deleted when it is refused', (tester) async {
    final app = await openTrash(tester);
    await tapOn(tester, find.byKey(const ValueKey('trash:l1')));

    await tapOn(tester, find.byKey(const ValueKey('trash-delete')));
    expect(find.text(t('trash.delete.title')), findsOneWidget);
    await tapOn(tester, find.text(t('changePw.cancel')));

    expect(state(app).trashCount, 2);

    await tapOn(tester, find.byKey(const ValueKey('trash-delete')));
    await tapOn(tester, find.widgetWithText(FilledButton, t('trash.delete.confirm')));

    expect(state(app).allLogins, isEmpty);
    expect(state(app).trashCount, 1);
    expect(find.byKey(const ValueKey('trash:l1')), findsNothing);
    expect(find.text(t('trash.snack.deleted')), findsOneWidget);
  });

  testWidgets('Empty Trash asks, then deletes everything in it and shows the empty page', (tester) async {
    final app = await openTrash(tester);

    await tapOn(tester, find.byKey(const ValueKey('trash-empty')));
    expect(find.text(t('trash.empty.title')), findsOneWidget);
    await tapOn(tester, find.text(t('changePw.cancel')));
    expect(state(app).trashCount, 2);

    await tapOn(tester, find.byKey(const ValueKey('trash-empty')));
    await tapOn(tester, find.widgetWithText(FilledButton, t('trash.empty.confirm')));

    expect(state(app).trashCount, 0);
    expect(state(app).allNotes, isEmpty);
    expect(find.text(t('trash.empty.state.title')), findsOneWidget);
  });

  testWidgets('lists what a merge moved there of backup codes and contacts, and restores a list of codes', (tester) async {
    final app = await open(tester);
    await controller(app).addBackupService('GitLab', ['1', '2']);
    await controller(app).addBackupService('GitLab again', ['2', '1']);
    for (final id in ['c1', 'c2']) {
      final grace = Contact(id: id, name: 'Grace $id', source: ContactSource.manual, email: 'g@example.org', addedAt: 0);
      await controller(app).addContact(grace);
    }
    expect(await controller(app).mergeDuplicates(MergeChoices(dedupItems(services: state(app).backupServices))), isTrue);
    expect(await controller(app).mergeDuplicates(MergeChoices(dedupItems(contacts: state(app).contacts))), isTrue);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await tapOn(tester, find.text(t('trash.title')));

    expect(find.textContaining(t('trash.kind.backupCodes')), findsOneWidget);
    expect(find.textContaining(t('trash.kind.contact')), findsOneWidget);
    final codes = state(app).allBackupServices.firstWhere((service) => service.trashedAt != null);
    await tapOn(tester, find.byKey(ValueKey('trash:${codes.id}')));
    await tapOn(tester, find.byKey(const ValueKey('trash-restore')));

    expect(state(app).backupServices, hasLength(2));
    expect(state(app).trashCount, 1);
  });

  testWidgets('the back arrow returns to the Vault tab', (tester) async {
    final app = await openTrash(tester);

    await tapOn(tester, find.byIcon(Icons.arrow_back_rounded));

    expect(location(app), '/vault');
  });

  testWidgets('flags an item that holds a conflict version, and its sheet opens the history (TH-M2)', (tester) async {
    final app = await open(tester);
    final withConflict = withVersions(_mail, [
      ItemVersion(at: 5, data: const {'name': 'Larkspur Mail (other phone)'}, conflict: true),
    ]);
    await controller(app).addLogin(withConflict);
    await controller(app).addNote(_note);
    await controller(app).deleteLogin(state(app).logins.single);
    await controller(app).deleteNote(state(app).notes.single);
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));
    await tapOn(tester, find.text(t('trash.title')));

    expect(find.textContaining(t('trash.row.conflict')), findsOneWidget, reason: 'only the login’s row has it');

    await tapOn(tester, find.byKey(const ValueKey('trash:l1')));

    expect(find.byKey(const ValueKey('item-history-row')), findsOneWidget);
  });
}
