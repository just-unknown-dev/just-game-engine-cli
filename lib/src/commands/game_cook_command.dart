/// `just game cook`, and what `just game build --cook` does with it.
library;

import 'dart:convert';
import 'dart:io';

import 'package:just_core_cli/just_core_cli.dart';
import 'package:just_core_cli/project.dart';
import 'package:meta/meta.dart';

import '../game/game.dart';
import '../project/project.dart';
import 'flutter_target.dart';

/// `just game cook [--platform …]`: the game's models and material maps
/// decoded, mipped and packed as a platform's GPUs read them, and its
/// sounds made as small as their import settings say, into
/// `.dart_tool/just_cook/<compression>/`. The project's own files stay as they
/// are; `just game build <platform> --cook` ships the cooked ones.
@internal
final class GameCookCommand extends JustCommand {
  /// The command and its options.
  GameCookCommand() {
    argParser.addOption(
      'platform',
      help:
          'What to cook for: ${CookTarget.platforms.keys.join(', ')} '
          '(default: this desktop).',
    );
    CookTarget.addCompression(argParser.addOption);
  }

  @override
  String get name => 'cook';

  @override
  String get description =>
      "Cook the game's models, textures and sounds for a platform: smaller in the "
      "build and in the GPU's memory, and quicker to load. `just game build "
      '<platform> --cook` builds with them.';

  @override
  String get invocation =>
      '${context.invokedAs} game cook [--platform <platform>] '
      '[--compression <kind>]';

  @override
  Future<int> run() async {
    final target = CookTarget.of(
      argResults!.option('platform') ?? desktopPlatform(),
      argResults!.option('compression'),
    );
    final cooked = await ReleaseCooking(this, requireProject(), target).cook();
    if (cooked == null) return 0;
    output.result = cooked.toJson();
    if (cooked.failed.isNotEmpty) {
      throw CommandFailure(
        '${cooked.failed.length} of ${cooked.files.length} files could not '
        'be cooked.',
      );
    }
    return 0;
  }
}

/// A platform cooked for, and how its textures are packed.
@internal
final class CookTarget {
  const CookTarget._(this.platform, this.compression);

  /// The target for [platform] (as `flutter build` names it), its textures
  /// packed as [compression] or, when that is null, as is best there.
  /// Throws a [UsageFailure] for a platform not cooked for.
  factory CookTarget.of(String platform, String? compression) {
    final best = platforms[platform];
    if (best == null) {
      throw UsageFailure(
        '"$platform" is not cooked for: ${platforms.keys.join(', ')}.',
      );
    }
    return CookTarget._(platform, compression ?? best);
  }

  /// What textures are packed as, by platform. Phones, tablets and
  /// Flutter's OpenGL ES on Linux sample ETC2; Macs BC7.
  static const Map<String, String> platforms = {
    'apk': 'etc2',
    'appbundle': 'etc2',
    'ios': 'etc2',
    'ipa': 'etc2',
    'linux': 'etc2',
    'macos': 'bc7',
    'web': 'none',
    'windows': 'none',
  };

  /// Every way to pack.
  static const List<String> compressions = ['none', 'etc2', 'bc7'];

  /// Adds the `--compression` option with [addOption].
  static void addCompression(
    void Function(String name, {List<String>? allowed, String? help})
    addOption,
  ) => addOption(
    'compression',
    allowed: compressions,
    help:
        'How textures are packed, in place of what is best on the platform. '
        'A device that cannot sample it unpacks it as it loads.',
  );

  /// The platform.
  final String platform;

  /// How its textures are packed.
  final String compression;

  /// Where its cooked files are kept, in the project: by how they are
  /// packed, so platforms alike share them.
  String get folder => '.dart_tool/just_cook/$compression';
}

/// One file cooked, as the editor package's `ReleaseCookedFile` writes it.
@internal
final class CookedAsset {
  CookedAsset._(this._json);

  final Map<String, dynamic> _json;

  /// The model, map or sound, a project path.
  String get path => _json['path'] as String;

  /// The project path a game reads its cooked copy from.
  String? get output => _json['output'] as String?;

  /// What a `.gltf` refers to.
  List<String> get files => (_json['files'] as List).cast<String>();

