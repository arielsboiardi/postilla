// SPDX-License-Identifier: GPL-3.0-or-later
//
// A PDF file that pages are taken from.

import Foundation
import Palimpsest

/// A file an app copies pages from into another: read by Palimpsest, so that the pages are
/// taken as the file has them (PDFKit only shows them).
///
/// PDFKit writes a page that came from another document from what it holds of it in memory,
/// which leaves out every key it doesn't know (a polygon's /Vertices, a callout's /CL, a
/// reply's /IRT, all names). So PDFKit's page is only shown: what is saved is Palimpsest's
/// import of the file's page (`FileBridge.noteInserted`).
public final class PageSource {
    public let document: Palimpsest.Document
    public let pageCount: Int

    /// Throws for a file Palimpsest can't take pages from (an encrypted one, say).
    public init(data: Data) throws {
        document = try Palimpsest.Document(data: data)
        if document.isEncrypted { throw PalimpsestError.encrypted }
        pageCount = try document.pageCount
        for page in try document.pages { try page.giveAnnotationsObjects() }
    }
}
