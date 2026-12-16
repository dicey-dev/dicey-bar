"""Verify bar smooth-animation and docked-collar behavior in Qt."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SOURCE = Path(os.environ.get("DICEY_BAR_SOURCE", Path(__file__).resolve().parents[1] / "Bar.qml"))


def extract_qml_function(source: str, signature: str) -> str:
    """Extract a complete top-level QML function block by its signature."""
    start = source.index(signature)
    brace = source.index("{", start)
    depth = 0
    for idx in range(brace, len(source)):
        ch = source[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return source[start : idx + 1]
    raise AssertionError(f"Unbalanced braces while extracting {signature}")


class BarAnimationsTest(unittest.TestCase):
    def test_bar_size_for_accounts_for_top_island_margin(self):
        source = SOURCE.read_text()
        fn = extract_qml_function(source, "function barSizeFor(screenName)")
        qml = f"""
import QtQuick
import QtTest
Item {{
    property int barSize: 26
    property int topIslandMargin: 5
    property string position: "top"
    {fn}
    TestCase {{
        name: "BarSizeFor"
        function test_positions() {{
            compare(barSizeFor("eDP-1"), 31)
            position = "bottom"
            compare(barSizeFor("eDP-1"), 26)
            position = "left"
            compare(barSizeFor("eDP-1"), 26)
            position = "right"
            compare(barSizeFor("eDP-1"), 26)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_bar_size_for.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_docked_chrome_slide_and_collar_attach_idempotently(self):
        source = SOURCE.read_text()
        extracted_fns = "\n\n".join(
            extract_qml_function(source, sig)
            for sig in (
                "function hasPopoutSlideTransform(card)",
                "function hasNamedChild(container, name)",
                "function findPanelCard(panel)",
                "function attachDockedChromeToPanel(panel, isKeyboardPanel)",
                "function enhancePopoutMotion(node, depth, seen)",
            )
        )

        qml = f"""
import QtQuick
import QtQuick.Shapes
import QtTest

Item {{
    id: root
    width: 400; height: 400
    property string position: "top"
    property bool reduceMotion: false
    property color dockedPopupSurface: Qt.rgba(0.12, 0.12, 0.16, 0.98)
    property color dockedPopupBorderColor: Qt.rgba(0.86, 0.84, 0.73, 0.16)
    property var dockedPopupBorderSpec: ({{ width: 1, color: dockedPopupBorderColor }})
    property int dockedPopupGap: 3
    property int dockedPopupRadius: 8

    Component {{
        id: popoutSlideComponent
        Translate {{
            objectName: "diceyPopoutSlide"
            property Item card: null
            property QtObject barRef: null
            readonly property real progress: card && card.shown !== undefined ? card.shown : 1
            readonly property real travel: root.reduceMotion ? 0 : 8
            readonly property string pos: barRef ? barRef.position : "top"
            x: pos === "left" ? -(1 - progress) * travel : (pos === "right" ? (1 - progress) * travel : 0)
            y: pos === "bottom" ? (1 - progress) * travel : (pos === "top" ? -(1 - progress) * travel : 0)
        }}
    }}

    Component {{
        id: dockedChromeComponent
        Item {{
            id: chrome
            objectName: "diceyDockedChrome"
            visible: false
            width: 0
            height: 0
            property var panel: null
            property Item card: null
            property QtObject barRef: null

            Binding {{
                target: chrome.panel
                property: "gap"
                value: chrome.barRef ? chrome.barRef.dockedPopupGap : 3
                when: chrome.panel !== null && chrome.barRef !== null && "gap" in chrome.panel
            }}
            Binding {{
                target: chrome.panel
                property: "borderSpec"
                value: chrome.barRef ? chrome.barRef.dockedPopupBorderSpec : null
                when: chrome.panel !== null && chrome.barRef !== null && "borderSpec" in chrome.panel
            }}
            Binding {{
                target: chrome.card
                property: "color"
                value: chrome.barRef ? chrome.barRef.dockedPopupSurface : "#1f1f28"
                when: chrome.card !== null && chrome.barRef !== null
            }}
            Binding {{
                target: chrome.card
                property: "radius"
                value: chrome.barRef ? chrome.barRef.dockedPopupRadius : 8
                when: chrome.card !== null && chrome.barRef !== null
            }}
        }}
    }}

    Component {{
        id: dockedShadowComponent
        Item {{
            objectName: "diceyDockedShadow"
            property var panel: null
            property Item card: null
            property QtObject barRef: null
            z: card ? card.z - 1 : -1
        }}
    }}

    Component {{
        id: dockedCollarComponent
        Item {{
            id: collar
            objectName: "diceyDockedCollar"
            property var panel: null
            property Item card: null
            property QtObject barRef: null

            readonly property string pos: barRef ? barRef.position : "top"
            readonly property bool horiz: pos === "top" || pos === "bottom"
            readonly property real span: 20
            readonly property real rise: 4
            readonly property real overlap: 1.5
            readonly property real cardRadius: card ? card.radius : 8
            readonly property real edgeLength: card ? (horiz ? card.width : card.height) : 0
            readonly property real minCenter: cardRadius + span / 2 + 2
            readonly property real maxCenter: edgeLength - cardRadius - span / 2 - 2
            readonly property real rawCenter: panel && card
                ? (horiz ? (panel.anchorScreenPos.x + panel.anchorW / 2) - card.x : (panel.anchorScreenPos.y + panel.anchorH / 2) - card.y)
                : edgeLength / 2
            readonly property real clampedCenter: maxCenter >= minCenter
                ? Math.max(minCenter, Math.min(maxCenter, rawCenter))
                : edgeLength / 2
            readonly property real shown: card && card.shown !== undefined ? card.shown : 0
            visible: card !== null && shown > 0.001 && maxCenter >= minCenter
            width: span
            height: rise + overlap
            x: horiz ? card.x + clampedCenter - span / 2
              : (pos === "left" ? card.x + (overlap - rise) / 2 - span / 2 : card.x + card.width + (rise - overlap) / 2 - span / 2)
            y: pos === "top" ? card.y - rise
              : (pos === "bottom" ? card.y + card.height - overlap : card.y + clampedCenter - (rise + overlap) / 2)
            rotation: pos === "bottom" ? 180 : (pos === "left" ? -90 : (pos === "right" ? 90 : 0))
        }}
    }}

    {extracted_fns}

    // Loader-wrapped KeyboardPanel mirroring real KeyboardPanel.qml where
    // `default property alias contentItem: contentHolder.children` shadows QQuickWindow.contentItem.
    Item {{
        id: loaderOwner
        Loader {{
            id: panelLoader
            active: true
            sourceComponent: Item {{
                Item {{
                    id: kbPanel
                    property point cardOrigin: Qt.point(40, 34)
                    property point growOrigin: Qt.point(80, 0)
                    property point anchorScreenPos: Qt.point(110, 6)
                    property real anchorW: 20
                    property real anchorH: 24
                    property int gap: 10
                    property int contentWidth: 260
                    property var borderSpec: ({{ width: 2 }})
                    default property alias contentItem: kbContentHolder.children
                    Item {{
                        id: kbWindowRoot
                        Rectangle {{
                            id: kbCard
                            property real shown: 0
                            x: 40; y: 34; width: 260; height: 180
                            radius: 6
                            color: "#000000"
                            transform: Scale {{ xScale: 0.97 + 0.03 * kbCard.shown }}
                            Item {{
                                id: kbContentHolder
                                Loader {{ id: kbContentLoader }}
                            }}
                        }}
                    }}
                }}
            }}
        }}
    }}

    // PopupCard-shaped PopupWindow mirroring real PopupCard.qml
    Item {{
        id: popupOwner
        Item {{
            id: popPanel
            property string triggerMode: "click"
            property int margin: 8
            property var borderSpec: ({{ width: 2 }})
            default property alias contentItem: popContentHolder.children
            Item {{
                id: popWindowRoot
                Rectangle {{
                    id: popCard
                    property real shown: 0
                    width: 180; height: 120
                    radius: 6
                    color: "#000000"
                    Item {{
                        id: popContentHolder
                        Item {{ id: popBody }}
                    }}
                }}
            }}
        }}
    }}

    TestCase {{
        name: "DockedCollar"
        when: windowShown
        function test_keyboard_panel_and_popup_card() {{
            root.enhancePopoutMotion(loaderOwner, 0, [])
            root.enhancePopoutMotion(loaderOwner, 0, [])
            var kbPanel = panelLoader.item.children[0]
            var kbCard = root.findPanelCard(kbPanel)
            var kbHost = kbCard.parent
            compare(kbPanel.gap, 3)
            compare(kbPanel.contentWidth, 260)
            compare(kbCard.radius, 8)
            compare(Qt.colorEqual(kbCard.color, root.dockedPopupSurface), true)
            compare(kbCard.transform.length, 2)
            compare(kbCard.transform[1].y, -8)

            var collars = []
            for (var i = 0; i < kbHost.children.length; i++) {{
                var c = kbHost.children[i]
                if (c.objectName === "diceyDockedCollar") collars.push(c)
            }}
            compare(collars.length, 1)
            var collar = collars[0]
            compare(collar.visible, false)
            kbCard.shown = 1
            compare(collar.visible, true)
            compare(kbCard.transform[1].y, 0)
            compare(collar.y, 30)
            compare(collar.x, 110)

            // Live theme update propagates through Binding
            root.dockedPopupSurface = Qt.rgba(0.2, 0.3, 0.4, 0.98)
            compare(Qt.colorEqual(kbCard.color, root.dockedPopupSurface), true)

            // Bottom/left/right rotations
            root.position = "bottom"
            compare(collar.rotation, 180)
            root.position = "left"
            compare(collar.rotation, -90)
            root.position = "right"
            compare(collar.rotation, 90)
            root.position = "top"

            // PopupCard gets docked chrome (surface/radius/border) but no slide/collar and keeps its margin
            root.enhancePopoutMotion(popupOwner, 0, [])
            compare(popPanel.margin, 8)
            compare(popCard.radius, 8)
            compare(Qt.colorEqual(popCard.color, root.dockedPopupSurface), true)
            compare(popCard.transform.length, 0)
            compare(root.hasNamedChild(kbHost, "diceyDockedShadow"), true)
            compare(root.hasNamedChild(popCard.parent, "diceyDockedChrome"), true)
            compare(root.hasNamedChild(popCard.parent, "diceyDockedShadow"), false)
            compare(root.hasNamedChild(popCard.parent, "diceyDockedCollar"), false)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_docked_collar.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_center_island_is_per_monitor_and_lazy_attached(self):
        source = SOURCE.read_text()
        self.assertIn("property bool panelCenterExpanded: false", source)
        self.assertIn("property bool panelCenterRevealHeld: false", source)
        self.assertIn("id: panelCenterCollapseTimer", source)
        self.assertIn("property int centerRevealHeldCount: 0", source)
        self.assertIn("Behavior on flankProgress", source)
        self.assertIn("Behavior on animatedAnchorWidth", source)
        self.assertIn("Behavior on revealScale", source)
        self.assertIn("activePopoutRegion", source)
        self.assertIn("dockedIslandBorderColor", source)
        self.assertIn("dockedGlowColor", source)
        self.assertIn("dockedShadowComponent", source)
        # Docked chrome/collar must attach lazily on popout open, never on widget startup.
        inject_fn = extract_qml_function(source, "function injectProps()")
        self.assertNotIn("enhancePopoutMotion", inject_fn)

    def test_right_island_pins_trailing_icons_when_tray_expands(self):
        source = SOURCE.read_text()
        right_block = re.search(r"id: rightIsland\n(.*?)\n        \}\n      \}\n    \}\n\n    Component \{\n      id: verticalBar", source, re.S)
        self.assertIsNotNone(right_block, "rightIsland block not found in Bar.qml")
        self.assertNotIn("Behavior on width", right_block.group(1))
        self.assertIn("anchors.right: parent.right", right_block.group(1))
        self.assertNotIn("anchors.centerIn: parent", right_block.group(1))

        left_block = re.search(r"id: leftIsland\n(.*?)\n        \}\n\n        readonly property bool centerPointerHovered", source, re.S)
        self.assertIsNotNone(left_block, "leftIsland block not found in Bar.qml")
        self.assertNotIn("Behavior on width", left_block.group(1))
        self.assertIn("anchors.left: parent.left", left_block.group(1))
        self.assertNotIn("anchors.centerIn: parent", left_block.group(1))

        qml = """
import QtQuick
import QtTest

Item {
    id: bar
    width: 600; height: 26

    Rectangle {
        id: rightIsland
        width: rightModules.width + 20
        height: 24
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter

        Row {
            id: rightModules
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter

            Item { id: tray; width: 27; height: 24 }
            Item { id: audio; width: 27; height: 24 }
            Item { id: battery; width: 50; height: 24 }
        }
    }

    TestCase {
        name: "RightIslandTrayExpand"
        when: windowShown
        function test_trailing_icons_stay_fixed_and_inside_island() {
            var audioX0 = audio.mapToItem(bar, 0, 0).x
            var batteryX0 = battery.mapToItem(bar, 0, 0).x
            for (var step = 1; step <= 4; step++) {
                tray.width = 27 + step * 27
                compare(audio.mapToItem(bar, 0, 0).x, audioX0)
                compare(battery.mapToItem(bar, 0, 0).x, batteryX0)
                var islandLeft = rightIsland.x
                var islandRight = rightIsland.x + rightIsland.width
                verify(tray.mapToItem(bar, 0, 0).x >= islandLeft)
                verify(battery.mapToItem(bar, 0, 0).x + battery.width <= islandRight)
            }
        }
    }
}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_right_island_tray.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_per_monitor_reveal_held_refcount(self):
        source = SOURCE.read_text()
        adjust_fn = extract_qml_function(source, "function adjustCenterRevealHeld(delta)")
        qml = f"""
import QtQuick
import QtTest
Item {{
    id: root
    property int centerRevealHeldCount: 0
    readonly property bool centerSectionRevealHeld: centerRevealHeldCount > 0
    {adjust_fn}

    component FakeMonitor: Item {{
        property bool panelCenterRevealHeld: false
        property bool _counted: false
        onPanelCenterRevealHeldChanged: {{
            if (panelCenterRevealHeld === _counted) return
            _counted = panelCenterRevealHeld
            root.adjustCenterRevealHeld(_counted ? 1 : -1)
        }}
    }}

    FakeMonitor {{ id: monA }}
    FakeMonitor {{ id: monB }}

    TestCase {{
        name: "PerMonitorCenter"
        function test_isolated_expansion() {{
            compare(root.centerSectionRevealHeld, false)
            monA.panelCenterRevealHeld = true
            compare(monA.panelCenterRevealHeld, true)
            compare(monB.panelCenterRevealHeld, false)
            compare(root.centerSectionRevealHeld, true)
            monA.panelCenterRevealHeld = false
            compare(root.centerSectionRevealHeld, false)
            compare(monB.panelCenterRevealHeld, false)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_per_monitor.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_center_flanks_inject_fixed_edge_and_in_tray_section(self):
        source = SOURCE.read_text()
        inject_fn = extract_qml_function(source, "function injectProps()")

        before_block = re.search(r"id: beforeAnchor\n(.*?)\n      \}", source, re.S)
        after_block = re.search(r"id: afterAnchor\n(.*?)\n      \}", source, re.S)
        tray_block = re.search(r"id: traySectionComponent\n(.*?)\n  \}", source, re.S)
        self.assertIsNotNone(before_block, "beforeAnchor block not found in Bar.qml")
        self.assertIsNotNone(after_block, "afterAnchor block not found in Bar.qml")
        self.assertIsNotNone(tray_block, "traySectionComponent block not found in Bar.qml")

        self.assertIn('fixedEdge: "end"', before_block.group(1))
        self.assertIn("inTraySection: islandCenterRoot.island.anchor.length > 0", before_block.group(1))
        self.assertIn('fixedEdge: "start"', after_block.group(1))
        self.assertIn("inTraySection: islandCenterRoot.island.anchor.length > 0", after_block.group(1))
        self.assertIn("inTraySection: true", tray_block.group(1))

        qml = f"""
import QtQuick
import QtTest

Item {{
    id: root
    property Item activeItem: fakeIndicators
    property string moduleName: "omarchy.indicators"
    property var moduleSettings: ({{}})
    property string fixedEdge: "end"
    property bool inTraySection: true
    {inject_fn}

    Item {{
        id: fakeIndicators
        property QtObject bar: null
        property string moduleName: ""
        property var settings: ({{}})
        property string fixedEdge: "center"
        property bool inTraySection: false
        property string edgeSeenWhenBarSet: ""
        property bool traySeenWhenBarSet: false
        readonly property bool revealInactiveIndicators: inTraySection

        onBarChanged: {{
            if (bar) {{
                edgeSeenWhenBarSet = fixedEdge
                traySeenWhenBarSet = inTraySection
            }}
        }}
    }}

    TestCase {{
        name: "CenterFlankIndicatorProps"
        function test_injects_fixed_edge_and_in_tray_ahead_of_bar() {{
            root.injectProps()
            compare(fakeIndicators.bar, root)
            compare(fakeIndicators.edgeSeenWhenBarSet, "end")
            compare(fakeIndicators.traySeenWhenBarSet, true)
            compare(fakeIndicators.revealInactiveIndicators, true)

            root.fixedEdge = "start"
            root.inTraySection = false
            root.injectProps()
            compare(fakeIndicators.fixedEdge, "start")
            compare(fakeIndicators.revealInactiveIndicators, false)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_center_flank_indicators.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_tight_center_island_pins_anchor_and_hugs_asymmetric_content_and_drag_pockets(self):
        source = SOURCE.read_text()
        self.assertIn("readonly property real visualCenterOffset:", source)
        self.assertIn("anchors.horizontalCenterOffset: Math.round(centerModules.visualCenterOffset)", source)
        self.assertIn("readonly property bool widgetDragActive:", source)
        self.assertIn("id: beforeTrayPocket", source)
        self.assertIn("id: afterTrayPocket", source)
        self.assertIn("id: centerBeforeModules", source)
        self.assertIn("id: centerAfterModules", source)
        self.assertIn("visible: entries.length > 0 || dragTrayActive", source)
        self.assertIn("visible: centerModules.entries.length > 0 || centerModules.dragTrayActive === true", source)
        self.assertNotIn("barDragTargetZone", source)

        qml = """
import QtQuick
import QtTest

Item {
    id: bar
    width: 1000; height: 26

    Rectangle {
        id: centerIsland
        width: centerModules.visualWidth + 20
        height: 24
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.horizontalCenterOffset: Math.round(centerModules.visualCenterOffset)
        anchors.verticalCenter: parent.verticalCenter
    }

    Item {
        id: centerModules
        property bool dragTrayActive: false
        property real dragPocketWidth: 28
        property real dragPocketGap: dragTrayActive ? 4 : 0
        property real flankProgress: 0
        readonly property real restingWidth: centerBeforeModules.width + centerAnchorModules.width + centerAfterModules.width
        readonly property real beforeFlankTargetWidth: dragTrayActive ? Math.max(beforeAnchor.width, dragPocketWidth) : beforeAnchor.width
        readonly property real afterFlankTargetWidth: dragTrayActive ? Math.max(afterAnchor.width, dragPocketWidth) : afterAnchor.width
        readonly property real beforeFlankWidth: beforeFlankTargetWidth * flankProgress
        readonly property real afterFlankWidth: afterFlankTargetWidth * flankProgress
        readonly property real emptyCenterHalf: centerBoxZone.emptyDragPocket ? dragPocketWidth / 2 : 0
        readonly property real beforeGapWidth: beforeFlankWidth > 0 ? dragPocketGap * flankProgress : 0
        readonly property real afterGapWidth: afterFlankWidth > 0 ? dragPocketGap * flankProgress : 0
        readonly property real visualLeftExtent: centerAnchorModules.width / 2 + centerBeforeModules.width + emptyCenterHalf + beforeFlankWidth + beforeGapWidth
        readonly property real visualRightExtent: centerAnchorModules.width / 2 + centerAfterModules.width + emptyCenterHalf + afterFlankWidth + afterGapWidth
        readonly property real visualWidth: visualLeftExtent + visualRightExtent
        readonly property real visualCenterOffset: (visualRightExtent - visualLeftExtent) / 2

        visible: restingWidth > 0 || beforeAnchor.width > 0 || afterAnchor.width > 0 || dragTrayActive
        width: restingWidth > 0 ? restingWidth : (beforeFlankWidth + afterFlankWidth + (centerBoxZone.emptyDragPocket ? dragPocketWidth : 0))
        height: Math.max(beforeAnchor.height, centerBeforeModules.height, centerAnchorModules.height, centerAfterModules.height, afterAnchor.height, dragTrayActive ? 26 : 0)
        anchors.centerIn: parent

        Item {
            id: centerBoxZone
            readonly property bool emptyDragPocket: centerModules.dragTrayActive && centerModules.restingWidth <= 0
            x: emptyDragPocket ? Math.round((parent.width - width) / 2) : (centerAnchorModules.x - centerBeforeModules.width)
            width: emptyDragPocket ? centerModules.dragPocketWidth : centerModules.restingWidth
            height: parent.height
            anchors.verticalCenter: parent.verticalCenter
        }

        Item {
            id: beforeFlank
            anchors.right: centerBoxZone.left
            anchors.rightMargin: centerModules.dragPocketGap * centerModules.flankProgress
            anchors.verticalCenter: parent.verticalCenter
            width: centerModules.beforeFlankWidth
            height: parent.height
            Item { id: beforeAnchor; width: 0; height: 24; anchors.right: parent.right }
        }

        Item {
            id: centerBeforeModules
            width: 0; height: 24
            anchors.right: centerAnchorModules.left
            anchors.verticalCenter: parent.verticalCenter
        }

        Item {
            id: centerAnchorModules
            width: 100; height: 24
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
        }

        Item {
            id: centerAfterModules
            width: 40; height: 24
            anchors.left: centerAnchorModules.right
            anchors.verticalCenter: parent.verticalCenter
        }

        Item {
            id: afterFlank
            anchors.left: centerBoxZone.right
            anchors.leftMargin: centerModules.dragPocketGap * centerModules.flankProgress
            anchors.verticalCenter: parent.verticalCenter
            width: centerModules.afterFlankWidth
            height: parent.height
            Item { id: afterAnchor; width: 80; height: 24; anchors.left: parent.left }
        }
    }

    TestCase {
        name: "TightCenterIsland"
        when: windowShown
        function test_anchor_stays_centered_and_pill_hugs_tightly() {
            // Resting: anchor [450, 550] centered at 500, centerAfter [550, 590], tight pill [440, 600]
            var anchorX0 = centerAnchorModules.mapToItem(bar, 0, 0).x
            var afterCenterX0 = centerAfterModules.mapToItem(bar, 0, 0).x
            compare(anchorX0, 450)
            compare(anchorX0 + centerAnchorModules.width / 2, 500)
            compare(afterCenterX0, 550)
            compare(centerIsland.x, 440)
            compare(centerIsland.x + centerIsland.width, 600)

            // Hover with unequal flanks (before=20, after=80): zero dead padding, anchor unmoved
            beforeAnchor.width = 20
            centerModules.flankProgress = 1
            compare(centerAnchorModules.mapToItem(bar, 0, 0).x, anchorX0)
            compare(centerAfterModules.mapToItem(bar, 0, 0).x, afterCenterX0)
            compare(centerIsland.x, 420)
            compare(centerIsland.x + centerIsland.width, 680)

            // Drag with empty beforeAnchor still opens a 28px drop pocket + 4px gap on the left
            beforeAnchor.width = 0
            centerModules.dragTrayActive = true
            compare(beforeFlank.width, 28)
            compare(centerAnchorModules.mapToItem(bar, 0, 0).x, anchorX0)
            compare(beforeFlank.mapToItem(bar, 0, 0).x, 450 - 4 - 28)
            compare(centerIsland.x, 450 - 4 - 28 - 10)
            compare(centerIsland.x + centerIsland.width, 590 + 4 + 80 + 10)

            // Completely empty center island still opens all 3 hit-testable pockets during drag
            centerModules.dragTrayActive = false
            centerAnchorModules.width = 0; centerAnchorModules.height = 0
            centerAfterModules.width = 0; centerAfterModules.height = 0
            afterAnchor.width = 0; afterAnchor.height = 0
            beforeAnchor.height = 0
            compare(centerModules.visible, false)
            centerModules.dragTrayActive = true
            compare(centerModules.visible, true)
            verify(centerModules.width > 0)
            verify(centerModules.height > 0)
            verify(beforeFlank.width > 0 && beforeFlank.height > 0)
            verify(centerBoxZone.width > 0 && centerBoxZone.height > 0)
            verify(afterFlank.width > 0 && afterFlank.height > 0)
        }
    }
}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_tight_center_island.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_empty_tray_reveals_and_opens_drop_pocket_during_widget_drag(self):
        source = SOURCE.read_text()
        self.assertIn("readonly property bool traySectionDragActive: !!barDragSource && !barDragSource.hostsTraySection", source)
        self.assertIn("id: trayDropPocket", source)
        self.assertIn("tray: intoTraySection ? traySectionZoneRect(traySlot) : null", source)
        zone_fn = extract_qml_function(source, "function traySectionZoneRect(traySlot)")
        rect_fn = extract_qml_function(source, "function zoneRectInScene(item)")

        qml = f"""
import QtQuick
import QtTest

Item {{
    id: root
    width: 600; height: 40
    property bool vertical: false
    property int barSize: 26
    property var barDragSource: null
    property var barDragWindow: null
    property string barDragTargetRegion: ""
    readonly property bool traySectionDragActive: !!barDragSource && !barDragSource.hostsTraySection
    property var trayEntries: []

    function slotWindow(slot) {{ return slot ? slot.winRef : null }}
    function sameWindow(a, b) {{ return !!a && a === b }}
    {rect_fn}
    {zone_fn}

    QtObject {{ id: winA }}
    QtObject {{ id: winB }}

    Component {{
        id: traySectionComponent
        Item {{
            id: traySectionRoot
            property var hostSlot: null
            readonly property var hostWindow: hostSlot ? root.slotWindow(hostSlot) : null
            readonly property bool dragActive: root.traySectionDragActive && root.sameWindow(root.barDragWindow, hostWindow)
            readonly property real dragPocketExtent: 27
            readonly property real contentWidth: traySectionList.width
            readonly property real contentHeight: traySectionList.height
            readonly property bool hasExtent: contentWidth > 0 || contentHeight > 0 || dragActive

            implicitWidth: root.vertical
                ? (hasExtent ? root.barSize : 0)
                : (dragActive ? Math.max(contentWidth, dragPocketExtent) : contentWidth)
            implicitHeight: root.vertical
                ? (dragActive ? Math.max(contentHeight, dragPocketExtent) : contentHeight)
                : (hasExtent ? root.barSize : 0)
            width: implicitWidth
            height: implicitHeight

            Rectangle {{
                id: trayDropPocket
                objectName: "trayDropPocket"
                visible: traySectionRoot.dragActive
                anchors.fill: parent
            }}

            Loader {{
                id: traySectionList
                active: root.trayEntries.length > 0
                visible: root.trayEntries.length > 0
                width: item ? item.implicitWidth : 0
                height: item ? item.implicitHeight : 0
                anchors.centerIn: parent
                sourceComponent: Item {{
                    implicitWidth: 32
                    implicitHeight: 26
                }}
            }}
        }}
    }}

    // Mirrors /usr/share/omarchy/shell/plugins/bar/widgets/Tray.qml's empty-tray lifecycle.
    component FakeTraySlot: Item {{
        id: slot
        property var winRef: null
        readonly property bool hostsTraySection: true
        readonly property var activeItem: trayWidget
        implicitWidth: trayWidget.visible ? trayWidget.implicitWidth : 0
        implicitHeight: trayWidget.visible ? trayWidget.implicitHeight : 0
        width: implicitWidth
        height: implicitHeight

        Item {{
            id: trayWidget
            property Item sectionHost: sectionArea
            readonly property bool barDragging: root.traySectionDragActive === true
            readonly property int sectionCount: root.trayEntries.length
            readonly property bool hasDrawer: sectionCount > 0 || barDragging
            readonly property real sectionExtent: sectionHost ? sectionHost.implicitWidth : 0
            readonly property real drawerExtent: sectionExtent
            readonly property real revealExtent: hasDrawer ? drawerExtent : 0
            readonly property var sectionShown: hasDrawer && revealExtent > 0
                ? ({{ x: 27, y: 0, width: revealExtent, height: root.barSize }})
                : null

            visible: hasDrawer
            implicitWidth: hasDrawer ? 27 + revealExtent : 0
            implicitHeight: root.barSize
            width: implicitWidth
            height: implicitHeight

            Item {{
                id: sectionArea
                x: 27
                implicitWidth: childrenRect.width
                implicitHeight: childrenRect.height
            }}
        }}

        Loader {{
            id: traySectionLoader
            parent: trayWidget.sectionHost
            active: !!trayWidget.sectionHost
            sourceComponent: traySectionComponent
        }}

        Binding {{
            target: traySectionLoader.item
            property: "hostSlot"
            when: !!traySectionLoader.item
            value: slot
        }}
    }}

    FakeTraySlot {{ id: traySlotA; winRef: winA; x: 400; y: 0 }}
    FakeTraySlot {{ id: traySlotB; winRef: winB; x: 400; y: 0 }}

    Item {{
        id: audioSlotA
        property var winRef: winA
        readonly property bool hostsTraySection: false
    }}

    TestCase {{
        name: "EmptyTrayDragDrop"
        when: windowShown
        function test_empty_tray_drag_lifecycle() {{
            // At rest with empty tray: hidden, zero width, no drop zone
            compare(traySlotA.activeItem.visible, false)
            compare(traySlotA.width, 0)
            compare(traySlotA.activeItem.sectionHost.implicitWidth, 0)
            compare(root.traySectionZoneRect(traySlotA), null)

            // Dragging a non-tray widget on winA reveals the tray and opens the drop pocket on winA only
            root.barDragWindow = winA
            root.barDragSource = audioSlotA
            compare(root.traySectionDragActive, true)
            compare(traySlotA.activeItem.visible, true)
            compare(traySlotA.activeItem.sectionHost.implicitWidth, 27)
            compare(traySlotA.width, 54)
            var zoneA = root.traySectionZoneRect(traySlotA)
            verify(zoneA !== null)
            compare(zoneA.x, 427)
            compare(zoneA.width, 27)
            compare(zoneA.height, 26)
            // Other monitor does not open a drag pocket
            compare(traySlotB.activeItem.sectionHost.implicitWidth, 0)
            compare(root.traySectionZoneRect(traySlotB), null)

            // Dragging the tray itself must NOT activate traySectionDragActive
            root.barDragSource = traySlotA
            compare(root.traySectionDragActive, false)
            compare(traySlotA.activeItem.visible, false)
            compare(traySlotA.width, 0)
            compare(root.traySectionZoneRect(traySlotA), null)

            // Ending drag cleanly hides the empty tray again
            root.barDragSource = null
            root.barDragWindow = null
            compare(traySlotA.activeItem.visible, false)
            compare(traySlotA.activeItem.sectionHost.implicitWidth, 0)

            // Adding an entry to layout.tray later must work without latching off
            root.trayEntries = [{{ id: "omarchy.audio" }}]
            compare(traySlotA.activeItem.visible, true)
            compare(traySlotA.activeItem.sectionHost.implicitWidth, 32)
            compare(traySlotA.width, 59)
        }}
    }}
}}
"""
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / "tst_empty_tray_drag.qml"
            fixture.write_text(qml)
            result = subprocess.run(
                ["/usr/lib/qt6/bin/qmltestrunner", "-input", str(fixture)],
                env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software"},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
