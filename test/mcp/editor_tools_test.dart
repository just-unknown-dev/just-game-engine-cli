// `just game mcp`'s tools for the open level: over a real MCP connection on
// one side, and on the other a small server that answers as the editor does.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/client.dart';
import 'package:just_game_engine_cli/src/mcp/editor_link.dart';
import 'package:just_game_engine_cli/src/mcp/editor_tools.dart';
import 'package:just_game_engine_cli/src/mcp/game_knowledge.dart';
import 'package:just_game_engine_cli/src/mcp/game_mcp_server.dart';
import 'package:just_game_engine_formats/just_game_engine_formats.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

/// Answers as the editor's bridge does: a greeting with the right token,
/// then whatever [reply] says.
class _Editor {
  _Editor(this._server, this.token);

  static Future<_Editor> start(
    Directory game, {
    String token = 's3cret',
  }) async {
    final editor = _Editor(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      token,
    );
    editor._server.listen(editor._take);
    File('${game.path}/${EditorBridgeAddress.path}')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        EditorBridgeAddress(
          port: editor._server.port,
          token: 's3cret',
        ).encode(),
      );
    return editor;
  }

  final ServerSocket _server;
  final String token;
  final List<Socket> _open = [];
  final List<String> clients = [];
  final List<(String, Object?)> asked = [];
  Map<String, Object?> Function(String action, Object? args) reply = (_, _) => {
    'ok': {'done': true},
  };

  void _take(Socket socket) {
    _open.add(socket);
    var known = false;
    utf8.decoder.bind(socket).transform(const LineSplitter()).listen((line) {
      final json = jsonDecode(line) as Map;
      Map<String, Object?> answer;
      if (!known) {
        known = json['do'] == 'hello' && json['token'] == token;
        answer = known ? {'ok': {}} : {'error': 'Not let in.'};
        if (known) clients.add(json['client'] as String);
      } else {
        asked.add((json['do'] as String, json['args']));
        answer = reply(json['do'] as String, json['args']);
      }
      socket.write('${jsonEncode({'id': json['id'], ...answer})}\n');
    }, onError: (_) {});
  }

  Future<void> stop() async {
    for (final socket in _open) {
      socket.destroy();
    }
    await _server.close();
  }
}

