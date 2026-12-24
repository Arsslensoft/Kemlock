// What "Saved to …" names: the provider's file name, and the suggested one where it only gives a number.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/platform/files.dart';

void main() {
  test('a document the provider names by a number alone is called as suggested', () {
    expect(savedFileName(Uri.parse('content://com.android.providers.downloads.documents/document/msf%3A19'), 'key.asc'), 'key.asc');
    expect(savedFileName(Uri.parse('content://com.android.providers.downloads.documents/document/19'), 'key.asc'), 'key.asc');
  });

  test('a document named by its path says its name', () {
    expect(
      savedFileName(Uri.parse('content://com.android.externalstorage.documents/document/primary%3ADocuments%2Fmine.asc'), 'key.asc'),
      'mine.asc',
    );
  });
}
