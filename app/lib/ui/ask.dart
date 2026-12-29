import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/models.dart';
import '../data/repo.dart';
import 'session.dart';

class AskTab extends StatefulWidget {
  const AskTab({super.key, required this.ws});
  final String ws;
  @override
  State<AskTab> createState() => _AskTabState();
}

class _AskTabState extends State<AskTab> {
  final _input = TextEditingController();
  List<ChatMessage>? _messages;
  bool _busy = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final m = await app.repo.chat(widget.ws);
      if (mounted) setState(() { _messages = m; _failed = false; });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _ask(String q) async {
    q = q.trim();
    if (q.isEmpty || _busy) return;
    if (!app.aiAllowed) return context.say(context.t('Turn on AI processing in Settings first.', 'شغل معالجة الذكاء الاصطناعي من الإعدادات الأول.'));
    final before = _messages!;
    _input.clear();
    setState(() { _busy = true; _messages = [...before, ChatMessage.mine(q)]; });
    try {
      await app.repo.ask(widget.ws, q);
      await _load();
    } on Object catch (e) {
      if (mounted) {
        setState(() => _messages = before);
        _input.text = q; // nothing typed is lost
        e is ServiceError && e.code == 'busy'
            ? context.say(context.t('The AI is busy. Try again in a minute.', 'الذكاء الاصطناعي مشغول. جرب كمان دقيقة.'))
            : context.sayFailed();
      }
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = _messages;
    if (m == null) return _failed ? loadFailed(context, _load) : const Center(child: CircularProgressIndicator());
    return Column(children: [
      Expanded(
        child: m.isEmpty
            ? Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: Column(spacing: 10, children: [
                Text(context.t('Ask your memories', 'اسأل ذكرياتك'), style: context.type.headlineSmall),
                Text(context.t('Answers come only from this workspace, with the words they are based on.', 'الإجابات من مساحة العمل دي بس، ومعاها الكلام اللي اعتمدت عليه.'), textAlign: TextAlign.center),
                for (final q in [
                  context.t('What did we decide recently?', 'إيه آخر القرارات اللي أخدناها؟'),
                  context.t('What did I promise to do?', 'أنا وعدت أعمل إيه؟'),
                  context.t('What is the next deadline?', 'إيه أقرب deadline؟'),
                ]) ActionChip(label: Text(q), onPressed: () => _ask(q)),
              ])))
            : ListView(reverse: true, padding: const EdgeInsets.all(16), children: [
                if (_busy) Padding(padding: const EdgeInsets.all(12), child: Text(context.t('Looking through your memories…', 'بدور في ذكرياتك…'))),
                for (final x in m.reversed) _bubble(context, x),
              ]),
      ),
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 12),
          child: Row(children: [
            Expanded(child: TextField(controller: _input, minLines: 1, maxLines: 4, maxLength: 1000, textInputAction: TextInputAction.send, onSubmitted: _ask,
                decoration: InputDecoration(counterText: '', hintText: context.t('Ask about a conversation', 'اسأل عن محادثة')))),
            IconButton(tooltip: context.t('Send', 'ابعت'), icon: const Icon(Icons.send), color: context.colors.primary, onPressed: _busy ? null : () => _ask(_input.text)),
          ]),
        ),
      ),
    ]);
  }

  Widget _bubble(BuildContext context, ChatMessage m) => Align(
        alignment: m.mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .86),
          margin: const EdgeInsets.symmetric(vertical: 6), padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: m.mine ? context.colors.primary : context.colors.surfaceContainerLow, borderRadius: BorderRadius.circular(16),
            border: m.mine ? null : Border.all(color: context.colors.outlineVariant)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 8, children: [
            SelectableText(m.text, textDirection: directionOf(m.text), style: TextStyle(color: m.mine ? context.colors.onPrimary : null, fontSize: 16, height: 1.45)),
            for (final c in m.citations)
              InkWell(
                onTap: () => openSession(context, c.sessionId, segment: c.segment),
                child: Container(
                  padding: const EdgeInsetsDirectional.only(start: 10, top: 6, bottom: 6),
                  decoration: BoxDecoration(border: BorderDirectional(start: BorderSide(color: context.colors.tertiary, width: 3))),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c.quote, textDirection: directionOf(c.quote)),
                    Text('${c.title}, ${context.day(DateTime.parse(c.date))}', style: context.type.labelSmall),
                  ]),
                ),
              ),
          ]),
        ),
      );
}
