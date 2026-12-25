import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// The app's icon: a white K with a keyhole cut into its stem, on blue, the
/// same as on the home screen. It is decoration, so screen readers skip it.
///
/// It is drawn from `assets/brand/`, where `tool/icons/build_svgs.mjs` writes it.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 22});

  final double size;

  static const asset = 'assets/brand/kemlock-icon.svg';

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SvgPicture.asset(asset, width: size, height: size),
    );
  }
}

/// The Klavidor wordmark: the keyhole K, then "lavidor" in plain light letters
/// on the dark theme and gunmetal on the light one. [label] is what screen readers say.
class BrandWordmark extends StatelessWidget {
  const BrandWordmark({super.key, this.height = 24, required this.label});

  final double height;
  final String label;

  static const darkAsset = 'assets/brand/klavidor-wordmark-dark.svg';
  static const lightAsset = 'assets/brand/klavidor-wordmark-light.svg';

  @override
  Widget build(BuildContext context) {
    return SvgPicture.asset(context.palette.isDark ? darkAsset : lightAsset, height: height, semanticsLabel: label);
  }
}
