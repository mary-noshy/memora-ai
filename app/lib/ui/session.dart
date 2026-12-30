import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/models.dart';
import 'home.dart';

Future<void> openSession(BuildContext context, String id, {int? segment}) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SessionScreen(id: id, segment: segment)));

class SessionScreen extends StatefulWidget {
  const SessionScreen({super.key, required this.id, this.segment});
  final String id;
  final int? segment; // transcript line to show first
  @override
  State<SessionScreen> createState() => _SessionScreenState();
}

class _SessionScreenState extends State<SessionScreen> with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 2, vsync: this, initialIndex: widget.segment == null ? 0 : 1);
  Session? _s;
  List<Segment> _lines = [];
  List<Todo> _todos = [];
  bool _failed = false, _loaded = false;
  int? _marked;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _marked = widget.segment;
    _load();
    _timer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (_s != null && !_s!.ready && !_s!.failed) _load();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await app.repo.session(widget.id);
      final (lines, todos) = s == null ? (<Segment>[], <Todo>[])
          : await (app.repo.transcript(s.id), app.repo.todos(s.workspaceId, sessionId: s.id)).wait;
      if (mounted) setState(() { _s = s; _lines = lines; _todos = todos; _loaded = true; _failed = false; });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _show(int? segment) {
    if (segment == null) return;
    setState(() => _marked = segment);
    _tabs.animateTo(1);
  }

  Future<void> _try(Future<void> Function() action) async {
    try {
      await action();
    } on Object {
      if (mounted) context.sayFailed();
    }
  }

  Future<String?> _askText(String title, String now, int max) {
    final c = TextEditingController(text: now);
    return showDialog<String>(context: context, builder: (d) => AlertDialog(
      title: Text(title), content: TextField(controller: c, autofocus: true, maxLength: max),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: Text(d.t('Cancel', 'إلغاء'))), FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: Text(d.t('Save', 'حفظ')))],
    ));
  }

  Future<void> _nameSpeaker(int n) async {
    final name = await _askText(context.t('Who is this?', 'مين ده؟'), _s!.speakerNames['$n'] ?? '', 60);
    if (name == null) return;
    final names = {..._s!.speakerNames}..remove('$n');
    if (name.isNotEmpty) names['$n'] = name;
    await _try(() async { await app.repo.nameSpeakers(widget.id, names); await _load(); });
  }

  /// Tasks may belong to "Speaker 2". Shows the name once the user has given one.
  String _owner(String owner) => _s!.speakerNames[RegExp(r'^Speaker (\d+)$').firstMatch(owner)?.group(1)] ?? owner;

  Future<void> _rename() async {
    final title = await _askText(context.t('Rename', 'تغيير الاسم'), _s!.title, 120);
    if (title != null && title.isNotEmpty) await _try(() async { await app.repo.rename(widget.id, title); await _load(); });
  }

  Future<void> _delete() async {
    if (!await confirm(context, title: context.t('Delete this memory?', 'تمسح الذكرى دي؟'),
        body: context.t('Its transcript, summary, tasks and any audio are deleted for good.', 'النص والملخص والمهام وأي صوت هيتمسحوا نهائي.'), action: context.t('Delete', 'امسح'))) {
      return;
    }
    await _try(() async { await app.repo.deleteSession(widget.id); if (mounted) Navigator.pop(context); });
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    if (s == null) {
      return Scaffold(appBar: AppBar(), body: _failed ? loadFailed(context, _load)
          : !_loaded ? const Center(child: CircularProgressIndicator())
          : Notice(icon: Icons.delete_outline, title: context.t('This memory was deleted', 'الذكرى دي اتمسحت'), body: ''));
    }
    final mine = s.ownerId == app.repo.userId;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.title, textDirection: directionOf(s.title)),
        actions: [
          PopupMenuButton<VoidCallback>(onSelected: (f) => f(), itemBuilder: (_) => [
            if (s.summary != null) PopupMenuItem(value: () { Clipboard.setData(ClipboardData(text: '${s.title}\n\n${s.summary}')); context.say(context.t('Summary copied', 'الملخص اتنسخ')); }, child: Text(context.t('Copy summary', 'انسخ الملخص'))),
            if (mine) PopupMenuItem(value: _rename, child: Text(context.t('Rename', 'غير الاسم'))),
            if (mine) PopupMenuItem(value: _delete, child: Text(context.t('Delete', 'امسح'))),
          ]),
        ],
        bottom: TabBar(controller: _tabs, tabs: [Tab(text: context.t('Summary', 'الملخص')), Tab(text: context.t('Transcript', 'النص'))]),
      ),
      body: TabBarView(controller: _tabs, children: [_summary(context, s, mine), Transcript(lines: _lines, marked: _marked, names: s.speakerNames, onSpeaker: mine ? _nameSpeaker : null)]),
    );
  }

  Widget _summary(BuildContext context, Session s, bool mine) => ListView(padding: const EdgeInsets.all(20), children: [
        Text('${context.day(s.startedAt)}, ${context.time(s.startedAt)}', style: context.type.labelLarge),
        if (s.audioDeleted) Text(context.t('Audio deleted. Only the text is kept.', 'الصوت اتمسح. النص بس اللي محفوظ.'), style: context.type.bodySmall),
        const SizedBox(height: 14),
        if (!s.ready) ...[
          Text(statusText(context, s), style: context.type.titleMedium),
          const SizedBox(height: 10),
          if (!s.failed) LinearProgressIndicator(value: s.status == 'transcribing' && s.progress > 0 && s.progress < 1 ? s.progress : null)
          else if (mine) FilledButton(onPressed: () => _try(() async { await app.repo.retry(s.id); await _load(); }), child: Text(context.t('Try again', 'جرب تاني'))),
        ] else
          SelectableText(s.summary ?? context.t('No speech was found in this recording.', 'مفيش كلام في التسجيل ده.'), textDirection: directionOf(s.summary ?? ''), style: context.type.bodyLarge),
        ..._points(context, context.t('Decisions', 'القرارات'), s.decisions),
        ..._points(context, context.t('Follow-ups', 'المتابعات'), s.followUps),
        if (_todos.isNotEmpty) ...[
          _title(context, context.t('Tasks', 'المهام')),
          for (final t in _todos)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: t.done,
              title: Text(t.title, textDirection: directionOf(t.title)), subtitle: t.owner == null ? null : Text(_owner(t.owner!)),
              onChanged: (v) => _try(() async { await app.repo.setDone(t.id, v!); await _load(); }),
            ),
        ],
        if (s.ready && s.summary != null) Padding(padding: const EdgeInsets.only(top: 24), child: Text(
            context.t('Written by AI. Tap an item to check what was actually said.', 'مكتوب بالذكاء الاصطناعي. دوس على أي نقطة تشوف اتقال إيه بالظبط.'), style: context.type.bodySmall)),
      ]);

  Widget _title(BuildContext context, String t) => Padding(padding: const EdgeInsets.only(top: 24, bottom: 6), child: Text(t, style: context.type.titleMedium));

  List<Widget> _points(BuildContext context, String title, List<Point> points) => points.isEmpty ? const [] : [
        _title(context, title),
        for (final p in points)
          Card(clipBehavior: Clip.antiAlias, child: ListTile(title: Text(p.text, textDirection: directionOf(p.text)), trailing: const Icon(Icons.format_quote, size: 18), onTap: () => _show(p.segment))),
      ];
}

