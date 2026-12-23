import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:kemlock/core/clock_text.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

void main() {
  final at = DateTime(2026, 11, 22, 14, 5);

  Future<List<String>> shown(WidgetTester tester, {required bool use24Hour}) async {
    late List<String> texts;
    await pumpScreen(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: use24Hour),
          child: Builder(
            builder: (context) {
              texts = [clockTime(context, at), dateAndTime(context, at)];
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    return texts;
  }

  testWidgets('shows the language’s clock, and 24 hours where the phone is set to it', (tester) async {
    expect(await shown(tester, use24Hour: false), [DateFormat.jm('en').format(at), DateFormat.yMMMd('en').add_jm().format(at)]);
    expect(await shown(tester, use24Hour: true), ['14:05', DateFormat.yMMMd('en').add_Hm().format(at)]);
  });
}
