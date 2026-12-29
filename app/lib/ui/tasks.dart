import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../data/models.dart';
import 'session.dart';

class TasksTab extends StatefulWidget {
  const TasksTab({super.key, required this.ws});
  final String ws;
  @override
  State<TasksTab> createState() => _TasksTabState();
}

class _TasksTabState extends State<TasksTab> {
  final _new = TextEditingController();
  List<Todo>? _todos;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _new.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final t = await app.repo.todos(widget.ws);
      if (mounted) setState(() { _todos = t; _failed = false; });
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _do(Future<void> Function() action) async {
    try { await action(); } on Object { if (mounted) context.sayFailed(); }
    await _load();
  }

  void _add() {
    final title = _new.text.trim();
    if (title.isEmpty) return;
    _new.clear();
    _do(() => app.repo.addTodo(widget.ws, title));
  }

  @override
  Widget build(BuildContext context) {
    final todos = _todos;
    if (todos == null) return _failed ? loadFailed(context, _load) : const Center(child: CircularProgressIndicator());
    final today = DateUtils.dateOnly(DateTime.now());
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _new, maxLength: 500, onSubmitted: (_) => _add(), decoration: InputDecoration(counterText: '', hintText: context.t('Add a task', 'ضيف مهمة'),
            suffixIcon: IconButton(tooltip: context.t('Add', 'ضيف'), icon: const Icon(Icons.add), onPressed: _add))),
        const SizedBox(height: 8),
        if (todos.isEmpty) Padding(padding: const EdgeInsets.only(top: 48), child: Notice(icon: Icons.check_circle_outline, title: context.t('No tasks yet', 'لسه مفيش مهام'),
            body: context.t('Tasks and promises from your conversations appear here.', 'المهام والوعود من محادثاتك هتظهر هنا.'))),
        for (final t in todos)
          Dismissible(
            key: ValueKey(t.id), direction: DismissDirection.endToStart,
            background: Container(alignment: AlignmentDirectional.centerEnd, padding: const EdgeInsets.all(16), child: Icon(Icons.delete_outline, color: context.colors.error)),
            confirmDismiss: (_) => confirm(context, title: context.t('Delete this task?', 'تمسح المهمة دي؟'), body: t.title, action: context.t('Delete', 'امسح')),
            onDismissed: (_) { setState(() => _todos = todos.where((x) => x.id != t.id).toList()); _do(() => app.repo.deleteTodo(t.id)); },
            child: Card(child: CheckboxListTile(
              controlAffinity: ListTileControlAffinity.leading, value: t.done, onChanged: (v) => _do(() => app.repo.setDone(t.id, v!)),
              title: Text(t.title, textDirection: directionOf(t.title), style: TextStyle(decoration: t.done ? TextDecoration.lineThrough : null)),
              subtitle: t.owner == null && t.due == null && !t.isCommitment ? null : Text(
                [if (t.isCommitment) context.t('Promise', 'وعد'), ?t.owner, if (t.due != null) context.day(t.due!)].join(' · '),
                style: TextStyle(color: !t.done && t.due != null && t.due!.isBefore(today) ? context.colors.error : null)),
              secondary: t.sessionId == null ? null : IconButton(tooltip: context.t('See where it was said', 'شوف اتقالت فين'), icon: const Icon(Icons.format_quote), onPressed: () => openSession(context, t.sessionId!, segment: t.segment)),
            )),
          ),
      ]),
    );
  }
}