class Transcript extends StatefulWidget {
  const Transcript({super.key, required this.lines, this.marked, this.names = const {}, this.onSpeaker});
  final List<Segment> lines;
  final int? marked;
  final Map<String, String> names;
  final void Function(int speaker)? onSpeaker; // null: names cannot be changed
  @override
  State<Transcript> createState() => _TranscriptState();
}

class _TranscriptState extends State<Transcript> {
  final _center = GlobalKey();

  @override
  Widget build(BuildContext context) {
    if (widget.lines.isEmpty) return Notice(icon: Icons.notes, title: context.t('No text yet', 'لسه مفيش نص'), body: '');
    // The marked line anchors the list, so it opens there however long the transcript is.
    final found = widget.lines.indexWhere((l) => l.idx == widget.marked), at = found < 0 ? 0 : found;
    Widget line(int i) {
      final l = widget.lines[i], on = l.idx == widget.marked;
      final who = l.speaker, newVoice = who != null && (i == 0 || widget.lines[i - 1].speaker != who);
      final row = Container(
        color: on ? context.colors.primaryContainer : null,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 12, children: [
          Text(clock(l.start), textDirection: TextDirection.ltr, style: context.type.labelSmall),
          Expanded(child: Text(l.text, textDirection: directionOf(l.text), style: context.type.bodyLarge?.copyWith(color: on ? context.colors.onPrimaryContainer : null))),
        ]),
      );
      if (!newVoice) return row;
      final name = Text(widget.names['$who'] ?? context.t('Speaker $who', 'متحدث $who'), style: context.type.titleSmall?.copyWith(color: context.colors.primary));
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, top: 8),
          child: widget.onSpeaker == null ? Padding(padding: const EdgeInsets.all(8), child: name)
              : TextButton(onPressed: () => widget.onSpeaker!(who), child: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [name, const Icon(Icons.edit_outlined, size: 16)])),
        ),
        row,
      ]);
    }

    return SelectionArea(
      child: CustomScrollView(key: ValueKey(widget.marked), center: _center, slivers: [
        SliverList.builder(itemCount: at, itemBuilder: (_, i) => line(at - 1 - i)),
        SliverList.builder(key: _center, itemCount: widget.lines.length - at, itemBuilder: (_, i) => line(at + i)),
      ]),
    );
  }
}
