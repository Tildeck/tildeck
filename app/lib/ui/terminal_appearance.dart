import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../ssh/terminal_session.dart';
import '../terminal/terminal_options.dart';
import '../terminal/terminal_themes.dart';
import '../theme.dart';
import '../vault/host_settings.dart';
import '../vault/models.dart';
import '../vault/vault.dart';
import 'font_choice.dart';

Future<void> showTerminalAppearance(
  BuildContext context,
  PersonalVault vault,
  TerminalSession session, {
  required VoidCallback? onKeyBar,
}) async {
  final editsKeyBar = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.7),
        child: AppearanceList(
          vault: vault,
          session: session,
          titled: true,
          onKeyBar: onKeyBar == null ? null : () => Navigator.pop(sheet, true),
        ),
      ),
    ),
  );
  if (editsKeyBar == true) onKeyBar?.call();
}

HostPlace? _themedHostOf(PersonalVault vault, TerminalSession session) {
  final place = vault.placeOf(session.target.hostId);
  return place != null && themeNamed(terminalThemeOf(place.vault, place.host)) != null ? place : null;
}

HostPlace? _fontHostOf(PersonalVault vault, TerminalSession session) => switch (sessionFont(vault, session)) {
  null => _themedHostOf(vault, session),
  _ => vault.placeOf(session.target.hostId),
};

NamedTheme sessionTheme(PersonalVault vault, TerminalSession session) => switch (_themedHostOf(vault, session)) {
  null => themeById(vault.preferences.terminalTheme),
  final place => themeById(terminalThemeOf(place.vault, place.host)),
};

String? sessionFont(PersonalVault vault, TerminalSession session) => switch (vault.placeOf(session.target.hostId)) {
  null => null,
  final place => terminalFontOf(place.vault, place.host),
};

double sessionFontSize(PersonalVault vault, TerminalSession session) {
  final place = vault.placeOf(session.target.hostId);
  final own = place == null ? null : terminalFontSizeOf(place.vault, place.host);
  return (own ?? vault.preferences.fontSize ?? defaultFontSize).clamp(minFontSize, maxFontSize);
}

class AppearanceList extends StatelessWidget {
  const AppearanceList({super.key, required this.vault, required this.session, this.titled = false, this.onKeyBar});

  final PersonalVault vault;
  final TerminalSession session;
  final bool titled;
  final VoidCallback? onKeyBar;

