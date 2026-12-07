import Darwin

/// The directory the app, `lurosd-session`, the plugin host and the desktop
/// pet HUD hand each other sockets and locks through.
///
/// The name is meant to be unremarkable: a dot directory in `/var/tmp` named
/// by a short hex token and the owning uid, the shape the system's own
/// scratch directories have. 1.0.x named it after the bundle identifier
/// (`/var/tmp/com.fluoxetine.luros.<uid>`), which is exactly what a
/// jailbreak check looks for there, and the sockets inside it are what leads
/// on from it.
///
/// It stays out of the bootstrap's root on purpose. `sun_path` is 104 bytes,
/// and a roothide `jbroot` prefix plus `/plugin-host.sock` is longer than
/// that, so `bind` and `connect` would fail; `/var/tmp` is the device's own
/// tmp, which a renamed install root does not move, so nothing here has to be
/// resolved at run time. The path is derived on every call and is never
/// written into a preference, a cache or any other file that outlives the
/// run.
public enum LurosControlDirectory {
    /// The part of the name that is not the uid: short, fixed, and saying
    /// nothing about who made the directory.
    public static let token = ".c1f4a7d3"

    /// The system directory it lives in.
    public static let parent = "/var/tmp"

    public static let petHUDSocketName = "pet-hud.sock"
    public static let petHUDLockName = "pet-hud.lock"
    public static let pluginHostSocketName = "plugin-host.sock"
    public static let pluginHostLockName = "plugin-host.lock"

    /// Every name the directory holds, and the only ones the migration
    /// below removes.
    public static let entryNames = [petHUDLockName, petHUDSocketName, pluginHostLockName, pluginHostSocketName]

    /// The name 1.0.x gave the directory: the bundle identifier and a uid.
    /// Kept only so the migration can find and remove it.
    public static let legacyToken = "com.fluoxetine.luros"

    public static func name(uid: UInt32) -> String {
        "\(token).\(uid)"
    }

    public static func path(uid: UInt32 = WorkerRole.mobileUID) -> String {
        "\(parent)/\(name(uid: uid))"
    }

    /// One of `entryNames`, spelled in full.
    public static func entry(_ entry: String, uid: UInt32 = WorkerRole.mobileUID) -> String {
        "\(path(uid: uid))/\(entry)"
    }

    public static func legacyPath(uid: UInt32 = WorkerRole.mobileUID) -> String {
        "\(parent)/\(legacyToken).\(uid)"
    }

    /// Makes the directory when it is missing, and answers whether it may be
    /// used: a directory owned by `uid`, 0700, opened without following a
    /// link. These are the rules the pet HUD's Objective-C listener applies
    /// to the same directory (`Luros/PetHUD/LPSession.m`), which cannot
    /// import this type.
    public static func ensureDirectory(uid: UInt32 = WorkerRole.mobileUID) -> Bool {
        guard geteuid() == uid else { return false }
        let path = self.path(uid: uid)
        if mkdir(path, 0o700) != 0, errno != EEXIST { return false }
        let directory = open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return false }
        defer { close(directory) }
        var info = stat()
        return fstat(directory, &info) == 0
            && info.st_mode & S_IFMT == S_IFDIR
            && info.st_uid == uid
            && info.st_mode & 0o077 == 0
    }

    /// Removes the directory 1.0.x used, best effort, once at each entry
    /// point — the app's `main.swift` and `lurosd`'s.
    ///
    /// It is not a sweeping delete: the path is opened without following a
    /// link, the descriptor must be a directory owned by `uid`, and every
    /// entry in it must be one of the four names above. Anything else — a
    /// fifth name, a subdirectory, a link — leaves the whole directory
    /// alone. Nothing here recurses, and a failure is expected rather than
    /// reported: on a device that never ran 1.0.x the directory is simply
    /// not there.
    @discardableResult
    public static func removeLegacyDirectory(uid: UInt32 = WorkerRole.mobileUID) -> Bool {
        let path = legacyPath(uid: uid)
        // O_NOFOLLOW: a link at that path is not ours to walk into.
        let directory = open(path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { return false }
        defer { close(directory) }

        var info = stat()
        guard fstat(directory, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == uid,
              geteuid() == 0 || geteuid() == uid
        else { return false }

        guard let listed = listedNames(in: directory),
              listed.allSatisfy(entryNames.contains)
        else { return false }

        for name in listed {
            unlinkat(directory, name, 0)
        }
        return rmdir(path) == 0
    }

    /// The names `directory` holds, read through the descriptor so that the
    /// checks already made about the directory still stand; nil when it
    /// cannot be read.
    private static func listedNames(in directory: Int32) -> [String]? {
        let duplicate = dup(directory)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else {
            if duplicate >= 0 {
                close(duplicate)
            }
            return nil
        }
        defer { closedir(stream) }
        rewinddir(stream)
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(decoding: bytes.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name != ".", name != ".." {
                names.append(name)
            }
        }
        return names
    }
}
