import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'config.dart';
import 'data/outbox.dart';
import 'ui/home.dart';
import 'ui/welcome.dart';

/// Keeps the sign-in session in the Keychain / Keystore instead of plain preferences.
class SecureSession extends LocalStorage {
  const SecureSession();
  static const _box = FlutterSecureStorage(iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device));
  static const _key = 'memora_session';
  @override
  Future<void> initialize() async {}
  @override
  Future<bool> hasAccessToken() => _box.containsKey(key: _key);
  @override
  Future<String?> accessToken() => _box.read(key: _key);
  @override
  Future<void> persistSession(String persistSessionString) => _box.write(key: _key, value: persistSessionString);
  @override
  Future<void> removePersistedSession() => _box.delete(key: _key);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (supabaseUrl.isEmpty || supabaseKey.isEmpty) {
    return runApp(const MaterialApp(home: Scaffold(body: Center(child: Text('Build with --dart-define-from-file=env.json')))));
  }
  await Supabase.initialize(
    url: supabaseUrl,
    publishableKey: supabaseKey,
    authOptions: const FlutterAuthClientOptions(localStorage: SecureSession()),
  );
  final dir = await getApplicationSupportDirectory();
  app = AppState(await SharedPreferences.getInstance(), Outbox(Directory('${dir.path}/recordings')));
  runApp(const MemoraApp());
}

class MemoraApp extends StatelessWidget {
  const MemoraApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) => MaterialApp(
          title: 'MEMORA AI',
          debugShowCheckedModeBanner: false,
          theme: theme(Brightness.light),
          darkTheme: theme(Brightness.dark),
          locale: app.locale,
          supportedLocales: const [Locale('en'), Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: const Gate(),
        ),
      );
}

/// Sign in, then agree, then use the app. No step can be skipped.
class Gate extends StatefulWidget {
  const Gate({super.key});
  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  String? _user;
  Future<void>? _loading;

  void _reload() => setState(() => _loading = app.load());

  @override
  Widget build(BuildContext context) => StreamBuilder<AuthState>(
        stream: Supabase.instance.client.auth.onAuthStateChange,
        builder: (context, _) {
          final user = Supabase.instance.client.auth.currentUser?.id;
          if (user == null) {
            _user = null;
            return const SignInScreen();
          }
          if (user != _user) {
            _user = user;
            app.clear();
            _loading = Future.microtask(app.load);
          }
          return FutureBuilder(
            future: _loading,
            builder: (context, s) {
              if (s.hasError) return Scaffold(body: loadFailed(context, _reload));
              if (s.connectionState != ConnectionState.done) {
                return const Scaffold(body: Center(child: CircularProgressIndicator()));
              }
              return ListenableBuilder(
                  listenable: app, builder: (_, _) => app.agreed ? const HomeScreen() : const ConsentScreen());
            },
          );
        },
      );
}
