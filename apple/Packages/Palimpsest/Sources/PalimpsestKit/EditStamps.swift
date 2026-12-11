// SPDX-License-Identifier: GPL-3.0-or-later
//
// Recording an app's edits to PDFKit annotations, for `FileBridge`.

import Foundation
import ObjectiveC
import PDFKit

extension PDFAnnotation {
    private static var editVersionKey: UInt8 = 0
    private static let versions = NSLock()
    private static var lastVersion = 0

    /// Which of the app's edits the annotation shows: 0 as read from the file, otherwise
    /// a number no other edit has. `FileBridge` saves an annotation whose version changed
    /// since the file was read or saved.
    public internal(set) var editVersion: Int {
        get { (objc_getAssociatedObject(self, &Self.editVersionKey) as? NSNumber)?.intValue ?? 0 }
        set { objc_setAssociatedObject(self, &Self.editVersionKey, NSNumber(value: newValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Records that the app changed the annotation: it gets a new version. Call it after
    /// every change an app makes to an annotation, from the change itself or from redo.
    public func markEdited() {
        Self.versions.lock()
        Self.lastVersion += 1
        let version = Self.lastVersion
        Self.versions.unlock()
        editVersion = version
    }
}

/// An annotation's edit version and modification date (/M), for undo: take one before a
/// change and apply it when the change is undone, and the annotation is as it was, also to
/// `FileBridge` (an edit undone isn't written). Redo applies the one taken after.
public struct EditStamp {
    public let version: Int
    public let modificationDate: Date?

    public init(_ annotation: PDFAnnotation) {
        version = annotation.editVersion
        modificationDate = annotation.modificationDate
    }

    public func apply(to annotation: PDFAnnotation) {
        annotation.editVersion = version
        annotation.modificationDate = modificationDate
    }
}