  /// Bytes of the source and of the cooked copy; of its textures on a GPU.
  int get sourceBytes => _json['sourceBytes'] as int;

  /// See [sourceBytes].
  int get bytes => _json['bytes'] as int;

  /// See [sourceBytes].
  int get textureBytes => _json['textureBytes'] as int;

  /// Whether it was cooked before, from the same.
  bool get fresh => _json['fresh'] as bool;

  /// What the author should know.
  List<String> get warnings => (_json['warnings'] as List).cast<String>();

  /// Why it could not be cooked.
  String? get error => _json['error'] as String?;
}

/// What a cook made.
@internal
final class CookedAssets {
  CookedAssets._(this.target, this.assets, this.files);

  /// What for.
  final CookTarget target;

  /// The project's assets.
  final ReleaseAssets assets;

  /// Every file, models first.
  final List<CookedAsset> files;

  /// Those that could not be cooked.
  List<CookedAsset> get failed => [
    for (final f in files)
      if (f.error != null) f,
  ];

  /// Those that could.
  List<CookedAsset> get done => [
    for (final f in files)
      if (f.error == null) f,
  ];

  /// As `--json` gives it.
  Map<String, Object?> toJson() => {
    'platform': target.platform,
    'compression': target.compression,
    'folder': target.folder,
    'files': [for (final f in files) f._json],
  };
}

/// Cooks a project's assets, and has a build ship them.
@internal
final class ReleaseCooking {
  /// Cooks [project] for [target], speaking through [command].
  ReleaseCooking(this.command, this.project, this.target);

  /// The command asking.
  final JustCommand command;

  /// The project.
  final JustProject project;

  /// What for.
  final CookTarget target;

  static const String _folder = '.dart_tool/just_cook';

