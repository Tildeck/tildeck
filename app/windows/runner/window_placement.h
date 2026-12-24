#ifndef RUNNER_WINDOW_PLACEMENT_H_
#define RUNNER_WINDOW_PLACEMENT_H_

#include <windows.h>

void SaveWindowPlacement(HWND window);

int RestoreWindowPlacement(HWND window);

#endif  // RUNNER_WINDOW_PLACEMENT_H_
