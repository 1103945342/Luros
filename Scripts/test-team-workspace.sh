#!/bin/bash
# Persistent teams and the authenticated host handler, using production
# sources. macOS is a test host only. On a prepared device the Python runner
# reuses the device build's real Core/Protocol modules instead.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"
mkdir -p build
work="$(mktemp -d build/team-workspace.XXXXXX)"
trap 'rm -rf -- "${work:?}"' EXIT
python3 - "$work" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, 'Scripts/device')
from stage import stage_text
out = Path(sys.argv[1])
import re
sources = list(Path('Packages/LurosKit/Sources/LurosCore').rglob('*.swift'))
sources += list(Path('Packages/LurosKit/Sources/LurosProtocol').rglob('*.swift'))
sources += [Path('Lurosd/Session/Agent/AgentTeamStore.swift')]
for source in sources:
    text = stage_text(source.read_text())
    text = re.sub(r'^import (?:struct |enum |class |protocol )?Luros(?:Core|Protocol)(?:\.[^\n]*)?\n', '', text, flags=re.M)
    (out / source.as_posix().replace('/', '__')).write_text(text)
for name in ['TeamWorkspaceChecks', 'TeamHostChecks']:
    text = stage_text(Path('Tests/TeamCollaboration/' + name + '.swift').read_text())
    text = re.sub(r'^import Luros(?:Core|Protocol)\n', '', text, flags=re.M)
    (out / (name + '.swift')).write_text(text)
text = Path('Lurosd/Dispatch/AgentTeamHandler.swift').read_text()
(out / 'AgentTeamHandler.swift').write_text(re.sub(r'^import Luros(?:Core|Protocol)\n', '', stage_text(text), flags=re.M))
PY
sources=("$work"/Packages__*.swift "$work/Lurosd__Session__Agent__AgentTeamStore.swift")
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
    "${sources[@]}" "$work/TeamWorkspaceChecks.swift" -o "$work/check"
"$work/check" "$work/fixtures"
xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
    "${sources[@]}" "$work/AgentTeamHandler.swift" "$work/TeamHostChecks.swift" -o "$work/host-check"
"$work/host-check" "$work/fixtures"
