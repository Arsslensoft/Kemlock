/// The notices of the native libraries in the phone builds, which Flutter's licence page doesn't
/// hold by itself: it lists the Dart and Flutter packages only.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/build_kind.dart';

/// The Android libraries under the Apache License 2.0, both builds.
const _androidApache = [
  'AndroidX',
  'AutoValue annotations',
  'Dagger',
  'Error Prone annotations',
  'FindBugs JSR-305',
  'Gson',
  'Guava ListenableFuture',
  'Jakarta Inject',
  'javax.inject',
  'JetBrains annotations',
  'JSpecify',
  'Kotlin standard library and reflection',
  'kotlinx.atomicfu, coroutines and serialization',
  'Okio',
  'ReLinker',
  'Tink',
  'UnifiedPush connector',
];

/// What ML Kit brings with it under the same licence, in the store build.
const _storeApache = ['Firebase encoders and components', 'Google data transport'];

const _bsdTerms = '''
Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of Google Inc. nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
''';

/// The notices for [platform] and [build].
Stream<LicenseEntry> nativeLicences(TargetPlatform platform, BuildKind build) async* {
  final android = platform == TargetPlatform.android;
  final store = build == BuildKind.store;
  final apache = [if (android) ..._androidApache, if (android && store) ..._storeApache, if (store) 'PDFium'];
  if (apache.isNotEmpty) yield LicenseEntryWithLineBreaks(apache, await rootBundle.loadString('assets/licenses/Apache-2.0.txt'));
  if (store) yield LicenseEntryWithLineBreaks(const ['PDFium'], 'Copyright 2014 The PDFium Authors\n\n$_bsdTerms');
  if (android) {
    yield LicenseEntryWithLineBreaks(const ['Protocol Buffers'], 'Copyright 2008 Google Inc. All rights reserved.\n\n$_bsdTerms');
    yield const LicenseEntryWithLineBreaks(
      ['desugar_jdk_libs'],
      'GNU General Public License, version 2, with the Classpath Exception.\n\nhttps://github.com/google/desugar_jdk_libs',
    );
  }
  if (android && store) {
    yield const LicenseEntryWithLineBreaks(
      ['Google ML Kit', 'Google Play services'],
      'These are not free software. They are used under the ML Kit Terms of Service (https://developers.google.com/ml-kit/terms) '
          'and the Android Software Development Kit License (https://developer.android.com/studio/terms).',
    );
  }
}

/// Adds the native libraries to Flutter's licence list; once, at launch.
void registerNativeLicences() => LicenseRegistry.addLicense(() => nativeLicences(defaultTargetPlatform, buildKind));
