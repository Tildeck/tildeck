import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/ssh_connector.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/vault.dart';
import 'choice_field.dart';

const terminalTypes = ['xterm-256color', 'xterm', 'vt220', 'vt100', 'linux'];

class InheritedSwitch extends StatelessWidget {
  const InheritedSwitch({
    super.key,
    required this.fieldKey,
    required this.title,
    required this.help,
    required this.value,
    required this.inherited,
    this.dangerous = false,
    required this.onChanged,
  });

  final Key fieldKey;
  final String title;
  final String help;
  final bool? value;
  final Inherited<bool>? inherited;
  final bool dangerous;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    final usual = inherited?.value ?? false;
    final on = value ?? usual;
    return SwitchListTile(
      key: fieldKey,
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      subtitle: Text.rich(
        TextSpan(
          children: [
            TextSpan(text: help),
            if (inherited case final from? when value == null)
              TextSpan(
                text: '\n${t.switchFromGroup(from.group)}',
                style: TextStyle(color: c.ink),
              ),
          ],
        ),
        style: TextStyle(color: dangerous && on ? c.danger : c.muted),
      ),
      value: on,
      onChanged: (v) => onChanged(v == usual ? null : v),
    );
  }
}

class SessionTextFields extends StatelessWidget {
  const SessionTextFields({
    super.key,
    required this.vault,
    required this.terminalType,
    required this.charset,
    required this.backspaceIsCtrlH,
    required this.inherited,
    this.asksType = true,
    required this.onTerminalType,
    required this.onCharset,
    required this.onBackspace,
  });

  final Vault vault;
  final String? terminalType;
  final TerminalCharset? charset;
  final bool? backspaceIsCtrlH;
  final GroupSettings inherited;
  final bool asksType;
  final ValueChanged<String?> onTerminalType;
  final ValueChanged<TerminalCharset?> onCharset;
  final ValueChanged<bool?> onBackspace;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final fromGroup = inherited.charset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (asksType) ...[
          ChoiceField(
            fieldKey: const ValueKey('terminalType'),
            label: t.terminalTypeLabel,
            value: terminalType,
            options: {
              for (final type in {...terminalTypes, ?terminalType}) type: type,
            },
            emptyLabel: t.valueOfSettings(usualTerminalType(vault)),
            inherited: switch (inherited.terminalType) {
              null => null,
              final from => t.choiceFromGroup(from.value, from.group),
            },
            onChanged: onTerminalType,
          ),
          const SizedBox(height: 14),
        ],
        ChoiceField(
          fieldKey: const ValueKey('charset'),
          label: t.charsetLabel,
          value: charset?.name,
          options: {
            for (final option in TerminalCharset.values)
              if (option != TerminalCharset.utf8 || fromGroup != null || charset == TerminalCharset.utf8)
                option.name: _charsetName(t, option),
          },
          emptyLabel: _charsetName(t, TerminalCharset.utf8),
          inherited: fromGroup == null ? null : t.choiceFromGroup(_charsetName(t, fromGroup.value), fromGroup.group),
          onChanged: (name) => onCharset(TerminalCharset.values.asNameMap()[name]),
        ),
        InheritedSwitch(
          fieldKey: const ValueKey('backspaceIsCtrlH'),
          title: t.backspaceIsCtrlH,
          help: t.backspaceIsCtrlHHelp,
          value: backspaceIsCtrlH,
          inherited: inherited.backspaceIsCtrlH,
          onChanged: onBackspace,
        ),
      ],
    );
  }

  static String _charsetName(AppLocalizations t, TerminalCharset charset) {
    final language = switch (charset) {
      TerminalCharset.utf8 => null,
      TerminalCharset.latin1 ||
      TerminalCharset.windows1252 ||
      TerminalCharset.iso8859x15 ||
      TerminalCharset.cp850 => t.charsetWestern,
      TerminalCharset.cp437 => 'DOS',
      TerminalCharset.windows1255 || TerminalCharset.iso8859x8 => t.charsetHebrew,
      TerminalCharset.windows1251 ||
      TerminalCharset.koi8r ||
      TerminalCharset.koi8u ||
      TerminalCharset.iso8859x5 ||
      TerminalCharset.cp866 => t.charsetCyrillic,
      TerminalCharset.windows1250 || TerminalCharset.iso8859x2 || TerminalCharset.cp852 => t.charsetCentralEuropean,
      TerminalCharset.windows1253 || TerminalCharset.iso8859x7 => t.charsetGreek,
      TerminalCharset.windows1254 || TerminalCharset.iso8859x9 => t.charsetTurkish,
      TerminalCharset.windows1257 || TerminalCharset.iso8859x13 => t.charsetBaltic,
      TerminalCharset.windows1256 || TerminalCharset.iso8859x6 => t.charsetArabic,
    };
    return language == null ? charset.label : t.charsetFor(charset.label, language);
  }
}

class TelnetSignInFields extends StatelessWidget {
  const TelnetSignInFields({
    super.key,
    required this.username,
    required this.port,
    required this.password,
    required this.inherited,
    required this.portIsValid,
  });

  final TextEditingController username;
  final TextEditingController port;
  final Widget password;
  final GroupSettings inherited;
  final bool portIsValid;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                key: const ValueKey('telnetUsername'),
                controller: username,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: t.usernameLabel,
                  helperText: switch (inherited.telnetUsername) {
                    final from? when username.text.trim().isEmpty => inheritedHint(t, from, from.value),
                    _ => null,
                  },
                ),
              ),
            ),
            const SizedBox(width: 12),
            SizedBox(
              width: 96,
              child: TextFormField(
                key: const ValueKey('telnetPort'),
                controller: port,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.number,
                validator: (_) => portIsValid ? null : t.portInvalid,
                decoration: InputDecoration(
                  labelText: t.portLabel,
                  hintText: '${inherited.telnetPort?.value ?? 23}',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  helperText: switch (inherited.telnetPort) {
                    final from? when port.text.trim().isEmpty => t.portFromGroup(from.group),
                    _ => null,
                  },
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        password,
      ],
    );
  }
}

const unreadablePort = -1;

int? portIn(TextEditingController field) {
  final text = field.text.trim();
  return text.isEmpty ? null : int.tryParse(text) ?? unreadablePort;
}

bool isPortOrEmpty(TextEditingController field) => switch (portIn(field)) {
  null => true,
  final port => port >= 1 && port <= 65535,
};
