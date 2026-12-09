import 'package:flutter/painting.dart' show Color;

/// What the "updated" notification shows on the lock screen.
enum LockScreen {
  /// The whole notification.
  show,

  /// Only that the app has a notification, until the phone is unlocked.
  hideText,

  /// Nothing.
  hide,
}

/// The notification Android shows after an APK update, when Android won't let the app reopen
/// itself. Opt in by passing one to `SelfUpdater(updatedNotification: …)`; without it there's no
/// notification and no notification permission request.
///
/// It's posted by a receiver that runs without Flutter, so these settings are saved with each
/// install and read from there.
///
/// **Android keeps a channel's sound, vibration, banner and badge settings from when it was first
/// made**, and from then on only the person can change them, in the system
/// settings. To change them for people who already have the channel, also change [channelId].
class UpdatedNotification {
  const UpdatedNotification({
    this.title = '{app} updated to {version}',
    this.text = 'Tap to open',
    this.banner = true,
    this.sound = true,
    this.vibrate = true,
    this.badge = true,
    this.lockScreen = LockScreen.show,
    this.icon,
    this.color,
    this.channelId = 'self_updater',
    this.channelName = 'App updates',
    this.channelDescription,
    this.requestPermission = true,
  });

  /// The title. `{app}` becomes the app name, `{version}` the version now installed.
  final String title;

  /// The text under the title, with the same placeholders.
  final String text;

  /// Pop up over whatever's on screen (a heads-up notification). Needs [sound] or [vibrate] on
  /// most phones.
  final bool banner;

  /// Play the default notification sound.
  final bool sound;

  /// Vibrate.
  final bool vibrate;

  /// Show a dot or count on the app's launcher icon.
  final bool badge;

  final LockScreen lockScreen;

  /// The small icon: a drawable resource name in the app, e.g. `ic_stat_updated` for
  /// `android/app/src/main/res/drawable/ic_stat_updated.xml`. It should be white on transparent.
  /// Without one, Android's "download done" icon is used. Keep the resource from being removed by
  /// resource shrinking (see the README).
  final String? icon;

  /// The accent colour Android uses for the icon and app name.
  final Color? color;

  /// The notification channel: one per app is enough. See the class notes on changing settings.
  final String channelId;

  /// The channel's name in the app's notification settings.
  final String channelName;
  final String? channelDescription;

  /// Ask for the notification permission (Android 13+) before an APK install, if the manifest
  /// declares `POST_NOTIFICATIONS` and it isn't granted yet. Turn off to ask at a time of your
  /// own choosing.
  final bool requestPermission;

  Map<String, Object?> toMap() => {
    'title': title,
    'text': text,
    'banner': banner,
    'sound': sound,
    'vibrate': vibrate,
    'badge': badge,
    'lockScreen': lockScreen.name,
    'icon': icon,
    'color': color?.toARGB32(),
    'channelId': channelId,
    'channelName': channelName,
    'channelDescription': channelDescription,
  };
}
