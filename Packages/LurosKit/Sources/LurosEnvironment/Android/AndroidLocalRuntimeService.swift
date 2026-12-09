import LurosCore
import LurosProject
import LurosProtocol
import Darwin
import Foundation

@_silgen_name("proc_pidinfo")
private func runtimeProcPIDInfo(
    _ pid: Int32,
    _ flavor: Int32,
    _ argument: UInt64,
    _ buffer: UnsafeMutableRawPointer?,
    _ size: Int32
) -> Int32

/// Manages the optional on-device Android 15 native ARM64 runtime
/// (`luros-binderd`, `luros-linux-exec`, loop ADB bridge, and persistent
/// 6 GB RAM arbitration state under `Android/runtime/state.json`).
public final class AndroidLocalRuntimeService: @unchecked Sendable {
    public struct PersistedState: Codable, Sendable {
        public var autoPauseDuringBuild: Bool
        public var pausedForBuild: Bool
        public var pid: Int32?
        public var binderPID: Int32?
        public var displayPID: Int32?
        public var adbPort: Int

        public init(
            autoPauseDuringBuild: Bool = true,
            pausedForBuild: Bool = false,
            pid: Int32? = nil,
            binderPID: Int32? = nil,
            displayPID: Int32? = nil,
            adbPort: Int = 15555
        ) {
            self.autoPauseDuringBuild = autoPauseDuringBuild
            self.pausedForBuild = pausedForBuild
            self.pid = pid
            self.binderPID = binderPID
            self.displayPID = displayPID
            self.adbPort = adbPort
        }
    }

    public let layout: EnvironmentLayout
    private let lock = PthreadLock()

    public init(layout: EnvironmentLayout) {
        self.layout = layout
    }

    public func status() -> AndroidLocalRuntimeStatus {
        lock.withLock {
            snapshotStatusLocked()
        }
    }

