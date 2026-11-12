/*
 * Зонд совместимости Wine: проверяет то, на чём ломаются установщики лаунчеров.
 *
 *   api_probe.exe            все проверки, строки PASS/FAIL/INFO и итог RESULT
 *   api_probe.exe tree       только вызов TreeSetNamedSecurityInfoW (в Wine без реализации
 *                            процесс аварийно завершается, поэтому вызов вынесен в дочерний процесс)
 *   api_probe.exe --service  режим службы: так программу запускает диспетчер служб
 *
 * Код выхода равен числу проваленных проверок.
 */
#include <windows.h>
#include <aclapi.h>
#include <stdio.h>
#include <string.h>

#define SERVICE_NAME L"KettikProbe"

static int failures;

static void report(int ok, const char *name, const char *detail)
{
    printf("%s  %s%s%s\n", ok ? "PASS" : "FAIL", name, detail[0] ? ": " : "", detail);
    fflush(stdout);
    if (!ok) failures++;
}

/* ---------- режим службы ---------- */

static SERVICE_STATUS_HANDLE status_handle;
static SERVICE_STATUS status;
static HANDLE stop_event;

static DWORD WINAPI control_handler(DWORD control, DWORD type, void *data, void *context)
{
    (void)type; (void)data; (void)context;
    if (control == SERVICE_CONTROL_STOP) {
        status.dwCurrentState = SERVICE_STOP_PENDING;
        SetServiceStatus(status_handle, &status);
        SetEvent(stop_event);
    }
    return NO_ERROR;
}

static void WINAPI service_main(DWORD argc, WCHAR **argv)
{
    (void)argc; (void)argv;
    status_handle = RegisterServiceCtrlHandlerExW(SERVICE_NAME, control_handler, NULL);
    if (!status_handle) return;
    status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    status.dwCurrentState = SERVICE_RUNNING;
    status.dwControlsAccepted = SERVICE_ACCEPT_STOP;
    SetServiceStatus(status_handle, &status);
    WaitForSingleObject(stop_event, 30000);
    status.dwCurrentState = SERVICE_STOPPED;
    SetServiceStatus(status_handle, &status);
}

static int run_as_service(void)
{
    SERVICE_TABLE_ENTRYW table[] = { { (WCHAR *)SERVICE_NAME, service_main }, { NULL, NULL } };
    stop_event = CreateEventW(NULL, TRUE, FALSE, NULL);
    return StartServiceCtrlDispatcherW(table) ? 0 : 1;
}

/* ---------- TreeSetNamedSecurityInfoW ---------- */

typedef DWORD (WINAPI *tree_set_fn)(WCHAR *, SE_OBJECT_TYPE, SECURITY_INFORMATION, PSID, PSID,
                                    PACL, PACL, DWORD, void *, DWORD, void *);

static int run_tree_call(void)
{
    WCHAR dir[MAX_PATH];
    tree_set_fn fn = (tree_set_fn)(void *)GetProcAddress(LoadLibraryW(L"advapi32.dll"),
                                                         "TreeSetNamedSecurityInfoW");
    if (!fn) return 2;
    GetTempPathW(MAX_PATH, dir);
    lstrcatW(dir, L"kettik-probe-tree");
    CreateDirectoryW(dir, NULL);
    /* Ничего не меняем: пустой набор сведений, только проверяем, что функция существует и возвращается. */
    DWORD rc = fn(dir, SE_FILE_OBJECT, 0, NULL, NULL, NULL, NULL,
                  1 /* TREE_SEC_INFO_SET */, NULL, 1 /* ProgressInvokeNever */, NULL);
    RemoveDirectoryW(dir);
    printf("INFO  TreeSetNamedSecurityInfoW вернула %lu\n", rc);
    return 0;
}

static void check_tree_in_child(const WCHAR *self)
{
    WCHAR cmd[MAX_PATH + 16];
    STARTUPINFOW si = { sizeof(si) };
    PROCESS_INFORMATION pi;
    DWORD code = 99;
    char detail[512];

    wsprintfW(cmd, L"\"%s\" tree", self);
    if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) {
        report(0, "TreeSetNamedSecurityInfoW", "не удалось запустить дочерний процесс");
        return;
    }
    if (WaitForSingleObject(pi.hProcess, 20000) != WAIT_OBJECT_0) TerminateProcess(pi.hProcess, 98);
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    if (code == 0) detail[0] = 0;
    else if (code == 2) snprintf(detail, sizeof(detail), "%s", "функции нет в advapi32.dll");
    else snprintf(detail, sizeof(detail), "вызов завершил процесс аварийно (код 0x%lx): в этой сборке Wine функция не реализована", code);
    report(code == 0, "TreeSetNamedSecurityInfoW", detail);
}

/* ---------- диспетчер служб ---------- */

