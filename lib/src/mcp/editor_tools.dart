/// `just game mcp`'s tools for the level that is open in the editor.
library;

import 'package:dart_mcp/server.dart';
import 'package:meta/meta.dart';

/// One of the editor's tools: the MCP [tool], and what it asks the editor to
/// do ([action]).
@internal
typedef EditorTool = ({String action, Tool tool});

final _look = ToolAnnotations(readOnlyHint: true, openWorldHint: false);
final _change = ToolAnnotations(
  readOnlyHint: false,
  destructiveHint: false,
  openWorldHint: false,
);
final _take = ToolAnnotations(
  readOnlyHint: false,
  destructiveHint: true,
  openWorldHint: false,
);

final _entity = Schema.string(
  description: 'The entity: its name, or "#" and its id ("#12").',
);
final _component = Schema.string(
  description: 'The component\'s type, as editor_component_types lists it.',
);
final _fields = Schema.object(
  description:
      'Field names and values, as editor_component_types and editor_entity '
      'give them: {"speed": 120, "tint": "#FF8800", "offset": {"x": 4}}. '
      'Fields left out keep their values.',
);

/// Every tool that sees or changes the open level, in the order an assistant
/// comes to need them. Each is done by the editor's own code, through its
/// undo history.
@internal
final List<EditorTool> editorTools = [
  (
    action: 'state',
    tool: Tool(
      name: 'editor_state',
      title: 'What is open in the level editor',
      description:
          'The level open in the running editor: its name, 2d or 3d, how many '
          'things, unsaved changes, what the author has selected, its '
          'problems and its size, whether a play-test is on, and whether you '
          'can edit now. Start here. The editor_* tools work on the level as '
          'it is in the editor, unsaved changes included; do not edit the '
          'scene file of an open level on disk.',
      inputSchema: Schema.object(),
      annotations: _look,
    ),
  ),
  (
    action: 'game_rules',
    tool: Tool(
      name: 'editor_game_rules',
      title: "The game's rules and style",
      description:
          'What this game asks of its levels: its rules, its style, its size '
          'limits, tools of its own, and what the open level breaks now. Read '
          'it once before you change anything: a change that breaks a rule is '
          'refused.',
      inputSchema: Schema.object(),
      annotations: _look,
    ),
  ),
  (
    action: 'entities',
    tool: Tool(
      name: 'editor_entities',
      title: 'List what is in the open level',
      description:
          'The entities of the open level in tree order: id, name, parent, '
          'position and component types. At most 200 at a time; "more" says '
          'where the rest starts.',
      inputSchema: Schema.object(
        properties: {
          'name': Schema.string(description: 'Only names with this in them.'),
          'component': Schema.string(
            description: 'Only entities with a component of this type.',
          ),
          'under': Schema.string(
            description: 'Only what is under this entity (name or "#id").',
          ),
          'from': Schema.int(description: 'Skip this many.', minimum: 0),
        },
      ),
      annotations: _look,
    ),
  ),
  (
    action: 'entity',
    tool: Tool(
      name: 'editor_entity',
      title: 'Read one entity',
      description:
          'One entity of the open level with every field of every component.',
      inputSchema: Schema.object(
        properties: {'entity': _entity},
        required: ['entity'],
      ),
      annotations: _look,
    ),
  ),
  (
    action: 'component_types',
    tool: Tool(
      name: 'editor_component_types',
      title: 'The components and prefabs there are',
      description:
          'With no arguments, every component and prefab the open level can '
          'use, a line each. With `types`, the fields of those: kinds, '
          'limits, choices and defaults. Look a component up before you set '
          'its fields.',
      inputSchema: Schema.object(
        properties: {
          'types': Schema.list(
            description: 'Component types to describe in full.',
            items: Schema.string(),
          ),
          'search': Schema.string(
            description: 'Only those with this in their name or description.',
          ),
        },
      ),
      annotations: _look,
    ),
  ),
  (
    action: 'picture',
    tool: Tool(
      name: 'editor_picture',
      title: 'See the level',
      description:
          'A picture of the editor\'s view of the level, or of the running '
          'play-test. editor_select brings an entity into view first.',
      inputSchema: Schema.object(
        properties: {
          'width': Schema.int(
            description: 'How wide, in pixels (default 1024).',
            minimum: 160,
            maximum: 1600,
          ),
        },
      ),
      annotations: _look,
    ),
  ),
  (
    action: 'add_entity',
    tool: Tool(
      name: 'editor_add_entity',
      title: 'Add an entity',
      description:
          'Adds an entity to the open level, of `components`, or of a '
          '`prefab` with `components` set over what it comes with. One undo '
          'step.',
      inputSchema: Schema.object(
        properties: {
          'name': Schema.string(
            description: 'A name no other entity has (default: one is made).',
          ),
          'at': Schema.object(
            description: 'Where: {"x": 0, "y": 0}, and "z" in a 3-D level.',
            properties: {
              'x': Schema.num(),
              'y': Schema.num(),
              'z': Schema.num(),
            },
            required: ['x', 'y'],
          ),
          'components': Schema.list(
            description:
                'Its components: [{"type": "SpriteComponent", "fields": '
                '{…}}]. It has a TransformComponent without asking.',
            items: Schema.object(
              properties: {'type': _component, 'fields': _fields},
              required: ['type'],
            ),
          ),
          'prefab': Schema.string(
            description: 'A prefab\'s id, from editor_component_types.',
          ),
          'parent': Schema.string(
            description: 'The entity to put it under (default: top level).',
          ),
        },
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'set_fields',
    tool: Tool(
      name: 'editor_set_fields',
      title: "Set a component's fields",
      description:
          'Sets fields of one component of an entity, together as one undo '
          'step. A value outside its limits, or of the wrong kind, is refused '
          'with what would do.',
      inputSchema: Schema.object(
        properties: {
          'entity': _entity,
          'component': _component,
          'fields': _fields,
        },
        required: ['entity', 'component', 'fields'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'change_entity',
    tool: Tool(
      name: 'editor_change_entity',
      title: 'Rename, switch or move an entity in the tree',
      description:
          'Renames an entity, switches it on or off, or puts it under another '
          'one, as one undo step. (Its position is a field of its '
          'TransformComponent: editor_set_fields.)',
      inputSchema: Schema.object(
        properties: {
          'entity': _entity,
          'name': Schema.string(description: 'Its new name.'),
          'enabled': Schema.bool(description: 'Whether it is on.'),
          'parent': Schema.string(
            description: 'What to put it under; "" for the top level.',
          ),
          'index': Schema.int(
            description: 'Its place among its siblings (default: last).',
            minimum: 0,
          ),
        },
        required: ['entity'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'add_component',
    tool: Tool(
      name: 'editor_add_component',
      title: 'Add a component',
      description: 'Gives an entity a component it does not have.',
      inputSchema: Schema.object(
        properties: {
          'entity': _entity,
          'component': _component,
          'fields': _fields,
        },
        required: ['entity', 'component'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'remove_component',
    tool: Tool(
      name: 'editor_remove_component',
      title: 'Remove a component',
      description: 'Takes a component off an entity. One undo step.',
      inputSchema: Schema.object(
        properties: {'entity': _entity, 'component': _component},
        required: ['entity', 'component'],
      ),
      annotations: _take,
    ),
  ),
  (
    action: 'remove_entity',
    tool: Tool(
      name: 'editor_remove_entity',
      title: 'Delete an entity',
      description:
          'Deletes an entity of the open level, and everything under it. One '
          'undo step. Deletes no file.',
      inputSchema: Schema.object(
        properties: {'entity': _entity},
        required: ['entity'],
      ),
      annotations: _take,
    ),
  ),
  (
    action: 'undo',
    tool: Tool(
      name: 'editor_undo',
      title: 'Take back your last change',
      description:
          'Undoes the last step in the editor, when it was yours: never the '
          "author's.",
      inputSchema: Schema.object(),
      annotations: _change,
    ),
  ),
  (
    action: 'redo',
    tool: Tool(
      name: 'editor_redo',
      title: 'Do your last undone change again',
      description:
          'Does again what editor_undo took back. What the author undid stays '
          'undone.',
      inputSchema: Schema.object(),
      annotations: _change,
    ),
  ),
  (
    action: 'select',
    tool: Tool(
      name: 'editor_select',
      title: 'Show an entity',
      description:
          'Selects an entity in the editor and brings it into view, to show '
          'it to the author or before editor_picture.',
      inputSchema: Schema.object(
        properties: {'entity': _entity},
        required: ['entity'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'play',
    tool: Tool(
      name: 'editor_play',
      title: 'Play-test the level',
      description:
          'Plays, pauses or stops the level inside the editor. What happens '
          'while it plays is put back by stop; nothing can be edited until '
          'then.',
      inputSchema: Schema.object(
        properties: {
          'do': Schema.string(
            description: 'play (also resumes), pause or stop.',
            enumValues: ['play', 'pause', 'stop'],
          ),
        },
        required: ['do'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'open_scene',
    tool: Tool(
      name: 'editor_open_scene',
      title: 'Open a level',
      description:
          'Opens another level of the game in the editor. Refused while the '
          'open one has unsaved changes.',
      inputSchema: Schema.object(
        properties: {
          'scene': Schema.string(
            description: 'Its name, as list_scenes gives it.',
          ),
        },
        required: ['scene'],
      ),
      annotations: _change,
    ),
  ),
  (
    action: 'save',
    tool: Tool(
      name: 'editor_save',
      title: 'Save the open level',
      description:
          "Saves the open level over its file, the author's unsaved changes "
          'with yours. Save when what you were asked for is done.',
      inputSchema: Schema.object(),
      annotations: _take,
    ),
  ),
  (
    action: 'game_tool',
    tool: Tool(
      name: 'editor_game_tool',
      title: "Use one of the game's own tools",
      description:
          'Runs a tool this game gives assistants, drawing a picture in its '
          'style for example. editor_game_rules lists them, with what each '
          'takes.',
      inputSchema: Schema.object(
        properties: {
          'tool': Schema.string(description: 'Its name.'),
          'arguments': Schema.object(description: 'What it takes.'),
        },
        required: ['tool'],
      ),
      annotations: _change,
    ),
  ),
];
