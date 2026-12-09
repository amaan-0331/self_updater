import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:self_updater/self_updater.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

/// Stands in for Shorebird: patch [current] running, [status] from a check.
class FakeShorebird implements ShorebirdUpdater {
  FakeShorebird({this.isAvailable = true, this.current, this.status = UpdateStatus.upToDate});

  @override
  final bool isAvailable;
  int? current;
  UpdateStatus status;
  int updates = 0;

  @override
  Future<Patch?> readCurrentPatch() async => current == null ? null : Patch(number: current!);

  @override
  Future<Patch?> readNextPatch() async => null;

  @override
  Future<UpdateStatus> checkForUpdate({UpdateTrack? track}) async => status;

  @override
  Future<void> update({UpdateTrack? track}) async => updates++;
}

/// Fails the test if anything asks Shorebird anything.
class UntouchableShorebird implements ShorebirdUpdater {
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('Shorebird was used: ${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('self_updater');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Map<String, Object?> info;
  Map<String, Object?>? marker;
  late List<MethodCall> calls;
  late Directory downloads;
  late List<Map<String, Object?>> releases;
  late int releasesStatus;
  late List<http.BaseRequest> requests;

  Map<String, Object?> releaseJson(String tag, {String? apk, String body = '- notes', int size = 4}) => {
    'tag_name': tag,
    'body': body,
    'draft': false,
    'prerelease': false,
    'assets': [
      if (apk != null) {'name': apk, 'browser_download_url': 'https://dl.example/$apk', 'size': size},
    ],
  };

  final client = MockClient((req) async {
    requests.add(req);
    if (req.url.host == 'api.github.com') return http.Response(jsonEncode(releases), releasesStatus);
    return http.Response.bytes([1, 2, 3, 4], 200);
  });

  SelfUpdater make({
    ShorebirdUpdater? shorebird,
    bool apkInstalls = true,
    bool patches = true,
    String tagPrefix = 'v',
    String apkAsset = 'myapp-{version}.apk',
    UpdatedNotification? notification,
  }) => SelfUpdater(
    repo: 'someone/myapp',
    apkAsset: apkAsset,
    appName: 'MyApp',
    tagPrefix: tagPrefix,
    apkInstalls: apkInstalls,
    patches: patches,
    updatedNotification: notification,
    httpClient: client,
    shorebird: shorebird ?? FakeShorebird(isAvailable: false),
  );

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    downloads = Directory.systemTemp.createTempSync('self_updater_test');
    info = {
      'versionName': '1.0.0',
      'versionCode': 10,
      'sdk': 34,
      'installer': null,
      'installDeclared': true,
      'canInstall': true,
      'selfInstalled': false,
      'downloadDir': downloads.path,
    };
    marker = null;
    calls = [];
    requests = [];
    releasesStatus = 200;
    releases = [
      releaseJson('v1.1.0', apk: 'myapp-1.1.0.apk', body: '- One one\n\n## Patch 1\n\n- Fix'),
      releaseJson(
        'v1.0.0',
        apk: 'myapp-1.0.0.apk',
        body: '- One\n\n## Patch 1\n\n- Early fix\n\n## Patch 2\n\n- Later fix',
      ),
      releaseJson('notes-v9.0.0', apk: 'notes-9.0.0.apk'),
      {...releaseJson('v2.0.0', apk: 'myapp-2.0.0.apk'), 'draft': true},
      {...releaseJson('v1.5.0', apk: 'myapp-1.5.0.apk'), 'prerelease': true},
    ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'info':
          return info;
        case 'askNotifications':
          return true;
        case 'takeMarker':
          final m = marker;
          marker = null;
          return m;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    downloads.deleteSync(recursive: true);
  });

