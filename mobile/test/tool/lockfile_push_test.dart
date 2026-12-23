import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The push job of dependabot-lockfiles.yml takes a patch from a job that ran a dependency's code.
/// Its own check is run here, as the workflow has it, against patches a hostile dependency could make.
const _workflow = '../.github/workflows/dependabot-lockfiles.yml';

const _files = ['mobile/pubspec.lock', 'mobile/pubspec.free.lock', 'mobile/android/gradle/verification-metadata.xml'];

/// The script of the step called [name]: its `run: |` block.
String _script(String name) {
  final lines = File(_workflow).readAsStringSync().replaceAll('\r\n', '\n').split('\n');
  final step = lines.indexWhere((line) => line.trim() == '- name: $name');
  expect(step, isNonNegative, reason: 'no step called $name');
  final run = lines.indexWhere((line) => line.trim() == 'run: |', step);
  final indent = lines[run].indexOf('run:') + 2;
  return lines
      .skip(run + 1)
      .takeWhile((line) => line.isEmpty || line.startsWith(' ' * indent))
      .map((line) => line.isEmpty ? line : line.substring(indent))
      .join('\n');
}

void main() {
  late Directory temp;
  late String repo;

  ProcessResult git(List<String> arguments) {
    final result = Process.runSync('git', [
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.com',
      '-c',
      'commit.gpgsign=false',
      ...arguments,
    ], workingDirectory: repo);
    expect(result.exitCode, 0, reason: 'git ${arguments.join(' ')}: ${result.stderr}');
    return result;
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('lockfile_push');
    repo = '${temp.path}/repo';
    for (final path in [..._files, 'mobile/android/build.gradle.kts']) {
      File('$repo/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync('one\n');
    }
    git(['init', '-q']);
    git(['add', '-A']);
    git(['commit', '-q', '-m', 'start']);
  });

  tearDown(() => temp.deleteSync(recursive: true));

  /// Makes [change], hands it over as the refresh job does, and runs the push job's check on it.
  ProcessResult apply(void Function() change) {
    change();
    git(['add', '-A']);
    final patch = git(['diff', '--cached', '--binary']).stdout as String;
    File('${temp.path}/patch/lockfiles.patch')
      ..createSync(recursive: true)
      ..writeAsStringSync(patch);
    git(['reset', '-q', '--hard']);
    return Process.runSync(
      'bash',
      ['-e', '-c', _script('Apply the patch')],
      workingDirectory: repo,
      environment: {'RUNNER_TEMP': temp.path},
    );
  }

  test('takes a change to the contents of the three files', () {
    final result = apply(() {
      for (final path in _files) {
        File('$repo/$path').writeAsStringSync('two\n');
      }
    });
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  }, testOn: '!windows');

  test('refuses a lockfile turned into a symbolic link', () {
    final result = apply(() {
      File('$repo/${_files.first}').deleteSync();
      Link('$repo/${_files.first}').createSync('/proc/self/environ');
    });
    expect(result.exitCode, isNot(0));
  }, testOn: '!windows');

  test('refuses a changed mode', () {
    final result = apply(() => expect(Process.runSync('chmod', ['+x', '$repo/${_files.first}']).exitCode, 0));
    expect(result.exitCode, isNot(0));
  }, testOn: '!windows');

  test('refuses a removed file and any other file', () {
    expect(apply(() => File('$repo/${_files.last}').deleteSync()).exitCode, isNot(0));
    git(['reset', '-q', '--hard']);
    expect(apply(() => File('$repo/mobile/android/build.gradle.kts').writeAsStringSync('two\n')).exitCode, isNot(0));
  }, testOn: '!windows');

  test('the app token is only in the step that sends the commit, which reads no file of the tree', () {
    final workflow = File(_workflow).readAsStringSync();
    expect('steps.app.outputs.token'.allMatches(workflow), hasLength(1));
    expect(_script('Make the commit'), contains('git cat-file blob ":\$file"'));
    final send = workflow.substring(workflow.indexOf("- name: Commit to the pull request's branch"));
    expect(send, isNot(contains('base64')));
  });
}
