// The halves of the export switch (plan add-credential-exchange, tasks 8.5 to 8.7): Dart's two switches, one for Android
// and one for iOS, and the Android plugin's `credential_export_enabled` resource, which decides whether the exported activity
// exists. Android's Dart switch and the resource must flip together, so the plugin's build reads the Dart switch's own
// defines instead of keeping a second copy of them. Both platforms are off until the owner has checked them on a phone.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/credential_export.dart';

import '../../fakes/fake_credential_exchange.dart';

const _android = 'KEMLOCK_CREDENTIAL_EXPORT_ANDROID';
const _ios = 'KEMLOCK_CREDENTIAL_EXPORT_IOS';
const _both = 'KEMLOCK_CREDENTIAL_EXPORT';
const _plugin = 'packages/credential_transfer/android';

void main() {
  test("Dart's switches are read from the defines the plugin's build reads", () {
    final dart = File('lib/features/export/credential_export.dart').readAsStringSync();
    final gradle = File('$_plugin/build.gradle.kts').readAsStringSync();

    expect(dart, contains("bool.fromEnvironment('$_android')"));
    expect(dart, contains("bool.fromEnvironment('$_ios')"));
    expect(dart, contains("bool.fromEnvironment('$_both')"));
    // The resource follows Android's define and the old one, and never iOS's
    expect(gradle, contains('dartDefineOn("$_android")'));
    expect(gradle, contains('dartDefineOn("$_both")'));
    expect(gradle, isNot(contains('dartDefineOn("$_ios")')));
    expect(gradle, contains('findProperty("dart-defines")'));
    expect(gradle, contains('resValue("bool", "credential_export_enabled"'));
  });

  test('the resource has one source, the build, and no copy that is false for ever in a file', () {
    final values = Directory('$_plugin/src/main/res/values');
    final files = values.existsSync() ? values.listSync().map((entry) => entry.path) : const <String>[];
    for (final path in files) {
      expect(File(path).readAsStringSync(), isNot(contains('credential_export_enabled')), reason: path);
    }
    // The manifest still names it, so the activity exists only when the build says it may
    final manifest = File('$_plugin/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:enabled="@bool/credential_export_enabled"'));
  });

  test('both platforms are off in a build with no define', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(credentialExportAndroidEnabledProvider), isFalse);
    expect(container.read(credentialExportIosEnabledProvider), isFalse);
  });

  test('the old switch turns on both, and each platform has a switch of its own', () {
    final both = ProviderContainer(overrides: [credentialExportEnabledProvider.overrideWithValue(true)]);
    addTearDown(both.dispose);
    expect(both.read(credentialExportAndroidEnabledProvider), isTrue);
    expect(both.read(credentialExportIosEnabledProvider), isTrue);

    final android = ProviderContainer(overrides: [credentialExportAndroidEnabledProvider.overrideWithValue(true)]);
    addTearDown(android.dispose);
    expect(android.read(credentialExportAndroidEnabledProvider), isTrue);
    expect(android.read(credentialExportIosEnabledProvider), isFalse);

    final ios = ProviderContainer(overrides: [credentialExportIosEnabledProvider.overrideWithValue(true)]);
    addTearDown(ios.dispose);
    expect(ios.read(credentialExportIosEnabledProvider), isTrue);
    expect(ios.read(credentialExportAndroidEnabledProvider), isFalse);
  });

  group('the row of the export sheet', () {
    final exchange = FakeIosCredentialExchange();
    final transfer = FakeCredentialTransfer();

    ProviderContainer container({bool android = false, bool ios = false}) {
      final made = ProviderContainer(
        overrides: [
          credentialExportAndroidEnabledProvider.overrideWithValue(android),
          credentialExportIosEnabledProvider.overrideWithValue(ios),
          exchange.asOverride,
          transfer.asOverride,
        ],
      );
      addTearDown(made.dispose);
      return made;
    }

    test('shows nothing while both platforms are off', () async {
      expect(await container().read(exportRowProvider.future), ExportRow.none);
    });

    test('shows the iOS button only when iOS is on', () async {
      expect(await container(ios: true).read(exportRowProvider.future), ExportRow.iosStart);
      // iOS is supported by the fake, but its switch is off, and Android's steps are Android's own switch
      expect(await container(android: true).read(exportRowProvider.future), ExportRow.androidSteps);
    });

    test('shows the Android steps only when Android is on and the phone can', () async {
      expect(await container(android: true).read(exportRowProvider.future), ExportRow.androidSteps);
      transfer.available = false;
      addTearDown(() => transfer.available = true);
      expect(await container(android: true).read(exportRowProvider.future), ExportRow.none);
    });
  });
}