    public func control(_ request: AndroidLocalRuntimeControlRequest) throws -> AndroidLocalRuntimeControlResponse {
        switch request.action {
        case .configure:
            return try lock.withLock {
                var st = loadStateLocked()
                if let autoPause = request.autoPauseDuringBuild {
                    st.autoPauseDuringBuild = autoPause
                }
                try saveStateLocked(st)
                return AndroidLocalRuntimeControlResponse(status: snapshotStatusLocked())
            }

        case .start, .resumeAfterBuild:
            return try lock.withLock {
                let paths = resolvePaths()
                guard let engineExec = paths.engineExec, let binderdExec = paths.binderdExec else {
                    throw LurosError(.unavailable, "Local Runtime Engine is not installed. Install it in Settings ▸ Environment ▸ Android.")
                }
                guard let rootfs = paths.rootfs else {
                    throw LurosError(.unavailable, "Android 15 rootfs is not installed. Install or import it in Settings ▸ Environment ▸ Android.")
                }

                try layout.make(layout.data.androidRuntime)
                var st = loadStateLocked()
                var detailLines: [String] = []

                if let existingBinder = st.binderPID, isProcessAlive(existingBinder) {
                    detailLines.append("luros-binderd already active (pid \(existingBinder))")
                } else {
                    let sockPath = paths.binderSocket.path
                    try? FileManager.default.removeItem(atPath: sockPath)
                    let binderPID = try spawnDaemon(executable: binderdExec.path, arguments: ["--socket", sockPath])
                    st.binderPID = binderPID
                    detailLines.append("started luros-binderd (pid \(binderPID))")
                }

                if let adbd = paths.miniAdbd, FileManager.default.isExecutableFile(atPath: adbd.path) {
                    if let existingMain = st.pid, isProcessAlive(existingMain) {
                        detailLines.append("runtime already active (pid \(existingMain))")
                    } else {
                        let mainPID = try spawnDaemon(
                            executable: engineExec.path,
                            arguments: [
                                "--sysroot", rootfs.path,
                                "--binder-sock", paths.binderSocket.path,
                                "--display-shm", paths.displayShm.path,
                                "--input-sock", "udp:127.0.0.1:15556",
                                adbd.path, "\(st.adbPort)",
                            ]
                        )
                        st.pid = mainPID
                        detailLines.append("started mini-adbd (pid \(mainPID), port \(st.adbPort))")
                        connectLocalADBIfAvailable(port: st.adbPort)
                    }
                } else {
                    // Smoke check dynamic linker / toybox when starting binder-only local runtime.
                    let probe = runCapturedCommand(
                        executable: engineExec.path,
                        arguments: ["--sysroot", rootfs.path, rootfs.appendingPathComponent("system/bin/toybox").path, "uname", "-a"],
                        timeoutSeconds: 10
                    )
                    if probe.status == 0 {
                        detailLines.append(probe.output.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }

                if let disp = paths.displayDemo, FileManager.default.isExecutableFile(atPath: disp.path) {
                    if let existingDisp = st.displayPID, isProcessAlive(existingDisp) {
                        detailLines.append("display surface already active (pid \(existingDisp))")
                    } else {
                        let dispPID = try spawnDaemon(
                            executable: engineExec.path,
                            arguments: [
                                "--sysroot", rootfs.path,
                                "--binder-sock", paths.binderSocket.path,
                                "--display-shm", paths.displayShm.path,
                                "--input-sock", "udp:127.0.0.1:15556",
                                disp.path,
                            ]
                        )
                        st.displayPID = dispPID
                        detailLines.append("started 60 FPS surface bridge (pid \(dispPID), 540x1170 RGBA8888)")
                    }
                }

                st.pausedForBuild = false
                try saveStateLocked(st)
                let snap = snapshotStatusLocked()
                return AndroidLocalRuntimeControlResponse(
                    status: snap,
                    output: detailLines.joined(separator: "\n"),
                    exitCode: 0
                )
            }

        case .stop, .pauseForBuild:
            return try lock.withLock {
                var st = loadStateLocked()
                let killedDisplay = terminatePIDIfAlive(st.displayPID)
                let killedMain = terminatePIDIfAlive(st.pid)
                let killedBinder = terminatePIDIfAlive(st.binderPID)
                if killedMain { disconnectLocalADBIfAvailable(port: st.adbPort) }
                st.pid = nil
                st.binderPID = nil
                st.displayPID = nil
                st.pausedForBuild = (request.action == .pauseForBuild)
                try saveStateLocked(st)
                let snap = snapshotStatusLocked()
                let summary = st.pausedForBuild
                    ? "Paused local Android runtime for Gradle build (data preserved)."
                    : "Stopped local Android runtime (display_stopped=\(killedDisplay), binderd_stopped=\(killedBinder), runtime_stopped=\(killedMain))."
                return AndroidLocalRuntimeControlResponse(status: snap, output: summary, exitCode: 0)
            }

        case .exec:
            let command = request.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !command.isEmpty else {
                throw LurosError(.badRequest, "command is required for exec")
            }
            let (engineExec, rootfs, binderSock, binderLive) = lock.withLock { () -> (URL?, URL?, URL, Bool) in
                let p = resolvePaths()
                let st = loadStateLocked()
                let live = st.binderPID.map { isProcessAlive($0) } ?? false
                return (p.engineExec, p.rootfs, p.binderSocket, live)
            }
            guard let engineExec else {
                throw LurosError(.unavailable, "Local Runtime Engine is not installed.")
            }
            guard let rootfs else {
                throw LurosError(.unavailable, "Android rootfs is not installed.")
            }
            var args = ["--sysroot", rootfs.path]
            if binderLive, FileManager.default.fileExists(atPath: binderSock.path) {
                args += ["--binder-sock", binderSock.path]
            }
            let guestShell = rootfs.appendingPathComponent("system/bin/sh").path
            args += [guestShell, "-c", command]
            let res = runCapturedCommand(executable: engineExec.path, arguments: args, timeoutSeconds: 30)
            let snap = status()
            return AndroidLocalRuntimeControlResponse(status: snap, output: res.output, exitCode: res.status)

        case .launchAPK:
            return try lock.withLock {
                try layout.make(layout.data.androidRuntime)
                let paths = resolvePaths()
                guard let hostJar = paths.androidHostJar else {
                    throw LurosError(.unavailable, "luros-android-host.jar is not installed under Android/runtime/engine/lib/.")
                }
                guard let javaBin = resolveJavaBinary() else {
                    throw LurosError(.unavailable, "OpenJDK 17 is not installed. Install it in Settings ▸ Environment ▸ Android.")
                }
                let apkURL = try resolveAPKURL(
                    artifactID: request.artifactID,
                    apkPath: request.apkPath,
                    projectName: request.projectName
                )

                var st = loadStateLocked()
                _ = terminatePIDIfAlive(st.displayPID)
                st.displayPID = nil

                var args: [String] = [
                    "-Xmx256m",
                ]
                if let coretextLib = paths.coretextDylib {
                    args.append("-Dluros.coretext.lib=\(coretextLib.path)")
                }
                args += [
                    "-cp", hostJar.path,
                    "com.luros.runtime.LurosApkLauncher",
                    "--apk", apkURL.path,
                    "--display-shm", paths.displayShm.path,
                    "--input-port", "15556",
                ]
                if let aapt2 = resolveLatestAapt2() {
                    args += ["--aapt2", aapt2.path]
                }
                let classpathEntries = collectProjectClasspath(apkURL: apkURL, projectName: request.projectName)
                if !classpathEntries.isEmpty {
                    args += ["--classes", classpathEntries.joined(separator: ":")]
                }

                var extraEnv: [String: String] = [
                    "JAVA_TOOL_OPTIONS": "-XX:ReservedCodeCacheSize=64m -XX:-UseCompressedClassPointers -XX:+UseCompressedOops",
                    "ANDROID_HOME": layout.data.androidSDK.path,
                    "ANDROID_SDK_ROOT": layout.data.androidSDK.path,
                ]
                if let wx = resolveWXJITDylib() {
                    extraEnv["DYLD_INSERT_LIBRARIES"] = wx.path
                }

                let apkPID = try spawnDaemon(executable: javaBin.path, arguments: args, extraEnvironment: extraEnv)
                usleep(150_000)
                guard isProcessAlive(apkPID) else {
                    throw LurosError(.internal, "APK launcher exited unexpectedly while loading \(apkURL.lastPathComponent); check runtime.log.")
                }
                st.displayPID = apkPID
                st.pausedForBuild = false
                try saveStateLocked(st)
                let snap = snapshotStatusLocked()
                let msg = "Launched \(apkURL.lastPathComponent) on 60 FPS surface (pid \(apkPID), classes=\(classpathEntries.count))"
                return AndroidLocalRuntimeControlResponse(status: snap, output: msg, exitCode: 0)
            }
        }
    }

    /// Invoked by `AndroidGradleBuild` before starting Gradle so 6 GB devices
    /// reclaim runtime memory automatically while preserving `Android/runtime/`.
    public static func pauseForGradleBuildIfRunning(dataFolder: DataFolder) -> Bool {
        let stateURL = dataFolder.androidRuntime.appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return false }
        // persisted-read: runtime state is ephemeral across builds and recreated on start
        guard let data = try? Data(contentsOf: stateURL),
              var doc = try? JSONCoding.decode(PersistedState.self, from: data),
              doc.autoPauseDuringBuild
        else {
            return false
        }

        var stoppedAny = false
        for candidate in [doc.displayPID, doc.pid, doc.binderPID].compactMap({ $0 }) {
            if Darwin.kill(candidate, 0) == 0 {
                _ = Darwin.kill(candidate, SIGTERM)
                stoppedAny = true
            }
        }
        guard stoppedAny else { return false }

        doc.displayPID = nil
        doc.pid = nil
        doc.binderPID = nil
        doc.pausedForBuild = true
        if let encoded = try? JSONCoding.encode(doc) {
            try? encoded.write(to: stateURL, options: .atomic)
        }
        return true
    }

    // MARK: Internals

    private struct ResolvedPaths {
        var engineExec: URL?
        var binderdExec: URL?
        var miniAdbd: URL?
        var displayDemo: URL?
        var androidHostJar: URL?
        var coretextDylib: URL?
        var rootfs: URL?
        var highVaArtInstalled: Bool
        var binderSocket: URL
        var displayShm: URL
    }

    private func resolvePaths() -> ResolvedPaths {
        let fm = FileManager.default
        let engineBin = layout.data.androidRuntime.appendingPathComponent("engine/bin", isDirectory: true)
        let engineLib = layout.data.androidRuntime.appendingPathComponent("engine/lib", isDirectory: true)
        let exec = engineBin.appendingPathComponent("luros-linux-exec")
        let binderd = engineBin.appendingPathComponent("luros-binderd")
        let adbd = engineBin.appendingPathComponent("mini-adbd")
        let dispDemo = engineBin.appendingPathComponent("android15-surface-demo")
        let hostJar = engineLib.appendingPathComponent("luros-android-host.jar")
        let coretextLib = engineLib.appendingPathComponent("libluros_coretext.dylib")

        let rootfs35 = layout.data.androidRuntime.appendingPathComponent("rootfs-android35", isDirectory: true)
        let rootfs28 = layout.data.androidRuntime.appendingPathComponent("rootfs-android28", isDirectory: true)
        let rootfs: URL? = if fm.fileExists(atPath: rootfs35.appendingPathComponent("system/bin/linker64").path) {
            rootfs35
        } else if fm.fileExists(atPath: rootfs28.appendingPathComponent("system/bin/linker64").path) {
            rootfs28
        } else {
            nil
        }

        let highVaArt = fm.fileExists(atPath: layout.data.androidRuntime.appendingPathComponent("art-highva-35/lib64/libart.so").path)
            || fm.fileExists(atPath: rootfs35.appendingPathComponent("apex/com.android.art/lib64/libart.so").path)

        return ResolvedPaths(
            engineExec: fm.isExecutableFile(atPath: exec.path) ? exec : nil,
            binderdExec: fm.isExecutableFile(atPath: binderd.path) ? binderd : nil,
            miniAdbd: fm.fileExists(atPath: adbd.path) ? adbd : nil,
            displayDemo: fm.isExecutableFile(atPath: dispDemo.path) ? dispDemo : nil,
            androidHostJar: fm.fileExists(atPath: hostJar.path) ? hostJar : nil,
            coretextDylib: fm.fileExists(atPath: coretextLib.path) ? coretextLib : nil,
            rootfs: rootfs,
            highVaArtInstalled: highVaArt,
            binderSocket: layout.data.androidRuntime.appendingPathComponent("binder.sock"),
            displayShm: layout.data.androidRuntime.appendingPathComponent("display.shm")
        )
    }

    private func snapshotStatusLocked() -> AndroidLocalRuntimeStatus {
        let p = resolvePaths()
        var st = loadStateLocked()
        let engineOK = p.engineExec != nil && p.binderdExec != nil
        let rootfsOK = p.rootfs != nil

        if let pid = st.pid, !isProcessAlive(pid) {
            st.pid = nil
        }
        if let bpid = st.binderPID, !isProcessAlive(bpid) {
            st.binderPID = nil
        }
        if let dpid = st.displayPID, !isProcessAlive(dpid) {
            st.displayPID = nil
        }

        let isLive = (st.pid != nil || st.binderPID != nil || st.displayPID != nil)
        let state: AndroidLocalRuntimeState = if !(engineOK && rootfsOK) {
            .notInstalled
        } else if isLive {
            .running
        } else if st.pausedForBuild {
            .pausedForBuild
        } else {
            .stopped
        }

        var totalRSS: Int64 = 0
        if let pid = st.pid, let r = residentMemoryBytes(pid: pid) {
            totalRSS += r
        }
        if let bpid = st.binderPID, let r = residentMemoryBytes(pid: bpid) {
            totalRSS += r
        }
        if let dpid = st.displayPID, let r = residentMemoryBytes(pid: dpid) {
            totalRSS += r
        }

        let serial: String? = (st.pid != nil && p.miniAdbd != nil) ? "127.0.0.1:\(st.adbPort)" : nil
        let rootName = p.rootfs?.lastPathComponent ?? "none"
        let detail = "\(rootName) · highVA=\(p.highVaArtInstalled ? "yes" : "no")"
        return AndroidLocalRuntimeStatus(
            state: state,
            engineInstalled: engineOK,
            rootfsInstalled: rootfsOK,
            highVaArtInstalled: p.highVaArtInstalled,
            adbSerial: serial,
            adbPort: st.adbPort,
            binderSocketPath: p.binderSocket.path,
            pid: st.pid,
            binderPID: st.binderPID,
            pausedForBuild: st.pausedForBuild,
            autoPauseDuringBuild: st.autoPauseDuringBuild,
            memoryRSSBytes: totalRSS > 0 ? totalRSS : nil,
            statusDetail: detail
        )
    }

    private var stateURL: URL {
        layout.data.androidRuntime.appendingPathComponent("state.json")
    }

    private func loadStateLocked() -> PersistedState {
        let url = stateURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return PersistedState()
        }
        // persisted-read: runtime state resets cleanly if corrupt
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONCoding.decode(PersistedState.self, from: data)
        else {
            UnreadableFile.setAside(url)
            return PersistedState()
        }
        return decoded
    }

