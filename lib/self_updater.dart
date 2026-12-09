/// Headless self-updates for sideloaded Android Flutter apps: APKs from GitHub Releases and
/// Shorebird patches. See [SelfUpdater].
library;

export 'package:shorebird_code_push/shorebird_code_push.dart' show UpdateTrack;

export 'src/release.dart' show ApkAsset, Change, Release;
export 'src/self_updater.dart';
export 'src/updated_notification.dart';
