#!/usr/bin/env python3
"""Refuse a control directory the app, lurosd and the plugin host disagree on.

The app, `lurosd-session`, the plugin host and the desktop pet HUD pass each
other sockets and locks through one directory, and 1.0.x named it after the
bundle identifier: `/var/tmp/com.fluoxetine.luros.<uid>`, exactly the shape a
jailbreak check looks for there. It is a dot directory named by a short hex
token and the uid now, spelled once in `LurosControlDirectory`
(`Packages/LurosKit/Sources/LurosProtocol/ControlDirectory.swift`).

The pet HUD's listener is Objective-C and cannot import that Swift constant,
so `Luros/PetHUD/LurosControlDirectory.h` mirrors the token and the parent.
This refuses the two copies drifting apart, refuses the old name coming back
anywhere, and refuses a path that no longer fits `sun_path` (104 bytes, the
trailing NUL included): a longer one makes bind and connect fail on a device
and nowhere else.

usage: check-control-directory.py <repository root>
"""
import os
import re
import sys

CONTROL_SWIFT = 'Packages/LurosKit/Sources/LurosProtocol/ControlDirectory.swift'
CONTROL_HEADER = 'Luros/PetHUD/LurosControlDirectory.h'
PET_HUD_LISTENER = 'Luros/PetHUD/LPSession.m'
PLUGIN_PATHS = 'Packages/LurosKit/Sources/LurosProtocol/Operations/Plugins.swift'
PET_HUD_SUPERVISOR = 'Lurosd/Session/Notice/PetHUDSupervisor.swift'
APP_MAIN = 'Luros/main.swift'
DAEMON_MAIN = 'Lurosd/main.swift'

# A path, spelled in code, that names Luros by its bundle identifier: the
# directory 1.0.x used. A comment may still describe it.
LEGACY_PATH = re.compile(r'''["'](?:/tmp|/var/tmp)/com\.fluoxetine\.luros''')

# The names the directory holds, and the only ones a migration removes.
ENTRY_NAMES = ('pet-hud.sock', 'pet-hud.lock', 'plugin-host.sock', 'plugin-host.lock')

SUN_PATH_BYTES = 104
# The largest uid the directory is named for, so the check cannot pass on 501
# and fail on a device whose mobile user has a five-digit id.
LONGEST_UID = '00000'
LONGEST_SOCKET = 'plugin-host.sock'

SCANNED_DIRECTORIES = {'.git', 'Builds', '.build', 'DerivedData', 'node_modules'}
SCANNED_SUFFIXES = ('.swift', '.m', '.mm', '.h', '.c', '.cc', '.py', '.sh', '.plist', '.json', '.js', '.md')
LARGEST_SCANNED_FILE = 2 * 1024 * 1024


def read(root, relative):
    with open(os.path.join(root, relative), encoding='utf-8') as handle:
        return handle.read()


def swift_constant(text, name):
    match = re.search(r'public static let %s = "([^"]*)"' % re.escape(name), text)
    return match.group(1) if match else None


def header_constant(text, name):
    match = re.search(r'#define %s "([^"]*)"' % re.escape(name), text)
    return match.group(1) if match else None


def legacy_paths(root):
    """(relative path, line number) for every path that names the old directory."""
    found = []
    for directory, subdirectories, names in os.walk(root):
        subdirectories[:] = [name for name in subdirectories if name not in SCANNED_DIRECTORIES]
        for name in names:
            if not name.endswith(SCANNED_SUFFIXES):
                continue
            path = os.path.join(directory, name)
            if os.path.getsize(path) > LARGEST_SCANNED_FILE:
                continue
            try:
                with open(path, encoding='utf-8') as handle:
                    lines = handle.readlines()
            except (UnicodeDecodeError, OSError):
                continue
            for number, line in enumerate(lines, 1):
                if LEGACY_PATH.search(line):
                    found.append((os.path.relpath(path, root), number))
    return found


