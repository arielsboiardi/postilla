import SwiftUI

/// Shape of the loupe's magnified area.
enum LoupeShape: String, CaseIterable, Identifiable {
    case circle, square, strip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .circle: "Circle"
        case .square: "Square"
        case .strip: "Reading Strip"
        }
    }

    var systemImage: String {
        switch self {
        case .circle: "circle"
        case .square: "square"
        case .strip: "rectangle"
        }
    }

    /// On-screen size of the lens, in points.
    var size: CGSize {
        switch self {
        case .circle: CGSize(width: 190, height: 190)
        case .square: CGSize(width: 200, height: 200)
        case .strip: CGSize(width: 460, height: 110) // a couple of lines of text
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .circle: size.width / 2
        case .square: 14
        case .strip: 10
        }
    }
}

/// How pages are coloured for reading.
enum PageAppearance: String, CaseIterable, Identifiable {
    case normal, dark, night, sepia, solarizedLight, solarizedDark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .dark: "Dark (Inverted)"
        case .night: "Night (Warm)"
        case .sepia: "Sepia"
        case .solarizedLight: "Solarized Light"
        case .solarizedDark: "Solarized Dark"
        }
    }

    /// Colours of the page (paper) and its text in this appearance, for the menu swatches.
    var swatch: (paper: Color, ink: Color) {
        switch self {
        case .normal: (.white, .black)
        case .dark: (Color(white: 0.12), Color(white: 0.88))
        case .night: (Color(red: 0x1c / 255, green: 0x1a / 255, blue: 0x17 / 255),
                      Color(red: 0xe6 / 255, green: 0xdc / 255, blue: 0xc8 / 255))
        case .sepia: (Color(red: 0.96, green: 0.91, blue: 0.80), Color(red: 0.33, green: 0.25, blue: 0.16))
        case .solarizedLight: (Color(red: 0.99, green: 0.96, blue: 0.89), Color(red: 0.40, green: 0.48, blue: 0.51))
        case .solarizedDark: (Color(red: 0.00, green: 0.17, blue: 0.21), Color(red: 0.51, green: 0.58, blue: 0.59))
        }
    }
}

/// How pages are laid out: one per row, two side by side, or two with the first page
/// (the cover) on its own so that spreads pair up like a printed book.
enum PageLayout: String, CaseIterable, Identifiable {
    case single, twoUp, twoUpCover

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: "Single Page"
        case .twoUp: "Two Pages"
        case .twoUpCover: "Two Pages with Cover"
        }
    }

    var systemImage: String {
        switch self {
        case .single: "rectangle.portrait"
        case .twoUp: "rectangle.split.2x1"
        case .twoUpCover: "book"
        }
    }

    /// ⌥⌘1, ⌥⌘2, ⌥⌘3 in the View menu.
    var shortcut: KeyEquivalent {
        switch self {
        case .single: "1"
        case .twoUp: "2"
        case .twoUpCover: "3"
        }
    }
}

/// Reading preferences shared by all windows and remembered between launches.
enum ReadingSettings {
    static let handSelectsTextKey = "handSelectsText"
    static let handSelectsAnnotationsKey = "handSelectsAnnotations"
    static let loupeShapeKey = "loupeShape"
    static let loupeMagnificationKey = "loupeMagnification"
    static let pageAppearanceKey = "pageAppearance"
    static let lastPageAppearanceKey = "lastPageAppearance"
    /// The two-page layout the page layout button turns on.
    static let lastTwoPageLayoutKey = "lastTwoPageLayout"
    static let pageLayoutKey = "pageLayout"
    static let autosaveKey = "saveAutomatically"
    static let autoReloadKey = "reloadAutomatically"
    static let savesUpdatesKey = "saveChangesAsUpdates"
    static let palimpsestAreasKey = "palimpsestHoldsAreas"

    static let magnifications: [Double] = [1.5, 2, 3, 4]

    /// Hand tool: select text when over text, move the page elsewhere (default), or always move.
    static var handSelectsText: Bool {
        UserDefaults.standard.object(forKey: handSelectsTextKey) as? Bool ?? true
    }

    /// Hand tool: a click on an annotation selects it (a drag still moves the page). Off
    /// by default.
    static var handSelectsAnnotations: Bool {
        UserDefaults.standard.bool(forKey: handSelectsAnnotationsKey)
    }

    /// Save changes shortly after they're made. Off (the default): changes wait for Save,
    /// and closing asks about them. Signed PDFs are never saved automatically.
    static var autosave: Bool {
        UserDefaults.standard.bool(forKey: autosaveKey)
    }

    /// Read a file again when another app changes it, unless there are unsaved changes
    /// in it. Off (the default): a bar asks first.
    static var autoReload: Bool {
        UserDefaults.standard.bool(forKey: autoReloadKey)
    }

    /// Saves add the changes at the end of the file, keeping its bytes (`FileBridge`). On
    /// (the default); off, the whole file is written anew through PDFKit, as before.
    static var savesUpdates: Bool {
        UserDefaults.standard.object(forKey: savesUpdatesKey) as? Bool ?? true
    }

    /// Trial: areas, drawings and lines are kept by Palimpsest, and PDFKit only shows them
    /// (see `StoreEdits`). Off (the default). Takes effect for files
    /// opened afterwards, and only while saves add changes to the end of the file.
    static var palimpsestAreas: Bool {
        savesUpdates && UserDefaults.standard.bool(forKey: palimpsestAreasKey)
    }
}
