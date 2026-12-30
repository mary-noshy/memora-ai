import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/models.dart';
import 'ask.dart';
import 'record.dart';
import 'session.dart';
import 'settings.dart';
import 'tasks.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) app.outbox.sync();
  }

  @override
  Widget build(BuildContext context) {
    final ws = app.workspace;
    if (ws == null) return Scaffold(body: loadFailed(context, app.load));
    return Scaffold(
      appBar: AppBar(
        title: _tab == 3 ? Text(context.t('Settings', 'الإعدادات')) : PopupMenuButton<Workspace>(
          tooltip: context.t('Change workspace', 'غير مساحة العمل'),
          onSelected: app.open,
          itemBuilder: (_) => [
            for (final w in app.workspaces)
              PopupMenuItem(value: w, child: Row(spacing: 12, children: [Icon(w.isBusiness ? Icons.work_outline : Icons.person_outline), Text(_name(context, w))])),
          ],
          child: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
            Icon(ws.isBusiness ? Icons.work_outline : Icons.person_outline, color: ws.isBusiness ? context.colors.tertiary : context.colors.primary),
            Text(_name(context, ws)), const Icon(Icons.expand_more),
          ]),
        ),
        actions: [
          if (_tab == 0) ...[
            IconButton(tooltip: context.t('Upload a recording', 'ارفع تسجيل'), icon: const Icon(Icons.upload_file_outlined), onPressed: () => uploadRecording(context)),
            IconButton(tooltip: context.t('Search', 'بحث'), icon: const Icon(Icons.search), onPressed: () => showSearch(context: context, delegate: MemorySearch(ws.id))),
          ],
        ],
      ),
      // A new key per workspace: nothing from one workspace can linger on screen in another.
      body: KeyedSubtree(key: ValueKey('${ws.id}$_tab'), child: switch (_tab) {
        0 => MemoriesTab(ws: ws.id), 1 => AskTab(ws: ws.id), 2 => TasksTab(ws: ws.id), _ => const SettingsTab(),
      }),
      floatingActionButton: _tab != 0 ? null : ListenableBuilder(
        listenable: app.recorder,
        builder: (context, _) => FloatingActionButton.extended(
          onPressed: () => startRecording(context),
          backgroundColor: app.recorder.active ? context.colors.error : context.colors.primary,
          foregroundColor: app.recorder.active ? context.colors.onError : context.colors.onPrimary,
          icon: const Icon(Icons.mic),
          label: Text(app.recorder.active ? clock(app.recorder.elapsed) : context.t('Record', 'سجل')),
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab, onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(icon: const Icon(Icons.graphic_eq), label: context.t('Memories', 'الذكريات')),
          NavigationDestination(icon: const Icon(Icons.chat_bubble_outline), label: context.t('Ask', 'اسأل')),
          NavigationDestination(icon: const Icon(Icons.check_circle_outline), label: context.t('Tasks', 'المهام')),
          NavigationDestination(icon: const Icon(Icons.settings_outlined), label: context.t('Settings', 'الإعدادات')),
        ],
      ),
    );
  }

  String _name(BuildContext context, Workspace w) => switch (w.name) {
        'Personal' => context.t('Personal', 'شخصي'), 'Business' => context.t('Business', 'شغل'), _ => w.name };
}

String statusText(BuildContext context, Session s) => switch (s.status) {
      'uploading' => context.t('Uploading', 'بيترفع'),
      'queued' => context.t('Waiting to be processed', 'مستني المعالجة'),
      'transcribing' => s.progress > 0 && s.progress < 1
          ? context.t('Writing the transcript, ${(s.progress * 100).round()}%', 'بيكتب النص، ${(s.progress * 100).round()}%')
          : context.t('Writing the transcript', 'بيكتب النص'),
      'summarizing' => context.t('Writing the summary', 'بيكتب الملخص'),
      'failed' => s.error == 'consent_required'
          ? context.t('Needs your AI permission in Settings', 'محتاج موافقتك على الذكاء الاصطناعي من الإعدادات')
          : context.t('Could not be processed. Open to retry.', 'المعالجة مانفعتش. افتح وجرب تاني.'),
      _ => '',
    };

class MemoriesTab extends StatefulWidget {
  const MemoriesTab({super.key, required this.ws});
  final String ws;
  @override
  State<MemoriesTab> createState() => _MemoriesTabState();
}

