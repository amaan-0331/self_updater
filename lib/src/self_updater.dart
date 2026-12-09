import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'release.dart';
import 'updated_notification.dart';

/// What a [SelfUpdater] is doing.
enum UpdatePhase {
  idle,
  checking,

  /// [SelfUpdater.install] opened Android's "Install unknown apps" setting for this app. Call
  /// [SelfUpdater.install] again once the person is back.
  needsPermission,
  downloading,
  installing,

  /// Android is showing its install confirmation.
  confirming,

  /// Downloading a Shorebird patch; the app restarts when it's ready.
  patching,

  /// Something went wrong; see [SelfUpdater.error].
  failed,
}

/// Whether [SelfUpdater] can install APKs from GitHub Releases, and if not, why.
enum ApkInstalls {
  /// It can.
  on,

  /// The app turned them off (`apkInstalls: false`).
  turnedOff,

  /// The app was installed by a store (Play, F-Droid…), which keeps it up to date instead.
  /// Shorebird patches still work.
  fromStore,

  /// The app's manifest doesn't ask for `android.permission.REQUEST_INSTALL_PACKAGES`.
  notDeclared,

  /// Not Android, or Android older than 8.0.
  unsupported,
}

/// What's installed, read by [SelfUpdater.load].
@immutable
class Installed {
  const Installed({
    required this.version,
    required this.buildNumber,
    required this.patch,
    required this.installer,
    required this.selfInstalled,
  });

  /// The version name, e.g. `1.2.0`.
  final String? version;

  /// The Android version code.
  final int? buildNumber;

  /// The Shorebird patch running, or null for none.
  final int? patch;

  /// The package that installed this app (e.g. `com.android.vending` for Play), or null if
  /// Android doesn't know (adb, some file managers).
  final String? installer;

  /// This app installed its own current version, so Android usually won't ask to confirm the
  /// next update.
  final bool selfInstalled;
}

/// How the app got here, when it updated itself on its last run. See [SelfUpdater.justUpdated].
@immutable
class JustUpdated {
  const JustUpdated({
    required this.patched,
    required this.fromVersion,
    required this.fromPatch,
    required this.version,
    required this.patch,
  });

  /// True for a Shorebird patch, false for a new APK.
  final bool patched;

  final String? fromVersion;
  final int? fromPatch;

  /// What runs now.
  final String? version;
  final int? patch;

  @override
  String toString() => 'JustUpdated($fromVersion+$fromPatch → $version+$patch)';
}

/// Keeps a sideloaded Android app up to date from GitHub Releases, without a store.
///
/// Two parts, each of which can be off:
///
/// - **APK installs**: a newer release's APK is downloaded and installed over the app with
///   Android's PackageInstaller. The first update asks the person to confirm; after that the app
///   is its own installer and Android usually doesn't ask again. The app reopens afterwards.
///   Off when the app came from a store ([ApkInstalls.fromStore]).
/// - **Shorebird patches**: Dart-only changes, applied when the app asks ([applyPatch]); the app
///   restarts to run them.
///
/// Headless: it holds state and notifies listeners; the app draws its own UI and decides when to
/// [check]. Make one per app and keep it for the app's lifetime.
class SelfUpdater extends ChangeNotifier {
  SelfUpdater({
    required this.repo,
    required this.apkAsset,
    required this.appName,
    this.tagPrefix = 'v',
    this.apkInstalls = true,
    this.patches = true,
    this.patchTrack,
    this.storeInstallers = defaultStoreInstallers,
    this.releasesToRead = 30,
    this.updatedNotification,
    http.Client? httpClient,
    ShorebirdUpdater? shorebird,
  }) : assert(RegExp(r'^[\w.-]+/[\w.-]+$').hasMatch(repo), 'repo must be "owner/name"'),
       assert(apkAsset.contains('{version}'), 'apkAsset must contain {version}'),
       _http = httpClient,
       _injectedShorebird = shorebird {
    _channel.setMethodCallHandler(_onNative);
  }

  /// The GitHub repository its releases are published to, as `owner/name`. It must be public.
  final String repo;

  /// The APK's file name on each release, with `{version}` in place of the version, e.g.
  /// `myapp-{version}.apk`.
  final String apkAsset;

  /// The app's name, for [label] and the `{app}` in [updatedNotification].
  final String appName;

  /// What starts this app's release tags. A tag is the prefix followed by the version: `v1.2.0`
  /// for `v`. Give two apps in one repository different prefixes (`notes-v`, `diary-v`).
  final String tagPrefix;

