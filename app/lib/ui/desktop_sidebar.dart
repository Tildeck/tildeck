import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../logo.dart';
import '../theme.dart';
import 'account_page.dart' show SyncServices;
import 'sync_status.dart';
import 'window_frame.dart';

const _widerThanPhone = 600.0;
const _tallerThanPhoneOnItsSide = 480.0;
const _roomForSidebar = 1000.0;

bool isDesktopLayout(BuildContext context) => switch (defaultTargetPlatform) {
  TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
  _ => switch (MediaQuery.sizeOf(context)) {
    Size(:final width, :final height) => width >= _widerThanPhone && height >= _tallerThanPhoneOnItsSide,
  },
};

bool sidebarFits(BuildContext context) => MediaQuery.sizeOf(context).width >= _roomForSidebar;

Widget deskSectionTheme(BuildContext context, Widget child) {
  final theme = Theme.of(context);
  final c = context.colors;
  final narrow = !sidebarFits(context);
  return Theme(
    data: theme.copyWith(
      appBarTheme: theme.appBarTheme.copyWith(
        backgroundColor: c.page,
        foregroundColor: c.ink,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        toolbarHeight: narrow ? 64 : 80,
        titleSpacing: narrow ? 20 : 28,
        titleTextStyle: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: c.ink),
        actionsPadding: EdgeInsetsDirectional.only(end: narrow ? 8 : 20),
      ),
    ),
    child: child,
  );
}

enum DeskSection { hosts, keys, identities, knownHosts, forwards, snippets, history, settings, connections }

List<(DeskSection, IconData, String)> _vaultSections(AppLocalizations t) => [
  (DeskSection.hosts, Icons.dns_outlined, t.hostsTitle),
  (DeskSection.keys, Icons.key_outlined, t.keysTitle),
  (DeskSection.identities, Icons.badge_outlined, t.identitiesTitle),
  (DeskSection.knownHosts, Icons.verified_user_outlined, t.knownHostsTitle),
  (DeskSection.forwards, Icons.swap_horiz_rounded, t.forwardsTitle),
  (DeskSection.snippets, Icons.code_rounded, t.snippetsTitle),
  (DeskSection.history, Icons.history_rounded, t.historyTitle),
];

class DesktopSidebar extends StatelessWidget {
  const DesktopSidebar({
    super.key,
    required this.section,
    required this.sectionShown,
    required this.onSection,
    required this.onLock,
    required this.sync,
    required this.onSync,
    required this.onToggleLocale,
    required this.onToggleTheme,
    required this.onShortcuts,
    required this.onFind,
    required this.findKeys,
    required this.otherLanguageName,
    required this.collapsed,
    required this.onToggle,
    this.toggleKeys,
  });

  final DeskSection section;
  final bool sectionShown;
  final ValueChanged<DeskSection> onSection;
  final VoidCallback onLock;
  final SyncServices sync;
  final VoidCallback onSync;
  final VoidCallback onToggleLocale;
  final VoidCallback onToggleTheme;
  final VoidCallback onShortcuts;
  final VoidCallback onFind;
  final String? findKeys;
  final String otherLanguageName;
  final bool collapsed;
  final VoidCallback onToggle;
  final String? toggleKeys;

  static const width = 232.0;
  static const railWidth = 56.0;

  @override
  Widget build(BuildContext context) => Material(
    color: context.colors.desk,
    child: SafeArea(
      top: !WindowFrame.isAround(context),
      right: Directionality.of(context) == TextDirection.rtl,
      left: Directionality.of(context) == TextDirection.ltr,
      child: SizedBox(width: collapsed ? railWidth : width, child: collapsed ? _rail(context) : _full(context)),
    ),
  );

  Widget _toggle(BuildContext context) {
    final t = AppLocalizations.of(context);
    return TitleBarControl(
      child: IconButton(
        key: const ValueKey('toggleSidebar'),
        tooltip: _withKeys(collapsed ? t.showSidebar : t.hideSidebar, toggleKeys),
        color: context.colors.deskMuted,
        visualDensity: VisualDensity.compact,
        icon: Icon(collapsed ? Icons.menu_rounded : Icons.menu_open_rounded, size: 20),
        onPressed: onToggle,
      ),
    );
  }

  static String _withKeys(String name, String? keys) => keys == null ? name : '$name (\u2066$keys\u2069)';

  static const _actionDensity = VisualDensity(horizontal: -4, vertical: -2);

  Widget _action(BuildContext context, String key, IconData icon, String tooltip, VoidCallback onPressed) => IconButton(
    key: ValueKey(key),
    tooltip: tooltip,
    color: context.colors.deskMuted,
    visualDensity: _actionDensity,
    icon: Icon(icon, size: 20),
    onPressed: onPressed,
  );

  List<Widget> _actions(BuildContext context) {
    final t = AppLocalizations.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return [
      _action(context, 'lockVault', Icons.lock_outline, t.lockNow, onLock),
      SyncStatusButton(services: sync, size: 20, density: _actionDensity, onPressed: onSync),
      _action(
        context,
        'toggleTheme',
        dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
        dark ? t.switchToLight : t.switchToDark,
        onToggleTheme,
      ),
      _action(context, 'showShortcuts', Icons.keyboard_outlined, t.keyboardShortcuts, onShortcuts),
    ];
  }

