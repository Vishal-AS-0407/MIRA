// Server-Sent Events, just enough for GET /api/chat/stream: `event:` and `data:` fields, events separated by a
// blank line, and comment lines (`: ping`) that only show the connection is alive.
import 'dart:convert';

class SseEvent {
  const SseEvent(this.event, this.data);

  /// Event name; 'message' when the server sent none.
  final String event;
  final String data;

  @override
  String toString() => 'SseEvent($event, $data)';
}

/// Line-by-line parser: feed every line of the response (without its line ending) to [addLine].
class SseParser {
  String _event = '';
  final List<String> _data = [];

  /// Returns the finished event when [line] is the blank line that ends one, else null.
  SseEvent? addLine(String line) {
    if (line.isEmpty) {
      final event = _data.isEmpty ? null : SseEvent(_event.isEmpty ? 'message' : _event, _data.join('\n'));
      _event = '';
      _data.clear();
      return event;
    }
    if (line.startsWith(':')) return null; // comment (keep-alive ping)
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'event') {
      _event = value;
    } else if (field == 'data') {
      _data.add(value);
    }
    return null; // id / retry / unknown fields are not used
  }
}

/// The events in a text/event-stream response body. (Plain transforms, so cancelling the subscription cancels the
/// response at once.)
Stream<SseEvent> sseEvents(Stream<List<int>> bytes) {
  final parser = SseParser();
  return bytes
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .map(parser.addLine)
      .where((e) => e != null)
      .cast<SseEvent>();
}
