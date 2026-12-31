/// `just game mcp`'s connection to the running level editor.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder;

import 'package:just_game_engine_formats/just_game_engine_formats.dart'
    show EditorBridgeAddress;
import 'package:meta/meta.dart';

/// Why the editor did not do what was asked, in words for the assistant.
@internal
final class EditorLinkException implements Exception {
  /// Not done, because of [message].
  const EditorLinkException(this.message);

  /// The reason.
  final String message;

  @override
  String toString() => message;
}

/// Talks to the level editor that has the game at a folder open, over the
/// assistant bridge its author switched on ([EditorBridgeAddress]).
///
/// Connects at the first thing asked and stays connected, so the editor can
/// show who is there; an editor started again since is connected to again.
@internal
final class EditorLink {
  /// The editor of the game at [projectRoot], open when [editorOpen] says
  /// so.
  EditorLink({
    required this.projectRoot,
    required this.editorOpen,
    this.patience = const Duration(minutes: 2),
  });

  /// The game's folder.
  final String projectRoot;

  /// Whether the editor has the game open.
  final bool Function() editorOpen;

  /// How long to wait for an answer: opening a large level takes a while.
  final Duration patience;

  _Connection? _connection;

  /// Asks the editor to do [action] with [args], for the assistant called
  /// [client]; gives what came of it. Throws an [EditorLinkException] with
  /// the editor's reason when it does not, or with what to do when no editor
  /// can be reached.
  Future<Object?> ask(
    String action,
    Map<String, Object?> args, {
    required String client,
  }) async {
    final connection = await _connected(client);
    return connection.ask({'do': action, 'args': args}, patience);
  }

  Future<_Connection> _connected(String client) async {
    if (_connection case final open? when open.isOpen) return open;
    final file = File('$projectRoot/${EditorBridgeAddress.path}');
    EditorBridgeAddress? address;
    try {
      address = EditorBridgeAddress.decode(file.readAsStringSync());
    } on FileSystemException {
      address = null;
    }
    if (address == null) throw _closed();
    if (address.protocol != EditorBridgeAddress.currentProtocol) {
      throw const EditorLinkException(
        'The level editor and this just tool are of different versions: '
        'update the older one (`just upgrade`).',
      );
    }
    final Socket socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        address.port,
        timeout: const Duration(seconds: 5),
      );
    } on SocketException {
      throw _closed();
    } on TimeoutException {
      throw _closed();
    }
    final connection = _Connection(socket);
    try {
      await connection.ask({
        'do': 'hello',
        'token': address.token,
        'client': client,
        'protocol': EditorBridgeAddress.currentProtocol,
      }, const Duration(seconds: 10));
    } on EditorLinkException {
      connection.close();
      // Another program has the port of an editor that crashed, or the
      // editor was started again between the reading and the greeting.
      throw _closed();
    }
    return _connection = connection;
  }

  EditorLinkException _closed() => EditorLinkException(
    editorOpen()
        ? 'The level editor is open, but AI assistants are not let in. Ask '
              'the person you work for to switch it on in the editor: '
              'Settings (Ctrl+,) > AI assistants > Let AI assistants change '
              'this level.'
        : 'The level editor is not open. Start it with `just game run '
              '--editor`, or ask the person you work for to; then they switch '
              'on Settings > AI assistants > Let AI assistants change this '
              'level.',
  );

  /// Leaves the editor.
  void close() {
    _connection?.close();
    _connection = null;
  }
}

/// One open connection to an editor.
final class _Connection {
  _Connection(this._socket) {
    unawaited(_socket.done.then((_) => close(), onError: (_) => close()));
    _socket.listen(_read, onError: (Object _) => close(), onDone: close);
  }

  final Socket _socket;
  final Map<int, Completer<Object?>> _asked = {};
  BytesBuilder _line = BytesBuilder(copy: false);
  int _next = 1;

  bool isOpen = true;

  Future<Object?> ask(Map<String, Object?> request, Duration patience) {
    if (!isOpen) throw _gone;
    final id = _next++;
    final answer = _asked[id] = Completer<Object?>();
    final line = utf8.encode(jsonEncode({'id': id, ...request}));
    if (line.length >= EditorBridgeAddress.maxRequestBytes) {
      _asked.remove(id);
      throw const EditorLinkException(
        'That is too much at once for the editor: do it in smaller parts.',
      );
    }
    _socket
      ..add(line)
      ..add(const [10]);
    return answer.future.timeout(
      patience,
      onTimeout: () {
        _asked.remove(id);
        throw EditorLinkException(
          'The editor did not answer in ${patience.inSeconds} seconds: it may '
          'be waiting for its author to answer a question.',
        );
      },
    );
  }

  void _read(List<int> bytes) {
    var from = 0;
    while (true) {
      final end = bytes.indexOf(10, from);
      _line.add(bytes.sublist(from, end < 0 ? bytes.length : end));
      if (_line.length > EditorBridgeAddress.maxReplyBytes) return close();
      if (end < 0) return;
      _answer(utf8.decode(_line.takeBytes(), allowMalformed: true));
      _line = BytesBuilder(copy: false);
      from = end + 1;
    }
  }

  void _answer(String line) {
    final Object? json;
    try {
      json = jsonDecode(line);
    } on FormatException {
      return close();
    }
    if (json is! Map) return close();
    final asked = _asked.remove(json['id']);
    if (asked == null) return;
    if (json['error'] case final String why) {
      asked.completeError(EditorLinkException(why));
    } else {
      asked.complete(json['ok']);
    }
  }

  static const _gone = EditorLinkException(
    'The level editor closed, or its author switched assistants off, before '
    'it answered. Look at editor_state before you go on.',
  );

  void close() {
    if (!isOpen) return;
    isOpen = false;
    for (final asked in _asked.values.toList()) {
      asked.completeError(_gone);
    }
    _asked.clear();
    _socket.destroy();
  }
}
