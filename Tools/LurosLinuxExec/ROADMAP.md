# Luros Native ARM64 Android Runtime Roadmap (`Tools/LurosLinuxExec/`)

> **Goal**: Run standard ARM64 Android binaries & apps directly on jailbroken iOS 16+ (roothide & rootless) at ~100% native CPU speed — with zero built-in VM/emulator blobs inside Luros (installed as optional developer tools under `~/Documents/com.fluoxetine.luros/Android/`).

---

## Phase 1: Native ARM64 Execution Foundation
- [x] **M1 — Minimal ARM64 ELF Loader & Native Execution**
  - Verified `dynamic-codesigning` RW→RX code execution, `brk #0x7000` `SIGTRAP` syscall dispatch, and `com.apple.developer.kernel.extended-virtual-addressing` (for Scudo 8.25 GiB VA reservation).
  - Automatic `svc #0` + `mrs/msr tpidr_el0` rewriting, ARM64 TBI pointer untagging (`0xb4...`), `DT_RELA` `R_AARCH64_RELATIVE` static-PIE relocation, and 4K/16K W^X boundary handling.
  - Verified on iPhone 15 Plus (A16, iOS 17.3.1 roothide): Bionic `libc.a` 4K & 16K pass; CPU benchmark **~98.7% native speed** (`88.25 ms` vs `87.11 ms` Mach-O).
- [x] **M1.5 — Multi-Threading, `--sysroot` VFS, Sockets & `epoll`**
  - `clone(CLONE_THREAD)` with per-thread `sigaltstack`, `tpidr_el0`, `gettid`, `futex` wait/wake/requeue, `CLONE_CHILD_CLEARTID` cleanup, and 16 KiB `GNU_RELRO` `.data`/`.bss` boundary protection.
  - `--sysroot <dir>` VFS path normalization, VMA table, synthetic `/proc/self/{maps,auxv,cmdline,exe,status,stat}`, and `getdents64`.
  - `AF_INET`/`AF_INET6`/abstract `AF_UNIX` sockets, `epoll` via Darwin `kqueue`, `eventfd2`, and `ppoll`.
  - Verified with 8-thread C++17 `std::thread`, VFS/procfs test, and TCP+Unix+epoll+eventfd test.

---

## Phase 2: Multi-Process IPC, Signals & ADB Transport
- [x] **M2-A — Multi-Process (`fork`/`execve`/`memfd`/`SCM_RIGHTS`) & User-Space Binder Broker (`luros-binderd`)**
  - `memfd_create (279)`, `sendmsg (211)` / `recvmsg (212)` with `SCM_RIGHTS` FD passing, `clone` `fork`/`vfork` (with child direct guest resume & post-fork/execve signal mask reset), self-re-exec `execve (221)`, `wait4 (260)`.
  - Standalone `luros-binderd` broker + guest `/dev/binder` 64-bit driver (`BINDER_VERSION=8`, `BINDER_SET_CONTEXT_MGR`, `BINDER_WRITE_READ`, `BINDER_TYPE_BINDER`↔`BINDER_TYPE_HANDLE` marshaling, `BINDER_TYPE_FD`).
  - Verified on A16 hardware: `07_fork_exec_scm_test.elf` (`child_pid=67046 shm='CHILD_SHM_REPLY'`) + 3-process auto-forked `08_binder_ipc_test.elf` (`binder_handle=1 reply='Binder Reply + SharedMem OK!'`).