static void check_service(const WCHAR *self)
{
    WCHAR dir[MAX_PATH], exe[MAX_PATH], cmd[MAX_PATH + 32];
    SC_HANDLE scm, service;
    SERVICE_STATUS st = { 0 };
    char detail[512] = "";
    int i, ok;

    /* Путь с пробелами в Program Files, как у настоящих лаунчеров. */
    ExpandEnvironmentStringsW(L"%ProgramFiles%\\Kettik Probe", dir, MAX_PATH);
    CreateDirectoryW(dir, NULL);
    wsprintfW(exe, L"%s\\probe service.exe", dir);
    if (!CopyFileW(self, exe, FALSE)) {
        snprintf(detail, sizeof(detail), "не удалось скопировать себя в Program Files, ошибка %lu", GetLastError());
        report(0, "Служба: подготовка", detail);
        return;
    }
    wsprintfW(cmd, L"\"%s\" --service", exe);

    scm = OpenSCManagerW(NULL, NULL, SC_MANAGER_ALL_ACCESS);
    if (!scm) {
        snprintf(detail, sizeof(detail), "OpenSCManager, ошибка %lu", GetLastError());
        report(0, "Служба: диспетчер", detail);
        return;
    }
    service = OpenServiceW(scm, SERVICE_NAME, SERVICE_ALL_ACCESS);
    if (service) { DeleteService(service); CloseServiceHandle(service); }

    service = CreateServiceW(scm, SERVICE_NAME, L"Kettik Probe", SERVICE_ALL_ACCESS,
                             SERVICE_WIN32_OWN_PROCESS, SERVICE_DEMAND_START, SERVICE_ERROR_NORMAL,
                             cmd, NULL, NULL, NULL, NULL, NULL);
    if (!service) snprintf(detail, sizeof(detail), "ошибка %lu", GetLastError());
    report(service != NULL, "Служба: регистрация (CreateService)", detail);
    if (!service) { CloseServiceHandle(scm); return; }

    detail[0] = 0;
    ok = StartServiceW(service, 0, NULL);
    if (!ok) snprintf(detail, sizeof(detail), "ошибка %lu", GetLastError());
    report(ok, "Служба: запуск (StartService)", detail);

    if (ok) {
        for (i = 0; i < 50; i++) {
            if (QueryServiceStatus(service, &st) && st.dwCurrentState == SERVICE_RUNNING) break;
            Sleep(200);
        }
        snprintf(detail, sizeof(detail), "состояние %lu", st.dwCurrentState);
        report(st.dwCurrentState == SERVICE_RUNNING, "Служба: перешла в RUNNING",
               st.dwCurrentState == SERVICE_RUNNING ? "" : detail);

        ControlService(service, SERVICE_CONTROL_STOP, &st);
        for (i = 0; i < 50; i++) {
            if (QueryServiceStatus(service, &st) && st.dwCurrentState == SERVICE_STOPPED) break;
            Sleep(200);
        }
        snprintf(detail, sizeof(detail), "состояние %lu", st.dwCurrentState);
        report(st.dwCurrentState == SERVICE_STOPPED, "Служба: остановка",
               st.dwCurrentState == SERVICE_STOPPED ? "" : detail);
    }

    DeleteService(service);
    CloseServiceHandle(service);
    CloseServiceHandle(scm);
    Sleep(300);
    DeleteFileW(exe);
    RemoveDirectoryW(dir);
}

/* ---------- прочее ---------- */

static void check_dotnet(void)
{
    HKEY key;
    WCHAR root[MAX_PATH] = L"";
    DWORD size = sizeof(root);
    char detail[1024] = "";
    int ok = RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"Software\\Microsoft\\.NETFramework", 0, KEY_READ, &key) == ERROR_SUCCESS
          && RegQueryValueExW(key, L"InstallRoot", NULL, NULL, (BYTE *)root, &size) == ERROR_SUCCESS;
    if (ok) snprintf(detail, sizeof(detail), "%ls", root);
    else snprintf(detail, sizeof(detail), "%s", "ключ InstallRoot не найден, установщики на .NET работать не будут");
    report(ok, ".NET (Wine Mono)", detail);
}

static void print_version(void)
{
    const char *(*wine_get_version)(void) =
        (const char *(*)(void))(void *)GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "wine_get_version");
    OSVERSIONINFOW os = { sizeof(os) };
    GetVersionExW(&os);
    printf("INFO  Wine %s, Windows %lu.%lu сборка %lu, %s-разрядный процесс\n",
           wine_get_version ? wine_get_version() : "не обнаружен",
           os.dwMajorVersion, os.dwMinorVersion, os.dwBuildNumber, sizeof(void *) == 8 ? "64" : "32");
}

int main(void)
{
    WCHAR self[MAX_PATH];
    const char *line = GetCommandLineA();

    if (strstr(line, "--service")) return run_as_service();
    {
        size_t len = strlen(line);
        if (len >= 5 && strcmp(line + len - 5, " tree") == 0) return run_tree_call();
    }

    SetConsoleOutputCP(CP_UTF8);
    GetModuleFileNameW(NULL, self, MAX_PATH);
    print_version();
    check_dotnet();
    check_tree_in_child(self);
    check_service(self);
    printf("RESULT %s (провалено проверок: %d)\n", failures ? "FAIL" : "PASS", failures);
    return failures;
}