    private func saveStateLocked(_ doc: PersistedState) throws {
        try layout.make(layout.data.androidRuntime)
        let data = try JSONCoding.encode(doc)
        try data.write(to: stateURL, options: .atomic)
    }

    private func isProcessAlive(_ pid: Int32) -> Bool {
        pid > 0 && Darwin.kill(pid, 0) == 0
    }

    @discardableResult
    private func terminatePIDIfAlive(_ pid: Int32?) -> Bool {
        guard let pid, isProcessAlive(pid) else { return false }
        _ = Darwin.kill(pid, SIGTERM)
        for _ in 0 ..< 10 {
            if !isProcessAlive(pid) { return true }
            usleep(50_000)
        }
        _ = Darwin.kill(pid, SIGKILL)
        var st: Int32 = 0
        _ = waitpid(pid, &st, WNOHANG)
        return true
    }

    private func residentMemoryBytes(pid: Int32) -> Int64? {
        var buffer = [UInt8](repeating: 0, count: 96)
        let readBytes = buffer.withUnsafeMutableBytes {
            runtimeProcPIDInfo(pid, 4, 0, $0.baseAddress, 96)
        }
        guard readBytes == 96 else { return nil }
        let rss = buffer.withUnsafeBytes { $0.load(fromByteOffset: 8, as: UInt64.self) }
        return Int64(rss)
    }

