import 'package:supabase_flutter/supabase_flutter.dart' hide Session;

import '../config.dart';
import 'models.dart';

class ServiceError implements Exception {
  ServiceError(this.code);
  final String code; // busy, consent_required, failed
}

/// All reads and writes. The database enforces who may see what; nothing here is trusted for that.
class Repo {
  SupabaseClient get db => Supabase.instance.client;
  String get userId => db.auth.currentUser!.id;

  Future<List<Workspace>> workspaces() async =>
      (await db.from('workspaces').select().order('kind', ascending: false).order('created_at')).map(Workspace.new).toList();

  // ---- consent ----
  Future<Map<String, bool>> consents() async {
    final rows = await db.from('consents').select().eq('version', policyVersion).order('created_at');
    return {for (final r in rows) r['kind'] as String: r['granted'] as bool};
  }

  Future<void> setConsents(Map<String, bool> choices) => db.from('consents').insert([
        for (final c in choices.entries) {'kind': c.key, 'granted': c.value, 'version': policyVersion}
      ]);

  // ---- sessions ----
  static const _sessionFields =
      'id, workspace_id, user_id, title, status, error, started_at, duration_seconds, summary, audio_deleted_at, decisions, follow_ups, progress, speaker_names';

  Future<List<Session>> sessions(String ws, {int from = 0, int count = 50}) async => (await db
          .from('sessions').select(_sessionFields).eq('workspace_id', ws)
          .order('started_at', ascending: false).range(from, from + count - 1))
      .map(Session.new).toList();

  Future<Session?> session(String id) async {
    final row = await db.from('sessions').select(_sessionFields).eq('id', id).maybeSingle();
    return row == null ? null : Session(row);
  }

  Future<List<Segment>> transcript(String sessionId) async {
    final all = <Segment>[];
    while (true) {
      final page = await db.from('segments').select('idx, start_seconds, text, speaker').eq('session_id', sessionId)
          .order('idx').range(all.length, all.length + 999);
      all.addAll(page.map(Segment.new));
      if (page.length < 1000) return all;
    }
  }

  Future<void> rename(String id, String title) => db.from('sessions').update({'title': title}).eq('id', id);

  Future<void> nameSpeakers(String id, Map<String, String> names) => db.from('sessions').update({'speaker_names': names}).eq('id', id);

  Future<void> process(String id) async {
    await db.functions.invoke('process', body: {'session_id': id});
  }

  Future<void> retry(String id) async {
    await db.from('sessions').update({'status': 'queued', 'attempts': 0, 'next_attempt_at': null, 'error': null}).eq('id', id);
    await process(id);
  }

  Future<void> deleteSession(String id) async {
    // Audio first: if this fails the session stays visible and can be deleted again.
    final parts = await db.from('audio_parts').select('path').eq('session_id', id);
    if (parts.isNotEmpty) await db.storage.from('audio').remove([for (final p in parts) p['path'] as String]);
    await db.from('sessions').delete().eq('id', id);
  }

  // ---- tasks and suggestions ----
  Future<List<Todo>> todos(String ws, {String? sessionId}) async {
    var q = db.from('tasks').select().eq('workspace_id', ws);
    if (sessionId != null) q = q.eq('session_id', sessionId);
    return (await q.order('done').order('due_date', ascending: true, nullsFirst: false).order('created_at', ascending: false).limit(300))
        .map(Todo.new).toList();
  }

  /// Open tasks due today or earlier. Read from saved data, so it costs no AI.
  Future<List<Todo>> due(String ws) async {
    final today = DateTime.now().toIso8601String().substring(0, 10);
    return (await db.from('tasks').select().eq('workspace_id', ws).eq('done', false).lte('due_date', today)
            .order('due_date', ascending: true).limit(5))
        .map(Todo.new).toList();
  }

  Future<void> setDone(String id, bool done) => db.from('tasks').update({'done': done}).eq('id', id);
  Future<void> addTodo(String ws, String title) => db.from('tasks').insert({'workspace_id': ws, 'title': title});
  Future<void> deleteTodo(String id) => db.from('tasks').delete().eq('id', id);

  Future<List<Suggestion>> suggestions(String ws) async => (await db.from('suggestions').select()
          .eq('workspace_id', ws).eq('dismissed', false).order('created_at', ascending: false).limit(5))
      .map(Suggestion.new).toList();
  Future<void> dismiss(String id) => db.from('suggestions').update({'dismissed': true}).eq('id', id);

  // ---- search and chat ----
  Future<List<Hit>> search(String ws, String q) async {
    final args = {'q': q, 'ws': ws, 'max_results': 20};
    final r = await Future.wait([
      db.rpc<List<dynamic>>('search_summaries', params: args),
      db.rpc<List<dynamic>>('search_memory', params: args),
    ]);
    return [
      for (final j in r[0]) Hit(j as Json, isSummary: true),
      for (final j in r[1]) Hit(j as Json, isSummary: false),
    ];
  }

  Future<List<ChatMessage>> chat(String ws) async =>
      (await db.from('chat_messages').select().eq('workspace_id', ws).order('created_at', ascending: false).limit(60))
          .reversed.map(ChatMessage.new).toList();

  Future<void> ask(String ws, String question) async {
    try {
      await db.functions.invoke('chat', body: {'workspace_id': ws, 'question': question});
    } on FunctionException catch (e) {
      final d = e.details;
      throw ServiceError(d is Map && d['error'] is String ? d['error'] as String : 'failed');
    }
  }

  Future<void> clearChat(String ws) => db.from('chat_messages').delete().eq('workspace_id', ws);

  // ---- account ----
  Future<List<OAuthGrant>> assistants() => db.auth.oauth.listGrants();
  Future<void> disconnect(String clientId) => db.auth.oauth.revokeGrant(clientId);

  Future<void> deleteAccount() async {
    await db.functions.invoke('delete-account', body: {'confirm': 'DELETE'});
    await db.auth.signOut(scope: SignOutScope.local);
  }
}