  /// Whether to look for and install APKs. Even when true, they're off for store installs and
  /// some others: see [apkInstallsState].
  final bool apkInstalls;

  /// The notification to show after an APK update, in case Android won't let the app reopen
  /// itself. Null (the default) for none: then the notification permission isn't asked for
  /// either.
  final UpdatedNotification? updatedNotification;

  /// Whether to look for and apply Shorebird patches. Off by itself when the app isn't built
  /// with Shorebird (and in debug builds). Apps that don't use Shorebird at all pass false.
  final bool patches;

  /// The Shorebird track to read patches from; stable by default.
  final UpdateTrack? patchTrack;

  /// Installers that count as a store: when one of these installed the app, APK installs are
  /// off. See [defaultStoreInstallers].
  final Set<String> storeInstallers;

  /// How many of the repository's newest releases to read. Release notes of versions older
  /// than these aren't shown. Raise it if several apps share the repository.
  final int releasesToRead;

  /// Google Play, F-Droid and its common clients, Aurora Store (which installs Play builds),
  /// and the Amazon, Samsung and Huawei stores.
  static const defaultStoreInstallers = {
    'com.android.vending',
    'com.google.android.feedback',
    'org.fdroid.fdroid',
    'org.fdroid.basic',
    'com.looker.droidify',
    'com.machiav3lli.fdroid',
    'com.aurora.store',
    'com.amazon.venezia',
    'com.sec.android.app.samsungapps',
    'com.huawei.appmarket',
  };

  static const _channel = MethodChannel('self_updater');

  final http.Client? _http;
  final ShorebirdUpdater? _injectedShorebird;

  /// Made only when [patches] is on: in an app built without Shorebird, making it prints
  /// Shorebird's "unavailable" banner.
  late final ShorebirdUpdater _shorebird = _injectedShorebird ?? ShorebirdUpdater();
  Future<void>? _loading;
  bool _checking = false;
  bool _patchDownloaded = false;
  bool _disposed = false;

  /// What's installed. Null until [load] (or [check]) has run.
  Installed? installed;

  /// Whether APK installs are possible here. [ApkInstalls.unsupported] until [load] has run.
  ApkInstalls apkInstallsState = ApkInstalls.unsupported;

  /// Set when this run is the first after an update this app installed (an APK or a Shorebird
  /// patch), so the app can say so. Read by [load]; stays set for the rest of this run.
  JustUpdated? justUpdated;

  /// The newest release on GitHub with an APK that's newer than what's installed, if there is
  /// one and [apkInstallsState] is [ApkInstalls.on].
  Release? release;

  /// A Shorebird patch for this version that isn't running yet.
  bool patchAvailable = false;

  /// What the waiting update brings that this install doesn't have, newest first: the notes of
  /// every newer version up to [release], and of the patches in between. With only a patch
  /// waiting, the notes of this version's patches after the running one.
  ///
  /// Patch notes are the `## Patch <n>` sections of the version's release notes.
  List<Change> changes = const [];

  UpdatePhase phase = UpdatePhase.idle;

  /// Download progress from 0 to 1, while [phase] is [UpdatePhase.downloading].
  double? progress;

  /// Why the last check or update failed.
  String? error;

  String? get version => installed?.version;
  int? get patch => installed?.patch;

  /// Whether Android will probably install the next APK without asking (it may still ask).
  bool get silent => installed?.selfInstalled ?? false;

  /// Whether Shorebird patches can be checked for in this build.
  bool get patchesSupported => patches && _shorebird.isAvailable;

  bool get busy => const {UpdatePhase.downloading, UpdatePhase.installing, UpdatePhase.patching}.contains(phase);
  bool get hasUpdate => release != null || patchAvailable;

  /// `MyApp 1.2.0 · patch 3`.
  String get label => [appName, ?version, if (patch != null) '· patch $patch'].join(' ');

  /// Reads what's installed, whether APK installs are possible, and [justUpdated]. No network.
  /// [check] calls it first, so it's only needed to know these before the first check.
  Future<void> load() => _loading ??= _load().catchError((Object e) {
    _loading = null;
    throw e;
  });

