import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What the repository's workflows and release files must hold to (the tests run from mobile/).
String _repo(String path) => File('../$path').readAsStringSync().replaceAll('\r\n', '\n');

/// The lines of [yaml] that are not comments.
String _code(String yaml) => yaml.split('\n').where((line) => !line.trimLeft().startsWith('#')).join('\n');

/// The steps of a workflow or composite action, each from its `- ` line to the next.
List<String> _steps(String yaml) => _code(yaml).split(RegExp(r'^(?= +- (?:name|uses|id):)', multiLine: true));

void main() {
  group('the jobs that sign the store builds', () {
    final store = _repo('.github/workflows/store.yml');

    test('restore no cache of their own', () {
      expect(_code(store), isNot(contains('actions/cache')));
    });

    test('set up Flutter without its caches', () {
      final setups = _steps(store).where((step) => step.contains('uses: ./.github/actions/setup-flutter')).toList();
      expect(setups, hasLength(2));
      for (final step in setups) {
        expect(step, contains('cache: "false"'));
      }
    });

    test('and the action has no cache step that ignores that', () {
      final caches = _steps(_repo('.github/actions/setup-flutter/action.yml')).where((step) => step.contains('actions/cache@')).toList();
      expect(caches, isNotEmpty);
      for (final step in caches) {
        expect(step, contains("if: inputs.cache == 'true'"));
      }
    });
  });

  test('CI makes the release builds, and a failed iOS job fails the gate unless turned off', () {
    final ci = _code(_repo('.github/workflows/ci.yml'));
    expect(ci, contains('flutter build appbundle --release'));
    expect(ci, contains('flutter build apk --release --split-per-abi'));
    expect(ci, contains('xcodebuild archive'));
    expect(ci, contains(r'[ "$REQUIRE_IOS" = false ]'));
  });

  test('the settings script keeps the review rules the auto-merge workflows count on', () {
    final script = _repo('tool/github/apply_settings.sh');
    for (final rule in ['dismiss_stale_reviews_on_push', 'require_code_owner_review', 'require_last_push_approval']) {
      expect(script, contains('"$rule": true'), reason: rule);
    }
  });

  test('the licence check runs no package fetched unpinned from PyPI', () {
    final licences = _code(_repo('.github/workflows/licences.yml'));
    expect(licences, isNot(matches(RegExp(r'\b(pipx|pip|pip3|uvx)\b'))));
  });
}
