import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/transfer_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';

void main() {
  testWidgets('Next goes to the next field, past the eye that shows the password', (tester) async {
    final next = FocusNode();
    addTearDown(next.dispose);
    await pumpOnPage(
      tester,
      Column(
        children: [
          const PasswordField(label: 'Password', textInputAction: TextInputAction.next),
          TextField(focusNode: next),
        ],
      ),
    );
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(next.hasFocus, isTrue);
  });
}
