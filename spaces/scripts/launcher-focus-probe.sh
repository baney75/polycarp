#!/bin/bash
# Exercise the app's own field and panel off screen. No app activation, global events or permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 - "$work/main.swift" <<'PY'
from pathlib import Path
import sys
source = Path("Sources/BaneySpaces/Launcher.swift").read_text()
panel = source[source.index("final class LauncherPanel:"):source.index("    override func performKeyEquivalent", source.index("final class LauncherPanel:"))]
field = source[source.index("private final class LauncherSearchField:"):source.index("/// The search box: an AppKit field")]
Path(sys.argv[1]).write_text("import AppKit\n" + panel + """
    var keyForTest = false
    override var isKeyWindow: Bool { keyForTest }
    override var isVisible: Bool { true }
}
""" + field)
PY
cat >> "$work/main.swift" <<'SWIFT'
_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
let panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
func attach() -> NSTextField {
    let field = LauncherSearchField(frame: NSRect(x: 5, y: 5, width: 300, height: 30))
    panel.contentView!.addSubview(field)
    return field
}
let first = attach()
precondition(first.currentEditor() == nil, "a background open took the keyboard")
panel.keyForTest = true
panel.focusSearch()
precondition(first.currentEditor() != nil, "the first search field never received focus")
first.removeFromSuperview()
let second = attach()
precondition(second.currentEditor() != nil, "the replacement field never received focus")
panel.makeFirstResponder(nil)
precondition(second.currentEditor() == nil)
let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
                           windowNumber: panel.windowNumber, context: nil, characters: "a",
                           charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
panel.sendEvent(key)
precondition(second.currentEditor()?.string == "a", "first typed letter was lost")
panel.sendEvent(key)
precondition(second.currentEditor()?.string == "aa", "typing reset or duplicated text")
print("Passed background open, replacement field, focus recovery and consecutive letters")
SWIFT
swift "$work/main.swift"
