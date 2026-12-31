/// What a release of a game cooks: the models, material maps and sounds
/// its pubspec puts in the build, and which source files their cooked
/// copies stand in for.
library;

import 'dart:convert';
import 'dart:io';

import 'package:just_core_cli/project.dart';
import 'package:just_game_engine_formats/just_game_engine_formats.dart';

/// The assets of a project that cooking is about.
final class ReleaseAssets {
  ReleaseAssets._(
    this.project,
    this.models,
    this.maps,
    this.sounds,
    this.unlisted,
  );

  /// Reads the assets [project]'s pubspec lists, as Flutter does: a folder
  /// means the files right in it.
  factory ReleaseAssets.of(JustProject project) {
    final (files, folders) = _assets(project);
    // A cooked copy ships because its folder is listed.
    bool ships(String path) => folders.contains(_folderOf(path));
    final models = <String>[], sounds = <String>[], unlisted = <String>[];
    final maps = <String, bool>{};
    for (final path in files.toList()..sort()) {
      final lower = path.toLowerCase();
      if (lower.endsWith('.glb') || lower.endsWith('.gltf')) {
        (ships(path) ? models : unlisted).add(path);
      } else if (lower.endsWith('.jmodel')) {
        // Cooked with no model file behind it (an HLOD's proxies): its
        // textures are packed. A model's own cooked copy is made anew.
        final source = path.substring(0, path.length - '.jmodel'.length);
        if (!files.contains(source)) models.add(path);
      } else if (AudioImportSettings.appliesTo(path)) {
        // One with settings; the others ship as they are.
        if (_shrinks(project, path)) sounds.add(path);
      } else if (Material3DFile.isMaterial3DPath(path)) {
        for (final (map, srgb) in _mapsOf(project, path)) {
          if (map.isEmpty || !files.contains(map)) continue;
          if (!_isPicture(map)) continue;
          if (!ships(map)) {
            if (!unlisted.contains(map)) unlisted.add(map);
            continue;
          }
          maps[map] = (maps[map] ?? false) || srgb;
        }
      }
    }
    return ReleaseAssets._(project, models, maps, sounds, unlisted);
  }

  /// The project.
  final JustProject project;

  /// The model files, sorted.
  final List<String> models;

  /// The pictures material files use: whether each is a colour.
  final Map<String, bool> maps;

  /// The sounds whose import settings make them smaller, sorted. Each ships
  /// in its own place.
  final List<String> sounds;

  /// Files listed one by one in the pubspec, whose cooked copies would not
  /// ship: they stay as they are.
  final List<String> unlisted;

  /// Whether there is anything to cook.
  bool get isEmpty => models.isEmpty && maps.isEmpty && sounds.isEmpty;

  late final String _code = _textOf('lib', (path) => path.endsWith('.dart'));

  late final String _data = _textOf(
    'assets',
    (path) => path.endsWith('.json') && !Material3DFile.isMaterial3DPath(path),
  );

  /// Whether something other than a model or a material file names [path]
  /// (its file name, in the game's code or its other saved files), and so
  /// may read the file itself.
  bool isNamedElsewhere(String path) {
    final name = path.split('/').last;
    return _code.contains(name) || _data.contains(name);
  }

  /// The source files whose cooked copies stand in for them, of what was
  /// [cooked] (each file, with what a `.gltf` among them refers to): they
  /// need not ship. A picture or buffer that anything else names, or that
  /// a model [notCooked] still reads, does.
  Set<String> standIns(
    Map<String, List<String>> cooked, {
    Iterable<String> notCooked = const [],
  }) {
    final needed = <String>{};
    for (final path in notCooked) {
      needed.addAll([path, ..._filesOf(path)]);
    }
    bool free(String path) => !needed.contains(path) && !isNamedElsewhere(path);
    return {
      for (final MapEntry(key: path, value: files) in cooked.entries)
        // A `.jmodel` is packed in its own place, and so is a sound.
        if (!path.toLowerCase().endsWith('.jmodel') &&
            !sounds.contains(path)) ...{
          // A model is named by its path everywhere, and read cooked.
          if (maps.containsKey(path) ? free(path) : !needed.contains(path))
            path,
          for (final f in files)
            if (project.file(f).existsSync() && !maps.containsKey(f) && free(f))
              f,
        },
    };
  }

  /// The files the `.gltf` at [path] refers to; none for a `.glb`.
  List<String> _filesOf(String path) {
    if (!path.toLowerCase().endsWith('.gltf')) return const [];
    try {
      final json = jsonDecode(project.file(path).readAsStringSync()) as Map;
      final folder = _folderOf(path);
      return [
        for (final list in ['buffers', 'images'])
          for (final entry in (json[list] as List? ?? const []))
            if (entry case {
              'uri': final String uri,
            } when !uri.startsWith('data:'))
              '$folder/${Uri.decodeComponent(uri)}',
      ];
    } on Object {
      return const [];
    }
  }

