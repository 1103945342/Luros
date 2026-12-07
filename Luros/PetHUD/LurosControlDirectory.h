// SPDX-License-Identifier: MIT
#pragma once

// The directory the pet HUD's socket and lock live in, mirrored from
// `LurosControlDirectory` in Packages/LurosKit/Sources/LurosProtocol: the
// listener that creates it is Objective-C and cannot import the Swift
// constant. `Scripts/check-control-directory.py` refuses the two copies
// drifting apart, and the app's Swift and lurosd read the Swift one.

#define LUROS_CONTROL_DIRECTORY_TOKEN ".c1f4a7d3"
#define LUROS_CONTROL_DIRECTORY_PARENT "/var/tmp"

// `sun_path` holds 104 bytes, and the longest name in the directory decides
// whether bind and connect can work at all: a uid is at most five digits
// here. The Swift side is checked for the same length by the script above.
_Static_assert(
    sizeof(LUROS_CONTROL_DIRECTORY_PARENT "/" LUROS_CONTROL_DIRECTORY_TOKEN ".00000/plugin-host.sock") <= 104,
    "the control directory no longer fits sun_path"
);
