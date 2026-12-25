import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/core/project_links.dart';

/// What the repository publishes to people (the tests run from mobile/).
String _repo(String path) => File('../$path').readAsStringSync();

void main() {
  test('the security policy and the code of conduct give a real address', () {
    for (final path in ['.github/SECURITY.md', 'CODE_OF_CONDUCT.md']) {
      expect(_repo(path), isNot(contains('[MAINTAINER')), reason: path);
      expect(_repo(path), contains('contact@arsslensoft.com'), reason: path);
    }
  });

  test('the security policy names no version the app has not reached', () {
    expect(_repo('.github/SECURITY.md'), isNot(matches(RegExp(r'\b\d+\.\d+\.x\b'))));
  });

  test('the support row of Settings opens a heading the README has', () {
    expect(supportPage.path, sourceRepository.replaceFirst('https://github.com', ''));
    final headings = RegExp(
      r'^#+ +(.+?)\s*$',
      multiLine: true,
    ).allMatches(_repo('README.md')).map((match) => match[1]!.toLowerCase().replaceAll(RegExp(r'[^a-z0-9 -]'), '').replaceAll(' ', '-'));
    expect(headings, contains(supportPage.fragment));
  });

  test('the donation page is the account of the Sponsor button', () {
    final account = RegExp(r'^github: (\S+)$', multiLine: true).firstMatch(_repo('.github/FUNDING.yml'))?[1];
    expect(donationPage, Uri.parse('https://github.com/sponsors/$account'));
  });
}
