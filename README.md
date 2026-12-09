# self_updater

Headless self-updates for **sideloaded Android Flutter apps**: new APKs from GitHub Releases, and
Shorebird patches.

> **For sideloaded / GitHub Releases builds only. Not for Play Store or F-Droid builds.**
>
> Installing APKs from inside an app needs `REQUEST_INSTALL_PACKAGES`, which Google Play doesn't
> allow for this, and store apps are updated by their store. If a build that uses this package
> *is* installed by a store, `SelfUpdater` notices and turns APK installs off by itself (Shorebird
> patches keep working). Still, leave `REQUEST_INSTALL_PACKAGES` out of any build you upload to a
> store.

## What it does

Two parts, each of which can be turned off:

- **APK installs.** `check()` reads the repository's GitHub releases and finds the newest one
  newer than the installed version. `install()` downloads its APK, checks it's this app, newer,
  and signed with the same key, and installs it with a PackageInstaller session. The first update
  asks the person to confirm; after that the app is its own installer and, on Android 12 and
  newer, later updates go through without Android asking (`USER_ACTION_NOT_REQUIRED`, which
  needs `UPDATE_PACKAGES_WITHOUT_USER_ACTION`; see Setup). Android
  stops the app to replace it, and the app opens again afterwards.
- **Shorebird patches.** `check()` asks Shorebird for a patch; `applyPatch()` downloads it and
  restarts the app so it runs.

It is **headless**: no UI. `SelfUpdater` is a `ChangeNotifier`; your app builds its own update
screen or dialog from its state, and decides when to check.

`changes` lists what the waiting update brings, newest first: the notes of every version the
person skipped, and of every Shorebird patch in between, so someone updating from three versions
back sees all of it.

## Setup

### 1. Add the package

It's not on pub.dev yet; add it from GitHub, pinned to a commit:

```yaml
dependencies:
  self_updater:
    git:
      url: https://github.com/amaan-0331/self_updater.git
      ref: <commit>
```

### 2. Android manifest

The package adds a receiver (to reopen the app after an update) but no permissions. Add these to
`android/app/src/main/AndroidManifest.xml` of your sideloaded build:

```xml
<uses-permission android:name="android.permission.INTERNET" />
<!-- APK installs. Leave both out of store builds. -->
<uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES" />
<!-- Android 12+: after the first update, install the next ones without asking. -->
<uses-permission android:name="android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION" />
<!-- Only with updatedNotification (see "The updated notification"). -->
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
```

Without `REQUEST_INSTALL_PACKAGES`, APK installs are off (`ApkInstalls.notDeclared`) and only
patches remain. Without `UPDATE_PACKAGES_WITHOUT_USER_ACTION`, APK installs still work, but
Android asks the person to confirm every one. If you use product flavors, put the permission in the sideload flavor's manifest
only.

APK installs need Android 8.0 (API 26) or newer; the package itself supports API 24.

### 3. Shorebird (optional)

To apply patches only when your app asks, turn Shorebird's own background updates off in
`shorebird.yaml`:

```yaml
auto_update: false
```

Shorebird is optional. An app that doesn't use it passes `patches: false`; APK installs work
the same without it, and Shorebird is never called. (Leaving `patches` on in an app built
without Shorebird also works, but Shorebird prints an "updater is unavailable" banner to the
console at startup.) The `shorebird_code_push` package is still a dependency either way: it's
Dart only and adds no native code.

### 4. Releases

Publish each version as a GitHub release in a **public** repository:

- **Tag:** your tag prefix followed by the version: `v1.2.0` with the default prefix `v`. The
  version is compared part by part (`1.10.0` is newer than `1.9.3`), so use the app's
  `versionName`.
- **APK asset:** named by your `apkAsset` pattern, e.g. `myapp-1.2.0.apk` for
  `myapp-{version}.apk`. Its version code must be higher than the installed one, and it must be
  signed with the same key.
- **Notes:** the release body. Everything from a `## Install` heading on is left out of
  `changes`.
- **Patch notes:** Shorebird patches carry no notes, so add each patch's notes to its version's
  release as a `## Patch <n>` section:

```markdown
## New

- Search.

## Patch 1

- Fixed a crash when searching for nothing.

## Install

Download the APK below.
```

Drafts and pre-releases are ignored.

**Two apps, one repository:** give each its own tag prefix (`notes-v1.0.0`, `diary-v2.3.0`) and
APK name. Each `SelfUpdater` reads only its own tags. Raise `releasesToRead` (default 30) if the
other app's releases would push yours out of the newest 30.

## Usage

Create one `SelfUpdater` for the app's lifetime:

```dart
import 'package:self_updater/self_updater.dart';

final updater = SelfUpdater(
  repo: 'someone/myapp',            // GitHub owner/name
  apkAsset: 'myapp-{version}.apk',  // the APK's name on each release
  appName: 'MyApp',                 // for label and the notification's {app}
  tagPrefix: 'v',                   // tags are v1.2.0
  apkInstalls: true,                // false: patches only
  patches: true,                    // false: APKs only
);
```

Check when it suits your app, for example at startup:

```dart
await updater.check(); // never throws; see updater.error

if (updater.justUpdated case final just?) {
  // First run after an update this app installed: say so your own way.
  showSnackBar('Updated to ${just.patched ? 'patch ${just.patch}' : just.version}');
}

if (updater.hasUpdate) showMyUpdateSheet();
```

`load()` reads what's installed and `justUpdated` without going online; `check()` calls it
first.

Build the sheet from the updater's state (it's a `ChangeNotifier`, so use a `ListenableBuilder`):