  Future<void> _change(HostPlace? place, String field, String value, PreferencesEntry preferences) => place == null
      ? vault.put(preferences)
      : place.vault.put(HostEntry.fromJson(place.host.id, {...place.host.dataJson(), field: value}));

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ListenableBuilder(
      listenable: vault,
      builder: (context, _) {
        final prefs = vault.preferences;
        final current = sessionTheme(vault, session);
        final themed = _themedHostOf(vault, session);
        final fontHost = _fontHostOf(vault, session);
        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          children: [
            if (titled) ...[
              Text(t.terminalSettingsTitle, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
            ],
            TextSizeRow(session: session, defaultSize: sessionFontSize(vault, session)),
            if ((prefs.autocomplete ?? true) && session.container == null)
              ListenableBuilder(
                listenable: session,
                builder: (context, _) => SwitchListTile(
                  key: const ValueKey('sessionSuggestions'),
                  contentPadding: EdgeInsets.zero,
                  value: !session.suggestionsPaused,
                  onChanged: (on) => session.suggestionsPaused = !on,
                  title: Text(t.sessionSuggestions, style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
            const SizedBox(height: 16),
            Text(
              t.terminalFontLabel,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(15)),
            ),
            const SizedBox(height: 3),
            Text(
              fontHost == null ? t.syncedToAllDevices : t.themeOfHost(fontHost.host.name),
              style: TextStyle(color: c.muted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            FontDropdown(
              value: TerminalOptions.of(prefs, font: sessionFont(vault, session)).fontFamily,
              onChanged: fontHost?.vault.takesChanges ?? true
                  ? (family) => _change(fontHost, 'terminal_font', family, prefs.copyWith(fontFamily: family))
                  : null,
            ),
            if (onKeyBar != null) ...[
              const SizedBox(height: 8),
              ListTile(
                key: const ValueKey('editKeyBar'),
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.keyboard_alt_outlined, color: c.brand),
                title: Text(t.keyBarTitle, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text(t.keyBarHelp, style: TextStyle(color: c.muted, fontSize: 13)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: onKeyBar,
              ),
            ],
            const SizedBox(height: 16),
            Text(
              t.terminalThemeLabel,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: context.shape.text(15)),
            ),
            const SizedBox(height: 3),
            Text(
              themed == null ? t.syncedToAllDevices : t.themeOfHost(themed.host.name),
              style: TextStyle(color: c.muted, fontSize: 13),
            ),
            const SizedBox(height: 10),
            PairedCards(
              width: 156,
              children: (width) => [
                for (final theme in terminalThemes)
                  ThemeChip(
                    theme: theme,
                    width: width,
                    selected: theme.id == current.id,
                    onTap: themed?.vault.takesChanges ?? true
                        ? () => _change(themed, 'terminal_theme', theme.id, prefs.copyWith(terminalTheme: theme.id))
                        : null,
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class TextSizeRow extends StatelessWidget {
  const TextSizeRow({super.key, required this.session, required this.defaultSize});

  final TerminalSession session;
  final double defaultSize;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return ValueListenableBuilder(
      valueListenable: session.textSize,
      builder: (context, own, _) {
        final size = own ?? defaultSize;
        void resize(double by) => session.textSize.value = (size + by).clamp(minFontSize, maxFontSize);
        return Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.textSizeLabel,
                    style: TextStyle(color: c.ink, fontWeight: FontWeight.w700),
                  ),
                  Text(t.thisSessionOnly, style: TextStyle(color: c.muted, fontSize: 12.5)),
                ],
              ),
            ),
            if (own != null)
              IconButton(
                key: const ValueKey('textSizeReset'),
                tooltip: t.resetTextSize,
                icon: Icon(Icons.restart_alt_rounded, color: c.muted),
                onPressed: () => session.textSize.value = null,
              ),
            IconButton(
              key: const ValueKey('textSmaller'),
              tooltip: t.textSmaller,
              icon: Icon(Icons.remove_rounded, color: size <= minFontSize ? c.line : c.ink),
              onPressed: size <= minFontSize ? null : () => resize(-1),
            ),
            SizedBox(
              width: 30,
              child: Text(
                size == size.roundToDouble() ? '${size.round()}' : size.toStringAsFixed(1),
                key: const ValueKey('textSizeValue'),
                textAlign: TextAlign.center,
                style: TextStyle(color: c.ink, fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              key: const ValueKey('textLarger'),
              tooltip: t.textLarger,
              icon: Icon(Icons.add_rounded, color: size >= maxFontSize ? c.line : c.ink),
              onPressed: size >= maxFontSize ? null : () => resize(1),
            ),
          ],
        );
      },
    );
  }
}

class PairedCards extends StatelessWidget {
  const PairedCards({super.key, required this.width, required this.children});

  final double width;
  final List<Widget> Function(double width) children;

  static const _gap = 10.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final fits = ((box.maxWidth + _gap) / (width + _gap)).floor();
      return Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: children(fits > 2 ? width : ((box.maxWidth - _gap) / 2).floorToDouble()),
      );
    },
  );
}

class ThemeChip extends StatelessWidget {
  const ThemeChip({super.key, required this.theme, required this.selected, required this.onTap, required this.width});

  final NamedTheme theme;
  final bool selected;
  final VoidCallback? onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = theme.theme;
    return InkWell(
      key: ValueKey('theme-${theme.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: width,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: s.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? c.brand : c.line, width: selected ? 3 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    theme.name,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: s.foreground, fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                ),
                if (selected) ...[const SizedBox(width: 6), Icon(Icons.check_circle, size: 16, color: s.cursor)],
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final color in [s.red, s.green, s.yellow, s.blue, s.magenta, s.cyan])
                  Expanded(child: Container(height: 8, color: color)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
