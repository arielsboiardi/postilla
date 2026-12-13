// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// Shown instead of the pages while a document is password protected.
Rectangle {
    id: unlock

    required property PdfDocument document
    property bool failed: false

    color: Theme.canvas

    function focusField() { password.forceActiveFocus() }

    function tryUnlock() {
        failed = !document.unlock(password.text)
        if (failed)
            password.selectAll()
    }

    Column {
        anchors.centerIn: parent
        spacing: 12

        Icon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "file-lock"
            size: 44
            color: Theme.secondaryText
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: qsTr("This document is password protected")
            font.pixelSize: Theme.fontSize + 1
            font.weight: Font.DemiBold
            color: Theme.text
        }
        TextField {
            id: password
            anchors.horizontalCenter: parent.horizontalCenter
            width: 260
            echoMode: TextInput.Password
            placeholderText: qsTr("Password")
            font.pixelSize: Theme.smallFontSize
            onAccepted: unlock.tryUnlock()
            Component.onCompleted: forceActiveFocus()
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            visible: unlock.failed
            text: qsTr("Incorrect password")
            font.pixelSize: 12
            color: Theme.danger
        }
        ChromeButton {
            anchors.horizontalCenter: parent.horizontalCenter
            text: qsTr("Unlock")
            active: true
            onClicked: unlock.tryUnlock()
        }
    }
}
