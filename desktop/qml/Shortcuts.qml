// SPDX-License-Identifier: GPL-3.0-or-later
pragma Singleton
import QtQuick
import Postilla

// Keyboard shortcuts. On macOS they match the Apple app; elsewhere ⌘ becomes Ctrl,
// ⌃⌘ becomes Ctrl+Shift and ⌥⌘ becomes Ctrl+Alt. (Qt calls ⌘ "Ctrl" and ⌃ "Meta" on macOS.)
QtObject {
    readonly property bool mac: Platform.isMac

    /// ⌃⌘key on macOS, Ctrl+Shift+key elsewhere.
    function controlCommand(key) { return mac ? "Meta+Ctrl+" + key : "Ctrl+Shift+" + key }
    /// ⌥⌘key on macOS, Ctrl+Alt+key elsewhere.
    function optionCommand(key) { return mac ? "Alt+Ctrl+" + key : "Ctrl+Alt+" + key }

    readonly property string sidebar: controlCommand("S")
    readonly property string pageOverview: optionCommand("G")
    readonly property string annotate: "Ctrl+Shift+A"
    readonly property string home: "Ctrl+Shift+H"
    readonly property string nextTab: mac ? "Meta+Tab" : "Ctrl+Tab"
    readonly property string previousTab: mac ? "Meta+Shift+Tab" : "Ctrl+Shift+Tab"
    readonly property string fitWidth: "Ctrl+0"
    /// ⌘[ and ⌘] on macOS, Alt+Left and Alt+Right elsewhere (as in browsers).
    readonly property string back: mac ? "Ctrl+[" : "Alt+Left"
    readonly property string forward: mac ? "Ctrl+]" : "Alt+Right"
    /// ⇧⌘Z on macOS; elsewhere the platform's own (Ctrl+Y, plus Ctrl+Shift+Z in AppActions).
    readonly property var redo: mac ? "Ctrl+Shift+Z" : StandardKey.Redo
    readonly property string documentInfo: "Ctrl+I"
    /// ⇧⌘S on macOS. Elsewhere Ctrl+Shift+S shows the sidebar, so F12, as in Office.
    readonly property string saveAs: mac ? "Ctrl+Shift+S" : "F12"
    readonly property string loupe: controlCommand("L")
    readonly property string pageColours: controlCommand("I")
    readonly property string presentation: optionCommand("P")

    function tool(number) { return controlCommand(String(number)) }
    function layout(number) { return optionCommand(String(number)) }

    /// "Title (shortcut)" as shown in tooltips.
    function tip(title, sequence) { return sequence ? title + " (" + Platform.shortcutText(sequence) + ")" : title }
}
