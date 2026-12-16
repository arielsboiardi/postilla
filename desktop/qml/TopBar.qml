// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
// After Controls: the app's Menu, not the Basic style's.
import Postilla

// Three floating islands, as in the Apple app: the sidebar, page layout, Overview and the
// Hand on the left; the Annotate and Fill & Sign tabs in the middle (the open one's tools
// under them); page colours, the loupe and zoom on the right. The side islands are as wide
// as each other, so the middle one sits evenly between them. The page number floats in
// the bottom-right corner (PageIsland), Back and Forward in the bottom-left one after a
// jump (in DocumentPane).
//
// As the window narrows, the side islands give up a button each, in step so they stay
// alike: first page layout and the loupe, then Overview and page colours (regular →
// compact → tight). All of them stay in the View menu, with their shortcuts.
Item {
    id: topBar

    required property Item pane // a DocumentPane, which contains this: Qt 6.10 refuses the cycle
    readonly property DocumentView view: pane.view
    readonly property PdfDocument document: pane.document

    readonly property real islandHeight: 44
    readonly property real islandPadding: 10
    /// Where the middle island ends, which grows downwards with a mode's tools open.
    readonly property real middleBottom: middle.y + middle.height

    /// How far below the side islands it reaches with a mode open (once fully open).
    readonly property real openModeReach: Math.max(0, modeSwitch.implicitHeight + 2 * middle.padding - islandHeight)

    /// The density that fits: decided from the controls' own widths (and the middle
    /// island's width once a mode's change is done), so it doesn't hang on the animation.
    readonly property string density: width >= needs("regular") ? "regular"
                                    : width >= needs("compact") ? "compact" : "tight"
    /// The side islands' width at this density.
    readonly property real sideWidth: sideWidthAt(density)

    implicitHeight: 12 + islandHeight + 12

    function rowWidth(items) {
        const shown = items.filter(i => i.shows)
        return shown.reduce((sum, i) => sum + i.item.implicitWidth, 0) + 4 * Math.max(0, shown.length - 1)
    }
    function leftWidthAt(d) {
        return 2 * islandPadding + rowWidth([
            { item: sidebarButton, shows: true },
            { item: sidebarSeparator, shows: d !== "tight" },
            { item: layoutButton, shows: d === "regular" },
            { item: overviewButton, shows: d !== "tight" },
            { item: handSeparator, shows: true },
            { item: handButton, shows: true }
        ])
    }
    function rightWidthAt(d) {
        return 2 * islandPadding + rowWidth([
            { item: coloursButton, shows: d !== "tight" },
            { item: loupeButton, shows: d === "regular" },
            { item: zoomSeparator, shows: d !== "tight" },
            { item: zoom, shows: true }
        ])
    }
    function sideWidthAt(d) { return Math.max(leftWidthAt(d), rightWidthAt(d)) }
    function needs(d) { return 2 * sideWidthAt(d) + modeSwitch.implicitWidth + 12 + 2 * Theme.islandMargin }

    // ---- Left -------------------------------------------------------------------
    Island {
        id: left
        y: 12
        width: topBar.sideWidth
        height: topBar.islandHeight
        // The controls centred in the shared width.
        padding: topBar.islandPadding
        leading: (width - topBar.leftWidthAt(topBar.density)) / 2 + topBar.islandPadding
        clipsContent: true
        Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        ChromeButton {
            id: sidebarButton
            objectName: "sidebarButton"
            iconName: "panel-left"
            active: topBar.pane.sidebarVisible && topBar.pane.sidebarFits && !topBar.pane.overviewVisible
            enabled: !topBar.pane.overviewVisible
            tip: Shortcuts.tip(qsTr("Sidebar"), Shortcuts.sidebar)
            onClicked: topBar.pane.toggleSidebar()
        }
        // The sidebar is the window's; what follows is how the pages are shown.
        Separator { id: sidebarSeparator; visible: topBar.density !== "tight" }
        // Two pages side by side, on and off (single page is the default). The ▾ picks
        // how; a click turns on the last one used.
        SplitButton {
            id: layoutButton
            objectName: "layoutButton"
            visible: topBar.density === "regular"
            iconName: "book-open"
            active: AppSettings.pageLayout !== "single"
            tip: AppSettings.pageLayout === "single"
                 ? qsTr("Show %1").arg(AppSettings.pageLayouts.find(l => l.id === AppSettings.lastTwoPageLayout).title)
                 : qsTr("Back to Single Page")
            onClicked: AppSettings.toggleTwoPages()

            Repeater {
                model: AppSettings.pageLayouts.filter(l => l.id !== "single")
                MenuItem {
                    required property var modelData
                    text: modelData.title
                    checkable: true
                    checked: AppSettings.pageLayout === modelData.id
                    onTriggered: AppSettings.pageLayout = AppSettings.pageLayout === modelData.id ? "single" : modelData.id
                }
            }
        }
        ChromeButton {
            id: overviewButton
            visible: topBar.density !== "tight"
            iconName: "layout-grid"
            active: topBar.pane.overviewVisible
            tip: Shortcuts.tip(qsTr("Page Overview"), Shortcuts.pageOverview)
            onClicked: topBar.pane.overviewVisible = !topBar.pane.overviewVisible
        }
        Separator { id: handSeparator }
        // Select is the pointer to start with; the Hand, on and off, moves the page.
        SplitButton {
            id: handButton
            objectName: "handButton"
            iconName: "hand"
            active: topBar.pane.tool === "hand"
            tip: qsTr("Hand: drag to move the page")
            onClicked: topBar.pane.selectTool(topBar.pane.tool === "hand" ? "select" : "hand")

            MenuItem {
                text: qsTr("Select Text Under the Pointer")
                checkable: true
                checked: AppSettings.handSelectsText
                onTriggered: AppSettings.handSelectsText = checked
            }
            MenuItem {
                text: qsTr("Select Annotations")
                checkable: true
                checked: AppSettings.handSelectsAnnotations
                onTriggered: AppSettings.handSelectsAnnotations = checked
            }
        }
    }

    // ---- Middle -----------------------------------------------------------------
    Island {
        id: middle
        y: 12
        width: modeSwitch.implicitWidth + 2 * padding
        height: modeSwitch.implicitHeight + 2 * padding
        // Centred in the bar while there's room; as it narrows, it slides to the middle
        // of the space between the side islands, so the gaps stay even.
        x: {
            const earliest = left.x + left.width + Theme.islandMargin
            const latest = right.x - Theme.islandMargin - width
            const centred = (topBar.width - width) / 2
            const between = (earliest + latest) / 2
            const room = Math.min(centred - earliest, latest - centred)
            const t = Math.min(Math.max(room / 40, 0), 1)
            return Math.max(earliest, between + t * (centred - between))
        }
        clipsContent: true
        Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        ModeSwitch {
            id: modeSwitch
            objectName: "modeSwitch"
            pane: topBar.pane
            // The island's size as it grows or shrinks, not the final one: the tabs and
            // tools stay inside it, cut off at its edges.
            width: middle.width - 2 * middle.padding
            height: middle.height - 2 * middle.padding
        }
    }

    // ---- Right ------------------------------------------------------------------
    Island {
        id: right
        y: 12
        x: topBar.width - width
        width: topBar.sideWidth
        height: topBar.islandHeight
        padding: topBar.islandPadding
        leading: (width - topBar.rightWidthAt(topBar.density)) / 2 + topBar.islandPadding
        clipsContent: true
        Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        SplitButton {
            id: coloursButton
            objectName: "pageColoursButton"
            visible: topBar.density !== "tight"
            iconName: "contrast"
            active: AppSettings.pageAppearance !== "normal"
            tip: Shortcuts.tip(qsTr("Page colours: dark, sepia, solarized"), Shortcuts.pageColours)
            onClicked: AppSettings.togglePageAppearance()

            Repeater {
                model: AppSettings.pageAppearances
                MenuItem {
                    required property var modelData
                    text: modelData.title
                    checkable: true
                    checked: AppSettings.pageAppearance === modelData.id
                    onTriggered: AppSettings.setPageAppearance(modelData.id)
                }
            }
        }
        SplitButton {
            id: loupeButton
            visible: topBar.density === "regular"
            iconName: "zoom-in"
            active: topBar.pane.loupeVisible
            tip: Shortcuts.tip(qsTr("Loupe: magnify around the pointer"), Shortcuts.loupe)
            onClicked: topBar.pane.loupeVisible = !topBar.pane.loupeVisible

            MenuItem {
                text: qsTr("Show Loupe")
                checkable: true
                checked: topBar.pane.loupeVisible
                onTriggered: topBar.pane.loupeVisible = checked
            }
            MenuSeparator {}
            Repeater {
                model: AppSettings.loupeShapes
                MenuItem {
                    required property var modelData
                    text: modelData.title
                    checkable: true
                    checked: AppSettings.loupeShape === modelData.id
                    onTriggered: {
                        AppSettings.loupeShape = modelData.id
                        topBar.pane.loupeVisible = true
                    }
                }
            }
            MenuSeparator {}
            Repeater {
                model: AppSettings.loupeMagnifications
                MenuItem {
                    required property real modelData
                    text: modelData + "×"
                    checkable: true
                    checked: AppSettings.loupeMagnification === modelData
                    onTriggered: {
                        AppSettings.loupeMagnification = modelData
                        topBar.pane.loupeVisible = true
                    }
                }
            }
        }
        Separator { id: zoomSeparator; visible: topBar.density !== "tight" }
        Row {
            id: zoom
            anchors.verticalCenter: parent.verticalCenter

            ChromeButton {
                iconName: "minus"
                iconSize: 14
                leftPadding: 5
                rightPadding: 5
                tip: qsTr("Zoom Out")
                enabled: topBar.view.zoom > topBar.view.minZoom
                onClicked: topBar.view.zoomBy(0.8)
            }
            ChromeButton {
                id: zoomButton
                objectName: "zoomButton"
                leftPadding: 3
                rightPadding: 3
                text: Math.round(topBar.view.zoom * 100) + "%"
                tip: qsTr("Zoom")
                contentItem: Text {
                    text: zoomButton.text
                    font.pixelSize: Theme.smallFontSize
                    font.features: { "tnum": 1 }
                    color: Theme.text
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    width: Math.max(40, implicitWidth)
                }
                onClicked: zoomMenu.popup(zoomButton, 0, zoomButton.height + 6)

                Menu {
                    id: zoomMenu
                    MenuItem { text: qsTr("Fit Width"); onTriggered: topBar.view.fitWidth() }
                    MenuItem {
                        text: qsTr("Actual Size")
                        onTriggered: topBar.view.zoomAt(1, topBar.view.width / 2, topBar.view.height / 2)
                    }
                    MenuSeparator {}
                    Repeater {
                        model: [50, 75, 100, 125, 150, 200, 300]
                        MenuItem {
                            required property int modelData
                            text: modelData + "%"
                            checkable: true
                            checked: Math.round(topBar.view.zoom * 100) === modelData
                            onTriggered: topBar.view.zoomAt(modelData / 100, topBar.view.width / 2, topBar.view.height / 2)
                        }
                    }
                }
            }
            ChromeButton {
                iconName: "plus"
                iconSize: 14
                leftPadding: 5
                rightPadding: 5
                tip: qsTr("Zoom In")
                enabled: topBar.view.zoom < topBar.view.maxZoom
                onClicked: topBar.view.zoomBy(1.25)
            }
        }
    }

    // A thin upright line between groups of buttons.
    component Separator: Item {
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        implicitWidth: 7
        implicitHeight: 18
        Rectangle { anchors.centerIn: parent; width: 1; height: 18; color: Theme.separator }
    }
}
