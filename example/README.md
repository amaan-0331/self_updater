# self_updater example

A bare update screen built on `SelfUpdater`: what's installed, a check button, install or patch,
progress and release notes. Point it at your own GitHub releases:

```sh
flutter run --dart-define=REPO=owner/name --dart-define=APK=myapp-{version}.apk
```

An APK install only works when the release's APK has this example's package name, the same
signing key and a higher version code than the build that's running.
