## 0.1.0

First version, taken out of the AMN app's own updater.

- `SelfUpdater`: one instance per app, set up with its GitHub repository, tag prefix, APK asset
  name, app name, and whether APK installs and Shorebird patches are on.
- APK installs from GitHub Releases through a PackageInstaller session with
  `USER_ACTION_NOT_REQUIRED`: after the first update, Android doesn't ask again when the app
  declares `UPDATE_PACKAGES_WITHOUT_USER_ACTION`. The app
  reopens after updating, with an "updated" notification as a fallback.
- Shorebird patches, applied on request, then the app restarts. Optional: with
  `patches: false`, Shorebird is never called.
- APK installs turn off by themselves when a store (Play, F-Droid…) installed the app, when the
  manifest doesn't declare `REQUEST_INSTALL_PACKAGES`, and below Android 8.0.
- `justUpdated` on the first run after an update the app installed itself.
- `changes`: the notes of every skipped version and patch, from the releases' notes and their
  `## Patch <n>` sections.
