import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../settings/shortcuts.dart';
import '../theme.dart';

String commandLabel(AppLocalizations t, AppCommand command) => switch (command) {
  AppCommand.commandPalette => t.paletteTitle,
  AppCommand.switchTab => t.shortcutSwitchTab,
  AppCommand.newConnection => t.shortcutNewConnection,
  AppCommand.localTerminal => t.localTerminal,
  AppCommand.serialConnection => t.serialConnection,
  AppCommand.settings => t.settingsTitle,
  AppCommand.keyboardShortcuts => t.keyboardShortcuts,
  AppCommand.toggleSidebar => t.shortcutSidebar,
  AppCommand.lock => t.lockNow,
  AppCommand.nextTab => t.shortcutNextTab,
  AppCommand.previousTab => t.shortcutPreviousTab,
  AppCommand.moveTabBack => t.shortcutMoveTabBack,
  AppCommand.moveTabForward => t.shortcutMoveTabForward,
  AppCommand.goToTab => t.shortcutGoToTab,
  AppCommand.closeTab => t.shortcutCloseTab,
  AppCommand.duplicateTab => t.shortcutDuplicateTab,
  AppCommand.renameTab => t.renameTab,
  AppCommand.reconnect => t.reconnect,
  AppCommand.files => t.shortcutFiles,
  AppCommand.splitBeside => t.shortcutSplitBeside,
  AppCommand.splitBelow => t.shortcutSplitBelow,
  AppCommand.paneLeft => t.shortcutPaneLeft,
  AppCommand.paneRight => t.shortcutPaneRight,
  AppCommand.paneAbove => t.shortcutPaneAbove,
  AppCommand.paneBelow => t.shortcutPaneBelow,
  AppCommand.paneLarge => t.shortcutPaneLarge,
  AppCommand.paneGrow => t.shortcutPaneGrow,
  AppCommand.paneShrink => t.shortcutPaneShrink,
  AppCommand.broadcast => t.broadcastInput,
  AppCommand.saveWorkspace => t.shortcutSaveWorkspace,
  AppCommand.snippets => t.shortcutSidePanel,
  AppCommand.commandHistory => t.shortcutCommands,
  AppCommand.appearance => t.terminalSettingsTitle,
  AppCommand.copy => t.shortcutCopy,
  AppCommand.paste => t.shortcutPaste,
  AppCommand.find => t.shortcutFind,
  AppCommand.clear => t.clearTerminal,
  AppCommand.largerText => t.shortcutLargerText,
  AppCommand.smallerText => t.shortcutSmallerText,
  AppCommand.usualText => t.resetTextSize,
  AppCommand.pageUp => t.shortcutPageUp,
  AppCommand.pageDown => t.shortcutPageDown,
  AppCommand.toStart => t.shortcutToStart,
  AppCommand.toEnd => t.shortcutToEnd,
};

IconData commandIcon(AppCommand command) => switch (command) {
  AppCommand.commandPalette => Icons.search_rounded,
  AppCommand.switchTab => Icons.tab_rounded,
  AppCommand.newConnection => Icons.add_rounded,
  AppCommand.localTerminal => Icons.terminal_rounded,
  AppCommand.serialConnection => Icons.usb_rounded,
  AppCommand.settings => Icons.settings_outlined,
  AppCommand.keyboardShortcuts => Icons.keyboard_outlined,
  AppCommand.toggleSidebar => Icons.menu_open_rounded,
  AppCommand.lock => Icons.lock_outline,
  AppCommand.nextTab || AppCommand.previousTab || AppCommand.goToTab => Icons.swap_horiz_rounded,
  AppCommand.moveTabBack || AppCommand.moveTabForward => Icons.low_priority_rounded,
  AppCommand.closeTab => Icons.close_rounded,
  AppCommand.duplicateTab => Icons.control_point_duplicate_rounded,
  AppCommand.renameTab => Icons.edit_outlined,
  AppCommand.reconnect => Icons.refresh_rounded,
  AppCommand.files => Icons.folder_open_rounded,
  AppCommand.splitBeside => Icons.vertical_split_outlined,
  AppCommand.splitBelow => Icons.horizontal_split_outlined,
  AppCommand.paneLeft => Icons.west_rounded,
  AppCommand.paneRight => Icons.east_rounded,
  AppCommand.paneAbove => Icons.north_rounded,
  AppCommand.paneBelow => Icons.south_rounded,
  AppCommand.paneLarge => Icons.open_in_full_rounded,
  AppCommand.paneGrow => Icons.unfold_more_rounded,
  AppCommand.paneShrink => Icons.unfold_less_rounded,
  AppCommand.broadcast => Icons.cell_tower_outlined,
  AppCommand.saveWorkspace => Icons.dashboard_customize_outlined,
  AppCommand.snippets => Icons.code_rounded,
  AppCommand.commandHistory => Icons.history_rounded,
  AppCommand.appearance => Icons.palette_outlined,
  AppCommand.copy => Icons.copy_rounded,
  AppCommand.paste => Icons.content_paste_rounded,
  AppCommand.find => Icons.search_rounded,
  AppCommand.clear => Icons.cleaning_services_outlined,
  AppCommand.largerText => Icons.text_increase_rounded,
  AppCommand.smallerText => Icons.text_decrease_rounded,
  AppCommand.usualText => Icons.format_size_rounded,
  AppCommand.pageUp || AppCommand.toStart => Icons.keyboard_double_arrow_up_rounded,
  AppCommand.pageDown || AppCommand.toEnd => Icons.keyboard_double_arrow_down_rounded,
};

class KeyLabel extends StatelessWidget {
  const KeyLabel(this.keys, {super.key, this.large = false});

  final String keys;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: large
          ? const EdgeInsets.symmetric(horizontal: 14, vertical: 8)
          : const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.well,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(large ? 9 : 6),
      ),
      child: Text(
        keys,
        textDirection: TextDirection.ltr,
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontSize: large ? 17 : 12.5,
          fontWeight: large ? FontWeight.w700 : null,
          color: c.ink,
        ),
      ),
    );
  }
}
