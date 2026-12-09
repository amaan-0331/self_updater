import 'package:flutter_test/flutter_test.dart';
import 'package:self_updater/src/release.dart';

void main() {
  test('isNewer compares versions part by part', () {
    expect(isNewer('0.4.1', '0.4.0'), isTrue);
    expect(isNewer('0.10.0', '0.9.9'), isTrue);
    expect(isNewer('1.0.0', '0.99.0'), isTrue);
    expect(isNewer('0.4.0', '0.4.0'), isFalse);
    expect(isNewer('0.4.0', '0.4.1'), isFalse);
    expect(isNewer('0.4.1+18', '0.4.0'), isTrue);
    expect(isNewer('0.4.0+19', '0.4.0+18'), isFalse);
    expect(isNewer('1.0', '1.0.0'), isFalse);
    expect(isNewer('1.0.0.1', '1.0.0'), isTrue);
  });

  group('fromJson', () {
    Map<String, Object?> json(String tag, List<String> assets, {String body = 'Notes'}) => {
      'tag_name': tag,
      'body': body,
      'assets': [
        for (final a in assets) {'name': a, 'browser_download_url': 'https://x/$a', 'size': 1234},
      ],
    };

    test('finds the APK named by the pattern', () {
      final r = Release.fromJson(
        json('v0.5.0', ['other.txt', 'amn-0.5.0.apk']),
        tagPrefix: 'v',
        apkAsset: 'amn-{version}.apk',
      )!;
      expect(r.version, '0.5.0');
      expect(r.tag, 'v0.5.0');
      expect(r.notes, 'Notes');
      expect(r.apk?.name, 'amn-0.5.0.apk');
      expect(r.apk?.url, 'https://x/amn-0.5.0.apk');
      expect(r.apk?.size, 1234);
    });

    test('keeps a release without the APK, for its notes', () {
      final r = Release.fromJson(json('v0.5.0', ['amn-0.4.0.apk']), tagPrefix: 'v', apkAsset: 'amn-{version}.apk')!;
      expect(r.version, '0.5.0');
      expect(r.apk, isNull);
    });

    test('reads only tags with its prefix followed by a version', () {
      Release? read(String tag, String prefix) =>
          Release.fromJson(json(tag, []), tagPrefix: prefix, apkAsset: 'a-{version}.apk');
      expect(read('v1.2.0', 'v')?.version, '1.2.0');
      expect(read('diary-v1.2.0', 'diary-v')?.version, '1.2.0');
      expect(read('diary-v1.2.0', 'v'), isNull);
      expect(read('v1.2.0', 'diary-v'), isNull);
      expect(read('very-old', 'v'), isNull);
      expect(read('v1.2.0-beta', 'v'), isNull);
      expect(read('1.2.0', ''), isNotNull);
      expect(read('v1.2.0+7', 'v')?.version, '1.2.0+7');
    });
  });

  test('release notes become plain lines, without the Install section', () {
    const notes = Release(
      version: '0.4.2',
      tag: 'v0.4.2',
      notes: '''## New

- **Startup updates.** It asks when it starts.

## Changed

* Built with Flutter 3.50.

## Install

Download it below.
''',
    );
    expect(notes.summary, ['• Startup updates. It asks when it starts.', '• Built with Flutter 3.50.']);
  });

  test('patch sections are read by number and kept out of the release notes', () {
    const r = Release(
      version: '0.6.0',
      tag: 'v0.6.0',
      notes: '''## New

- Lines.

## Patch 2

- **Faster** People.
- Fixed a crash.

## patch 1

- Fixed dates.

## Install

Download it below.
''',
    );
    expect(r.summary, ['• Lines.']);
    expect(r.patches, {
      2: ['• Faster People.', '• Fixed a crash.'],
      1: ['• Fixed dates.'],
    });
  });

  group('changes', () {
    Release release(String version, {Map<int, String> patches = const {}, bool apk = true}) => Release(
      version: version,
      tag: 'v$version',
      apk: apk ? ApkAsset(name: 'amn-$version.apk', url: '', size: 0) : null,
      notes: [
        '- $version notes',
        for (final MapEntry(:key, :value) in patches.entries) '## Patch $key\n\n- $value',
        '## Install\n\nDownload it below.',
      ].join('\n\n'),
    );
    final all = [
      release('0.6.0', patches: {1: '0.6.0 fix'}),
      release('0.4.0', patches: {1: '0.4.0 fix'}),
      release('0.5.0', patches: {1: '0.5.0 fix one', 2: '0.5.0 fix two'}),
    ];
    List<String> titles(List<Change> changes) => [for (final c in changes) c.title];

    test('a new version brings every version and patch since the installed one', () {
      final changes = changesSince(all, version: '0.4.0', patch: 0, upTo: '0.6.0');
      expect(titles(changes), ['0.6.0', '0.5.0 · patch 2', '0.5.0 · patch 1', '0.5.0', '0.4.0 · patch 1']);
      expect(changes.first.lines, ['• 0.6.0 notes']);
      expect(changes[1].lines, ['• 0.5.0 fix two']);
    });

    test('patches already running are left out', () {
      expect(titles(changesSince(all, version: '0.5.0', patch: 1, upTo: '0.6.0')), ['0.6.0', '0.5.0 · patch 2']);
    });

    test('a patch brings only this version\'s newer patches', () {
      expect(titles(changesSince(all, version: '0.5.0', patch: 0)), ['0.5.0 · patch 2', '0.5.0 · patch 1']);
      expect(titles(changesSince(all, version: '0.5.0', patch: 2)), isEmpty);
      expect(titles(changesSince(all, version: '0.7.0', patch: 0)), isEmpty);
    });

    test('the newest installable release newer than the installed one is offered', () {
      expect(newestInstallable(all, after: '0.4.0')?.version, '0.6.0');
      expect(newestInstallable(all, after: '0.6.0'), isNull);
      expect(newestInstallable([...all, release('0.7.0', apk: false)], after: '0.4.0')?.version, '0.6.0');
    });

    test('a version without an APK still counts toward the notes', () {
      final withGap = [release('0.4.0'), release('0.5.0', apk: false), release('0.6.0')];
      expect(titles(changesSince(withGap, version: '0.4.0', patch: 0, upTo: '0.6.0')), ['0.6.0', '0.5.0']);
    });
  });
}