  String _textOf(String folder, bool Function(String path) wanted) {
    final dir = project.dir(folder);
    if (!dir.existsSync()) return '';
    final out = StringBuffer();
    for (final f in dir.listSync(recursive: true, followLinks: false)) {
      if (f is! File || !wanted(f.path.replaceAll(r'\', '/').toLowerCase())) {
        continue;
      }
      try {
        out.writeln(f.readAsStringSync());
      } on FileSystemException {
        // Not text: it names nothing.
      }
    }
    return out.toString();
  }

  /// Whether the sound at [path] has import settings that change it.
  static bool _shrinks(JustProject project, String path) {
    final file = project.file(AudioImportSettings.sidecarOf(path));
    if (!file.existsSync()) return false;
    try {
      return !AudioImportSettings.fromJson(
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
      ).isDefault;
    } on Object {
      return true; // Damaged: cooking says so.
    }
  }

  static bool _isPicture(String path) {
    final lower = path.toLowerCase();
    return ['.png', '.jpg', '.jpeg', '.webp'].any(lower.endsWith);
  }

  static String _folderOf(String path) =>
      path.contains('/') ? path.substring(0, path.lastIndexOf('/')) : '';

  /// The maps the material file at [path] uses, and which are colours.
  static List<(String, bool)> _mapsOf(JustProject project, String path) {
    try {
      final file = Material3DFile.fromJson(
        jsonDecode(project.file(path).readAsStringSync())
            as Map<String, dynamic>,
      );
      return [
        (file.colorMap, true),
        (file.emissionMap, true),
        (file.metalRoughMap, false),
        (file.normalMap, false),
        (file.occlusionMap, false),
      ];
    } on Object {
      return const []; // Unreadable: `just game check` says so.
    }
  }

  /// The project files under `flutter: assets:`, and the folders listed.
  static (Set<String>, Set<String>) _assets(JustProject project) {
    final files = <String>{}, folders = <String>{};
    for (final entry in assetEntries(project.readText('pubspec.yaml') ?? '')) {
      if (entry.startsWith('packages/')) continue;
      if (!entry.endsWith('/')) {
        files.add(entry);
        continue;
      }
      final folder = entry.substring(0, entry.length - 1);
      folders.add(folder);
      final dir = project.dir(folder);
      if (!dir.existsSync()) continue;
      for (final f in dir.listSync().whereType<File>()) {
        files.add('$folder/${f.uri.pathSegments.last}');
      }
    }
    return (files, folders);
  }

  /// The entries of `flutter: assets:` in [pubspec], in order.
  static List<String> assetEntries(String pubspec) {
    final out = <String>[];
    var flutter = false;
    int? list;
    for (final raw in const LineSplitter().convert(pubspec)) {
      final line = raw.replaceFirst(RegExp(r'\s+#.*$'), '').trimRight();
      if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
      final indent = line.length - line.trimLeft().length;
      final text = line.trimLeft();
      if (indent == 0 && !text.startsWith('-')) {
        flutter = text == 'flutter:';
        list = null;
        continue;
      }
      if (!flutter) continue;
      if (text == 'assets:') {
        list = indent;
        continue;
      }
      if (list == null) continue;
      if (indent < list || (indent == list && !text.startsWith('-'))) {
        list = null;
        continue;
      }
      final item = RegExp(r'''^-\s+(?:path:\s*)?(.+)$''').firstMatch(text);
      if (item == null) continue; // An entry's flavors, platforms, …
      var value = item.group(1)!.trim();
      if (value.length > 1 &&
          (value.startsWith('"') || value.startsWith("'")) &&
          value.endsWith(value[0])) {
        value = value.substring(1, value.length - 1);
      }
      if (value.contains(': ') || value.endsWith(':')) continue;
      // An entry's own lists (flavors: [- paid]) lie deeper.
      if (out.isNotEmpty && indent > _itemIndent(pubspec, list)) continue;
      out.add(value);
    }
    return out;
  }

  /// How far in the items of the list under the key at [list] are.
  static int _itemIndent(String pubspec, int list) {
    var inside = false;
    for (final line in const LineSplitter().convert(pubspec)) {
      final text = line.trimLeft();
      if (text == 'assets:' && line.length - text.length == list) {
        inside = true;
      } else if (inside && text.startsWith('- ')) {
        return line.length - text.length;
      }
    }
    return list;
  }
}