  Widget _line(BuildContext context) => Divider(height: 1, color: context.colors.deskMuted.withValues(alpha: 0.2));

  Widget _footerLine(BuildContext context) => Divider(height: 1, color: context.colors.navFooterLine);

  Widget _item(BuildContext context, DeskSection s, IconData icon, String label) {
    final c = context.colors;
    final on = sectionShown && section == s;
    final mark = Icon(icon, size: context.shape.navIcon, color: on ? c.navShownIcon : c.deskMuted);
    final button = Material(
      color: on ? c.navShown : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: ValueKey('nav-${s.name}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => onSection(s),
        child: collapsed
            ? SizedBox(height: 40, child: mark)
            : Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    mark,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: on ? c.navShownInk : c.deskMuted,
                          fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                          fontSize: context.shape.text(14),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: collapsed ? 8 : 10, vertical: 1),
      child: collapsed
          ? Tooltip(
              message: label,
              child: Semantics(selected: on, label: label, button: true, child: button),
            )
          : button,
    );
  }

  Widget _rail(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Column(
      children: [
        const SizedBox(height: 6),
        _toggle(context),
        TitleBarControl(
          child: _action(context, 'openPalette', Icons.search_rounded, _withKeys(t.paletteTitle, findKeys), onFind),
        ),
        const SizedBox(height: 6),
        _line(context),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 6),
            children: [
              for (final (section, icon, label) in _vaultSections(t)) _item(context, section, icon, label),
              Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: _line(context)),
              _item(context, DeskSection.settings, Icons.settings_outlined, t.settingsTitle),
            ],
          ),
        ),
        _footerLine(context),
        const SizedBox(height: 6),
        ..._actions(context),
        const SizedBox(height: 6),
      ],
    );
  }

  Widget _full(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    Widget heading(String text) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(22, 18, 16, 6),
      child: Text(
        text,
        style: TextStyle(color: c.deskMuted.withValues(alpha: 0.7), fontSize: 11.5, fontWeight: FontWeight.w700),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(20, 14, 10, 6),
          child: Row(
            children: [
              TildeckLogo(tile: c.deskBright, stroke: c.desk, size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  t.appName,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.deskInk, fontWeight: FontWeight.w800, fontSize: 19),
                ),
              ),
              _toggle(context),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Material(
            color: c.deskMuted.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              key: const ValueKey('openPalette'),
              borderRadius: BorderRadius.circular(8),
              onTap: onFind,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                child: Row(
                  children: [
                    Icon(Icons.search_rounded, size: context.shape.navIcon, color: c.deskMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        t.paletteTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.deskInk,
                          fontSize: context.shape.text(13.5),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (findKeys != null)
                      Text(
                        findKeys!,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(color: c.deskMuted, fontSize: 11),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              heading(t.navVault),
              for (final (section, icon, label) in _vaultSections(t)) _item(context, section, icon, label),
              heading(t.navSettings),
              _item(context, DeskSection.settings, Icons.settings_outlined, t.settingsTitle),
            ],
          ),
        ),
        _footerLine(context),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              ..._actions(context),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const ValueKey('toggleLanguage'),
                    style: TextButton.styleFrom(
                      foregroundColor: c.deskMuted,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: onToggleLocale,
                    child: Text(otherLanguageName, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class PhoneMenu extends StatelessWidget {
  const PhoneMenu({super.key, required this.onSection});

  final ValueChanged<DeskSection> onSection;

  static const _width = 280.0;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final c = context.colors;
    return Material(
      color: c.desk,
      child: SafeArea(
        right: Directionality.of(context) == TextDirection.rtl,
        left: Directionality.of(context) == TextDirection.ltr,
        child: SizedBox(
          width: _width,
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 10, 20, 14),
                child: Row(
                  children: [
                    TildeckLogo(tile: c.deskBright, stroke: c.desk, size: 26),
                    const SizedBox(width: 10),
                    Text(
                      t.appName,
                      style: TextStyle(color: c.deskInk, fontWeight: FontWeight.w800, fontSize: 20),
                    ),
                  ],
                ),
              ),
              for (final (section, icon, label) in _vaultSections(t))
                if (section != DeskSection.hosts)
                  ListTile(
                    key: ValueKey('nav-${section.name}'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    leading: Icon(icon, color: c.deskMuted),
                    title: Text(
                      label,
                      style: TextStyle(color: c.deskInk, fontWeight: FontWeight.w600),
                    ),
                    onTap: () => onSection(section),
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showSidebarOver(BuildContext context, WidgetBuilder sidebar) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
  barrierColor: Colors.black38,
  transitionDuration: const Duration(milliseconds: 160),
  pageBuilder: (context, _, _) => Align(alignment: AlignmentDirectional.centerStart, child: sidebar(context)),
  transitionBuilder: (context, shown, _, child) {
    final from = Directionality.of(context) == TextDirection.rtl ? 1.0 : -1.0;
    return SlideTransition(
      position: Tween(
        begin: Offset(from, 0),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: shown, curve: Curves.easeOutCubic)),
      child: child,
    );
  },
);
