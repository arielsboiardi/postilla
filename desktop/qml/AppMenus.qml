// SPDX-License-Identifier: GPL-3.0-or-later
import QtQuick
import QtQuick.Controls.Basic
import Postilla

// File, Edit, View, Annotate and Window, as in the Apple app. Main puts them in the menu
// bar on macOS and in the ≡ menu at the end of the tab bar elsewhere.
QtObject {
    id: appMenus

    required property AppActions actions
    required property Workspace workspace

    property list<Menu> menus: [
        Menu {
            title: qsTr("&File")
            MenuItem { action: appMenus.actions.open }
            Menu {
                id: recentMenu
                title: qsTr("Open Recent")
                property var paths: []
                onAboutToShow: paths = appMenus.workspace.recents.paths(15)
                Component.onCompleted: paths = appMenus.workspace.recents.paths(15)

                Instantiator {
                    model: recentMenu.paths
                    delegate: MenuItem {
                        required property string modelData
                        text: modelData.split(/[\\/]/).pop()
                        onTriggered: appMenus.workspace.open(Platform.fileUrl(modelData))
                    }
                    onObjectAdded: (index, object) => recentMenu.insertItem(index, object)
                    onObjectRemoved: (index, object) => recentMenu.removeItem(object)
                }
                MenuSeparator {}
                MenuItem {
                    text: qsTr("Clear Menu")
                    enabled: recentMenu.paths.length > 0
                    onTriggered: {
                        appMenus.workspace.recents.clear()
                        recentMenu.paths = []
                    }
                }
            }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.closeTab }
            MenuItem { action: appMenus.actions.save }
            MenuItem { action: appMenus.actions.saveAs }
            MenuItem { action: appMenus.actions.saveCopy }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.printDocument }
            MenuItem { action: appMenus.actions.exportAnnotations }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.documentInfo }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.quit }
        },
        Menu {
            title: qsTr("&Edit")
            MenuItem { action: appMenus.actions.undo }
            MenuItem { action: appMenus.actions.redo }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.copy }
            MenuItem { action: appMenus.actions.paste }
            MenuItem { action: appMenus.actions.selectAll }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.find }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.preferences }
        },
        Menu {
            title: qsTr("&View")
            MenuItem { action: appMenus.actions.sidebar }
            MenuItem { action: appMenus.actions.overview }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.back }
            MenuItem { action: appMenus.actions.forward }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.hand }
            MenuItem { action: appMenus.actions.loupe }
            MenuItem { action: appMenus.actions.pageColours }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.presentation }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.zoomIn }
            MenuItem { action: appMenus.actions.zoomOut }
            MenuItem { action: appMenus.actions.fitWidth }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.layouts[0] }
            MenuItem { action: appMenus.actions.layouts[1] }
            MenuItem { action: appMenus.actions.layouts[2] }
            // The macOS menu bar is always there.
            MenuSeparator { visible: !Platform.isMac; height: visible ? implicitHeight : 0 }
            MenuItem {
                objectName: "showMenuBarItem"
                action: appMenus.actions.menuBar
                visible: !Platform.isMac
                height: visible ? implicitHeight : 0
            }
        },
        Menu {
            title: qsTr("&Annotate")
            MenuItem { action: appMenus.actions.annotate }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.tools[0] }
            MenuItem { action: appMenus.actions.tools[1] }
            MenuItem { action: appMenus.actions.tools[2] }
            MenuItem { action: appMenus.actions.tools[3] }
            MenuItem { action: appMenus.actions.tools[4] }
            MenuItem { action: appMenus.actions.tools[5] }
            MenuItem { action: appMenus.actions.tools[6] }
            MenuSeparator {}
            MenuItem { action: appMenus.actions.fillInFormFields }
            // Fill & Sign, in the toolbar's order.
            MenuItem { action: appMenus.actions.tools[9] }
            MenuItem { action: appMenus.actions.tools[7] }
            MenuItem { action: appMenus.actions.tools[10] }
            MenuItem { action: appMenus.actions.tools[11] }
            MenuItem { action: appMenus.actions.tools[12] }
            MenuItem { action: appMenus.actions.tools[8] }
            MenuItem { action: appMenus.actions.tools[13] }
        },
        Menu {
            title: qsTr("&Window")
            MenuItem { action: appMenus.actions.home }
            MenuItem { action: appMenus.actions.nextTab }
            MenuItem { action: appMenus.actions.previousTab }
        }
    ]
}
