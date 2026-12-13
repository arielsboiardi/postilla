// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Dialogs
import Postilla

// Makes a signature to keep: drawn on a pad, a name typed in a handwriting font, or made
// from a file (a picture becomes ink in the chosen colour; PDF and SVG stay vectors, in
// their own colours). Saved in StampLibrary; show() calls `done` with the new choice
// ("signature:<id>").
Popup {
    id: dialog

    property var done: null
    property string mode: "draw"
    /// The pad's strokes: lists of points, in pad pixels (which are kept as points).
    property var strokes: []
    property string fontFamily: StampLibrary.signatureFonts[0]
    /// Image: the art read from the picked file ({ art, width, height, vector }), or null.
    property var art: null
    /// Whether the last file picked couldn't be read.
    property bool unreadable: false
    readonly property bool canSave: mode === "draw" ? strokes.length > 0
                                  : mode === "type" ? nameField.text.trim() !== "" : art !== null

    function show(callback) {
        done = callback
        strokes = []
        nameField.text = ""
        dropArt()
        open()
    }
    function save() {
        if (!canSave)
            return
        const choice = mode === "draw"
            ? StampLibrary.addDrawnSignature(strokes, Qt.size(pad.width, pad.height), colours.current)
            : mode === "type" ? StampLibrary.addTypedSignature(nameField.text, fontFamily, colours.current)
            : StampLibrary.addArtSignature(art, colours.current)
        if (mode === "image")
            art = null // kept: not to be discarded
        const callback = done
        done = null
        close()
        if (callback && choice !== "")
            callback(choice)
    }
    /// Reads `url` into `art`, in place of any read before.
    function readFile(url) {
        dropArt()
        const read = StampLibrary.readSignatureFile(url)
        unreadable = !read.art
        art = read.art ? read : null
    }
    function dropArt() {
        if (art)
            StampLibrary.discardArt(art)
        art = null
        unreadable = false
    }

    parent: Overlay.overlay
    anchors.centerIn: parent
    width: Math.min(520, (parent ? parent.width : 520) - 40)
    modal: true
    focus: true
    padding: 22
    closePolicy: Popup.CloseOnEscape
    onClosed: {
        done = null
        dropArt()
    }

    Overlay.modal: Rectangle { color: Qt.rgba(0, 0, 0, Theme.dark ? 0.45 : 0.22) }
    background: Island { radius: 14 }

    contentItem: Column {
        spacing: 14

        Row {
            spacing: 12
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("New Signature")
                font.pixelSize: Theme.fontSize
                font.weight: Font.DemiBold
                color: Theme.text
            }
            Repeater {
                model: [{ id: "draw", title: qsTr("Draw") }, { id: "type", title: qsTr("Type") },
                        { id: "image", title: qsTr("Image") }]
                AbstractButton {
                    id: tab
                    required property var modelData
                    objectName: "signatureMode-" + modelData.id
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.title
                    hoverEnabled: true
                    focusPolicy: Qt.NoFocus
                    leftPadding: 12
                    rightPadding: 12
                    topPadding: 4
                    bottomPadding: 4
                    contentItem: Text {
                        text: tab.text
                        font.pixelSize: Theme.smallFontSize
                        font.weight: dialog.mode === tab.modelData.id ? Font.DemiBold : Font.Normal
                        color: dialog.mode === tab.modelData.id ? Theme.text : Theme.secondaryText
                    }
                    background: Rectangle {
                        radius: 6
                        color: dialog.mode === tab.modelData.id ? Theme.hover : "transparent"
                    }
                    onClicked: {
                        dialog.mode = modelData.id
                        if (dialog.mode === "type")
                            nameField.forceActiveFocus()
                    }
                }
            }
        }

        // ---- Draw ----
        Rectangle {
            id: pad
            objectName: "signaturePad"
            visible: dialog.mode === "draw"
            width: parent.width
            height: 170
            radius: 8
            color: "white"
            border.color: Theme.islandEdge
            border.width: 0.5

            Rectangle {
                x: 24
                width: parent.width - 48
                y: parent.height - 44
                height: 1
                color: "#c8c8c8"
            }
            Text {
                x: 24
                y: parent.height - 40
                text: qsTr("Sign above the line")
                font.pixelSize: Theme.smallFontSize - 1
                color: "#a0a0a0"
                visible: dialog.strokes.length === 0
            }
            Canvas {
                id: canvas
                anchors.fill: parent
                property color ink: colours.colorOf(colours.current)
                onInkChanged: requestPaint()
                onPaint: {
                    const ctx = getContext("2d")
                    ctx.reset()
                    ctx.strokeStyle = ink
                    ctx.lineWidth = Math.max(pad.height / 60, 1)
                    ctx.lineCap = "round"
                    ctx.lineJoin = "round"
                    for (const stroke of dialog.strokes) {
                        if (stroke.length === 0)
                            continue
                        ctx.beginPath()
                        ctx.moveTo(stroke[0].x, stroke[0].y)
                        if (stroke.length === 1)
                            ctx.lineTo(stroke[0].x + 0.1, stroke[0].y)
                        for (let i = 1; i < stroke.length; ++i) {
                            const p = stroke[i - 1], q = stroke[i]
                            ctx.quadraticCurveTo(p.x, p.y, (p.x + q.x) / 2, (p.y + q.y) / 2)
                        }
                        ctx.lineTo(stroke[stroke.length - 1].x, stroke[stroke.length - 1].y)
                        ctx.stroke()
                    }
                }
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.CrossCursor
                preventStealing: true
                property var current: []
                onPressed: mouse => {
                    current = [Qt.point(mouse.x, mouse.y)]
                    dialog.strokes = dialog.strokes.concat([current])
                }
                onPositionChanged: mouse => {
                    if (!pressed)
                        return
                    const p = Qt.point(Math.max(0, Math.min(width, mouse.x)), Math.max(0, Math.min(height, mouse.y)))
                    const last = current[current.length - 1]
                    if (Math.hypot(p.x - last.x, p.y - last.y) < 1)
                        return
                    current = current.concat([p])
                    const all = dialog.strokes.slice()
                    all[all.length - 1] = current
                    dialog.strokes = all
                }
            }
            Connections {
                target: dialog
                function onStrokesChanged() { canvas.requestPaint() }
            }
        }

        // ---- Type ----
        Column {
            visible: dialog.mode === "type"
            width: parent.width
            spacing: 8

            TextField {
                id: nameField
                objectName: "signatureName"
                width: parent.width
                font.pixelSize: Theme.fontSize
                color: Theme.text
                placeholderText: qsTr("Your name")
                placeholderTextColor: Theme.secondaryText
                selectByMouse: true
                leftPadding: 8
                rightPadding: 8
                background: Rectangle {
                    implicitHeight: 28
                    radius: 6
                    color: Theme.field
                    border.width: nameField.activeFocus ? 2 : 0.5
                    border.color: nameField.activeFocus ? Theme.accent : Theme.islandEdge
                }
                Keys.onReturnPressed: dialog.save()
                Keys.onEnterPressed: dialog.save()
            }
            Repeater {
                model: StampLibrary.signatureFonts
                AbstractButton {
                    id: fontRow
                    required property string modelData
                    width: parent.width
                    height: 52
                    hoverEnabled: true
                    focusPolicy: Qt.NoFocus
                    contentItem: Text {
                        leftPadding: 12
                        text: nameField.text.trim() !== "" ? nameField.text : qsTr("Your name")
                        font.family: fontRow.modelData !== "" ? fontRow.modelData : "serif"
                        font.italic: fontRow.modelData === ""
                        font.pixelSize: 28
                        color: colours.colorOf(colours.current)
                        opacity: nameField.text.trim() !== "" ? 1 : 0.4
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }
                    background: Rectangle {
                        radius: 8
                        color: "white"
                        border.width: dialog.fontFamily === fontRow.modelData ? 2 : 0.5
                        border.color: dialog.fontFamily === fontRow.modelData ? Theme.accent : Theme.islandEdge
                    }
                    onClicked: dialog.fontFamily = modelData
                }
            }
        }

        // ---- Image ----
        Rectangle {
            id: filePad
            objectName: "signatureFilePad"
            visible: dialog.mode === "image"
            width: parent.width
            height: 170
            radius: 8
            color: "white"
            border.color: drop.containsDrag ? Theme.accent : Theme.islandEdge
            border.width: drop.containsDrag ? 2 : 0.5

            Image {
                anchors.fill: parent
                anchors.margins: 16
                anchors.bottomMargin: 48
                visible: dialog.art !== null
                fillMode: Image.PreserveAspectFit
                smooth: true
                sourceSize.height: 240
                source: dialog.art
                    ? "image://stamps/" + encodeURIComponent(StampLibrary.artPreview(dialog.art, colours.current))
                    : ""
            }
            Text {
                anchors.centerIn: parent
                anchors.verticalCenterOffset: -16
                visible: dialog.art === null
                width: parent.width - 40
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: dialog.unreadable ? qsTr("That file has no signature Postilla can read.")
                                        : qsTr("A picture of your signature on paper, or a PDF or SVG of it. Drop it here.")
                font.pixelSize: Theme.smallFontSize
                color: "#808080"
            }
            DialogButton {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 10
                text: dialog.art ? qsTr("Choose Another…") : qsTr("Choose File…")
                onClicked: fileDialog.open()
            }
            DropArea {
                id: drop
                anchors.fill: parent
                keys: ["text/uri-list"]
                onDropped: d => {
                    if (d.hasUrls && d.urls.length > 0) {
                        dialog.readFile(d.urls[0])
                        d.acceptProposedAction()
                    }
                }
            }
        }

        Item {
            width: parent.width
            height: buttons.height

            ColorChoice {
                id: colours
                anchors.verticalCenter: parent.verticalCenter
                // Vector art keeps its own colours.
                visible: !(dialog.mode === "image" && dialog.art !== null && dialog.art.vector)
            }
            Row {
                id: buttons
                anchors.right: parent.right
                spacing: 8
                DialogButton {
                    visible: dialog.mode === "draw"
                    text: qsTr("Clear")
                    enabled: dialog.strokes.length > 0
                    onClicked: dialog.strokes = []
                }
                DialogButton {
                    text: qsTr("Cancel")
                    onClicked: dialog.close()
                }
                DialogButton {
                    objectName: "saveSignature"
                    isDefault: true
                    text: qsTr("Save")
                    enabled: dialog.canSave
                    onClicked: dialog.save()
                }
            }
        }
    }

    FileDialog {
        id: fileDialog
        title: qsTr("Choose a Signature")
        nameFilters: [qsTr("Signatures (*.png *.jpg *.jpeg *.gif *.bmp *.webp *.tif *.tiff *.pdf *.svg)")]
        fileMode: FileDialog.OpenFile
        onAccepted: dialog.readFile(selectedFile)
    }
}
