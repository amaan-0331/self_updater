import 'package:material_ui/material_ui.dart';
import 'package:self_updater/self_updater.dart';

/// Point it at your own releases:
/// `flutter run --dart-define=REPO=owner/name --dart-define=APK=myapp-{version}.apk`
final updater = SelfUpdater(
  repo: const String.fromEnvironment('REPO', defaultValue: 'owner/name'),
  apkAsset: const String.fromEnvironment('APK', defaultValue: 'app-{version}.apk'),
  appName: 'Example',
  // Opt in to the notification, in case Android won't let the app reopen after updating.
  updatedNotification: const UpdatedNotification(sound: false, vibrate: false, banner: false),
);

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'self_updater example',
    theme: ThemeData(colorSchemeSeed: Colors.teal),
    home: const UpdatePage(),
  );
}

/// Everything below is the app's own UI: the package draws none.
class UpdatePage extends StatefulWidget {
  const UpdatePage({super.key});

  @override
  State<UpdatePage> createState() => _UpdatePageState();
}

class _UpdatePageState extends State<UpdatePage> {
  @override
  void initState() {
    super.initState();
    // The app decides when to check; here, at startup. load() alone (no network) is enough to
    // know justUpdated.
    updater.check().then((_) {
      final just = updater.justUpdated;
      if (just != null && mounted) {
        final what = just.patched ? 'patch ${just.patch}' : just.version;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Updated to $what')));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('self_updater')),
      body: ListenableBuilder(
        listenable: updater,
        builder: (context, _) {
          final u = updater;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(u.label, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text('APK installs: ${u.apkInstallsState.name} · installer: ${u.installed?.installer ?? 'unknown'}'),
              Text('Shorebird patches: ${u.patchesSupported ? 'on' : 'not in this build'}'),
              const SizedBox(height: 16),
              Text('Phase: ${u.phase.name}'),
              if (u.progress != null) ...[const SizedBox(height: 8), LinearProgressIndicator(value: u.progress)],
              if (u.error != null) Text(u.error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              const SizedBox(height: 16),
              if (u.release != null)
                FilledButton(
                  onPressed: u.busy ? null : u.install,
                  child: Text(u.phase == UpdatePhase.needsPermission ? 'Continue' : 'Install ${u.release!.version}'),
                )
              else if (u.patchAvailable)
                FilledButton(onPressed: u.busy ? null : u.applyPatch, child: const Text('Apply patch and restart'))
              else
                OutlinedButton(
                  onPressed: u.busy || u.phase == UpdatePhase.checking ? null : u.check,
                  child: const Text('Check for updates'),
                ),
              for (final change in u.changes) ...[
                const SizedBox(height: 16),
                Text(change.title, style: Theme.of(context).textTheme.titleMedium),
                for (final line in change.lines) Text(line),
              ],
            ],
          );
        },
      ),
    );
  }
}