  Future<void> _load() async {
    final patchNow = await _readPatch();
    if (!_isAndroid) {
      installed = Installed(version: null, buildNumber: null, patch: patchNow, installer: null, selfInstalled: false);
      apkInstallsState = ApkInstalls.unsupported;
      _notify();
      return;
    }
    final info = await _info();
    final installer = info['installer'] as String?;
    installed = Installed(
      version: info['versionName'] as String?,
      buildNumber: (info['versionCode'] as num?)?.toInt(),
      patch: patchNow,
      installer: installer,
      selfInstalled: info['selfInstalled'] == true,
    );
    apkInstallsState = switch (info) {
      _ when !apkInstalls => ApkInstalls.turnedOff,
      _ when installer != null && storeInstallers.contains(installer) => ApkInstalls.fromStore,
      {'sdk': final int sdk} when sdk < 26 => ApkInstalls.unsupported,
      {'installDeclared': false} => ApkInstalls.notDeclared,
      _ => ApkInstalls.on,
    };
    justUpdated = _readMarker(
      (await _channel.invokeMethod<Map<Object?, Object?>>('takeMarker'))?.cast<String, Object?>(),
    );
    _notify();
  }

  JustUpdated? _readMarker(Map<String, Object?>? m) {
    if (m == null) return null;
    final at = DateTime.fromMillisecondsSinceEpoch((m['at'] as num?)?.toInt() ?? 0);
    if (DateTime.now().difference(at) > const Duration(days: 1)) return null;
    final fromPatch = (m['patch'] as num?)?.toInt();
    final now = installed!;
    final updated = switch (m['kind']) {
      'apk' => (now.buildNumber ?? 0) > ((m['versionCode'] as num?)?.toInt() ?? 1 << 62),
      'patch' => now.patch != null && now.patch != fromPatch && m['versionCode'] == now.buildNumber,
      _ => false,
    };
    if (!updated) return null;
    return JustUpdated(
      patched: m['kind'] == 'patch',
      fromVersion: m['versionName'] as String?,
      fromPatch: fromPatch,
      version: now.version,
      patch: now.patch,
    );
  }

  /// Looks for a new release and a patch. Never throws: a failed check leaves [error] and
  /// [UpdatePhase.failed].
  Future<void> check() async {
    if (_checking || busy) return;
    _checking = true;
    error = null;
    _set(UpdatePhase.checking);
    try {
      await load();
      await _checkPatch();
      await _checkReleases();
      _set(UpdatePhase.idle);
    } catch (e) {
      error = 'Couldn\'t check for updates: ${_short(e)}';
      _set(UpdatePhase.failed);
    } finally {
      _checking = false;
    }
  }

  /// Downloads [release]'s APK and asks Android to install it. Android stops the app to replace
  /// it, and the app opens again afterwards.
  ///
  /// If the app may not install apps yet, this opens Android's setting for it and moves to
  /// [UpdatePhase.needsPermission]; call it again when the person comes back.
  Future<void> install() async {
    final r = release;
    final apk = r?.apk;
    if (r == null || apk == null || busy || apkInstallsState != ApkInstalls.on) return;
    error = null;
    try {
      final info = await _info();
      if (info['canInstall'] != true) {
        await _channel.invokeMethod<void>('openInstallSettings');
        _set(UpdatePhase.needsPermission);
        return;
      }
      // For the "updated" notification, should Android not let the app reopen itself. Waits for
      // the answer: once the install starts, the app is replaced and the dialog would be lost.
      if (updatedNotification?.requestPermission ?? false) await requestNotificationPermission();
      progress = 0;
      _set(UpdatePhase.downloading);
      final file = File('${info['downloadDir']}/${apk.name}');
      await _download(apk, file);
      progress = null;
      _set(UpdatePhase.installing);
      await _channel.invokeMethod<void>('install', {
        'path': file.path,
        'appName': appName,
        'patch': patch,
        'notification': updatedNotification?.toMap(),
      });
      // Android now replaces the app and stops this process; installStatus reports anything else.
    } catch (e) {
      progress = null;
      error = _short(e);
      _set(UpdatePhase.failed);
    }
  }

  /// Downloads the patch if needed, then restarts the app so it runs.
  Future<void> applyPatch() async {
    if (!patchAvailable || busy) return;
    error = null;
    _set(UpdatePhase.patching);
    try {
      if (!_patchDownloaded) await _shorebird.update(track: patchTrack);
      _patchDownloaded = true;
      await _channel.invokeMethod<void>('restart', {'patch': patch});
    } catch (e) {
      error = _short(e);
      _set(UpdatePhase.failed);
    }
  }

  /// Asks for the notification permission (Android 13+), for [updatedNotification], if the
  /// manifest declares `POST_NOTIFICATIONS` and it isn't granted yet, and waits for the answer.
  /// Returns whether the app may post notifications. [install] does this itself unless
  /// [UpdatedNotification.requestPermission] is off.
  Future<bool> requestNotificationPermission() async => await _channel.invokeMethod<bool>('askNotifications') ?? false;

