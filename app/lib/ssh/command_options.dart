import 'dart:convert';

import 'package:flutter/services.dart';

import 'shell_words.dart';

typedef CommandOption = ({String name, String? description});

class CommandOptions {
  CommandOptions._(this._commands);

  factory CommandOptions.parse(String source) => CommandOptions._({
    for (final MapEntry(:key, :value) in (jsonDecode(source) as Map<String, dynamic>).entries)
      key: _Command.fromJson(value as Map<String, dynamic>),
  });

  static CommandOptions? bundled;

  static Future<void>? _loading;

  static Future<void> load() => _loading ??= rootBundle
      .loadString('assets/commands/commands.json', cache: false)
      .then((source) => bundled = CommandOptions.parse(source));

  final Map<String, _Command> _commands;

  List<CommandOption> matching(ShellWord word) {
    if (word.before.isEmpty || word.text.isEmpty || word.isRedirected || word.quote.isNotEmpty) return const [];
    final [name, ...rest] = word.before;
    var command = _commands[name];
    if (command == null) return const [];
    final path = [command];
    var hasArgument = false;
    for (final part in rest.where((part) => !part.startsWith('-'))) {
      final next = command!.commands[part];
      if (next == null || hasArgument) {
        hasArgument = true;
        continue;
      }
      path.add(command = next);
    }
    final found = <String, String?>{};
    if (word.text.startsWith(_dash)) {
      final options = [for (final command in path.reversed) ...command.options.entries];
      for (final MapEntry(key: names, value: description) in options) {
        if (names.any((name) => rest.contains(name) || name == word.text)) continue;
        final matching = names.where((name) => name.startsWith(word.text));
        if (matching.isEmpty) continue;
        found.putIfAbsent(matching.reduce((a, b) => b.length > a.length ? b : a), () => description);
      }
    } else if (!hasArgument) {
      for (final MapEntry(key: name, value: next) in command!.commands.entries) {
        if (name.startsWith(word.text) && name != word.text) found[name] = next.description;
      }
    }
    return [for (final MapEntry(:key, :value) in found.entries) (name: key, description: value)];
  }

  static final _dash = RegExp('[-+]');
}

class _Command {
  _Command.fromJson(Map<String, dynamic> json)
    : description = _textOf(json['d']),
      commands = {
        for (final MapEntry(:key, :value) in (json['s'] as Map<String, dynamic>? ?? const {}).entries)
          key: _Command.fromJson(value as Map<String, dynamic>),
      },
      options = {
        for (final MapEntry(:key, :value) in (json['o'] as Map<String, dynamic>? ?? const {}).entries)
          key.split(' '): _textOf(value),
      };

  final String? description;
  final Map<String, _Command> commands;
  final Map<List<String>, String?> options;

  static String? _textOf(Object? text) => text is String && text.isNotEmpty ? text : null;
}