- [x] **M2-B — Guest Signal Forwarding, `/dev/ashmem`, Extended POSIX Syscalls & Dynamic Linker**
  - [x] Real guest signal frame delivery (`rt_sigaction` + `rt_sigreturn` + `rt_sigprocmask` + `rt_sigsuspend` + synchronous self-`kill`/`tkill`/`tgkill` dispatch + `waitid`) for `SIGUSR1`/`SIGUSR2`/`SIGALRM`/`SIGSEGV` (ART implicit null-check recovery).
  - [x] `/dev/ashmem` ioctl driver (`ASHMEM_SET_NAME`, `ASHMEM_SET_SIZE`, `ASHMEM_GET_SIZE`, pin/unpin).
  - [x] Extended syscalls & rootfs translation: `/proc/self/fd/<N>` (`F_GETPATH`), `AID_SHELL (2000)` UID/GID/groups mapping under `--sysroot`, 4 KiB-on-16 KiB sub-page permission tracker (`SubpageSlot`), `statfs`/`fstatfs`, `sysinfo`, `msync`, `renameat`/`renameat2`, `symlinkat`, `chdir`/`fchdir`, `fchmod*`, `fchown*`, `fsync`/`fdatasync`, `utimensat`, `kill`, `umask`, `flock`, `inotify_init1`, `timerfd_*`, plus `SHF_EXECINSTR`-only file-backed `PROT_EXEC` ELF rewriting.
  - [x] **`x18` platform register trap-and-emulate (`src/x18_emu.{h,c}`)**: Rewrites `x18`/`w18` instructions in executable ELF sections to `brk #0x7300` and emulates all AArch64 GPR/NEON forms via thread-local guest `x18` (workaround for XNU timer IRQ zeroing `x18`).
  - [x] Verified runtime layer: `09_signals_ashmem_props_test.elf` (`usr1=1 segv_addr=0x0 totalram=5649MB ashmem='luros_ashmem_region'`), all 11 checks in `run.sh` (benchmark `87.10 ms` vs Mach-O `87.04 ms`).
  - [x] Verified real unmodified AOSP Android 9 dynamic userspace (`run_aosp_tests.sh`): `/system/bin/linker64` + `libc.so` + `/system/bin/toybox uname -a` (`Linux luros-arm64 6.1.0-luros #1 SMP PREEMPT aarch64`) + `/system/bin/sh` pipeline (`AOSP_SH_OK`, `uid=2000(shell)`, `ls /system/framework | head -n 5`, exit `0`).
- [ ] **M2-C — ADB Transport Loopback & ART Runtime**
  - [x] Native Android Bionic `mini-adbd` speaking real ADB wire protocol (`CNXN`/`OPEN`/`OKAY`/`WRTE`/`CLSE`) over `127.0.0.1`, spawning guest commands via `fork`+`execve`.
  - [x] Verified on A16 hardware: Luros's official `adb connect 127.0.0.1:15555` + `adb shell "echo luros_native_adb"` (`ADB_CHILD_OK:luros_native_adb:pid=...`).
  - [x] Extracted official Google AOSP Android 9 `arm64-v8a` userspace (`scripts/fetch-aosp-rootfs.py` → `~/Documents/com.fluoxetine.luros/Android/runtime/rootfs-android28`, ~463 MiB resting, 1,518 files, 191 relative symlinks) and built `classes.dex` via Luros OpenJDK 17 + `d8.jar` (with `build/libwx_jit.dylib`).
  - [x] **Zero-trap user-space `tpidrro_el0` trampoline (`src/fast_trampoline.{h,c}`)**: Uses Darwin `tpidrro_el0` TSD slots (verified in `probe.c` Test E at offsets `2072`/`2080`) with near-branch islands (`±124 MiB`) to execute `mrs xRt, tpidr_el0` and Android 15 ShadowCallStack (`str x30, [x18], #8` / `ldr x30, [x18, #-8]!`) in pure user space (`tls_reads=0` across all tests).
  - [x] **Verified Android 15 (API 35) 16 KiB + ShadowCallStack native benchmark (`11_android15_scs_bench.c`)**: Built with `aarch64-linux-android35-clang -fsanitize=shadow-call-stack -Wl,-z,max-page-size=16384` — **4,000,000 non-leaf calls across 4 threads in `8.30 ms`** (`fast_scs=4`, `tls_reads=0`, `x18_traps=5`, `wx_faults=0`).
  - [x] **Android 15 Cloud Build & High-VA ART Pipeline (`.github/workflows/android15-runtime.yml`)**:
    - [x] `ci/patch-art-high4g.py`: Idempotently shifts AOSP ART compressed-ref heap base to `0x200000000` (`> 4 GiB __PAGEZERO` compatible), verified via `--self-test` (`Compress`/`UnCompress` + single-instruction AArch64 `orr` + `UNPOISON_HEAP_REF` asm macro).
    - [x] `ci/package-android15-rootfs.py`: Extracts/normalizes compact Android 15 ARM64 rootfs (ext4/EROFS + APEX/CAPEX) into `.tar.zst` + `manifest.json` + `SHA256SUMS`, verified via `--self-test`.
    - [ ] Trigger GitHub Actions `Android 15 Runtime Artifacts` on a push/remote run to produce downloadable release/artifact tarballs, then proceed to Phase 3 (Android UI/GPU bridge) & Phase 4 (optional download integration in Luros IDE).

