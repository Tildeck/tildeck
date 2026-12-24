# Vendored flutter_pty

This directory is `flutter_pty` 0.4.2 from pub.dev (TerminalStudio/flutter_pty, MIT license, see `LICENSE`), copied unchanged except for the patches below. Only `lib/`, `src/`, the `android/`, `linux/`, and `windows/` build files, `LICENSE`, and `pubspec.yaml` are kept, and the pubspec names only those platforms.

The published release cannot run local terminals on Windows well enough for daily use, so the app depends on this copy through a path dependency. Drop the copy and return to the published package once upstream releases the fixes.

## Patches

They are in `src/flutter_pty_win.c`, except for the parts of patch 5 in `lib/`. `app/integration_test/local_terminal_test.dart` runs them, on Windows only; it does not measure what a terminal leaves allocated.

1. The command line has the executable once, and quotes what needs quotes. Upstream adds the executable twice and quotes nothing, so PowerShell 7 and WSL took their own path for a script or a command to run, and ended at once.
2. Paths, arguments, and environment variables are converted from UTF-8. Upstream widens each byte, so a shell could not start in a home folder with a name outside ASCII.
3. When the shell ends or is killed, the pseudo console is closed, on a thread of its own. Upstream never closes it, which left a `conhost.exe` behind each terminal and the programs started in it running. The exit code is reported after the last output, or after two seconds when something holds the output open. Writing and resizing after that do nothing.
4. The one second wait before the shell starts, on the UI thread, is gone.
5. What a terminal allocates is released:
   - The pipes, the thread handles, and the memory that `pty_create` uses to start the shell, also when the shell cannot start. One case is left: when Windows starts the shell but refuses to start the threads that serve it, the handle and its pipes stay until the app closes.
   - The arguments, the environment, and the other start options that `Pty.start` passes, as soon as `pty_create` returns.
   - The `PtyHandle`, on Windows. It has two owners, the thread that waits for the shell and the Dart `Pty`, and each calls `pty_release` once: the thread when it ends, and `Pty` when it gets the exit code. The last call frees the handle. After that `Pty` ignores typing, resizing, and killing. On other systems the handle is not freed, as upstream; Tildeck ships local terminals on Windows only.
