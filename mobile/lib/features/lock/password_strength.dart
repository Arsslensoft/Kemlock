import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/strength/strength.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import 'master_password.dart';

/// The estimator's word lists and keyboard graphs, bundled with the app (a copy of core's `data/reports/strength_data.json`).
const strengthDataAsset = 'assets/data/reports/strength_data.json';

StrengthData? _strengthData;
Future<StrengthData>? _strengthLoading;

/// The estimator's data once [loadStrengthData] has read it, else null. The meters fall back to the five checks until then.
StrengthData? get loadedStrengthData => _strengthData;

/// Puts [data] in use, for tests that read the file themselves, as the asset bundle can't load it in fake time.
void useStrengthData(StrengthData data) => _strengthData = data;

/// Reads the bundled estimator data from [bundle] (the app's own by default), once, and keeps it for the meters.
Future<StrengthData> loadStrengthData({AssetBundle? bundle}) async {
  final loaded = _strengthData;
  if (loaded != null && bundle == null) return loaded;
  Future<StrengthData> read() async {
    final json = jsonDecode(await (bundle ?? rootBundle).loadString(strengthDataAsset, cache: false)) as Map<String, Object?>;
    return _strengthData = StrengthData.fromJson(json);
  }

  if (bundle != null) return read();
  try {
    return await (_strengthLoading ??= read());
  } catch (_) {
    _strengthLoading = null;
    rethrow;
  }
}

/// The estimator's data, loaded on first watch. Tests override it with the file read by hand.
final strengthDataProvider = FutureProvider<StrengthData>((ref) => loadStrengthData());

/// The strength levels, the estimator's score from 0 to 4.
const strengthIds = [
  'setup.strength.veryWeak',
  'setup.strength.weak',
  'setup.strength.fair',
  'setup.strength.strong',
  'setup.strength.veryStrong',
];

/// Which of the five checks [password] passes (12 characters or more, an
/// upper-case letter, a lower-case one, a digit and a symbol), and how many.
({int score, List<bool> passed}) passwordScore(String password) {
  final passed = [
    masterPasswordLongEnough(password),
    RegExp('[A-Z]').hasMatch(password),
    RegExp('[a-z]').hasMatch(password),
    RegExp(r'\d').hasMatch(password),
    RegExp('[^A-Za-z0-9]').hasMatch(password),
  ];
  return (score: passed.where((ok) => ok).length, passed: passed);
}

/// How strong the meter says [password] is, as an index into [strengthIds], and how many of its five bars are lit: the
/// estimator's score (0 to 4, docs/security-reports.md section 5), the one the weak-password report uses, with one more bar
/// than the score once something is typed. A master password ([master]) shorter than [masterPasswordMinLength] is never called
/// more than "fair", whatever the estimator says: that rule stays on top of the score (`Abc1!` is guessed in no time).
/// [userInputs] are words the estimator counts as easy, such as a login's name. Before the data is loaded the five checks
/// stand in.
({int level, int bars}) passwordStrength(String password, {bool master = false, List<String> userInputs = const []}) {
  if (password.isEmpty) return (level: 0, bars: 0);
  final data = _strengthData;
  var level = data == null
      ? math.min(passwordScore(password).score, strengthIds.length - 1)
      : estimateStrength(password, userInputs: userInputs, data: data).score;
  if (master && !masterPasswordLongEnough(password)) level = math.min(level, 2);
  return (level: level, bars: level + 1);
}

/// [password]'s level in [strengthIds], as [passwordStrength] gives it.
int strengthLevel(String password, {bool master = false}) => passwordStrength(password, master: master).level;

/// The colour [password]'s strength is written in: faint when empty, the
/// error colour when very weak or weak, the warning colour when fair, the
/// accent above.
Color strengthColor(BuildContext context, String password, {bool master = false}) {
  if (password.isEmpty) return context.bmc.faint;
  final level = strengthLevel(password, master: master);
  return level <= 1
      ? context.palette.error
      : level == 2
      ? context.palette.warning
      : context.bmc.accentText;
}

/// Five bars that fill with [password]'s score in its colour, each a little
/// after the one before, and its strength in words beside them, read out as
/// it changes.
class PasswordStrengthBar extends StatelessWidget {
  const PasswordStrengthBar({super.key, required this.password, this.master = false});

  final String password;

  /// A master password: under twelve characters it is never more than "fair".
  final bool master;

  @override
  Widget build(BuildContext context) {
    final b = context.bmc;
    final score = passwordStrength(password, master: master).bars;
    final color = strengthColor(context, password, master: master);
    final reduced = Motion.reduced(context);
    return Row(
      children: [
        for (var i = 0; i < 5; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: i < score ? color : b.line2),
              // .35s, each bar 40ms after the one before
              duration: reduced ? Duration.zero : Duration(milliseconds: 350 + i * 40),
              curve: Interval(i * 40 / (350 + i * 40), 1, curve: Ease.css),
              builder: (context, color, _) => Container(
                height: 5,
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
              ),
            ),
          ),
        ],
        const SizedBox(width: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 92),
          child: Semantics(
            liveRegion: true,
            child: AnimatedDefaultTextStyle(
              duration: reduced ? Duration.zero : const Duration(milliseconds: 300),
              style: TextStyle(fontFamily: fontSans, fontSize: 13, fontWeight: FontWeight.w600, color: color),
              child: Text(
                password.isEmpty ? '' : context.t(strengthIds[strengthLevel(password, master: master)]),
                textAlign: TextAlign.right,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
