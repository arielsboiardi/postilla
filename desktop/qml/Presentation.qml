// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import Postilla

// Shows a document one page at a time, filling the screen, for presenting it. As the
// Apple app's Presentation: a window of its own over the whole screen, the page scaled to
// fit on black, no bars, no editing. The pages are drawn as they are, annotations included.
//
// Next page: Right, Down, Space, Return, Page Down, or a click (a click on a link follows
// the link). Previous page: Left, Up, Backspace, Page Up, Shift+Space, or a right click.
// First and last page: Home, End. A page number and Return goes to that page; Esc clears
// the number. B or . blacks the screen out, W or , whites it out; any other key brings
// the page back. Esc or Ctrl+W (⌘W) ends the presentation: `ended` gets the page shown last.
Window {
    id: presentation

    property PdfDocument document: null
    /// The page shown, counted from 0.
    property int page: 0
    readonly property int pageCount: document && document.status === PdfDocument.Ready ? document.pageCount : 0
    /// Whether a presentation is going on.
    property bool active: false
    /// Digits typed so far, for going to a page.
    property string typedNumber: ""
    /// "black" or "white" while the screen is blacked or whited out, otherwise "".
    property string blank: ""
    /// The pointer hides after a moment of not moving.
    property bool pointerHidden: true

    signal ended(int page)

    flags: Qt.Window | Qt.FramelessWindowHint
    // A window of its own, not one belonging to the editor's: the editor's shortcuts
    // (Close Tab, Save, the tools...) don't reach the document behind it.
    transientParent: null
    color: "black"
    title: document ? document.fileName : ""

    /// Starts presenting `doc` from `startPage` on `onScreen`.
    function start(doc, startPage, onScreen) {
        if (active || !doc || doc.status !== PdfDocument.Ready || doc.pageCount === 0)
            return
        document = doc
        page = Math.max(0, Math.min(startPage, doc.pageCount - 1))
        typedNumber = ""
        blank = ""
        pointerHidden = true
        pointer.lastPoint = null
        active = true
        if (onScreen) {
            screen = onScreen
            x = onScreen.virtualX
            y = onScreen.virtualY
            width = onScreen.width
            height = onScreen.height
        }
        showFullScreen()
        raise()
        requestActivate()
        keys.forceActiveFocus()
    }

    /// Ends the presentation (also when the window is closed some other way).
    function end() {
        if (!active)
            return
        active = false
        cursorTimer.stop()
        const shown = page
        typedNumber = ""
        blank = ""
        if (visible)
            close()
        ended(shown)
    }

    onClosing: end()
    // Pages removed while presenting (the file read again).
    onPageCountChanged: if (active && pageCount > 0 && page >= pageCount) page = pageCount - 1

    function showPage(index) {
        if (pageCount > 0)
            page = Math.max(0, Math.min(index, pageCount - 1))
    }
    function next() { typedNumber = ""; showPage(page + 1) }
    function previous() { typedNumber = ""; showPage(page - 1) }
    /// Goes to page `number`, counted from 1, clamped to the document.
    function goToNumber(number) { typedNumber = ""; showPage(number - 1) }

    function blankColour(text) {
        switch (text.toLowerCase()) {
        case "b": case ".": return "black"
        case "w": case ",": return "white"
        default: return ""
        }
    }

    function handleKey(event) {
        pointerHidden = true
        const modifiers = event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)
        if (modifiers !== 0) {
            // Ctrl+W (⌘W on macOS) ends; the editor's other shortcuts don't reach it.
            if (modifiers === Qt.ControlModifier && event.key === Qt.Key_W)
                end()
            return
        }
        if (blank !== "") {
            // Any key brings the page back, except the other colour's, which switches to it.
            const colour = blankColour(event.text)
            blank = colour !== "" && colour !== blank ? colour : ""
            return
        }
        switch (event.key) {
        case Qt.Key_Escape:
            if (typedNumber === "") end(); else typedNumber = ""
            return
        case Qt.Key_Return:
        case Qt.Key_Enter:
            if (typedNumber !== "") goToNumber(parseInt(typedNumber, 10)); else next()
            return
        case Qt.Key_Space:
            if (event.modifiers & Qt.ShiftModifier) previous(); else next()
            return
        case Qt.Key_Right:
        case Qt.Key_Down:
        case Qt.Key_PageDown:
            next()
            return
        case Qt.Key_Left:
        case Qt.Key_Up:
        case Qt.Key_PageUp:
            previous()
            return
        case Qt.Key_Backspace:
            if (typedNumber === "") previous(); else typedNumber = typedNumber.slice(0, -1)
            return
        case Qt.Key_Home:
            typedNumber = ""
            showPage(0)
            return
        case Qt.Key_End:
            typedNumber = ""
            showPage(pageCount - 1)
            return
        }
        if (/^[0-9]$/.test(event.text)) {
            if (typedNumber.length < 6)
                typedNumber += event.text
            return
        }
        const colour = blankColour(event.text)
        if (colour !== "") {
            typedNumber = ""
            blank = colour
        }
        // Other keys do nothing.
    }

    // ---- The page -------------------------------------------------------------------

    readonly property size points: pageCount > 0 ? document.pageSize(page, document.layoutRevision) : Qt.size(0, 0)
    readonly property real scale: points.width > 0 && points.height > 0
        ? Math.min(width / points.width, height / points.height) : 1
    /// Where the page is drawn, in the window.
    readonly property rect pageRect: Qt.rect((width - points.width * scale) / 2, (height - points.height * scale) / 2,
                                             points.width * scale, points.height * scale)

    /// The window point of page point (x, y) on the page shown.
    function windowPoint(x, y) { return Qt.point(pageRect.x + x * scale, pageRect.y + y * scale) }

    /// The page's image source; the last part changes when the page is edited.
    function pageUrl(index) {
        return "image://pages/" + document.docId + "/" + index + "/normal/"
            + (document.revision, document.pageRevision(index))
    }

    /// The link of the page shown at window point (x, y), or null.
    function linkAt(x, y) {
        if (pageCount === 0)
            return null
        const px = (x - pageRect.x) / scale
        const py = (y - pageRect.y) / scale
        for (const l of document.links(page)) {
            if (px >= l.x && px <= l.x + l.width && py >= l.y && py <= l.y + l.height)
                return l
        }
        return null
    }

    function followLink(link) {
        typedNumber = ""
        if (link.uri !== "")
            Qt.openUrlExternally(link.uri)
        else if (link.page >= 0)
            showPage(link.page)
    }

    Item {
        id: keys
        objectName: "presentationKeys"
        anchors.fill: parent
        focus: true
        Keys.onPressed: event => {
            event.accepted = true
            presentation.handleKey(event)
        }

        Rectangle {
            x: presentation.pageRect.x
            y: presentation.pageRect.y
            width: presentation.pageRect.width
            height: presentation.pageRect.height
            color: "white"
            visible: presentation.pageCount > 0

            Image {
                // Cheap and cached: shown at once, under the sharp page while it loads.
                anchors.fill: parent
                asynchronous: true
                source: presentation.pageCount > 0 ? presentation.pageUrl(presentation.page) + "?preview" : ""
                sourceSize.width: 180
                smooth: true
                visible: sharp.status !== Image.Ready
            }
            Image {
                id: sharp
                objectName: "presentationPage"
                anchors.fill: parent
                asynchronous: true
                source: presentation.pageCount > 0 ? presentation.pageUrl(presentation.page) : ""
                sourceSize.width: Math.round(presentation.pageRect.width * Screen.devicePixelRatio)
                smooth: true
            }
        }

        // The next page, drawn ahead so it shows at once. (Pages of other sizes are drawn
        // again at their own.)
        Image {
            visible: false
            asynchronous: true
            readonly property int nextPage: presentation.page + 1
            source: presentation.active && nextPage < presentation.pageCount ? presentation.pageUrl(nextPage) : ""
            sourceSize.width: sharp.sourceSize.width
        }

        // Typing a page number.
        Rectangle {
            objectName: "presentationNumber"
            visible: presentation.typedNumber !== ""
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 48
            width: numberText.implicitWidth + 40
            height: numberText.implicitHeight + 20
            radius: 12
            color: Qt.rgba(0, 0, 0, 0.6)
            Text {
                id: numberText
                objectName: "presentationNumberText"
                anchors.centerIn: parent
                text: qsTr("Page %1 of %2").arg(presentation.typedNumber).arg(presentation.pageCount)
                color: "white"
                font.pixelSize: 28
                font.weight: Font.Medium
                font.features: { "tnum": 1 }
            }
        }

        // Covers the page while the screen is blacked or whited out.
        Rectangle {
            anchors.fill: parent
            visible: presentation.blank !== ""
            color: presentation.blank === "white" ? "white" : "black"
        }

        MouseArea {
            id: pointer
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            hoverEnabled: true
            property bool overLink: false
            /// Where the pointer was last seen. Showing the window under a pointer that
            /// stands still reports it too; only moving it shows it.
            property var lastPoint: null
            cursorShape: presentation.pointerHidden ? Qt.BlankCursor
                       : overLink && presentation.blank === "" ? Qt.PointingHandCursor : Qt.ArrowCursor

            onPositionChanged: mouse => {
                overLink = presentation.linkAt(mouse.x, mouse.y) !== null
                const moved = lastPoint !== null && (lastPoint.x !== mouse.x || lastPoint.y !== mouse.y)
                lastPoint = Qt.point(mouse.x, mouse.y)
                if (moved) {
                    presentation.pointerHidden = false
                    cursorTimer.restart()
                }
            }
            onPressed: mouse => {
                if (presentation.blank !== "") {
                    presentation.blank = ""
                    return
                }
                if (mouse.button === Qt.RightButton) {
                    presentation.previous()
                    return
                }
                const link = presentation.linkAt(mouse.x, mouse.y)
                if (link)
                    presentation.followLink(link)
                else
                    presentation.next()
            }
        }
    }

    Timer {
        id: cursorTimer
        interval: 2000
        onTriggered: presentation.pointerHidden = true
    }
}
