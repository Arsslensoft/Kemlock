import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// tool/ci/check_release_version.sh, run in a repository made for it.
const _script = '../tool/ci/check_release_version.sh';

void main() {
  late Directory repo;

  void write(String pubspec, String released) {
    File('${repo.path}/mobile/pubspec.yaml').writeAsStringSync('name: kemlock\nversion: $pubspec\n');
    File('${repo.path}/.release-please-manifest.json').writeAsStringSync('{\n  ".": "$released"\n}\n');
  }

  String git(List<String> arguments) {
    final result = Process.runSync('git', [
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.com',
      '-c',
      'commit.gpgsign=false',
      ...arguments,
    ], workingDirectory: repo.path);
    expect(result.exitCode, 0, reason: 'git ${arguments.join(' ')}: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  int check({String? tag, String base = ''}) => Process.runSync(
    'bash',
    ['tool/ci/check_release_version.sh', base],
    workingDirectory: repo.path,
    environment: {'GITHUB_REF_TYPE': tag == null ? 'branch' : 'tag', 'GITHUB_REF_NAME': tag ?? 'main'},
  ).exitCode;

  setUp(() {
    repo = Directory.systemTemp.createTempSync('release_version');
    Directory('${repo.path}/mobile').createSync();
    Directory('${repo.path}/tool/ci').createSync(recursive: true);
    File(_script).copySync('${repo.path}/tool/ci/check_release_version.sh');
  });

  tearDown(() => repo.deleteSync(recursive: true));

  test('the tag must be the pubspec\'s version', () {
    write('0.2.0+3', '0.2.0');
    expect(check(tag: 'v0.2.0'), 0);
    expect(check(tag: 'v0.3.0'), isNot(0));
    expect(check(), 0);
  }, testOn: '!windows');

  test('a release pull request that leaves the pubspec behind fails', () {
    write('0.1.0+2', '0.2.0');
    expect(check(), isNot(0));
  }, testOn: '!windows');

  test('a release raises the build number, and other changes need not', () {
    git(['init', '-q']);
    write('0.1.0+2', '0.1.0');
    git(['add', '-A']);
    git(['commit', '-q', '-m', 'base']);
    final base = git(['rev-parse', 'HEAD']);
    expect(check(base: base), 0);
    write('0.2.0+2', '0.2.0');
    expect(check(base: base), isNot(0));
    write('0.2.0+3', '0.2.0');
    expect(check(base: base), 0);
    expect(check(base: 'no-such-commit'), isNot(0));
  }, testOn: '!windows');

  test('both release workflows and CI run it', () {
    for (final (workflow, runs) in [('store.yml', 2), ('release.yml', 1), ('ci.yml', 1)]) {
      final text = File('../.github/workflows/$workflow').readAsStringSync();
      expect('tool/ci/check_release_version.sh'.allMatches(text).length, greaterThanOrEqualTo(runs), reason: workflow);
    }
  });
}