  group('load', () {
    test('reads what is installed', () async {
      final u = make(shorebird: FakeShorebird(current: 3));
      await u.load();
      expect(u.version, '1.0.0');
      expect(u.installed?.buildNumber, 10);
      expect(u.patch, 3);
      expect(u.label, 'MyApp 1.0.0 · patch 3');
      expect(u.apkInstallsState, ApkInstalls.on);
      expect(u.justUpdated, isNull);
    });

    test('turns APK installs off for store installs, and when the app says so', () async {
      info['installer'] = 'com.android.vending';
      expect((make()..load()).apkInstallsState, ApkInstalls.unsupported);
      final play = make();
      await play.load();
      expect(play.apkInstallsState, ApkInstalls.fromStore);

      info['installer'] = 'org.fdroid.fdroid';
      final fdroid = make();
      await fdroid.load();
      expect(fdroid.apkInstallsState, ApkInstalls.fromStore);

      info['installer'] = 'com.google.android.packageinstaller';
      final off = make(apkInstalls: false);
      await off.load();
      expect(off.apkInstallsState, ApkInstalls.turnedOff);
    });

    test('needs the install permission in the manifest and Android 8', () async {
      info['installDeclared'] = false;
      final u = make();
      await u.load();
      expect(u.apkInstallsState, ApkInstalls.notDeclared);

      info['sdk'] = 25;
      final old = make();
      await old.load();
      expect(old.apkInstallsState, ApkInstalls.unsupported);
    });

    test('knows the app itself installed it', () async {
      info['installer'] = 'dev.example.myapp';
      info['selfInstalled'] = true;
      final u = make();
      await u.load();
      expect(u.silent, isTrue);
      expect(u.apkInstallsState, ApkInstalls.on);
    });

    test('is off everywhere but Android', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final u = make();
      await u.check();
      expect(u.apkInstallsState, ApkInstalls.unsupported);
      expect(u.hasUpdate, isFalse);
      expect(calls, isEmpty);
      expect(requests, isEmpty);
    });
  });

  group('justUpdated', () {
    Map<String, Object?> mark(String kind, {int code = 9, int? patch, Duration ago = const Duration(minutes: 1)}) => {
      'kind': kind,
      'at': DateTime.now().subtract(ago).millisecondsSinceEpoch,
      'versionName': '0.9.0',
      'versionCode': code,
      'patch': patch,
    };

    test('after an APK this app installed', () async {
      marker = mark('apk', patch: 2);
      final u = make();
      await u.load();
      expect(u.justUpdated?.patched, isFalse);
      expect(u.justUpdated?.fromVersion, '0.9.0');
      expect(u.justUpdated?.fromPatch, 2);
      expect(u.justUpdated?.version, '1.0.0');
      expect(calls.map((c) => c.method), contains('takeMarker'));
    });

    test('not when the install didn\'t happen, or long ago', () async {
      marker = mark('apk', code: 10);
      final same = make();
      await same.load();
      expect(same.justUpdated, isNull);

      marker = mark('apk', ago: const Duration(days: 2));
      final old = make();
      await old.load();
      expect(old.justUpdated, isNull);
    });

    test('after a patch', () async {
      marker = mark('patch', code: 10, patch: 1);
      final u = make(shorebird: FakeShorebird(current: 2));
      await u.load();
      expect(u.justUpdated?.patched, isTrue);
      expect(u.justUpdated?.fromPatch, 1);
      expect(u.justUpdated?.patch, 2);

      marker = mark('patch', code: 10, patch: 2);
      final same = make(shorebird: FakeShorebird(current: 2));
      await same.load();
      expect(same.justUpdated, isNull);
    });
  });

  group('check', () {
    test('offers the newest release with its notes and the patches in between', () async {
      final u = make(shorebird: FakeShorebird(current: 1));
      await u.check();
      expect(u.phase, UpdatePhase.idle);
      expect(u.error, isNull);
      expect(u.release?.version, '1.1.0');
      expect(u.release?.apk?.name, 'myapp-1.1.0.apk');
      expect(u.hasUpdate, isTrue);
      expect([for (final c in u.changes) c.title], ['1.1.0', '1.0.0 · patch 2']);
      expect(requests.single.url.toString(), 'https://api.github.com/repos/someone/myapp/releases?per_page=30');
    });

    test('reads another app\'s releases in the same repository by its prefix', () async {
      info['versionName'] = '8.0.0';
      final u = make(tagPrefix: 'notes-v', apkAsset: 'notes-{version}.apk');
      await u.check();
      expect(u.release?.version, '9.0.0');
      expect(u.release?.apk?.name, 'notes-9.0.0.apk');
    });

    test('from a store, only patches: no APK, but their notes', () async {
      info['installer'] = 'com.android.vending';
      final u = make(shorebird: FakeShorebird(current: 1, status: UpdateStatus.outdated));
      await u.check();
      expect(u.release, isNull);
      expect(u.patchAvailable, isTrue);
      expect([for (final c in u.changes) c.title], ['1.0.0 · patch 2']);
    });

    test('nothing to offer when up to date', () async {
      info['versionName'] = '1.1.0';
      final u = make();
      await u.check();
      expect(u.hasUpdate, isFalse);
      expect(u.changes, isEmpty);
    });

    test('with only a patch waiting, its notes', () async {
      info['versionName'] = '1.1.0';
      final u = make(shorebird: FakeShorebird(status: UpdateStatus.outdated));
      await u.check();
      expect(u.release, isNull);
      expect([for (final c in u.changes) c.title], ['1.1.0 · patch 1']);
    });

    test('a repository without releases is no error', () async {
      releasesStatus = 404;
      final u = make();
      await u.check();
      expect(u.phase, UpdatePhase.idle);
      expect(u.hasUpdate, isFalse);
    });

    test('a failed check leaves an error', () async {
      releasesStatus = 500;
      final u = make();
      await u.check();
      expect(u.phase, UpdatePhase.failed);
      expect(u.error, 'Couldn\'t check for updates: GitHub answered 500');
    });
  });

  group('install', () {
    test('asks for the install permission first', () async {
      info['canInstall'] = false;
      final u = make();
      await u.check();
      await u.install();
      expect(u.phase, UpdatePhase.needsPermission);
      expect(calls.map((c) => c.method), contains('openInstallSettings'));
      expect(calls.map((c) => c.method), isNot(contains('install')));
    });

    test('downloads the APK and hands it to Android', () async {
      final u = make(shorebird: FakeShorebird(current: 2));
      await u.check();
      File(p(downloads, 'myapp-1.0.0.apk')).writeAsStringSync('old');
      await u.install();
      expect(u.phase, UpdatePhase.installing);
      final install = calls.lastWhere((c) => c.method == 'install');
      final path = p(downloads, 'myapp-1.1.0.apk');
      expect(install.arguments, {'path': path, 'appName': 'MyApp', 'patch': 2, 'notification': null});
      // No notification by default, so no permission request either.
      expect(calls.map((c) => c.method), isNot(contains('askNotifications')));
      expect(File(path).readAsBytesSync(), [1, 2, 3, 4]);
      expect(File(p(downloads, 'myapp-1.0.0.apk')).existsSync(), isFalse);
      expect(requests.last.url.toString(), 'https://dl.example/myapp-1.1.0.apk');
    });

    test('an opted-in notification asks for the permission and goes with the install', () async {
      const notification = UpdatedNotification(
        title: '{app} is now {version}',
        banner: false,
        sound: false,
        badge: false,
        lockScreen: LockScreen.hideText,
        icon: 'ic_stat_updated',
        color: Color(0xFF00897B),
        channelId: 'updates_v2',
      );
      final u = make(notification: notification);
      await u.check();
      await u.install();
      final methods = calls.map((c) => c.method).toList();
      expect(methods.indexOf('askNotifications'), lessThan(methods.indexOf('install')));
      expect((calls.last.arguments as Map)['notification'], {
        'title': '{app} is now {version}',
        'text': 'Tap to open',
        'banner': false,
        'sound': false,
        'vibrate': true,
        'badge': false,
        'lockScreen': 'hideText',
        'icon': 'ic_stat_updated',
        'color': 0xFF00897B,
        'channelId': 'updates_v2',
        'channelName': 'App updates',
        'channelDescription': null,
      });
    });

    test('the app can ask for the notification permission itself', () async {
      final u = make(notification: const UpdatedNotification(requestPermission: false));
      await u.check();
      await u.install();
      expect(calls.map((c) => c.method), isNot(contains('askNotifications')));
      expect((calls.last.arguments as Map)['notification'], isNotNull);
      expect(await u.requestNotificationPermission(), isTrue);
      expect(calls.last.method, 'askNotifications');
    });

    test('a short download fails', () async {
      releases = [releaseJson('v1.1.0', apk: 'myapp-1.1.0.apk', size: 99)];
      final u = make();
      await u.check();
      await u.install();
      expect(u.phase, UpdatePhase.failed);
      expect(u.error, 'Download was cut short');
    });

    test('follows what Android reports', () async {
      final u = make();
      Future<void> report(String status, [String? message]) => messenger.handlePlatformMessage(
        'self_updater',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('installStatus', {'status': status, 'message': message}),
        ),
        (_) {},
      );
      await report('confirm');
      expect(u.phase, UpdatePhase.confirming);
      await report('cancelled');
      expect(u.phase, UpdatePhase.failed);
      expect(u.error, 'The update was cancelled');
      await report('failed', 'INSTALL_FAILED_UPDATE_INCOMPATIBLE');
      expect(u.error, 'INSTALL_FAILED_UPDATE_INCOMPATIBLE');
      u.dispose();
    });
  });

  test('applyPatch downloads the patch and restarts', () async {
    final shorebird = FakeShorebird(current: 1, status: UpdateStatus.outdated);
    final u = make(shorebird: shorebird);
    await u.check();
    expect(u.patchAvailable, isTrue);
    await u.applyPatch();
    expect(shorebird.updates, 1);
    expect(calls.last.method, 'restart');
    expect(calls.last.arguments, {'patch': 1});
  });

  test('with patches off, Shorebird is never touched and APKs still work', () async {
    final u = make(shorebird: UntouchableShorebird(), patches: false);
    await u.check();
    expect(u.patchesSupported, isFalse);
    expect(u.patch, isNull);
    expect(u.release?.version, '1.1.0');
    await u.install();
    expect(calls.last.method, 'install');
  });

  test('a downloaded patch only needs the restart', () async {
    final shorebird = FakeShorebird(current: 1, status: UpdateStatus.restartRequired);
    final u = make(shorebird: shorebird);
    await u.check();
    await u.applyPatch();
    expect(shorebird.updates, 0);
    expect(calls.last.method, 'restart');
  });
}

String p(Directory dir, String name) => '${dir.path}/$name';
