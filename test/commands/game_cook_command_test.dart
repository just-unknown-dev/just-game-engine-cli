// `just game cook` and `just game build --cook`: which assets are cooked,
// what the build finds in the project while it runs, and that the project
// is as it was afterwards. The cooking itself is the editor package's; here
// a launcher stands in for the Flutter test that does it.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:just_core_cli/just_core_cli.dart';
import 'package:just_core_cli/project.dart' show ProjectTransaction;
import 'package:just_game_engine_cli/just_game_engine_cli.dart';
import 'package:test/test.dart';

import '../support/fake_launcher.dart';

const _pubspec = '''
name: game
dependencies:
  flutter:
    sdk: flutter
flutter:
  uses-material-design: true
  assets:
    # The models.
    - assets/models/
    - "assets/materials/"   # with their maps
    - path: assets/maps/
      flavors:
        - paid
    - assets/lone/one.glb
    - packages/kit/assets/a.glb
  fonts:
    - family: X
      fonts:
        - asset: fonts/x.ttf
''';

void main() {
  late Directory tmp;
  late GameHarness h;

  String text(String path) => File('${h.project.root}/$path').readAsStringSync();
  bool there(String path) => File('${h.project.root}/$path').existsSync();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('just_cook_');
    File(
      '${tmp.path}/flutter/bin/flutter${Platform.isWindows ? '.bat' : ''}',
    ).createSync(recursive: true);
    h = GameHarness('${tmp.path}/game')
      ..env = {'FLUTTER_ROOT': '${tmp.path}/flutter'}
      ..write('pubspec.yaml', _pubspec)
      ..write('lib/main.dart', "const icon = 'named.png';")
      ..write('assets/models/tree.glb', 'TREE')
      ..write('assets/models/car.gltf', jsonEncode({
        'buffers': [{'uri': 'car.bin'}],
        'images': [{'uri': 'car.png'}],
      }))
      ..write('assets/models/car.bin', 'BIN')
      ..write('assets/models/car.png', 'PNG')
      ..write('assets/models/bad.glb', 'BAD')
      ..write('assets/lone/one.glb', 'ONE')
      ..write('assets/materials/wall.material.json', jsonEncode({
        'formatVersion': 1,
        'colorMap': 'assets/maps/wall.png',
        'normalMap': 'assets/maps/wall_n.png',
        'emissionMap': 'assets/maps/named.png',
      }))
      ..write('assets/maps/wall.png', 'WALL')
      ..write('assets/maps/wall_n.png', 'WALL_N')
      ..write('assets/maps/named.png', 'NAMED');
    resolve(Directory(h.project.root), const []);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  /// Stands in for the cook, and for `flutter build` with [onBuild].
  void launch({int Function()? onBuild, List<String> warnings = const []}) {
    h.launcher.exitCodeFor = (args) {
      if (args.first != 'test') return onBuild?.call() ?? 0;
      final job = jsonDecode(text('.dart_tool/just_cook/job.json')) as Map;
      Map<String, Object?> cooked(String path, String output, List<String> files) {
        if (path.contains('bad')) {
          return {
            'path': path, 'files': const <String>[], 'sourceBytes': 0, 'bytes': 0, //
            'textureBytes': 0, 'fresh': false, 'warnings': const <String>[], 'error': 'no glTF',
          };
        }
        File('${job['out']}/$output')
          ..createSync(recursive: true)
          ..writeAsStringSync('COOKED ${job['compression']} $path');
        return {
          'path': path, 'output': output, 'files': files, 'sourceBytes': 4 << 20, //
          'bytes': 1 << 20, 'textureBytes': 2 << 20, 'fresh': false, 'warnings': warnings,
        };
      }

      File(job['result'] as String).writeAsStringSync(jsonEncode({
        'models': [
          for (final p in (job['models'] as List).cast<String>())
            cooked(p, p.endsWith('.jmodel') ? p : '$p.jmodel', [
              if (p.endsWith('.gltf')) ...['assets/models/car.bin', 'assets/models/car.png'],
            ]),
        ],
        'maps': [
          for (final p in (job['maps'] as Map).keys.cast<String>()) cooked(p, '$p.ktx2', const []),
        ],
        // An editor older than sounds' settings leaves them out.
        if ((job['sounds'] as List).isNotEmpty)
          'sounds': [for (final p in (job['sounds'] as List).cast<String>()) cooked(p, p, const [])],
      }));
      return 0;
    };
  }

  test('the pubspec\'s assets are read as Flutter reads them', () {
    expect(ReleaseAssets.assetEntries(_pubspec), [
      'assets/models/',
      'assets/materials/',
      'assets/maps/',
      'assets/lone/one.glb',
      'packages/kit/assets/a.glb',
    ]);
    expect(ReleaseAssets.assetEntries('name: a\nflutter:\n  assets:\n  - a/\n  - b.png\n'), ['a/', 'b.png']);
    expect(ReleaseAssets.assetEntries('name: a\n'), isEmpty);
    final assets = ReleaseAssets.of(h.project);
    expect(assets.models, ['assets/models/bad.glb', 'assets/models/car.gltf', 'assets/models/tree.glb']);
    expect(assets.maps, {
      'assets/maps/wall.png': true,
      'assets/maps/wall_n.png': false,
      'assets/maps/named.png': true,
    });
    expect(assets.unlisted, ['assets/lone/one.glb']);
  });

  test('a warning many files share is said once, with how to get levels of detail', () async {
    launch(warnings: ['Its levels of detail are not built.']);
    h.project.file('assets/models/bad.glb').deleteSync();
    expect(await h.just(['game', 'cook']), 0, reason: '${h.err}');
    var said = '${h.out}${h.err}';
    expect('levels of detail are not built'.allMatches(said), hasLength(1));
    expect(said, contains('assets/models/car.gltf, assets/models/tree.glb and 3 more'));
    expect(said, isNot(contains('just_meshopt')), reason: 'the game has no lod kit');
    h.write('.dart_tool/package_config.json', '{"packages": [{"name": "just_lod_kit"}]}');
    h.out.clear();
    h.err.clear();
    expect(await h.just(['game', 'cook']), 0, reason: '${h.err}');
    said = '${h.out}${h.err}';
    expect(said, contains('add "just_meshopt:" with "build: true"'));
  });

  test('cook packs for the platform, and leaves the project alone', () async {
    launch();
    h.project.file('assets/models/bad.glb').deleteSync();
    expect(await h.just(['game', 'cook', '--platform', 'apk', '--json']), 0, reason: '${h.err}');
    final result = (jsonDecode('${h.out}') as Map)['result'] as Map;
    expect(result['compression'], 'etc2');
    expect(result['files'], hasLength(5));
    expect(text('.dart_tool/just_cook/etc2/assets/models/tree.glb.jmodel'), startsWith('COOKED etc2'));
    expect(there('assets/models/tree.glb.jmodel'), isFalse);
    // What runs is a test that knows its job, without a kit the game lacks.
    final test = text('.dart_tool/just_cook/cook_test.dart');
    expect(test, contains('ReleaseCook.runJob('));
    expect(test, isNot(contains('just_lod_kit')));
    expect('${h.err}', contains('one.glb is listed by itself'));
  });

  test('a file that can\'t be cooked is told, and fails the cook', () async {
    launch();
    expect(await h.just(['game', 'cook', '--platform', 'apk']), 1);
    expect('${h.err}', contains('bad.glb is not cooked: no glTF'));
  });

  test('a platform or a packing there is none of is a usage failure', () async {
    expect(await h.just(['game', 'cook', '--platform', 'amiga']), ExitCodes.usage);
    expect(await h.just(['game', 'cook', '--compression', 'zip']), ExitCodes.usage);
  });

  test('build --cook ships the cooked files, then puts the project back', () async {
    h.write('assets/models/tree.glb.jmodel', 'MINE');
    final during = <String, String?>{};
    launch(
      onBuild: () {
        for (final p in [
          'assets/models/tree.glb', 'assets/models/tree.glb.jmodel', 'assets/models/car.gltf', //
          'assets/models/car.bin', 'assets/models/bad.glb', 'assets/maps/wall.png',
          'assets/maps/wall.png.ktx2', 'assets/maps/named.png', 'assets/lone/one.glb',
        ]) {
          during[p] = text(p);
        }
        return 0;
      },
    );
    expect(await h.just(['game', 'build', 'apk', '--cook']), 0, reason: '${h.err}');
    expect(during['assets/models/tree.glb.jmodel'], startsWith('COOKED etc2'));
    expect(during['assets/maps/wall.png.ktx2'], startsWith('COOKED etc2'));
    for (final p in ['assets/models/tree.glb', 'assets/models/car.gltf', 'assets/models/car.bin', 'assets/maps/wall.png']) {
      expect(during[p], startsWith('Cooked:'), reason: p);
    }
    expect(during['assets/models/bad.glb'], 'BAD', reason: 'not cooked');
    expect(during['assets/maps/named.png'], 'NAMED', reason: 'the code names it');
    expect(during['assets/lone/one.glb'], 'ONE');
    // And after.
    expect(text('assets/models/tree.glb'), 'TREE');
    expect(text('assets/models/tree.glb.jmodel'), 'MINE');
    expect(text('assets/models/car.bin'), 'BIN');
    expect(text('assets/maps/wall.png'), 'WALL');
    expect(there('assets/maps/wall.png.ktx2'), isFalse);
    expect(there('assets/models/car.gltf.jmodel'), isFalse);
  });

  test('a cooked model with no source is packed in its own place', () async {
    h
      ..write('assets/models/city.hlod.jmodel', 'PROXIES')
      ..write('assets/models/tree.glb.jmodel', 'OLD');
    expect(ReleaseAssets.of(h.project).models, [
      'assets/models/bad.glb',
      'assets/models/car.gltf',
      'assets/models/city.hlod.jmodel',
      'assets/models/tree.glb',
    ]);
    String? during;
    launch(
      onBuild: () {
        during = text('assets/models/city.hlod.jmodel');
        return 0;
      },
    );
    expect(await h.just(['game', 'build', 'apk', '--cook']), 0, reason: '${h.err}');
    expect(during, startsWith('COOKED etc2'));
    expect(text('assets/models/city.hlod.jmodel'), 'PROXIES');
    expect(text('assets/models/tree.glb.jmodel'), 'OLD');
  });

  test('a sound with import settings ships smaller, in its own place', () async {
    const settings = {'formatVersion': 1, 'mono': true};
    h
      ..write('assets/maps/hit.wav', 'HIT')
      ..write('assets/maps/hit.wav.import.json', jsonEncode(settings))
      ..write('assets/maps/step.wav', 'STEP')
      ..write('assets/maps/wind.wav', 'WIND')
      ..write('assets/maps/wind.wav.import.json', '{"formatVersion": 1, "mono": false}')
      ..write('assets/maps/song.ogg', 'SONG')
      ..write('assets/maps/song.ogg.import.json', jsonEncode(settings));
    expect(ReleaseAssets.of(h.project).sounds, ['assets/maps/hit.wav']);
    final during = <String, String?>{};
    launch(
      onBuild: () {
        for (final p in ['hit.wav', 'step.wav', 'wind.wav', 'song.ogg']) {
          during[p] = text('assets/maps/$p');
        }
        return 0;
      },
    );
    expect(await h.just(['game', 'build', 'apk', '--cook']), 0, reason: '${h.err}');
    expect(during, {
      'hit.wav': 'COOKED etc2 assets/maps/hit.wav',
      'step.wav': 'STEP',
      'wind.wav': 'WIND',
      'song.ogg': 'SONG',
    });
    expect(text('assets/maps/hit.wav'), 'HIT');
  });

  test('a build that fails puts the project back too', () async {
    launch(onBuild: () => 3);
    expect(await h.just(['game', 'build', 'apk', '--cook']), 1);
    expect(text('assets/models/tree.glb'), 'TREE');
    expect(there('assets/models/tree.glb.jmodel'), isFalse);
  });

  test('a build cut off is put back by the next', () async {
    // Killed while it built: the journal is there, nothing rolled back.
    final change = ProjectTransaction.begin(h.project, trash: 'cook')
      ..write('assets/models/tree.glb', 'Cooked')
      ..write('assets/models/tree.glb.jmodel', 'COOKED');
    expect(change.dir.existsSync(), isTrue);
    launch(
      onBuild: () {
        expect(text('assets/models/tree.glb'), 'TREE');
        expect(there('assets/models/tree.glb.jmodel'), isFalse);
        return 0;
      },
    );
    expect(await h.just(['game', 'build', 'apk']), 0, reason: '${h.err}');
    expect(text('assets/models/tree.glb'), 'TREE');
  });
}
