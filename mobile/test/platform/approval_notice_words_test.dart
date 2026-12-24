@TestOn('vm')
library;

// The Android plugin raises the sign-in notice without Flutter, from its own string resources: they say what the app's
// kemlock.approval.notice.* say.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const res = 'packages/unified_push/android/src/main/res';

  for (final (language, folder) in [('en', 'values'), ('fr', 'values-fr')]) {
    test('the words of the notice raised by Android are the app’s, in $language', () {
      final messages = jsonDecode(File('assets/i18n/$language.json').readAsStringSync()) as Map<String, Object?>;
      final strings = File('$res/$folder/approval.xml').readAsStringSync();
      String? word(String name) => RegExp('name="kemlock_approval_$name"[^>]*>([^<]*)<').firstMatch(strings)?.group(1);

      expect(word('channel'), messages['kemlock.approval.notice.channel']);
      expect(word('body'), messages['kemlock.approval.notice.body']);
      // The title is the app's name, the same in every language
      if (language == 'en') expect(word('title'), messages['kemlock.approval.notice.title']);
    });
  }
}
