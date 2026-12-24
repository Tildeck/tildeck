#include <stdlib.h>
#include <wchar.h>
#include <Windows.h>

#include "flutter_pty.h"

#include "include/dart_api.h"
#include "include/dart_api_dl.h"
#include "include/dart_native_api.h"

static int wide_length(const char *text)
{
    return MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);
}

static LPWSTR to_wide(const char *text)
{
    if (text == NULL)
    {
        return NULL;
    }

    int length = wide_length(text);

    LPWSTR wide = malloc(length * sizeof(WCHAR));

    if (wide != NULL)
    {
        MultiByteToWideChar(CP_UTF8, 0, text, -1, wide, length);
    }

    return wide;
}

static LPWSTR append_quoted(LPWSTR end, LPCWSTR argument)
{
    BOOL quoted = argument[0] == 0 || wcspbrk(argument, L" \t\"") != NULL;

    if (!quoted)
    {
        while (*argument != 0)
        {
            *end++ = *argument++;
        }

        return end;
    }

    *end++ = L'"';

    int backslashes = 0;

    for (; *argument != 0; argument++)
    {
        if (*argument == L'"')
        {
            for (int i = 0; i <= backslashes; i++)
            {
                *end++ = L'\\';
            }
        }

        backslashes = *argument == L'\\' ? backslashes + 1 : 0;

        *end++ = *argument;
    }

    while (backslashes-- > 0)
    {
        *end++ = L'\\';
    }

    *end++ = L'"';

    return end;
}

static LPWSTR build_command(char **arguments)
{
    size_t capacity = 1;

    for (int i = 0; arguments[i] != NULL; i++)
    {
        capacity += 2 * (size_t)wide_length(arguments[i]) + 3;
    }

    LPWSTR command = malloc(capacity * sizeof(WCHAR));

    if (command == NULL)
    {
        return NULL;
    }

    LPWSTR end = command;

    for (int i = 0; arguments[i] != NULL; i++)
    {
        LPWSTR argument = to_wide(arguments[i]);

        if (argument == NULL)
        {
            free(command);
            return NULL;
        }

        if (i > 0)
        {
            *end++ = L' ';
        }

        end = append_quoted(end, argument);

        free(argument);
    }

    *end = 0;

    return command;
}

static LPWSTR build_environment(char **environment)
{
    size_t capacity = 2;

    for (int i = 0; environment[i] != NULL; i++)
    {
        capacity += wide_length(environment[i]);
    }

    LPWSTR block = calloc(capacity, sizeof(WCHAR));

    if (block == NULL)
    {
        return NULL;
    }

    LPWSTR end = block;

    for (int i = 0; environment[i] != NULL; i++)
    {
        int length = wide_length(environment[i]);

        MultiByteToWideChar(CP_UTF8, 0, environment[i], -1, end, length);

        end += length;
    }

    return block;
}

typedef struct PtyHandle
{
    HANDLE inputWriteSide;

    SRWLOCK inputLock;

    HPCON hPty;

    SRWLOCK consoleLock;

    DWORD dwProcessId;

    HANDLE readAck;

    LONG owners;

} PtyHandle;

static const LONG caller_and_exit_thread = 2;

FFI_PLUGIN_EXPORT void pty_release(PtyHandle *handle)
{
    if (InterlockedDecrement(&handle->owners) > 0)
    {
        return;
    }

    if (handle->readAck != NULL)
    {
        CloseHandle(handle->readAck);
    }

    free(handle);
}

typedef struct ReadLoopOptions
{
    HANDLE fd;

    Dart_Port port;

    HANDLE process;

    HANDLE readAck;

} ReadLoopOptions;

static DWORD WINAPI read_loop(LPVOID arg)
{
    ReadLoopOptions *options = (ReadLoopOptions *)arg;

    HANDLE ackOrExit[2] = {options->readAck, options->process};

    char buffer[1024];

    while (1)
    {
        DWORD readlen = 0;

        if (options->readAck != NULL)
        {
            WaitForMultipleObjects(2, ackOrExit, FALSE, INFINITE);
        }

        BOOL ok = ReadFile(options->fd, buffer, sizeof(buffer), &readlen, NULL);

        if (!ok)
        {
            break;
        }

        if (readlen <= 0)
        {
            break;
        }

        Dart_CObject result;
        result.type = Dart_CObject_kTypedData;
        result.value.as_typed_data.type = Dart_TypedData_kUint8;
        result.value.as_typed_data.length = readlen;
        result.value.as_typed_data.values = (uint8_t *)buffer;

        Dart_PostCObject_DL(options->port, &result);
    }

    CloseHandle(options->fd);

    free(options);

    return 0;
}