    private func resolveAPKURL(artifactID: String?, apkPath: String?, projectName: String?) throws -> URL {
        let fm = FileManager.default
        if let artifactID, !artifactID.isEmpty {
            let store = ProjectStore(dataFolder: layout.data)
            let recordURL = store.buildsDirectory
                .appendingPathComponent("artifacts", isDirectory: true)
                .appendingPathComponent("\(artifactID).json")
            // persisted-read: single artifact record lookup for launchAPK; not written back
            if let data = try? Data(contentsOf: recordURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rawPath = json["path"] as? String
            {
                let rebased = BootstrapRootPath.rebased(rawPath, onto: layout.installRoot)
                if let resolved = CanonicalPath.resolve(rebased),
                   resolved.hasSuffix(".apk"),
                   fm.fileExists(atPath: resolved)
                {
                    return URL(fileURLWithPath: resolved)
                }
            }
            throw LurosError(.notFound, "APK file for artifact \(artifactID) is missing")
        }
        if let apkPath, !apkPath.isEmpty {
            guard !CanonicalPath.containsNUL(apkPath),
                  let resolved = CanonicalPath.resolve(apkPath),
                  resolved.hasSuffix(".apk"),
                  fm.fileExists(atPath: resolved)
            else {
                throw LurosError(.notFound, "APK path not found: \(apkPath)")
            }
            return URL(fileURLWithPath: resolved)
        }
        if let projectName, !projectName.isEmpty {
            let projectDir = layout.data.projects.appendingPathComponent(projectName, isDirectory: true)
            for variant in ["debug", "release"] {
                let apkDir = projectDir.appendingPathComponent("app/build/outputs/apk/\(variant)", isDirectory: true)
                let files = (try? fm.contentsOfDirectory(atPath: apkDir.path)) ?? []
                if let apk = files.sorted().first(where: { $0.hasSuffix(".apk") }) {
                    return apkDir.appendingPathComponent(apk)
                }
            }
        }
        throw LurosError(.badRequest, "provide artifactID, apkPath, or projectName with a built APK")
    }

    private func resolveJavaBinary() -> URL? {
        let fm = FileManager.default
        let root = layout.data.androidJDK
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let item as URL in enumerator {
            if item.lastPathComponent == "java",
               item.deletingLastPathComponent().lastPathComponent == "bin",
               fm.isExecutableFile(atPath: item.path)
            {
                return item
            }
        }
        return nil
    }

    private func resolveLatestAapt2() -> URL? {
        let fm = FileManager.default
        let dir = layout.data.androidSDK.appendingPathComponent("build-tools", isDirectory: true)
        let versions = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted(by: >)
        for v in versions {
            let candidate = dir.appendingPathComponent("\(v)/aapt2")
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func resolveWXJITDylib() -> URL? {
        let fm = FileManager.default
        let prefix = layout.installRoot == "/" ? "" : layout.installRoot
        let candidates = [
            URL(fileURLWithPath: "\(prefix)/Applications/LurosDev.app/Frameworks/libwx_jit.dylib"),
            URL(fileURLWithPath: "\(prefix)/Applications/Luros.app/Frameworks/libwx_jit.dylib"),
            URL(fileURLWithPath: "\(prefix)/Applications/Luros.app/libwx_jit.dylib"),
            layout.data.android.appendingPathComponent("libwx_jit.dylib"),
        ]
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    private func collectProjectClasspath(apkURL: URL, projectName: String?) -> [String] {
        let fm = FileManager.default
        var entries: [String] = []
        let apkPath = apkURL.path
        let variant = apkPath.contains("/apk/release/") ? "release" : "debug"
        let capVariant = variant == "release" ? "Release" : "Debug"

        var moduleBuildDir: URL?
        if let r = apkPath.range(of: "/build/outputs/apk/") {
            let prefixPath = String(apkPath[..<r.lowerBound])
            moduleBuildDir = URL(fileURLWithPath: prefixPath, isDirectory: true).appendingPathComponent("build", isDirectory: true)
        } else if let projectName, !projectName.isEmpty {
            moduleBuildDir = layout.data.projects
                .appendingPathComponent(projectName, isDirectory: true)
                .appendingPathComponent("app/build", isDirectory: true)
        }

        if let buildDir = moduleBuildDir {
            let kotlinClasses = buildDir.appendingPathComponent("tmp/kotlin-classes/\(variant)", isDirectory: true)
            if fm.fileExists(atPath: kotlinClasses.path) { entries.append(kotlinClasses.path) }

            let javaClasses = buildDir.appendingPathComponent("intermediates/javac/\(variant)/classes", isDirectory: true)
            if fm.fileExists(atPath: javaClasses.path) { entries.append(javaClasses.path) }

            let rJar = buildDir.appendingPathComponent(
                "intermediates/compile_and_runtime_not_namespaced_r_class_jar/\(variant)/process\(capVariant)Resources/R.jar"
            )
            if fm.fileExists(atPath: rJar.path) { entries.append(rJar.path) }
        }

        let kstdlibRoot = layout.data.androidGradleHome.appendingPathComponent(
            "caches/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-stdlib",
            isDirectory: true
        )
        if let enumK = fm.enumerator(at: kstdlibRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            var jars: [String] = []
            for case let u as URL in enumK {
                let name = u.lastPathComponent
                if name.hasPrefix("kotlin-stdlib-"), name.hasSuffix(".jar"), !name.contains("-sources"), !name.contains("-javadoc") {
                    jars.append(u.path)
                }
            }
            if let newest = jars.sorted(by: >).first {
                entries.append(newest)
            }
        }
        return entries
    }

    private func spawnDaemon(
        executable: String,
        arguments: [String],
        extraEnvironment: [String: String] = [:]
    ) throws -> Int32 {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        let logURL = layout.data.androidRuntime.appendingPathComponent("runtime.log")
        posix_spawn_file_actions_addopen(&actions, 1, logURL.path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)

        let prefix = layout.installRoot == "/" ? "" : layout.installRoot
        var env: [String: String] = [
            "HOME": layout.home,
            "PATH": "\(prefix)/usr/bin:\(prefix)/bin:/usr/bin:/bin",
        ]
        for (k, v) in extraEnvironment {
            env[k] = v
        }
        let argv = [executable] + arguments
        let envStrings = env.map { "\($0.key)=\($0.value)" }
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = envStrings.map { strdup($0) } + [nil]
        defer {
            cArgv.forEach { free($0) }
            cEnv.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, nil, cArgv, cEnv)
        guard rc == 0 else {
            throw LurosError(.unavailable, "failed to launch \(executable): \(String(cString: strerror(rc)))")
        }
        return pid
    }

    private func connectLocalADBIfAvailable(port: Int) {
        let adb = AndroidADBService(layout: layout)
        _ = try? adb.connect(AndroidConnectRequest(address: "127.0.0.1:\(port)"))
    }

    private func disconnectLocalADBIfAvailable(port: Int) {
        let adbURL = layout.data.androidSDK.appendingPathComponent("platform-tools/adb")
        guard FileManager.default.isExecutableFile(atPath: adbURL.path) else { return }
        _ = runCapturedCommand(executable: adbURL.path, arguments: ["disconnect", "127.0.0.1:\(port)"], timeoutSeconds: 5)
    }

    private func runCapturedCommand(
        executable: String,
        arguments: [String],
        timeoutSeconds: Int
    ) -> (status: Int32, output: String) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { return (-1, "pipe failed") }
        let (readEnd, writeEnd) = (fds[0], fds[1])
        _ = fcntl(readEnd, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 1)
        posix_spawn_file_actions_adddup2(&actions, writeEnd, 2)

        let prefix = layout.installRoot == "/" ? "" : layout.installRoot
        let env: [String: String] = [
            "HOME": layout.home,
            "ANDROID_USER_HOME": layout.data.android.appendingPathComponent(".android").path,
            "PATH": "\(prefix)/usr/bin:\(prefix)/bin:/usr/bin:/bin",
        ]
        let argv = [executable] + arguments
        let envStrings = env.map { "\($0.key)=\($0.value)" }
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = envStrings.map { strdup($0) } + [nil]
        defer {
            cArgv.forEach { free($0) }
            cEnv.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, nil, cArgv, cEnv)
        close(writeEnd)
        guard rc == 0 else {
            close(readEnd)
            return (-1, "failed to launch \(executable): \(String(cString: strerror(rc)))")
        }

        _ = fcntl(readEnd, F_SETFL, O_NONBLOCK)
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        var status: Int32 = 0
        var exited = false

        while Date() < deadline {
            while true {
                let n = Darwin.read(readEnd, &buf, buf.count)
                if n > 0 {
                    out.append(buf, count: n)
                } else {
                    break
                }
            }
            let waited = waitpid(pid, &status, WNOHANG)
            if waited == pid {
                exited = true
                break
            }
            usleep(20_000)
        }

        if !exited {
            _ = Darwin.kill(pid, SIGKILL)
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            out.append(Data("\n[luros] command timed out after \(timeoutSeconds)s\n".utf8))
        } else {
            while true {
                let n = Darwin.read(readEnd, &buf, buf.count)
                if n > 0 {
                    out.append(buf, count: n)
                } else {
                    break
                }
            }
        }
        close(readEnd)

        let exitCode: Int32 = !exited ? 124
            : ((status & 0x7F) == 0 ? ((status >> 8) & 0xFF) : (128 + (status & 0x7F)))
        return (exitCode, String(decoding: out, as: UTF8.self))
    }
}
