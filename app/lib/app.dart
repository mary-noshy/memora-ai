import 'package:intl/intl.dart' as intl;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'data/models.dart';
import 'data/outbox.dart';
import 'data/recorder.dart';
import 'data/repo.dart';

/// Shared state: who is signed in, which workspace is open, and the language.
class AppState extends ChangeNotifier {
  AppState(this.prefs, this.outbox) : recorder = Recorder(outbox);
  final SharedPreferences prefs;
  final Outbox outbox;
  final Recorder recorder;
  final repo = Repo();

  List<Workspace> workspaces = [];
  Workspace? workspace;
  Map<String, bool> consents = {};

  Locale? get locale => switch (prefs.getString('lang')) { final String l => Locale(l), _ => null };
  Future<void> setLanguage(String? code) async {
    await (code == null ? prefs.remove('lang') : prefs.setString('lang', code));
    notifyListeners();
  }

  bool get agreed => ['terms', 'privacy', 'recording'].every((k) => consents[k] == true);
  bool get aiAllowed => consents['ai_processing'] == true;

  Future<void> load() async {
    final (spaces, choices) = await (repo.workspaces(), repo.consents()).wait;
    workspaces = spaces;
    consents = choices;
    final saved = prefs.getString('workspace');
    workspace = spaces.where((w) => w.id == saved).firstOrNull ?? spaces.firstOrNull;
    notifyListeners();
    if (agreed) outbox.sync();
  }

  void open(Workspace w) {
    workspace = w;
    prefs.setString('workspace', w.id);
    notifyListeners();
  }

  Future<void> consent(Map<String, bool> choices) async {
    await repo.setConsents(choices);
    consents = {...consents, ...choices};
    notifyListeners();
  }

  void clear() {
    workspaces = [];
    workspace = null;
    consents = {};
  }
}

late AppState app;

extension L10n on BuildContext {
  bool get isArabic => Localizations.localeOf(this).languageCode == 'ar';
  String t(String en, String ar) => isArabic ? ar : en;
  ColorScheme get colors => Theme.of(this).colorScheme;
  TextTheme get type => Theme.of(this).textTheme;
  String day(DateTime d) => intl.DateFormat.MMMEd(isArabic ? 'ar' : 'en').format(d);
  String time(DateTime d) => intl.DateFormat.jm(isArabic ? 'ar' : 'en').format(d);
  void say(String text) => ScaffoldMessenger.of(this)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
  void sayFailed() => say(t('That did not work. Check your connection and try again.', 'مانفعش. اتأكد من الإنترنت وجرب تاني.'));
}

/// Conversation text can be Arabic, English or both. Direction follows its first real letter.
TextDirection directionOf(String s) =>
    intl.Bidi.detectRtlDirectionality(s) ? TextDirection.rtl : TextDirection.ltr;

String clock(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours;
  return '${h > 0 ? '$h:' : ''}${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
}

Future<void> openSite(BuildContext context, String page) async {
  if (!await launchUrl(Uri.parse('$siteUrl/$page')) && context.mounted) context.sayFailed();
}

Future<bool> confirm(BuildContext context, {required String title, required String body, required String action}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(c.t('Cancel', 'إلغاء'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c.colors.error, foregroundColor: c.colors.onError),
            onPressed: () => Navigator.pop(c, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

ThemeData theme(Brightness b) {
  final light = b == Brightness.light;
  // Logo colours: purple leads, mint marks what is selected, blue marks business and sources.
  final c = ColorScheme.fromSeed(seedColor: const Color(0xFF68349A), brightness: b).copyWith(
    primary: light ? const Color(0xFF68349A) : const Color(0xFFC9B6E4),
    onPrimary: light ? const Color(0xFFFFFFFF) : const Color(0xFF2A1242),
    primaryContainer: light ? const Color(0xFFECE4F5) : const Color(0xFF4A2273),
    onPrimaryContainer: light ? const Color(0xFF3D1C5E) : const Color(0xFFECE4F5),
    secondaryContainer: light ? const Color(0xFFB5F0D3) : const Color(0xFF0D5A37),
    onSecondaryContainer: light ? const Color(0xFF0D5A37) : const Color(0xFFB5F0D3),
    tertiary: light ? const Color(0xFF0077CC) : const Color(0xFF5CC3F5),
    surface: light ? const Color(0xFFF4F1F8) : const Color(0xFF150A24),
    surfaceContainerLow: light ? const Color(0xFFFFFFFF) : const Color(0xFF241338),
    onSurface: light ? const Color(0xFF1E0F33) : const Color(0xFFF4F1F8),
    onSurfaceVariant: light ? const Color(0xFF5E5672) : const Color(0xFFC3B8D2),
  );
  return ThemeData(
    colorScheme: c,
    scaffoldBackgroundColor: c.surface,
    appBarTheme: AppBarTheme(backgroundColor: c.surface, scrolledUnderElevation: 0),
    cardTheme: CardThemeData(
      elevation: 0, color: c.surfaceContainerLow, margin: const EdgeInsets.symmetric(vertical: 5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: c.outlineVariant)),
    ),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(64, 50))),
    inputDecorationTheme: InputDecorationTheme(
        filled: true, fillColor: c.surfaceContainerLow, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// Shown when a list is empty or could not load.
class Notice extends StatelessWidget {
  const Notice({super.key, required this.icon, required this.title, required this.body, this.action, this.onAction});
  final IconData icon;
  final String title, body;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, spacing: 10, children: [
            Icon(icon, size: 44, color: context.colors.primary),
            Text(title, style: context.type.titleLarge, textAlign: TextAlign.center),
            Text(body, textAlign: TextAlign.center, style: TextStyle(color: context.colors.onSurfaceVariant)),
            if (action != null) FilledButton(onPressed: onAction, child: Text(action!)),
          ]),
        ),
      );
}

Widget loadFailed(BuildContext context, VoidCallback retry) => Notice(
      icon: Icons.cloud_off_outlined,
      title: context.t('Could not load', 'التحميل مانفعش'),
      body: context.t('Check your connection. Recordings on this phone are safe.', 'اتأكد من الإنترنت. التسجيلات اللي على الموبايل في أمان.'),
      action: context.t('Try again', 'جرب تاني'),
      onAction: retry,
    );