static HANDLE start_read_thread(HANDLE fd, Dart_Port port, HANDLE process, HANDLE readAck)
{
    ReadLoopOptions *options = malloc(sizeof(ReadLoopOptions));

    if (options == NULL)
    {
        return NULL;
    }

    options->fd = fd;
    options->port = port;
    options->process = process;
    options->readAck = readAck;

    HANDLE thread = CreateThread(NULL, 0, read_loop, options, 0, NULL);

    if (thread == NULL)
    {
        free(options);
    }

    return thread;
}

static DWORD WINAPI close_console(LPVOID console)
{
    ClosePseudoConsole((HPCON)console);

    return 0;
}

typedef struct WaitExitOptions
{
    PtyHandle *pty;

    HANDLE process;

    HANDLE reader;

    Dart_Port port;

} WaitExitOptions;

static const DWORD last_output_timeout = 2000;

static DWORD WINAPI wait_exit_thread(LPVOID arg)
{
    WaitExitOptions *options = (WaitExitOptions *)arg;

    PtyHandle *pty = options->pty;

    DWORD exit_code = 0;

    WaitForSingleObject(options->process, INFINITE);

    GetExitCodeProcess(options->process, &exit_code);

    AcquireSRWLockExclusive(&pty->consoleLock);
    HPCON console = pty->hPty;
    pty->hPty = NULL;
    ReleaseSRWLockExclusive(&pty->consoleLock);

    HANDLE closing = CreateThread(NULL, 0, close_console, (LPVOID)console, 0, NULL);

    WaitForSingleObject(options->reader, last_output_timeout);

    Dart_PostInteger_DL(options->port, exit_code);

    WaitForSingleObject(options->reader, INFINITE);

    AcquireSRWLockExclusive(&pty->inputLock);
    CloseHandle(pty->inputWriteSide);
    pty->inputWriteSide = NULL;
    ReleaseSRWLockExclusive(&pty->inputLock);

    CloseHandle(closing);
    CloseHandle(options->reader);
    CloseHandle(options->process);

    pty_release(pty);

    free(options);

    return 0;
}

static BOOL start_wait_exit_thread(PtyHandle *pty, HANDLE process, HANDLE reader, Dart_Port port)
{
    WaitExitOptions *options = malloc(sizeof(WaitExitOptions));

    if (options == NULL)
    {
        return FALSE;
    }

    options->pty = pty;
    options->process = process;
    options->reader = reader;
    options->port = port;

    HANDLE thread = CreateThread(NULL, 0, wait_exit_thread, options, 0, NULL);

    if (thread == NULL)
    {
        free(options);
        return FALSE;
    }

    CloseHandle(thread);

    return TRUE;
}

char *error_message = NULL;

static BOOL start_process(PtyOptions *options, HPCON console, PROCESS_INFORMATION *processInfo)
{
    STARTUPINFOEXW startupInfo;

    ZeroMemory(&startupInfo, sizeof(startupInfo));
    startupInfo.StartupInfo.cb = sizeof(startupInfo);
    startupInfo.StartupInfo.dwFlags = STARTF_USESTDHANDLES;

    SIZE_T bytesRequired = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &bytesRequired);

    LPPROC_THREAD_ATTRIBUTE_LIST attributes = malloc(bytesRequired);

    if (attributes == NULL || !InitializeProcThreadAttributeList(attributes, 1, 0, &bytesRequired))
    {
        free(attributes);
        error_message = "Failed to initialize proc thread attribute list";
        return FALSE;
    }

    startupInfo.lpAttributeList = attributes;

    LPWSTR command = build_command(options->arguments);

    LPWSTR environment = build_environment(options->environment);

    LPWSTR working_directory = to_wide(options->working_directory);

    BOOL ok = command != NULL && environment != NULL &&
              UpdateProcThreadAttribute(attributes,
                                        0,
                                        PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                                        console,
                                        sizeof(console),
                                        NULL,
                                        NULL) &&
              CreateProcessW(NULL,
                             command,
                             NULL,
                             NULL,
                             FALSE,
                             EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                             environment,
                             working_directory,
                             &startupInfo.StartupInfo,
                             processInfo);

    if (!ok)
    {
        error_message = "Failed to create process";
    }

    free(command);
    free(environment);
    free(working_directory);

    DeleteProcThreadAttributeList(attributes);
    free(attributes);

    return ok;
}

