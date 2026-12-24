# Changelog

## [0.2.1](https://github.com/Arsslensoft/Klavidor/compare/v0.2.0...v0.2.1) (2026-12-24)


### Bug Fixes

* **android:** use the app id com.arsslensoft.klavidor ([#88](https://github.com/Arsslensoft/Klavidor/issues/88)) ([d822707](https://github.com/Arsslensoft/Klavidor/commit/d8227075d467d0037ccc905fe08a2cc3e49d139d))

## [0.2.0](https://github.com/Arsslensoft/Klavidor/compare/v0.1.0...v0.2.0) (2026-12-24)


### Features

* **mobile:** drop the glossy metal look from the icon ([#77](https://github.com/Arsslensoft/Klavidor/issues/77)) ([83bf3ab](https://github.com/Arsslensoft/Klavidor/commit/83bf3abd86f767756d1e2705e9fe69d3e8ffde45))
* **mobile:** put passwords first and close the release audit's findings ([#75](https://github.com/Arsslensoft/Klavidor/issues/75)) ([1f75094](https://github.com/Arsslensoft/Klavidor/commit/1f7509474f2659aa7be5d20582e251b50fccbaea))
* **mobile:** rename the app to Klavidor ([#86](https://github.com/Arsslensoft/Klavidor/issues/86)) ([8e3f538](https://github.com/Arsslensoft/Klavidor/commit/8e3f5385f4efdcd31be7cb0d01d7bdf80ec1ba8a))
* **vault:** say who an invitation to a space is from ([#84](https://github.com/Arsslensoft/Klavidor/issues/84)) ([2e7803d](https://github.com/Arsslensoft/Klavidor/commit/2e7803dc3b809ab18bdc8bf09d4ff7bc3e09cf06))


### Bug Fixes

* **android:** let r8 shrink the store build without ml kit's other scripts ([#74](https://github.com/Arsslensoft/Klavidor/issues/74)) ([621e1af](https://github.com/Arsslensoft/Klavidor/commit/621e1af31a052278a94afc714f43c6dde1ea3377))
* **ci:** accept the agpl text in the licence check ([#69](https://github.com/Arsslensoft/Klavidor/issues/69)) ([18db668](https://github.com/Arsslensoft/Klavidor/commit/18db668cdcffab23a04faac3a0fd1432a99d96a3))
* **ci:** let dependabot and renovate pull requests merge by themselves ([#76](https://github.com/Arsslensoft/Klavidor/issues/76)) ([df339c0](https://github.com/Arsslensoft/Klavidor/commit/df339c0c478b30ad432583e71f4a36d593cfa841))
* **ci:** let the Swift scan run its build script ([#83](https://github.com/Arsslensoft/Klavidor/issues/83)) ([2f5550e](https://github.com/Arsslensoft/Klavidor/commit/2f5550e382d5b98e424e0badf4280f414b1826e8))
* **mobile:** faults found in a phone test of the newest app ([#82](https://github.com/Arsslensoft/Klavidor/issues/82)) ([ff4a6dd](https://github.com/Arsslensoft/Klavidor/commit/ff4a6ddf50451ba0892f165505c45d11d3470cbb))
* **sync:** fix the ship audit's findings in the app ([#78](https://github.com/Arsslensoft/Klavidor/issues/78)) ([bef9cea](https://github.com/Arsslensoft/Klavidor/commit/bef9cea230312a95217ec350b893782749acaec7))


### Documentation

* **repo:** add a privacy policy for the store listings ([#71](https://github.com/Arsslensoft/Klavidor/issues/71)) ([71009fa](https://github.com/Arsslensoft/Klavidor/commit/71009fab5a0ed5203bf2f76c93844f33e49ccaca))

## 0.1.0 (2026-12-21)


### ⚠ BREAKING CHANGES

* drop Vaultwarden sync, keep Move from Vaultwarden ([#31](https://github.com/Arsslensoft/Kemlock/issues/31))

### Features

* add the Trash, item history, imports, passkeys in spaces and account management ([#38](https://github.com/Arsslensoft/Kemlock/issues/38)) ([acb9912](https://github.com/Arsslensoft/Kemlock/commit/acb9912b7b8ee98217cfd9ee3345fff05dc5f2de))
* **android:** receive pushes through UnifiedPush ([#14](https://github.com/Arsslensoft/Kemlock/issues/14)) ([98d52e0](https://github.com/Arsslensoft/Kemlock/commit/98d52e087ccaaed2aae574b16c3a9994116205b8))
* drop Vaultwarden sync, keep Move from Vaultwarden ([#31](https://github.com/Arsslensoft/Kemlock/issues/31)) ([9c42214](https://github.com/Arsslensoft/Kemlock/commit/9c422145bda810d19f8a9bc33e5edee85dd582aa))
* **keys:** add Category 5 post-quantum keys, Key Health, and crypto warnings ([#30](https://github.com/Arsslensoft/Kemlock/issues/30)) ([44a65e8](https://github.com/Arsslensoft/Kemlock/commit/44a65e87451a9f6703eac9d64bf24f8c585c330d))
* **security:** add the Security hub and its reports, and call backup codes Recovery codes ([#33](https://github.com/Arsslensoft/Kemlock/issues/33)) ([e1c55ae](https://github.com/Arsslensoft/Kemlock/commit/e1c55ae1f5d3c24ccd4ac955de693bbf7a2f1977))
* **security:** add the security report of a space and change-password requests ([#34](https://github.com/Arsslensoft/Kemlock/issues/34)) ([d800bfc](https://github.com/Arsslensoft/Kemlock/commit/d800bfc862f1c71d8745c18ec776c6c8b7c2f8b5))
* **sync:** answer every Kemlock Server second step in flutter ([#23](https://github.com/Arsslensoft/Kemlock/issues/23)) ([ab71f9f](https://github.com/Arsslensoft/Kemlock/commit/ab71f9fdf5ce47b5c1beb7c2e0823af004f2eb68))
* **vault:** custom fields, item links, file items and contacts from the new item format ([#19](https://github.com/Arsslensoft/Kemlock/issues/19)) ([e2f6092](https://github.com/Arsslensoft/Kemlock/commit/e2f609298c065409afb24f83a549efc96b5d0078))


### Bug Fixes

* **ci:** retry the Flutter clone and the gitleaks download ([#46](https://github.com/Arsslensoft/Kemlock/issues/46)) ([667c74a](https://github.com/Arsslensoft/Kemlock/commit/667c74acecff3788e68b2ef0a9eb506157a41467))
* **ci:** write gradlew before the lockfile refresh runs it ([#51](https://github.com/Arsslensoft/Kemlock/issues/51)) ([19494a4](https://github.com/Arsslensoft/Kemlock/commit/19494a49c7e777b6adb0ab05106e4d2817880768))
* close 2026-11-29 mobile security audit findings and pin kemlock-core 7ce19e9 ([#29](https://github.com/Arsslensoft/Kemlock/issues/29)) ([b495b54](https://github.com/Arsslensoft/Kemlock/commit/b495b54c5783f33f56eda2a3d84a86db57558f3b))
* close the 2026-12-19 app audit findings ([#53](https://github.com/Arsslensoft/Kemlock/issues/53)) ([8be096c](https://github.com/Arsslensoft/Kemlock/commit/8be096cc307c4e733895faa40a3298aca96b7801))
* handle a missing sync file, send fresh proofs and pin Kemlock-core 6ef185d ([#54](https://github.com/Arsslensoft/Kemlock/issues/54)) ([a813c04](https://github.com/Arsslensoft/Kemlock/commit/a813c0491e48904485eaa380f9c0ba1913beb98f))
* **release:** start release-please at 0.1.0, not 1.0.0 ([#66](https://github.com/Arsslensoft/Kemlock/issues/66)) ([b04b077](https://github.com/Arsslensoft/Kemlock/commit/b04b077db44abd10ecafeabacdfce1d380b451fa))
* **security:** clear the code-scanning alerts ([#12](https://github.com/Arsslensoft/Kemlock/issues/12)) ([8e5fea3](https://github.com/Arsslensoft/Kemlock/commit/8e5fea3abfae523b01041d136226140023bb87fd))
* **security:** make OSV-Scanner read its config again, and skip lint's Guava ([#39](https://github.com/Arsslensoft/Kemlock/issues/39)) ([c63d796](https://github.com/Arsslensoft/Kemlock/commit/c63d7964282fb1b5d9a08c1259893221125f6cf6))
