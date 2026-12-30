typedef Json = Map<String, dynamic>;

List<Json> _list(Object? v) => (v as List? ?? const []).cast<Json>();

class Workspace {
  Workspace(Json j) : id = j['id'], name = j['name'], isBusiness = j['kind'] == 'business';
  final String id, name;
  final bool isBusiness;
}

/// A statement tied to the transcript line it came from.
class Point {
  Point(Json j) : text = j['text'], segment = j['segment_idx'];
  final String text;
  final int? segment;
}

class Session {
  Session(Json j)
      : id = j['id'],
        workspaceId = j['workspace_id'],
        ownerId = j['user_id'],
        title = j['title'],
        status = j['status'],
        error = j['error'],
        startedAt = DateTime.parse(j['started_at']).toLocal(),
        duration = Duration(seconds: j['duration_seconds'] ?? 0),
        summary = j['summary'],
        audioDeleted = j['audio_deleted_at'] != null,
        progress = (j['progress'] as num? ?? 0).toDouble(),
        speakerNames = (j['speaker_names'] as Map? ?? const {}).cast<String, String>(),
        decisions = _list(j['decisions']).map(Point.new).toList(),
        followUps = _list(j['follow_ups']).map(Point.new).toList();
  final String id, workspaceId, ownerId, title, status;
  final String? error, summary;
  final DateTime startedAt;
  final Duration duration;
  final bool audioDeleted;
  final double progress; // of the transcription, 0 to 1
  final Map<String, String> speakerNames; // chosen by the user, by speaker number
  final List<Point> decisions, followUps;
  bool get ready => status == 'ready';
  bool get failed => status == 'failed';
}

class Segment {
  Segment(Json j) : idx = j['idx'], start = Duration(seconds: (j['start_seconds'] as num).toInt()), text = j['text'], speaker = j['speaker'];
  final int idx;
  final int? speaker; // guessed from the voice; null when unknown
  final Duration start;
  final String text;
}

class Todo {
  Todo(Json j)
      : id = j['id'],
        title = j['title'],
        isCommitment = j['kind'] == 'commitment',
        owner = j['owner_name'],
        due = j['due_date'] == null ? null : DateTime.parse(j['due_date']),
        done = j['done'],
        sessionId = j['session_id'],
        segment = j['source_segment_idx'];
  final String id, title;
  final bool isCommitment, done;
  final String? owner, sessionId;
  final DateTime? due;
  final int? segment;
}

class Suggestion {
  Suggestion(Json j)
      : id = j['id'], text = j['text'], reason = j['reason'], sessionId = j['session_id'], segment = j['source_segment_idx'];
  final String id, text, reason, sessionId;
  final int? segment;
}

class Citation {
  Citation(Json j) : sessionId = j['session_id'], segment = j['segment_idx'], title = j['title'], date = j['date'], quote = j['quote'];
  final String sessionId, title, date, quote;
  final int? segment;
}

class ChatMessage {
  ChatMessage(Json j) : mine = j['role'] == 'user', text = j['content'], citations = _list(j['citations']).map(Citation.new).toList();
  ChatMessage.mine(this.text) : mine = true, citations = const [];
  final bool mine;
  final String text;
  final List<Citation> citations;
}

class Hit {
  Hit(Json j, {required this.isSummary})
      : sessionId = j['session_id'], title = j['title'], date = DateTime.parse(j['started_at']).toLocal(),
        text = (isSummary ? j['summary'] : j['snippet']) ?? '', segment = j['segment_idx'];
  final String sessionId, title, text;
  final DateTime date;
  final int? segment;
  final bool isSummary;
}