class _MemoriesTabState extends State<MemoriesTab> {
  List<Session>? _sessions;
  List<Suggestion> _ideas = [];
  List<Todo> _due = [];
  bool _failed = false, _more = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    app.outbox.addListener(_load);
    _timer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_sessions?.any((s) => !s.ready && !s.failed) ?? false) _load();
    });
  }

  @override
  void dispose() {
    app.outbox.removeListener(_load);
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final count = (_sessions?.length ?? 0) > 50 ? _sessions!.length : 50;
      final (s, i, d) = await (app.repo.sessions(widget.ws, count: count), app.repo.suggestions(widget.ws), app.repo.due(widget.ws)).wait;
      if (mounted) setState(() { _sessions = s; _ideas = i; _due = d; _failed = false; _more = s.length == count; });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadMore() async {
    try {
      final next = await app.repo.sessions(widget.ws, from: _sessions!.length);
      if (mounted) setState(() { _sessions = [..._sessions!, ...next]; _more = next.length == 50; });
    } on Object {
      if (mounted) context.sayFailed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final waiting = app.outbox.drafts(app.repo.userId).where((d) => d.meta['workspace_id'] == widget.ws).length;
    final sessions = _sessions;
    if (sessions == null) return _failed ? loadFailed(context, _load) : const Center(child: CircularProgressIndicator());
    if (sessions.isEmpty && waiting == 0) {
      return Notice(
        icon: Icons.graphic_eq,
        title: context.t('Your first memory starts here', 'أول ذكرى ليك تبدأ من هنا'),
        body: context.t('Press Record before your next conversation, or upload a recording you already have.', 'دوس سجل قبل المحادثة الجاية، أو ارفع تسجيل عندك.'),
      );
    }
    return RefreshIndicator(
      onRefresh: () async { await app.outbox.sync(); await _load(); },
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 96), children: [
        if (waiting > 0)
          Card(child: ListTile(
            leading: const Icon(Icons.phone_android), title: Text(context.t('$waiting safe on this phone, waiting to upload', '$waiting محفوظ على الموبايل ومستني يترفع')),
            trailing: IconButton(tooltip: context.t('Upload now', 'ارفع دلوقتي'), icon: const Icon(Icons.refresh), onPressed: app.outbox.sync),
          )),
        if (_due.isNotEmpty) ...[
          _heading(context, context.t('Due today or late', 'مطلوب النهارده أو متأخر')),
          for (final t in _due)
            Card(clipBehavior: Clip.antiAlias, child: ListTile(
              leading: Icon(Icons.event_outlined, color: context.colors.error),
              title: Text(t.title, textDirection: directionOf(t.title)), subtitle: Text([?t.owner, context.day(t.due!)].join(' · ')),
              trailing: IconButton(tooltip: context.t('Mark as done', 'خلصت'), icon: const Icon(Icons.check), onPressed: () async {
                try { await app.repo.setDone(t.id, true); } on Object { if (context.mounted) context.sayFailed(); }
                _load();
              }),
              onTap: t.sessionId == null ? null : () => openSession(context, t.sessionId!, segment: t.segment),
            )),
        ],
        if (_ideas.isNotEmpty) ...[
          _heading(context, context.t('Worth doing next', 'خطوات مقترحة')),
          for (final i in _ideas)
            Card(child: ListTile(
              title: Text(i.text, textDirection: directionOf(i.text)), subtitle: Text(i.reason, textDirection: directionOf(i.reason)),
              onTap: () => openSession(context, i.sessionId, segment: i.segment),
              trailing: IconButton(tooltip: context.t('Dismiss', 'إخفاء'), icon: const Icon(Icons.close), onPressed: () async {
                setState(() => _ideas = _ideas.where((x) => x.id != i.id).toList());
                try { await app.repo.dismiss(i.id); } on Object { if (context.mounted) context.sayFailed(); _load(); }
              }),
            )),
        ],
        for (final (n, s) in sessions.indexed) ...[
          if (n == 0 || !DateUtils.isSameDay(s.startedAt, sessions[n - 1].startedAt)) _heading(context, context.day(s.startedAt)),
          Card(clipBehavior: Clip.antiAlias, child: ListTile(
            title: Text(s.title, textDirection: directionOf(s.title), maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: s.ready
                ? Text(s.summary ?? context.t('No speech was found in this recording.', 'مفيش كلام في التسجيل ده.'), maxLines: 2, overflow: TextOverflow.ellipsis, textDirection: directionOf(s.summary ?? ''))
                : Text(statusText(context, s), style: TextStyle(color: s.failed ? context.colors.error : context.colors.primary)),
            trailing: s.ready ? Text(context.time(s.startedAt), style: context.type.labelMedium)
                : s.failed ? Icon(Icons.error_outline, color: context.colors.error)
                : const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            onTap: () async { await openSession(context, s.id); _load(); },
          )),
        ],
        if (_more) TextButton(onPressed: _loadMore, child: Text(context.t('Show older', 'اعرض الأقدم'))),
      ]),
    );
  }

  Widget _heading(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 4), child: Text(text, style: context.type.titleSmall?.copyWith(color: context.colors.onSurfaceVariant)));
}

class MemorySearch extends SearchDelegate<void> {
  MemorySearch(this.ws);
  final String ws;
  @override
  List<Widget> buildActions(BuildContext context) => [IconButton(tooltip: context.t('Clear', 'امسح'), icon: const Icon(Icons.clear), onPressed: () => query = '')];
  @override
  Widget buildLeading(BuildContext context) => BackButton(onPressed: () => close(context, null));
  @override
  Widget buildSuggestions(BuildContext context) => Notice(
        icon: Icons.search, title: context.t('Search everything that was said', 'دور في كل اللي اتقال'),
        body: context.t('Names, topics or exact words, in Arabic or English.', 'أسماء أو مواضيع أو كلام بالنص، عربي أو إنجليزي.'));
  @override
  Widget buildResults(BuildContext context) => query.trim().isEmpty ? buildSuggestions(context) : FutureBuilder(
        future: app.repo.search(ws, query.trim()),
        builder: (context, s) {
          if (s.hasError) return loadFailed(context, () => showResults(context));
          if (!s.hasData) return const Center(child: CircularProgressIndicator());
          if (s.data!.isEmpty) {
            return Notice(icon: Icons.search_off, title: context.t('Nothing found', 'مفيش نتايج'), body: context.t('Try fewer or different words.', 'جرب كلمات أقل أو مختلفة.'));
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            for (final h in s.data!)
              Card(child: ListTile(
                leading: Icon(h.isSummary ? Icons.notes : Icons.format_quote),
                title: Text(h.text, maxLines: 3, overflow: TextOverflow.ellipsis, textDirection: directionOf(h.text)),
                subtitle: Text('${h.title}\n${context.day(h.date)}'),
                onTap: () => openSession(context, h.sessionId, segment: h.segment),
              )),
          ]);
        });
}
