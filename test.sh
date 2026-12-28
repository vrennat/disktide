#!/bin/sh
set -eu
cd "$(dirname "$0")"
. Scripts/environment.sh
compile Sources/Model.swift Sources/Storage.swift Sources/Directory.swift Sources/Bulk.swift Sources/Prefetch.swift Sources/Scanner.swift Sources/Rings.swift Sources/TerminalInput.swift Sources/TerminalView.swift Sources/TerminalStatus.swift Sources/Highlight.swift Sources/FilePreview.swift Sources/PreviewProcess.swift Sources/TerminalGraphics.swift Sources/TerminalPreview.swift Sources/ChartPicture.swift Sources/SavedScan.swift Sources/Command.swift Sources/Activity.swift Sources/Reclaim.swift Sources/AgentCommand.swift \
    Tests/CoreTests.swift -o "$build/CoreTests"
"$build/CoreTests"
check_space
