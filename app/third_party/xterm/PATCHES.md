# Vendored xterm.dart

This directory is `xterm` 4.0.0 from pub.dev (TerminalStudio/xterm.dart, MIT license, see `LICENSE`), copied unchanged except for the patches below. Only `lib/`, `LICENSE`, and `pubspec.yaml` are kept.

Upstream has not published a release since 2024-02 and has not merged the fixes Tildeck needs, so the app depends on this copy through a path dependency. Drop the copy and return to the published package once upstream releases the fixes.

## Patches

1. `lib/src/ui/custom_text_edit.dart`: pass the Flutter view id in the `TextInputConfiguration`. Flutter's Windows embedder (Flutter 3.44 and later) rejects `TextInput.setClient` without it, and the terminal then drops every typed character. Upstream pull requests: TerminalStudio/xterm.dart#224, #228, #231. Covered by `app/test/terminal_input_test.dart`.
2. `lib/src/terminal.dart`: report the cursor position (the answer to `ESC [ 6 n`) 1-based, as VT100 and xterm do. Upstream sends the 0-based buffer position, so programs that ask where the cursor is (`resize`, full-screen programs measuring the screen) are told one row and one column less. Covered by `app/test/cursor_report_test.dart`.
3. `lib/src/utils/circular_buffer.dart`: lines keep their index when the scrollback is trimmed, when a scroll region moves them, and when a full buffer is resized. Upstream loses it, so after `clear`, or in a full-screen program that scrolled, a selection could not be made or fell on other rows, and a resize could show the wrong lines.
4. `lib/src/core/buffer/line.dart`, `buffer.dart`: copied text has spaces where tabs and cursor moves skipped cells; erasing the rest of a line does not split it from the line it wraps from; a wide character that does not fit goes to the next line whole.
5. `lib/src/core/mouse/`, `lib/src/ui/gesture/`, `lib/src/ui/scroll_handler.dart`: the mouse as xterm reports it: wheel codes 64 and 65, one event for one turn, positions on the screen and inside the terminal, the right row in the old modes, drags (mode 1002) and moves (1003), and Ctrl and Alt. Shift held selects instead.
6. `lib/src/ui/gesture/`, `lib/src/terminal_view.dart`: links (`isLink`, `onLinkOpen`), Ctrl and the wheel (`onZoomWheel`), and touch gestures (`TerminalTouchGestures`); a triple click selects the line; a drag past the edge scrolls; a touch opens the keyboard when it is lifted, not when it lands.
7. `lib/src/ui/shortcut/shortcuts.dart`, `lib/src/core/input/`: Ctrl+A and Ctrl+V go to the program; copying and pasting are Ctrl+Shift+C, Ctrl+Shift+V, Ctrl+Insert, and Shift+Insert. Alt with letters, digits, and symbols, Ctrl with symbols, and arrows and function keys with modifiers send what xterm sends; arrows follow the cursor key mode.
8. `lib/src/core/escape/`, `lib/src/terminal.dart`: pasted text has one carriage return for each line ending and cannot contain the end-of-paste sequence; OSC 8 links (`linkAt`); DCS and similar strings are skipped, not printed; a string that never ends is given up after 512 KiB; `clearAll`.
9. `lib/src/ui/painter.dart`: the underline and bar cursors are drawn where the cursor is; struck-through and hidden text.
10. `lib/src/terminal.dart`: call `onResize` after the buffers have the new size. Upstream calls it before, so a listener that draws on the terminal draws on lines that are then cut. Covered by `app/test/mosh_transport_test.dart`.
11. `lib/src/terminal.dart`: a terminal can share the links of another (`linksOf`), so that cells copied from the screen of a Mosh server keep theirs. Covered by `app/test/mosh_transport_test.dart`.
12. `lib/src/ui/infinite_scroll_view.dart`: the scroll view of the alternate screen adds nothing for screen readers. With it, a full-screen program that ended while a dialog or another tab covered the terminal broke Flutter's semantics tree. Covered by `app/test/sessions_shell_test.dart`.

13. `lib/src/core/clusters.dart`, `buffer.dart`, `line.dart`, `lib/src/ui/painter.dart`: combining marks, joiners, variation selectors, and direction marks stay with the character before them. Upstream gives each a column, so the cursor and the rest of the line are shifted from where the shell has them.
14. `lib/src/terminal_view.dart`: on Android, a character typed with AltGr reaches the program. Upstream takes AltGr, which Android reports as the right Alt, for Meta and sends Escape and the plain letter.
15. `lib/src/core/escape/`: colon sub-parameters of styles (`4:3`, `38:2::r:g:b`, `58:5:n`), empty first parameters, and private prefixes and intermediates, so that a sequence such as `ESC [ > 4 ; 2 m` is not read as a style. SGR 22 clears bold and faint, a cut colour (`ESC [ 38 m`) no longer stops the output, and a cursor position may give only a row or a column.
16. `lib/src/core/escape/`, `lib/src/terminal.dart`, `lib/src/ui/render.dart`: a full reset (`ESC c`), the cursor's shape and blinking from the program (`CSI Ps SP q`, mode 12), saving and restoring the cursor with `CSI s` and `CSI u`, focus reports (mode 1004), and the shell's folder (`onFolderChange`, OSC 7). A restored cursor stays on a screen that got smaller.

Patches 3 to 8 and 13 to 16 are covered by `app/test/emulator_test.dart`, and the parts the app uses by its terminal tests.
