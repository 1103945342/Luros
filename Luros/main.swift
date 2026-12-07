import Foundation
import LurosProtocol
import UIKit

// 1.0.x kept this state in `/var/tmp/com.fluoxetine.luros.<uid>`, a name that
// reads as the app's and is what a jailbreak check looks for; the control
// directory is `LurosControlDirectory` now. What the old one holds is removed
// here, once per launch and best effort — `lurosd` does the same at its own
// start, since the app may not be launched before the daemon is.
LurosControlDirectory.removeLegacyDirectory()

if CommandLine.arguments.contains("--plugin-host") {
    PluginHostServer().runForever()
} else if CommandLine.arguments.contains("--pet-hud-touch") {
    PetHUDHost.run(interactive: true)
} else if CommandLine.arguments.contains("--pet-hud") {
    PetHUDHost.run(interactive: false)
} else {
    // Manual entry rather than `@main` on the app delegate: work that must finish
    // before UIKit reads saved sessions has to run here. Background resumes do
    // not enter `main`, so a live scene is left alone. Not on Mac Catalyst, where
    // the same folder is AppKit's and holds the window frames.
    #if !targetEnvironment(macCatalyst)
        do {
            if let bundleIdentifier = Bundle.main.bundleIdentifier {
                let library = try FileManager.default.url(
                    for: .libraryDirectory,
                    in: .userDomainMask,
                    appropriateFor: nil,
                    create: false,
                )
                try SceneRestorationReset.removeSavedState(
                    in: library,
                    bundleIdentifier: bundleIdentifier,
                )
            }
        } catch {
            NSLog("Could not clear saved scene state: %@", String(describing: error))
        }
    #endif

    UIApplicationMain(
        CommandLine.argc,
        CommandLine.unsafeArgv,
        nil,
        NSStringFromClass(AppDelegate.self),
    )
}
