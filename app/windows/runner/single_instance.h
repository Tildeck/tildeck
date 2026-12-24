#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

#include <string>

constexpr ULONG_PTR kOpenLinkMessage = 0x4B4E494C;
constexpr DWORD kMaxLinkLength = 2048;

bool ClaimSingleInstance(const std::string& link);

#endif  // RUNNER_SINGLE_INSTANCE_H_