void main() {
  late Directory game;
  late bool editorOpen;
  late ServerConnection server;

  setUp(() async {
    game = Directory.systemTemp.createTempSync('editor_tools_');
    File('${game.path}/pubspec.yaml').writeAsStringSync('name: game\n');
    editorOpen = true;
    final channel = StreamChannelController<String>();
    GameMcpServer(
      channel.local,
      knowledge: GameKnowledge.read(game.path),
      editorOpen: () => editorOpen,
      runJust: (_) async => (exitCode: 0, document: null, messages: ''),
    );
    final client = MCPClient(Implementation(name: 'claude-code', version: '1'));
    server = client.connectServer(channel.foreign);
    await server.initialize(
      InitializeRequest(
        protocolVersion: ProtocolVersion.latestSupported,
        capabilities: client.capabilities,
        clientInfo: client.implementation,
      ),
    );
    server.notifyInitialized();
  });

  tearDown(() async {
    await server.shutdown();
    game.deleteSync(recursive: true);
  });

  Future<CallToolResult> call(String tool, [Map<String, Object?>? args]) =>
      server.callTool(CallToolRequest(name: tool, arguments: args));
  String text(CallToolResult result) =>
      (result.content.single as TextContent).text;

  test('every tool is offered, and says whether it changes anything', () async {
    final tools = (await server.listTools()).tools;
    for (final (:action, :tool) in editorTools) {
      final offered = tools.singleWhere((t) => t.name == tool.name);
      expect(tool.name, 'editor_$action');
      expect(
        offered.toolAnnotations?.readOnlyHint,
        isNotNull,
        reason: tool.name,
      );
    }
    final reading = {
      for (final (:action, :tool) in editorTools)
        if (tool.toolAnnotations!.readOnlyHint!) action,
    };
    expect(reading, {
      'state',
      'game_rules',
      'entities',
      'entity',
      'component_types',
      'picture',
    });
  });

  test('asks the editor, under the name of the assistant', () async {
    final editor = await _Editor.start(game);
    addTearDown(editor.stop);
    editor.reply = (_, args) => {
      'ok': {'entity': args},
    };
    final result = await call('editor_add_entity', {
      'name': 'Lamp',
      'at': {'x': 10, 'y': 20},
    });
    expect(result.isError, isNot(true));
    expect(editor.clients, ['Claude Code']);
    expect(editor.asked.single.$1, 'add_entity');
    expect(jsonDecode(text(result)), {
      'entity': {
        'name': 'Lamp',
        'at': {'x': 10, 'y': 20},
      },
    });

    // The same connection for the next.
    await call('editor_undo');
    expect(editor.clients, hasLength(1));
  });

  test('a refusal comes back as an error, in the editor\'s words', () async {
    final editor = await _Editor.start(game);
    addTearDown(editor.stop);
    editor.reply = (_, _) => {'error': 'There is no entity called "Lmap".'};
    final result = await call('editor_entity', {'entity': 'Lmap'});
    expect(result.isError, isTrue);
    expect(text(result), 'There is no entity called "Lmap".');
  });

  test('a picture is a picture', () async {
    final editor = await _Editor.start(game);
    addTearDown(editor.stop);
    editor.reply = (_, _) => {
      'ok': {'png': 'iVBORw0KGgo=', 'width': 1, 'height': 1},
    };
    final content = (await call('editor_picture')).content;
    expect((content.first as ImageContent).mimeType, 'image/png');
    expect((content.first as ImageContent).data, 'iVBORw0KGgo=');
    expect((content.last as TextContent).text, contains('"width":1'));
    expect((content.last as TextContent).text, isNot(contains('png')));

    editor.reply = (_, _) => {
      'ok': {'png': 'iVBORw0KGgo='},
    };
    expect((await call('editor_picture')).content, hasLength(1));
  });

  test('an answer is JSON, a line for what fits one', () async {
    final editor = await _Editor.start(game);
    addTearDown(editor.stop);
    final level = {
      'total': 40,
      'entities': [
        for (var i = 0; i < 40; i++)
          {
            'id': i,
            'name': 'Coin "$i"',
            'at': [1.5, 2, 0],
          },
      ],
      'scenes': [for (var i = 0; i < 80; i++) 'level_$i'],
      'nothing': <Object?>[],
    };
    editor.reply = (_, _) => {'ok': level};
    final text =
        ((await call('editor_entities')).content.single as TextContent).text;
    expect(jsonDecode(text), level);
    expect(
      text.split('\n'),
      contains(r'  {"id":7,"name":"Coin \"7\"","at":[1.5,2,0]},'),
    );
    expect(text.split('\n'), hasLength(47));
  });

  test('the rules come as they are written', () async {
    final editor = await _Editor.start(game);
    addTearDown(editor.stop);
    editor.reply = (_, _) => {
      'ok': {
        'rules': [
          {
            'of': 'Playroll',
            'guide': '# Rules\n\n- One card.',
            'tools': [
              {'name': 'draw_art'},
            ],
          },
        ],
        'brokenNow': {},
      },
    };
    final said = text(await call('editor_game_rules'));
    expect(said, startsWith('# Rules\n\n- One card.'));
    expect(said, contains('draw_art'));
    expect(said, contains('brokenNow'));
  });

  test('with no editor open, says how to open it', () async {
    editorOpen = false;
    final result = await call('editor_state');
    expect(result.isError, isTrue);
    expect(text(result), contains('just game run --editor'));
  });

  test('with assistants not let in, says who can', () async {
    final result = await call('editor_state');
    expect(result.isError, isTrue);
    expect(text(result), contains('AI assistants are not let in'));
  });

  test('a stale address — a crashed editor\'s — is no editor', () async {
    final editor = await _Editor.start(game);
    await editor.stop();
    expect((await call('editor_state')).isError, isTrue);
  });

  test('another program on the port is not told anything more', () async {
    final editor = await _Editor.start(game, token: 'another');
    addTearDown(editor.stop);
    final result = await call('editor_state');
    expect(result.isError, isTrue);
    expect(editor.asked, isEmpty);
  });

  test('an editor of another version is said to be', () async {
    File('${game.path}/${EditorBridgeAddress.path}')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        const EditorBridgeAddress(port: 1, token: 'a', protocol: 99).encode(),
      );
    expect(text(await call('editor_state')), contains('different versions'));
  });

  test('an editor closed meanwhile answers what it was asked, and one '
      'started again is found', () async {
    final first = await _Editor.start(game);
    await call('editor_state');
    await first.stop();
    final second = await _Editor.start(game);
    addTearDown(second.stop);
    // The first may be found gone only as it is asked.
    var result = await call('editor_state');
    if (result.isError ?? false) result = await call('editor_state');
    expect(result.isError, isNot(true));
    expect(second.clients, ['Claude Code']);
  });

  test('gives up on an editor that does not answer', () async {
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final open = <Socket>[];
    silent.listen((socket) {
      open.add(socket);
      var first = true;
      socket.listen((_) {
        if (first) socket.write('{"id":1,"ok":{}}\n');
        first = false;
      });
    });
    addTearDown(() async {
      for (final socket in open) {
        socket.destroy();
      }
      await silent.close();
    });
    File('${game.path}/${EditorBridgeAddress.path}')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        EditorBridgeAddress(port: silent.port, token: 'a').encode(),
      );
    final link = EditorLink(
      projectRoot: game.path,
      editorOpen: () => true,
      patience: const Duration(milliseconds: 200),
    );
    addTearDown(link.close);
    await expectLater(
      link.ask('state', const {}, client: 'Test'),
      throwsA(
        isA<EditorLinkException>().having(
          (e) => e.message,
          'message',
          contains('did not answer'),
        ),
      ),
    );
  });
}
