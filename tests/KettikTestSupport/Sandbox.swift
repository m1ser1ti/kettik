import Foundation
import KettikCore

/// Временный каталог с поддельным деревом инструментов: вместо Wine — shell-скрипты.
/// Это позволяет проверять логику лаунчера быстро и без настоящего Wine.
public final class Sandbox {
    public let root: URL
    public let tools: URL
    public let paths: AppPaths

    public static let fakeWine = """
    #!/bin/sh
    case "$1" in
      --version) echo "wine-9.9 (Fake Toolkit 1.1)"; exit 0 ;;
      */bench_test.exe)
        echo "INFO  Видеоадаптер: Fake"
        echo "BENCH avg_fps=60.50"; echo "BENCH low1_fps=45.25"; echo "BENCH work_ms_avg=10.000"
        echo "BENCH window_fps=61.0,60.0"; echo "BENCH esync=$WINEESYNC"; echo "BENCH msync=$WINEMSYNC"; echo "BENCH args=$*"
        echo "RESULT PASS"; exit 0 ;;
      wineboot)
        mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64"
        echo builtin > "$WINEPREFIX/drive_c/windows/system32/d3d11.dll"
        echo REGEDIT > "$WINEPREFIX/system.reg"
        echo "init-overrides=$WINEDLLOVERRIDES" >&2
        exit 0 ;;
      msiexec)
        printf '%s\\n' "$*" >> "$(dirname "$WINEPREFIX")/msiexec.calls"
        case "$*" in *winemono-support.msi*) mkdir -p "$WINEPREFIX/drive_c/windows/Microsoft.NET" ;; esac
        exit 0 ;;
      *VC_redist.x86.exe|*VC_redist.x64.exe)
        printf '%s\\n' "$*" >> "$(dirname "$WINEPREFIX")/installer.calls"
        code="$(dirname "$WINEPREFIX")/installer.exit"
        [ -f "$code" ] && exit "$(cat "$code")"
        # Как у настоящего MSI: повторный /install уже записанного пакета ничего не делает.
        registered="$(dirname "$WINEPREFIX")/installer.registered"
        case "$2" in /install) [ -f "$registered" ] && exit 0 ;; esac
        dir=system32
        case "$1" in *x86.exe) [ -d "$WINEPREFIX/drive_c/windows/syswow64" ] && dir=syswow64 ;; esac
        printf 'MZ%062d' 0 > "$WINEPREFIX/drive_c/windows/$dir/msvcp140.dll"
        exit 0 ;;
      reg) printf '%s\\n' "$*" >> "$(dirname "$WINEPREFIX")/reg.calls"; exit 0 ;;
      sleep) exec sleep "$2" ;;
      fail) echo boom >&2; exit 7 ;;
      linger) (sleep 3 &) ; echo quick; exit 0 ;;
    esac
    echo "args:$*"
    echo "prefix:$WINEPREFIX"
    echo "overrides:$WINEDLLOVERRIDES"
    echo "cwd:$(pwd -P)"
    echo "to-stderr" >&2
    """

    public static let fakeWineserver = """
    #!/bin/sh
    echo "$@" >> "$(dirname "$WINEPREFIX")/wineserver.calls"
    exit 0
    """

    public init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kettik-tests-\(UUID().uuidString)").resolvingSymlinksInPath()
        tools = root.appendingPathComponent("tools")
        paths = AppPaths(home: root.appendingPathComponent("home"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    public func write(_ text: String, to url: URL, executable: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    /// Поддельный Wine, у которого инициализация бутылки зависает.
    public static let hangingWine = """
    #!/bin/sh
    case "$1" in wineboot) exec sleep 60 ;; esac
    exit 0
    """

    /// Сервер, который «занят»: на `--wait` не отвечает, как настоящий при работающей программе.
    public static let busyWineserver = """
    #!/bin/sh
    # WINEESYNC WINEMSYNC
    echo "$@" >> "$(dirname "$WINEPREFIX")/wineserver.calls"
    case "$1" in --wait) exec sleep 60 ;; esac
    exit 0
    """

    /// Путь к поддельному серверу Wine сборки: тест может подменить его содержимое.
    public func wineserverFile(_ kind: RuntimeKind) -> URL {
        tools.appendingPathComponent(RuntimeLocator.knownRoots.first { $0.0 == kind }!.1)
            .appendingPathComponent("bin/wineserver")
    }

    /// - Parameter sync: сборка «умеет» ESync и MSync (в файле сервера есть имена этих переменных).
    public func addRuntime(_ kind: RuntimeKind, wineName: String = "wine", d3dMetal: Bool = false,
                           script: String = Sandbox.fakeWine, sync: Bool = false) throws {
        let relative = RuntimeLocator.knownRoots.first { $0.0 == kind }!.1
        let runtimeRoot = tools.appendingPathComponent(relative)
        try write(script, to: runtimeRoot.appendingPathComponent("bin/\(wineName)"), executable: true)
        try write(Self.fakeWineserver + (sync ? "\n# WINEESYNC WINEMSYNC\n" : ""),
                  to: runtimeRoot.appendingPathComponent("bin/wineserver"), executable: true)
        if d3dMetal {
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>3.0</string></dict></plist>
            """
            try write(plist, to: runtimeRoot.appendingPathComponent(
                "lib/external/D3DMetal.framework/Versions/A/Resources/Info.plist"))
        }
    }

    /// Кладёт в сборку пакет поддержки Wine Mono указанной версии.
    public func addMono(to kind: RuntimeKind, version: String = "9.0.0") throws {
        let relative = RuntimeLocator.knownRoots.first { $0.0 == kind }!.1
        try write("msi", to: tools.appendingPathComponent(relative)
            .appendingPathComponent("share/wine/mono/wine-mono-\(version)/support/winemono-support.msi"))
    }

    public func addDXVK(version: String = "dxvk-macOS-async-v1.10.3") throws {
        let dir = tools.appendingPathComponent("dxvk-macOS/\(version)")
        try write("dxvk64-d3d11", to: dir.appendingPathComponent("x64/d3d11.dll"))
        try write("dxvk64-d3d10core", to: dir.appendingPathComponent("x64/d3d10core.dll"))
        try write("dxvk32-d3d11", to: dir.appendingPathComponent("x32/d3d11.dll"))
    }

    public var locator: RuntimeLocator { RuntimeLocator(toolsDirectory: tools) }
    public var manager: BottleManager { BottleManager(paths: paths, locator: locator) }

    public func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
}
