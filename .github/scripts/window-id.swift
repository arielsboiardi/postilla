// SPDX-License-Identifier: GPL-3.0-or-later
// Prints the id of the largest on-screen window of a process, for `screencapture -l`.
import CoreGraphics

guard CommandLine.arguments.count > 1, let pid = Int32(CommandLine.arguments[1]) else {
    fatalError("usage: window-id <pid>")
}
let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let area: ([String: Any]) -> Double = { window in
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
}
let mine = windows.filter {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
}
if let window = mine.max(by: { area($0) < area($1) }), let id = window[kCGWindowNumber as String] {
    print(id)
} else {
    exit(1)
}
