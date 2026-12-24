import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../vault/vault_kit.dart';

void main() {
  testWidgets('a note the web vault named is shown and saved by that name, restored from history too', (tester) async {
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    final controller = app.container.read(vaultControllerProvider.notifier);
    // As the web vault wrote a note before it wrote a `title`
    await controller.addNote(
      SecureNote.fromJson(const {
        'id': 'w1',
        'name': 'Door code',
        'text': '1234',
        'addedAt': 1,
        'history': [
          {
            'at': '2026-01-01T00:00:00.000Z',
            'data': {'name': 'Front door', 'text': '0000'},
          },
        ],
      }),
    );
    await tester.pump(const Duration(seconds: 10));
    SecureNote note() => app.container.read(vaultControllerProvider).notes.single;
    await tapOn(tester, tab('nav.vault'));
    // The tab starts on Logins, which lists no note
    await showKinds(tester);
    expect(note().title, 'Door code');
    expect(find.text('Door code'), findsOneWidget);

    expect(await controller.restoreItemVersion(note(), 0), isTrue);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(note().title, 'Front door');

    await tapOn(tester, find.text('Front door'));
    await tester.enterText(find.widgetWithText(TextField, t('notes.field.title')), 'Back door');
    await tester.pump();
    await tapOn(tester, find.text(t('notes.save')));

    // The apps read `title`, the web vault read `name`: a rename reaches both
    expect(note().toJson()['title'], 'Back door');
    expect(note().toJson()['name'], 'Back door');
  });
}
