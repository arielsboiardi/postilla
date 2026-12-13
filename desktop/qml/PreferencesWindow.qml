// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// Settings (⌘, on macOS, in the app menu; Ctrl+, elsewhere, under Edit), like the Apple
// app's Settings window: grouped sections, each setting with a line saying what it does.
Window {
    id: preferences

    title: Platform.isMac ? qsTr("Settings") : qsTr("Preferences")
    width: 480
    height: column.implicitHeight + 48
    minimumWidth: 380
    maximumHeight: height
    minimumHeight: height
    color: Theme.canvas

    Shortcut { sequences: [StandardKey.Close, "Esc"]; onActivated: preferences.close() }

    component Section: Column {
        id: section
        property string title
        default property alias rows: card.data
        width: column.width
        spacing: 6

        Text {
            leftPadding: 10
            text: section.title
            font.pixelSize: Theme.smallFontSize
            font.weight: Font.DemiBold
            color: Theme.secondaryText
        }
        Rectangle {
            width: parent.width
            height: card.implicitHeight + 24
            radius: 10
            color: Qt.alpha(Theme.island, Theme.islandOpacity)
            border.width: 0.5
            border.color: Theme.islandEdge
            Column {
                id: card
                x: 14
                y: 12
                width: parent.width - 28
                spacing: 12
            }
        }
    }

    component Setting: Column {
        id: setting
        property alias text: toggle.text
        property alias checked: toggle.checked
        property string explanation
        property string toggleName
        signal toggled()
        width: parent ? parent.width : 0
        spacing: 3
        ToggleSwitch {
            id: toggle
            objectName: setting.toggleName
            width: parent.width
            onToggled: setting.toggled()
        }
        Text {
            width: parent.width - 44
            text: setting.explanation
            wrapMode: Text.Wrap
            font.pixelSize: Theme.smallFontSize
            color: Theme.secondaryText
        }
    }

    Column {
        id: column
        x: 24
        y: 24
        width: preferences.width - 48
        spacing: 20

        Section {
            title: qsTr("Saving")
            Setting {
                toggleName: "saveAutomatically"
                text: qsTr("Save changes automatically")
                checked: AppSettings.autosave
                onToggled: AppSettings.autosave = checked
                explanation: checked
                    ? qsTr("Changes are written to the file shortly after you make them. Digitally signed PDFs are still saved only when you choose Save.")
                    : qsTr("Changes are written when you choose Save (%1). Closing a document asks about unsaved changes.")
                        .arg(Platform.shortcutText(StandardKey.Save))
            }
            Rectangle { width: parent.width; height: 0.5; color: Theme.separator }
            Setting {
                toggleName: "reloadAutomatically"
                text: qsTr("Reload files changed by other apps")
                checked: AppSettings.autoReload
                onToggled: AppSettings.autoReload = checked
                explanation: checked
                    ? qsTr("A file changed by another app is read again at once, unless you have unsaved changes in it.")
                    : qsTr("When another app changes a file, a bar asks whether to read it again.")
            }
        }

        Section {
            title: qsTr("Hand Tool")
            Setting {
                text: qsTr("Select text under the pointer")
                checked: AppSettings.handSelectsText
                onToggled: AppSettings.handSelectsText = checked
                explanation: checked ? qsTr("Over text, the hand selects it; elsewhere it moves the page.")
                                     : qsTr("The hand always moves the page.")
            }
            Setting {
                text: qsTr("Select annotations")
                checked: AppSettings.handSelectsAnnotations
                onToggled: AppSettings.handSelectsAnnotations = checked
                explanation: checked ? qsTr("A click on an annotation selects it; a drag still moves the page.")
                                     : qsTr("Clicks on annotations go through to the page.")
            }
        }

        Section {
            title: qsTr("Window")
            visible: !Platform.isMac
            Setting {
                text: qsTr("Show the menu bar")
                checked: AppSettings.showsMenuBar
                onToggled: AppSettings.showsMenuBar = checked
                explanation: checked ? qsTr("File, Edit, View… in a row above the tabs.")
                                     : qsTr("The menus are in the ≡ button at the end of the tab bar.")
            }
        }
    }
}