def problems(root):
    found = []
    try:
        swift = read(root, CONTROL_SWIFT)
        header = read(root, CONTROL_HEADER)
        listener = read(root, PET_HUD_LISTENER)
        plugin_paths = read(root, PLUGIN_PATHS)
        supervisor = read(root, PET_HUD_SUPERVISOR)
        app_main = read(root, APP_MAIN)
        daemon_main = read(root, DAEMON_MAIN)
    except OSError as error:
        return [f'{error.filename}: {error.strerror}']

    token = swift_constant(swift, 'token')
    parent = swift_constant(swift, 'parent')
    if not token:
        found.append(f'{CONTROL_SWIFT}: has no token constant')
    if not parent:
        found.append(f'{CONTROL_SWIFT}: has no parent constant')

    if token:
        if not re.fullmatch(r'\.[0-9a-f]{8}', token):
            found.append(f'{CONTROL_SWIFT}: the token {token!r} is not a dot and eight hex digits')
        for word in ('luros', 'fluoxetine'):
            if word in token.lower():
                found.append(f'{CONTROL_SWIFT}: the token {token!r} still names the app')
    if parent and parent != '/var/tmp':
        found.append(f"{CONTROL_SWIFT}: the parent is {parent!r}: the directory belongs in /var/tmp, "
                     'which no bootstrap root moves and which sun_path still fits')

    mirrored = {
        'token': header_constant(header, 'LUROS_CONTROL_DIRECTORY_TOKEN'),
        'parent': header_constant(header, 'LUROS_CONTROL_DIRECTORY_PARENT'),
    }
    for name, ours in (('token', token), ('parent', parent)):
        theirs = mirrored[name]
        if theirs is None:
            found.append(f'{CONTROL_HEADER}: has no LUROS_CONTROL_DIRECTORY_{name.upper()} macro')
        elif ours and theirs != ours:
            found.append(f'{CONTROL_HEADER}: mirrors {theirs!r}, but {CONTROL_SWIFT} spells {ours!r}')

    if token and parent:
        longest = '%s/%s.%s/%s' % (parent, token, LONGEST_UID, LONGEST_SOCKET)
        if len(longest.encode()) >= SUN_PATH_BYTES:
            found.append(f'{CONTROL_SWIFT}: {len(longest.encode())} bytes of sun_path are needed at most '
                         f'({longest}), and sun_path holds {SUN_PATH_BYTES}: bind and connect would fail')

    for name in ENTRY_NAMES:
        attribute = 'petHUDSocketName' if name == 'pet-hud.sock' else \
            'petHUDLockName' if name == 'pet-hud.lock' else \
            'pluginHostSocketName' if name == 'plugin-host.sock' else 'pluginHostLockName'
        if swift_constant(swift, attribute) != name:
            found.append(f'{CONTROL_SWIFT}: {attribute} is not {name!r}')

    if '#import "LurosControlDirectory.h"' not in listener:
        found.append(f'{PET_HUD_LISTENER}: does not import {CONTROL_HEADER}')
    for macro in ('LUROS_CONTROL_DIRECTORY_PARENT', 'LUROS_CONTROL_DIRECTORY_TOKEN'):
        if macro not in listener:
            found.append(f'{PET_HUD_LISTENER}: spells the control directory itself instead of {macro}')

    if 'LurosControlDirectory.pluginHost' not in plugin_paths:
        found.append(f'{PLUGIN_PATHS}: spells the plugin host paths itself instead of LurosControlDirectory')
    if 'LurosControlDirectory.petHUD' not in supervisor:
        found.append(f'{PET_HUD_SUPERVISOR}: spells the pet HUD lock itself instead of LurosControlDirectory')
    for name in ('pet-hud.sock', 'pet-hud.lock'):
        if '"%s"' % name not in listener:
            found.append(f'{PET_HUD_LISTENER}: no longer uses {name!r}, which the migration below removes by name')
    for main, where in ((app_main, APP_MAIN), (daemon_main, DAEMON_MAIN)):
        if 'LurosControlDirectory.removeLegacyDirectory()' not in main:
            found.append(f'{where}: does not remove the directory 1.0.x used at startup')

    for path, number in legacy_paths(root):
        found.append(f'{path}:{number}: names /var/tmp/com.fluoxetine.luros.<uid>, the directory 1.0.x used; '
                     f'use LurosControlDirectory instead')
    return found


def main(arguments):
    if len(arguments) != 1:
        print(__doc__.split('usage: ')[1].strip(), file=sys.stderr)
        return 2
    found = problems(arguments[0])
    for problem in found:
        print(f'error: {problem}', file=sys.stderr)
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
