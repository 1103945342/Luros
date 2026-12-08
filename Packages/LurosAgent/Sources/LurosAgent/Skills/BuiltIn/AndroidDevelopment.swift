extension BuiltInSkills {
    static let androidDevelopment = SkillDocument(
        name: "luros-android-development",
        description: "Developing, building, signing, deploying, and debugging Android apps (.apk) on-device with Luros: templates, luros-project.json android config, OpenJDK 17 + Gradle 8.7 + NDK r27d runtime constraints, Release keystores, and Wireless ADB.",
        body: """
        # Android development on Luros

        Luros compiles standard Android Gradle projects into signed `.apk` artifacts
        directly on this iOS device using OpenJDK 17 (with `libwx_jit.dylib` W^X JIT
        shim), Android SDK API 35, retargeted Build-Tools (`aapt2`), Gradle 8.7,
        Wireless ADB (`adb`), and optional CMake 3.22.1 + selective `arm64-v8a`
        NDK r27d. An Android project produces an `.apk`, never a `.deb` or `.ipa`.

        ## Checking the environment first
        - Call `luros_android_status` before building or deploying to verify
          `baseReady` (OpenJDK 17, Platform 35, Build-Tools 35.0.1, Platform-Tools,
          Gradle 8.7) and, for C/C++ native projects, `ndkReady` (CMake 3.22.1,
          Ninja, NDK r27d).
        - If a required component is missing or its self-test failed, ask the user
          to install or repair it in **Settings ▸ Environment ▸ Android** (a custom
          or regional mirror such as Tencent Cloud can be selected there).

        ## Creating or importing an Android project
        - Use `luros_project_create` with one of the three built-in templates —
          never pass iOS `output_format` (`deb` or `ipa`) for Android templates:
          - `com.fluoxetine.luros.android/kotlin-views` — Kotlin + Android Views
          - `com.fluoxetine.luros.android/kotlin-compose` — Kotlin + Jetpack Compose
          - `com.fluoxetine.luros.android/kotlin-ndk-cmake` — Kotlin + JNI / C++
            via CMake and NDK r27d (`ndkEnabled: true`)
        - Each template writes `luros-project.json` with `"kind": "android"` and an
          `"android"` block (`templateID`, `applicationId`, `module`, `compileSdk`,
          `minSdk`, `targetSdk`, `ndkEnabled`, optional `extraGradleArgs`,
          `keystoreID`).
        - An imported Git repository containing `settings.gradle` or
          `settings.gradle.kts` and an application module (`com.android.application`)
          is also detected automatically as an Android Gradle project.

        ## Building APKs (`luros_project_build`)
        - Always invoke `luros_project_build` rather than running Gradle manually in
          `shell_run`. The pipeline sets `JAVA_HOME`, `ANDROID_HOME`,
          `DYLD_INSERT_LIBRARIES` (`libwx_jit.dylib`), `LUROS_SH`, and passes:
          - `--no-daemon`, `--console=plain`
          - `-Dorg.gradle.native=false`, `-Dorg.gradle.vfs.watch=false`
          - `-Dkotlin.daemon.enabled=false`,
            `-Dkotlin.compiler.execution.strategy=in-process`
          - `-Pandroid.aapt2FromMavenOverride=<retargeted aapt2>`
        - Configuration `debug` runs `:<module>:assembleDebug`; `release` runs
          `:<module>:assembleRelease` and injects the managed keystore via a
          temporary init script so passwords never enter the repository.
        - After Gradle succeeds, the pipeline verifies the APK signature with
          `apksigner verify --verbose`, reads package metadata with `aapt2`, and
          records an artifact with `format: "apk"` and `architecture: "arm64-v8a"`.
        - Never pass an `.apk` artifact to `luros_package_install` or
          `luros_package_publish`: those are for iOS packages. Use
          `luros_android_install_apk` to deploy to an Android device, or
          **Distribute…** to share the `.apk`.

        ## On-device runtime constraints to respect
        - **AGP & Kotlin versions**: Built-in templates target Gradle 8.7 with AGP
          8.5.2, Kotlin 1.9.24, `compileSdk = 35`, `targetSdk = 35`, `minSdk = 24`.
          Keep `android.suppressUnsupportedCompileSdk=35` in `gradle.properties`
          when pairing AGP 8.5 with API 35.
        - **Memory & JVM flags**: OpenJDK 17 runs on iOS with
          `-XX:-UseCompressedClassPointers -XX:-UseCompressedOops`. Luros sizes
          the default Gradle heap by device RAM (`1024m` on 6 GB iPhones, `1536m`
          on 8 GB, `2048m` on 12 GB+) and respects higher `-Xmx` values in
          `gradle.properties` or an explicit `android.maxHeapMB` in
          `luros-project.json`. Avoid spawning extra Kotlin/Gradle daemons and
          keep parallel workers disabled under memory pressure.
        - **Native / NDK ABI**: Selective NDK r27d installs the **`arm64-v8a`**
          sysroot and Clang/LLD 18 alone. Restrict `ndk { abiFilters += "arm64-v8a" }`
          in `app/build.gradle.kts` — requesting `armeabi-v7a`, `x86`, or `x86_64`
          will fail because those sysroots are not downloaded.
        - **First build downloads dependencies**: The first Gradle run downloads
          Maven/AGP/Kotlin dependencies into the shared Gradle home cache; later
          builds reuse that cache. Ensure network connectivity is available for the
          first run or when adding new dependencies.

        ## Release signing
        - Create a managed RSA-2048 keystore in **Settings ▸ Environment ▸ Android**
          (stored under `Android/keystores/<id>.jks`, never committed to git).
        - Reference it via `android.keystoreID` in `luros-project.json` when doing
          a `release` APK build.

        ## Wireless ADB deployment & debugging
        - Check connected devices with `luros_android_devices`.
        - If none are connected, ask the user to enable **Wireless debugging** in
          Android Developer options, then:
          1. Pair once using `luros_android_pair` (`address: "ip:pair_port"`,
             `pairing_code: "6-digit"`).
          2. Connect using `luros_android_connect` (`address: "ip:connect_port"`).
        - Deploy and optionally launch the built APK with
          `luros_android_install_apk` passing the build's `artifact_id` (and
          optional `serial` if multiple devices are attached, plus
          `launch_component: "<applicationId>/.MainActivity"`).
        - Inspect runtime crashes, stack traces, and app logs with
          `luros_android_logcat` (supports `serial`, `filter_spec` such as
          `AndroidRuntime:E *:S` or `<Tag>:D *:S`, `lines`, and
          `clear_before_read`).
        """,
    )
}
