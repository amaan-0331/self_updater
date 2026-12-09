import 'package:flutter/foundation.dart';

/// The APK attached to a [Release].
@immutable
class ApkAsset {
  const ApkAsset({required this.name, required this.url, required this.size});

  /// The file name, e.g. `myapp-1.2.0.apk`.
  final String name;

  /// Where GitHub serves it (`browser_download_url`).
  final String url;

  /// In bytes, or 0 if GitHub didn't say.
  final int size;
}

/// A published (not draft, not pre-release) GitHub release of this app.
///
/// Only releases whose tag is the app's tag prefix followed by a version (`v1.2.0` for prefix
/// `v`) are read, so two apps can publish from one repository with different prefixes.
@immutable
class Release {
  const Release({required this.version, required this.tag, required this.notes, this.apk});

  /// Reads one release from the GitHub API, or returns null if it isn't one of this app's:
  /// its tag doesn't start with [tagPrefix] followed by a version.
  ///
  /// [apkAsset] is the APK's file name with `{version}` in place of the version, e.g.
  /// `myapp-{version}.apk`. A release without that asset is still returned (its notes count),
  /// with a null [apk].
  static Release? fromJson(Map<String, Object?> json, {required String tagPrefix, required String apkAsset}) {
    final tag = json['tag_name'] as String? ?? '';
    if (!tag.startsWith(tagPrefix)) return null;
    final version = tag.substring(tagPrefix.length);
    if (!_version.hasMatch(version)) return null;
    final want = apkAsset.replaceAll('{version}', version);
    ApkAsset? apk;
    for (final a in (json['assets'] as List? ?? const []).cast<Map<String, Object?>>()) {
      final url = a['browser_download_url'] as String?;
      if (a['name'] == want && url != null) {
        apk = ApkAsset(name: want, url: url, size: (a['size'] as num?)?.toInt() ?? 0);
        break;
      }
    }
    return Release(version: version, tag: tag, notes: json['body'] as String? ?? '', apk: apk);
  }

  static final _version = RegExp(r'^\d+(\.\d+)*(\+[0-9A-Za-z.]+)?$');

  /// The version, e.g. `1.2.0`: the tag without its prefix.
  final String version;

  /// The git tag, e.g. `v1.2.0`.
  final String tag;

  /// The release notes as written on GitHub (markdown).
  final String notes;

  /// The installable APK, or null if this release doesn't have one.
  final ApkAsset? apk;

  /// The release notes as plain lines: no `## Install` section or anything after it, no
  /// `## Patch <n>` sections (see [patches]), no headings, no bold; list items start with `• `.
  List<String> get summary => _sections().release;

  /// Each Shorebird patch's notes on this version, as plain lines, by patch number: the release
  /// notes' `## Patch <n>` sections.
  Map<int, List<String>> get patches => _sections().patches;

  static final _patchHeading = RegExp(r'^##\s+Patch\s+(\d+)\s*$', caseSensitive: false);
  static final _install = RegExp(r'^##\s+Install', caseSensitive: false);
  static final _bullet = RegExp(r'^[-*]\s+');

  ({List<String> release, Map<int, List<String>> patches}) _sections() {
    final release = <String>[];
    final patches = <int, List<String>>{};
    var into = release;
    for (final raw in notes.split('\n')) {
      final line = raw.trim();
      if (_install.hasMatch(line)) break;
      final heading = _patchHeading.firstMatch(line);
      if (heading != null) {
        into = patches.putIfAbsent(int.parse(heading[1]!), () => []);
        continue;
      }
      if (line.isEmpty || line.startsWith('#')) continue;
      into.add(line.replaceFirst(_bullet, '• ').replaceAll('**', ''));
    }
    return (release: release, patches: patches);
  }

  @override
  String toString() => 'Release($tag)';
}

/// Something an update brings: a version's release notes, or one of its patches' notes.
@immutable
class Change {
  const Change(this.version, this.lines, {this.patch});

  final String version;

  /// The Shorebird patch number, or null for the version's own release notes.
  final int? patch;

  /// Plain lines, list items starting with `• `.
  final List<String> lines;

  /// `1.2.0`, or `1.2.0 · patch 3`. Put the app's name in front if you like.
  String get title => patch == null ? version : '$version · patch $patch';

  @override
  String toString() => title;
}

/// Whether version [a] (`0.4.1`) is newer than [b] (`0.4.0`). Build numbers (`+18`) are
/// ignored; missing parts count as 0.
bool isNewer(String a, String b) {
  List<int> parts(String v) => v.split('+').first.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final x = parts(a), y = parts(b);
  final n = x.length > y.length ? x.length : y.length;
  for (var i = 0; i < n; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

bool _same(String a, String b) => !isNewer(a, b) && !isNewer(b, a);

/// The newest of [releases] with an APK that is newer than [after], if any.
Release? newestInstallable(Iterable<Release> releases, {required String after}) {
  Release? best;
  for (final r in releases) {
    if (r.apk != null && isNewer(r.version, after) && (best == null || isNewer(r.version, best.version))) best = r;
  }
  return best;
}

/// What updating from [version] with [patch] running brings, newest first.
///
/// Going to version [upTo], that's each version after [version] up to [upTo], with the patches
/// of the versions in between (their fixes are in the newer versions too), and this version's
/// patches after [patch]. [upTo]'s own patches aren't included: they're offered once [upTo]
/// runs. Without [upTo], only a patch is waiting, and it brings this version's patches after
/// [patch] (a Shorebird patch holds all the patches before it).
List<Change> changesSince(Iterable<Release> releases, {required String version, required int patch, String? upTo}) {
  final sorted = releases.toList()
    ..sort((a, b) => isNewer(a.version, b.version) ? -1 : (isNewer(b.version, a.version) ? 1 : 0));
  List<Change> patchesOf(Release r, {int after = 0}) => [
    for (final e in (r.patches.entries.where((e) => e.key > after).toList()..sort((a, b) => b.key - a.key)))
      Change(r.version, e.value, patch: e.key),
  ];
  final out = <Change>[];
  for (final r in sorted) {
    if (_same(r.version, version)) {
      out.addAll(patchesOf(r, after: patch));
    } else if (upTo != null && isNewer(r.version, version) && !isNewer(r.version, upTo)) {
      if (!_same(r.version, upTo)) out.addAll(patchesOf(r));
      out.add(Change(r.version, r.summary));
    }
  }
  return out;
}