---

## Phase 3: Android UI Framework & GPU Bridge
- [ ] **M3-A — Minimal AOSP Framework (`zygote64` + `system_server` + `PackageManager` + `ActivityManager`)**
- [x] **M3-B (MVP) — Zero-Copy Shared-Mem Framebuffer & Multi-Touch Input Bridge**
  - Implemented `src/display_proto.h` & `src/display_bridge.{h,c}` (`/dev/luros_display` `MAP_SHARED` double-buffered RGBA8888 `540x1170` + `/dev/input/event0` `LurosInputEvent` over `AF_UNIX`/`udp:127.0.0.1:15556`).
  - Verified native Android 15 GUI guest `tests/12_android15_gui_demo.c` (`-fsanitize=shadow-call-stack`, 16 KiB aligned, `frame_seq=5`, `tls_reads=0`) and wired live 60 FPS `CADisplayLink` + multi-touch `AndroidSurfaceViewportView` into `AndroidLocalPreviewController`.
  - Remaining M3-B stretch goal: full SurfaceFlinger/ANativeWindow + ANGLE Metal hardware GLESv2 bridge once CI High-VA ART GUI stack runs `system_server`.

---

## Phase 4: Optional Developer Tool Integration in Luros IDE
- [x] **M4-A — Optional Download Catalog (`localRuntime` in `AndroidCatalog` & `AndroidEnvironmentService`)**
  - Added optional `localRuntime` preset (`android-runtime-engine-ios`, `android-runtime-rootfs-35`, `android-runtime-art-35-highva`) defaulting to GitHub Releases CI tarballs, with custom URL override and `UIDocumentPickerViewController` local `.tar.zst`/`.tar.gz`/`.zip` import (`androidLocalRuntimeImport`), plus overlay into `runtime/rootfs-android35/apex/com.android.art/`.
- [x] **M4-B — `AndroidLocalRuntimeService` + 6 GB RAM Arbitration + Full-Screen Preview + Top-Bar Run**
  - Implemented `AndroidLocalRuntimeService` (daemon lifecycle for `luros-binderd`/`luros-linux-exec`/`mini-adbd`, live RSS, interactive guest shell `exec`, `state.json` persistence) and `AndroidGradleBuild` automatic runtime pause before Gradle builds.
  - Added `AndroidLocalPreviewController` (full-screen standalone simulator preview with swipe-down dismiss and expandable blurred Logcat/Shell capsule), `AndroidEnvironmentController` `This iPhone (Android 15)` row, `ChatController` Android project top-bar Play button, and `ProjectDistributionController`/`DistributionBuildController` `Run on This iPhone` actions.
  - Verified via `Scripts/typecheck-luroskit-protocol.sh`, `swiftc -parse` across all 17 modified/new Swift files, `Scripts/check-accessibility.py .`, and `Scripts/check-persisted-reads.py .` (`make check` / full Xcode link still owed to macOS/Xcode environment).