```dart
ListenableBuilder(
  listenable: updater,
  builder: (context, _) => Column(children: [
    for (final change in updater.changes) ...[
      Text('MyApp ${change.title}'), // "MyApp 1.2.0" or "MyApp 1.1.0 · patch 2"
      for (final line in change.lines) Text(line),
    ],
    if (updater.progress != null) LinearProgressIndicator(value: updater.progress),
    if (updater.release != null)
      FilledButton(
        onPressed: updater.busy ? null : updater.install,
        child: Text(updater.phase == UpdatePhase.needsPermission ? 'Continue' : 'Update'),
      )
    else if (updater.patchAvailable)
      FilledButton(onPressed: updater.busy ? null : updater.applyPatch, child: const Text('Restart to update')),
  ]),
)
```

### State

| Member | Meaning |
| --- | --- |
| `installed` | Version, version code, Shorebird patch, installer package, whether the app installed itself. |
| `apkInstallsState` | `on`, or why not: `turnedOff`, `fromStore`, `notDeclared`, `unsupported`. |
| `patchesSupported` | Whether this build can get Shorebird patches. |
| `release` | The newer release whose APK `install()` will install, or null. |
| `patchAvailable` | A Shorebird patch is waiting. |
| `changes` | What the waiting update brings, newest first (`Change.title`, `Change.lines`). |
| `justUpdated` | Set on the first run after an update this app installed (APK or patch). |
| `phase` | `idle`, `checking`, `needsPermission`, `downloading`, `installing`, `confirming`, `patching`, `failed`. |
| `progress` | Download progress, 0 to 1. |
| `error` | Why the last check or update failed. |
| `silent` | The app installed itself, so with `UPDATE_PACKAGES_WITHOUT_USER_ACTION` Android shouldn't ask about the next APK. |

### Installing

`install()` goes through these phases:

1. If the app may not install apps yet, it opens Android's **Install unknown apps** setting for
   the app and moves to `needsPermission`. Call `install()` again when the person comes back.
2. With `updatedNotification`, it asks for the notification permission (if declared and not
   granted yet) and waits for the answer, unless you turned `requestPermission` off.
3. `downloading`: the APK goes to the app's cache; older downloads there are removed.
4. `installing`: the APK is checked (same package, higher version code, same signing key) and
   handed to Android.
5. `confirming` if Android shows its confirmation; `failed` with `error` if the person cancels or
   Android refuses.

Android asks to confirm the first update (the app isn't its own installer yet), and every update
without `UPDATE_PACKAGES_WITHOUT_USER_ACTION`. Separately, Google Play Protect may offer to scan
an APK from a developer it doesn't know; that is Play Protect's own screen, outside the app.

Then Android stops the app to replace it. A `MY_PACKAGE_REPLACED` receiver opens it again.
Updates from anywhere else (a store, adb, a manual install) don't reopen the app.

### The updated notification

Android may block the app from reopening itself from the background. For that case the app can
opt in to a notification, posted right after the update and removed when the app opens. It's
off by default: without `updatedNotification` there's no notification and no permission request.

```dart
final updater = SelfUpdater(
  // …
  updatedNotification: const UpdatedNotification(
    title: '{app} updated to {version}', // the defaults
    text: 'Tap to open',
    banner: true,         // pop up over the screen (heads-up)
    sound: true,
    vibrate: true,
    badge: true,          // dot on the launcher icon
    lockScreen: LockScreen.show, // or hideText, hide
    icon: 'ic_stat_updated',     // a drawable in your app; default: Android's "download done"
    color: Color(0xFF00897B),
    channelId: 'self_updater',
    channelName: 'App updates',
    requestPermission: true,     // ask before installing (Android 13+)
  ),
);
```

It also needs `POST_NOTIFICATIONS` in the manifest (Android 13+). Pass `requestPermission:
false` to ask at a moment of your own choosing, with `requestNotificationPermission()` (which
returns whether notifications are allowed) or any permissions package.

Things Android decides:

- **Channel settings stick.** Android takes `banner`, `sound`, `vibrate` and `badge` from the
  channel when it's first made; from then on only the person changes them, in the system
  settings. To change them for existing installs, use a new `channelId`. (`lockScreen`, the
  text, icon and colour are set on each notification, so they can change any time.)
  `banner` makes it a high-importance channel; with `banner` off, `sound` or `vibrate` make it
  default importance; with all three off, low (silent, no pop-up).
- **The settings travel with the install.** The notification is posted by a receiver that runs
  without Flutter, so `SelfUpdater` saves these settings when it starts an install. The
  notification after an update uses the settings of the version that installed it.
- **Keep the icon.** Name a drawable that is white on transparent. If resource shrinking is on,
  keep it, e.g. in `android/app/src/main/res/raw/keep.xml`:

  ```xml
  <resources xmlns:tools="http://schemas.android.com/tools"
      tools:keep="@drawable/ic_stat_updated" />
  ```


### Store installs

`SelfUpdater` reads which package installed the app. When it's one of `storeInstallers`
(Google Play, F-Droid and its common clients, Aurora Store, and the Amazon, Samsung and Huawei
stores by default), `apkInstallsState` is `fromStore`, `release` stays null, and only patches are
offered. Pass your own `storeInstallers` set to change the list.

## Limits

- Android only. On other platforms both parts are off and `check()` does nothing.
- Public repositories only, read without a token: GitHub allows 60 unauthenticated API requests
  an hour per IP address, which is plenty for a check at startup.
- One `SelfUpdater` per app: they share one platform channel.
- Split APKs and app bundles aren't supported: each release needs one universal APK.