FFI_PLUGIN_EXPORT PtyHandle *pty_create(PtyOptions *options)
{
    HANDLE inputReadSide = NULL;
    HANDLE inputWriteSide = NULL;

    HANDLE outputReadSide = NULL;
    HANDLE outputWriteSide = NULL;

    if (!CreatePipe(&inputReadSide, &inputWriteSide, NULL, 0))
    {
        error_message = "Failed to create input pipe";
        return NULL;
    }

    if (!CreatePipe(&outputReadSide, &outputWriteSide, NULL, 0))
    {
        CloseHandle(inputReadSide);
        CloseHandle(inputWriteSide);
        error_message = "Failed to create output pipe";
        return NULL;
    }

    COORD size;

    size.X = options->cols;
    size.Y = options->rows;

    HPCON hPty = NULL;

    PROCESS_INFORMATION processInfo;
    ZeroMemory(&processInfo, sizeof(processInfo));

    PtyHandle *pty = calloc(1, sizeof(PtyHandle));

    BOOL ok = pty != NULL && SUCCEEDED(CreatePseudoConsole(size, inputReadSide, outputWriteSide, 0, &hPty));

    if (!ok)
    {
        error_message = "Failed to create pseudo console";
    }

    ok = ok && start_process(options, hPty, &processInfo);

    CloseHandle(inputReadSide);
    CloseHandle(outputWriteSide);

    if (!ok)
    {
        CloseHandle(outputReadSide);
        CloseHandle(inputWriteSide);

        if (hPty != NULL)
        {
            ClosePseudoConsole(hPty);
        }

        free(pty);
        return NULL;
    }

    CloseHandle(processInfo.hThread);

    pty->inputWriteSide = inputWriteSide;
    pty->hPty = hPty;
    pty->dwProcessId = processInfo.dwProcessId;
    pty->owners = caller_and_exit_thread;
    InitializeSRWLock(&pty->inputLock);
    InitializeSRWLock(&pty->consoleLock);

    if (options->ackRead)
    {
        pty->readAck = CreateSemaphore(NULL, 1, 1, NULL);
    }

    HANDLE reader = start_read_thread(outputReadSide, options->stdout_port, processInfo.hProcess, pty->readAck);

    if (reader == NULL || !start_wait_exit_thread(pty, processInfo.hProcess, reader, options->exit_port))
    {
        TerminateProcess(processInfo.hProcess, 1);
        ClosePseudoConsole(hPty);
        error_message = "Failed to start the threads of the pty";
        return NULL;
    }

    return pty;
}

FFI_PLUGIN_EXPORT void pty_write(PtyHandle *handle, char *buffer, int length)
{
    DWORD bytesWritten;

    AcquireSRWLockShared(&handle->inputLock);

    if (handle->inputWriteSide != NULL)
    {
        WriteFile(handle->inputWriteSide, buffer, length, &bytesWritten, NULL);

        FlushFileBuffers(handle->inputWriteSide);
    }

    ReleaseSRWLockShared(&handle->inputLock);
}

FFI_PLUGIN_EXPORT void pty_ack_read(PtyHandle *handle)
{
    if (handle->readAck != NULL)
    {
        ReleaseSemaphore(handle->readAck, 1, NULL);
    }
}

FFI_PLUGIN_EXPORT int pty_resize(PtyHandle *handle, int rows, int cols)
{
    COORD size;

    size.X = cols;
    size.Y = rows;

    AcquireSRWLockShared(&handle->consoleLock);

    HRESULT result = handle->hPty == NULL ? E_HANDLE : ResizePseudoConsole(handle->hPty, size);

    ReleaseSRWLockShared(&handle->consoleLock);

    return result;
}

FFI_PLUGIN_EXPORT int pty_getpid(PtyHandle *handle)
{
    return (int)handle->dwProcessId;
}

FFI_PLUGIN_EXPORT char *pty_error(void)
{
    return error_message;
}