  /// Opens Android's "Install unknown apps" setting for this app.
  Future<void> openInstallSettings() => _channel.invokeMethod<void>('openInstallSettings');

  @override
  void dispose() {
    _disposed = true;
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<int?> _readPatch() async {
    if (!patchesSupported) return null;
    try {
      return (await _shorebird.readCurrentPatch())?.number;
    } catch (e) {
      debugPrint('self_updater: Shorebird: $e');
      return null;
    }
  }

  /// A failed patch check shouldn't stop the release check, so it only logs.
  Future<void> _checkPatch() async {
    if (!patchesSupported) return;
    try {
      final status = await _shorebird.checkForUpdate(track: patchTrack);
      _patchDownloaded = status == UpdateStatus.restartRequired;
      patchAvailable = status == UpdateStatus.outdated || _patchDownloaded;
    } catch (e) {
      debugPrint('self_updater: Shorebird: $e');
    }
  }

  Future<void> _checkReleases() async {
    final v = version;
    if (v == null) {
      release = null;
      changes = const [];
      return;
    }
    final res = await _get(Uri.https('api.github.com', '/repos/$repo/releases', {'per_page': '$releasesToRead'}), {
      'Accept': 'application/vnd.github+json',
      'User-Agent': 'self_updater',
    }).timeout(const Duration(seconds: 20));
    // No releases yet (or the repository isn't public): nothing to offer.
    if (res.statusCode == 404) {
      release = null;
      changes = const [];
      return;
    }
    if (res.statusCode != 200) throw HttpException('GitHub answered ${res.statusCode}');
    final all = [
      for (final json in (jsonDecode(res.body) as List).cast<Map<String, Object?>>())
        if (json['draft'] != true && json['prerelease'] != true)
          ?Release.fromJson(json, tagPrefix: tagPrefix, apkAsset: apkAsset),
    ];
    release = apkInstallsState == ApkInstalls.on ? newestInstallable(all, after: v) : null;
    changes = release == null && !patchAvailable
        ? const []
        : changesSince(all, version: v, patch: patch ?? 0, upTo: release?.version);
  }

  Future<http.Response> _get(Uri url, Map<String, String> headers) {
    final client = _http;
    return client != null ? client.get(url, headers: headers) : http.get(url, headers: headers);
  }

  Future<void> _download(ApkAsset apk, File file) async {
    if (await file.exists() && await file.length() == apk.size) return;
    await file.parent.create(recursive: true);
    // Old downloads are useless once a newer one is here.
    for (final old in file.parent.listSync()) {
      if (old is File && old.path != file.path) old.deleteSync();
    }
    final client = _http ?? http.Client();
    try {
      final res = await client.send(
        http.Request('GET', Uri.parse(apk.url))..headers['Accept'] = 'application/octet-stream',
      );
      if (res.statusCode != 200) throw HttpException('Download failed (${res.statusCode})');
      final total = res.contentLength ?? apk.size;
      final part = File('${file.path}.part');
      final sink = part.openWrite();
      var got = 0;
      var shown = 0.0;
      try {
        await for (final chunk in res.stream) {
          sink.add(chunk);
          got += chunk.length;
          final p = total > 0 ? got / total : null;
          if (p != null && p - shown >= 0.01) {
            shown = p;
            progress = p;
            _notify();
          }
        }
      } finally {
        await sink.close();
      }
      if (apk.size > 0 && got != apk.size) throw const HttpException('Download was cut short');
      await part.rename(file.path);
    } finally {
      if (_http == null) client.close();
    }
  }

  Future<Map<Object?, Object?>> _info() async => (await _channel.invokeMethod<Map<Object?, Object?>>('info'))!;

  Future<void> _onNative(MethodCall call) async {
    if (call.method != 'installStatus') return;
    final args = (call.arguments as Map).cast<String, Object?>();
    final message = args['message'] as String?;
    switch (args['status']) {
      case 'confirm':
        _set(UpdatePhase.confirming);
      case 'installed':
        _set(UpdatePhase.idle);
      case 'cancelled':
        error = 'The update was cancelled';
        _set(UpdatePhase.failed);
      default:
        error = message ?? 'Android couldn\'t install the update';
        _set(UpdatePhase.failed);
    }
  }

  void _set(UpdatePhase p) {
    phase = p;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  static String _short(Object e) => switch (e) {
    PlatformException(:final message) => message ?? e.code,
    TimeoutException() => 'no answer from GitHub',
    SocketException() => 'no connection',
    HttpException(:final message) => message,
    UpdateException(:final message) => message,
    _ => e.toString(),
  };
}
