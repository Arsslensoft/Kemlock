import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart' show DateFormat;

// The one clock the app shows times with: 24 hours where the phone is set to it, else the language's own, which is
// "2:05 PM" in English and "14:05" in French. Every time on every page goes through here.

/// A time of day in [locale]. A screen passes the setting it holds ([use24Hour], from `MediaQuery`); code without a
/// screen leaves it out, and the phone is asked.
DateFormat clockFormat(String locale, {bool? use24Hour}) =>
    (use24Hour ?? PlatformDispatcher.instance.alwaysUse24HourFormat) ? DateFormat.Hm(locale) : DateFormat.jm(locale);

/// [at] as a time of day in the phone's zone.
String clockTime(BuildContext context, DateTime at) => clockFormat(
  Localizations.localeOf(context).toLanguageTag(),
  use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
).format(at.toLocal());

/// [at] as a medium date and a time of day in the phone's zone.
String dateAndTime(BuildContext context, DateTime at) {
  final date = DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag());
  return (MediaQuery.alwaysUse24HourFormatOf(context) ? date.add_Hm() : date.add_jm()).format(at.toLocal());
}
