import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:kemlock/features/files/file_size.dart';

void main() {
  test('a file’s day is written as the language writes it, as everywhere else in the app', () async {
    await initializeDateFormatting();
    final day = DateTime(2031, 3, 14).millisecondsSinceEpoch;
    expect(fileDateText(day, 'en'), 'Mar 14, 2031');
    expect(fileDateText(day, 'fr'), '14 mars 2031');
  });
}
