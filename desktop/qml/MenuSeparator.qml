// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Templates as T
import Postilla

T.MenuSeparator {
    id: control
    implicitWidth: 120
    implicitHeight: 9
    padding: 0
    contentItem: Item {
        Rectangle {
            x: 10
            y: Math.floor(parent.height / 2)
            width: parent.width - 20
            height: 1
            color: Theme.separator
        }
    }
    background: null
}