  /// Cooks what is not cooked yet; null when there is nothing to.
  Future<CookedAssets?> cook() async {
    final output = command.output;
    final assets = ReleaseAssets.of(project);
    for (final path in assets.unlisted) {
      output.warn(
        '$path is listed by itself in pubspec.yaml, so a cooked copy beside '
        'it would not ship: list its folder to have it cooked.',
      );
    }
    if (assets.isEmpty) {
      output.line(
        'Nothing to cook: no models or material maps are assets, and no '
        'sound has import settings.',
      );
      return null;
    }
    final job = project.file('$_folder/job.json');
    final result = project.file('$_folder/result.json');
    final harness = project.file('$_folder/cook_test.dart');
    if (result.existsSync()) result.deleteSync();
    job.parent.createSync(recursive: true);
    job.writeAsStringSync(
      jsonEncode({
        'root': project.root,
        'out': project.path(target.folder),
        'compression': target.compression,
        'models': assets.models,
        'maps': assets.maps,
        'sounds': assets.sounds,
        'result': result.absolute.path.replaceAll(r'\', '/'),
      }),
    );
    harness.writeAsStringSync(_harness(job.absolute.path.replaceAll(r'\', '/')));
    final code = await command.context.launcher.run(
      flutterFor(command, project).flutter,
      ['test', '--reporter', 'failures-only', '$_folder/cook_test.dart'],
      workingDirectory: project.root,
      toStderr: true,
    );
    if (code != 0 || !result.existsSync()) {
      throw CommandFailure(
        'Cooking failed (exit code $code). It runs as a Flutter test with '
        'just_game_engine_editor: the game needs both flutter_test and the '
        'editor among its packages.',
      );
    }
    final json = jsonDecode(result.readAsStringSync()) as Map<String, dynamic>;
    final cooked = CookedAssets._(target, assets, [
      for (final list in ['models', 'maps', 'sounds'])
        // An editor older than sounds' settings says nothing of them.
        for (final f in json[list] as List? ?? const [])
          CookedAsset._((f as Map).cast<String, dynamic>()),
    ]);
    _report(cooked);
    return cooked;
  }

  void _report(CookedAssets cooked) {
    final output = command.output;
    var before = 0, after = 0, gpu = 0, fresh = 0;
    final warned = <String, List<String>>{};
    for (final f in cooked.done) {
      before += f.sourceBytes;
      after += f.bytes;
      gpu += f.textureBytes;
      if (f.fresh) fresh++;
      for (final w in f.warnings) {
        (warned[w] ??= []).add(f.path);
      }
    }
    for (final MapEntry(key: warning, value: paths) in warned.entries) {
      output.warn(
        paths.length < 4
            ? '${paths.join(', ')}: $warning'
            : '${paths.take(2).join(', ')} and ${paths.length - 2} more: '
                  '$warning',
      );
    }
    if (_hasLodKit && warned.keys.any((w) => w.contains('levels of detail'))) {
      output.warn(
        'just_lod_kit builds levels of detail with just_meshopt, which this '
        'game does not compile: add "just_meshopt:" with "build: true" under '
        '"hooks: user_defines:" in pubspec.yaml, then cook again.',
      );
    }
    for (final f in cooked.failed) {
      output.warn('${f.path} is not cooked: ${f.error}');
    }
    output.line(
      'Cooked ${cooked.done.length} files for ${target.platform} '
      '(${target.compression == 'none' ? 'textures not packed' : target.compression.toUpperCase()}'
      '${fresh == 0 ? '' : ', $fresh cooked before'}): '
      '${megabytes(before)} of files, ${megabytes(after)} cooked, '
      '${megabytes(gpu)} of textures on the GPU.',
    );
  }

  /// Runs [build] with [cooked] in the project in place of the files they
  /// are made from, then puts everything back as it was, whether it built
  /// or not. A build cut off is put back by the next `just game build` or
  /// `cook`.
  Future<T> shipping<T>(
    CookedAssets cooked,
    Future<T> Function() build,
  ) async {
    if (project.editorIsOpen()) {
      throw const CommandFailure(
        'The editor has this project open, and would see its models change '
        'while it builds. Close it first.',
      );
    }
    final lock = ProjectLock.acquire(project);
    try {
      final change = ProjectTransaction.begin(
        project,
        trash: 'cook',
        trashRoot: GameTemplate.editorTrash,
      );
      try {
        final standIns = cooked.assets.standIns(
          {for (final f in cooked.done) f.path: f.files},
          notCooked: [for (final f in cooked.failed) f.path],
        );
        change.backUp([...standIns, for (final f in cooked.done) f.output!]);
        for (final f in cooked.done) {
          change.writeBytes(
            f.output!,
            project.file('${target.folder}/${f.output}').readAsBytesSync(),
          );
        }
        for (final path in standIns) {
          change.write(path, 'Cooked: the game reads the cooked copy.\n');
        }
        return await build();
      } finally {
        change.rollBack();
      }
    } finally {
      lock.release();
    }
  }

  /// Puts back what a build cut off left ([shipping]).
  static void recover(JustProject project) {
    if (!project.dir(ProjectTransaction.journals).existsSync()) return;
    final lock = ProjectLock.acquire(project);
    try {
      ProjectTransaction.recover(project, trashRoot: GameTemplate.editorTrash);
    } finally {
      lock.release();
    }
  }

  /// Whether the game has the kit that builds levels of detail.
  bool get _hasLodKit {
    try {
      final config = project.readText('.dart_tool/package_config.json') ?? '';
      return config.contains('"just_lod_kit"');
    } on FileSystemException {
      // Not fetched: `flutter test` does, and cooks without the kit.
      return false;
    }
  }

  /// The test that cooks: levels of detail are built where the game has the
  /// kit for it.
  String _harness(String job) {
    final lods = _hasLodKit;
    return '''
// Made by `just game cook`; made again each time.
import 'package:flutter_test/flutter_test.dart';
import 'package:just_game_engine_editor/cook.dart';
${lods ? "import 'package:just_lod_kit/just_lod_kit.dart';\n" : ''}
void main() {
  test('cook', () async {
${lods ? '    LodKit.install();\n' : ''}    await ReleaseCook.runJob(${jsonEncode(job).replaceAll(r'$', r'\$')});
  }, timeout: Timeout.none);
}
''';
  }

  /// [bytes] for a person.
  static String megabytes(int bytes) =>
      '${(bytes / (1 << 20)).toStringAsFixed(bytes < 10 << 20 ? 1 : 0)} MB';
}
