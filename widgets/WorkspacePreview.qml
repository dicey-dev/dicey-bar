pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "WorkspacesModel.js" as Model

// A headerless spatial map: evenly spaced glass tiles at each window's layout
// position over the dimmed wallpaper, with a centered app icon, a high-contrast
// footer, and a sliding bar-facing collar caret pointing at the previewed tile.
PopupCard {
  id: root

  required property var workspace
  required property string number
  property Item targetTile: null
  signal chosen()

  readonly property string barPos: root.bar ? root.bar.position : "top"
  readonly property bool horiz: barPos === "top" || barPos === "bottom"
  readonly property real collarSpan: Style.space(24)
  readonly property real collarRise: Style.space(6)
  readonly property real collarOverlap: 1.5
  readonly property real cardRadius: root.bar ? root.bar.dockedPopupRadius : Math.max(Style.cornerRadius, Style.space(8))
  readonly property real verticalCollarInset: horiz ? collarRise : 0
  readonly property real horizontalCollarInset: horiz ? 0 : collarRise

  triggerMode: "hover"
  padding: 0
  margin: Style.space(4)
  contentWidth: fittedContentWidth(Style.space(360) + horizontalCollarInset)
  contentHeight: fittedContentHeight(frameRoot.implicitHeight)
  BackgroundEffect.blurRegion: Region {
    item: surface
    radius: surface.radius
  }

  readonly property var bounds: Model.previewBounds(workspace ? workspace.monitor : null, Quickshell.screens, popupScreen)
  readonly property real aspect: bounds && bounds.width > 0 && bounds.height > 0 ? bounds.width / bounds.height : 1
  readonly property var frames: workspace && workspace.monitor ? Model.previewFrames(workspace.toplevels.values, bounds) : []
  // Most recently focused window on this workspace; the topmost frame otherwise.
  readonly property var primary: {
    if (!frames.length) return null
    return frames.reduce((best, frame) => frame.rank <= best.rank ? frame : best).window
  }
  property var hoveredWindow: null
  readonly property var activeWindow: hoveredWindow || primary
  readonly property var activeApp: activeWindow ? resolve(activeWindow) : null
  readonly property string activeTitle: {
    if (!activeWindow) return ""
    const title = String(activeWindow.title || "").trim()
    return title && activeApp && title !== activeApp.name ? title : ""
  }
  readonly property bool current: !!workspace && workspace.active
  readonly property color ink: Commons.Color.bar.text
  readonly property color tint: Commons.Color.bar.background
  // Outer PopupCard chrome stays clear so the collar caret can rise outside
  // the inner card without an enclosing frame or clipped edge.
  readonly property color glassSurface: "transparent"
  // Lifted near-opaque surface + luminous hairline keep the card boundary and
  // footer text legible over dark or bright windows alike.
  readonly property color cardSurface: Qt.tint(Qt.rgba(tint.r, tint.g, tint.b, 0.96), Qt.rgba(ink.r, ink.g, ink.b, 0.07))
  readonly property color cardBorderColor: Qt.rgba(ink.r, ink.g, ink.b, 0.24)
  readonly property color caretBorderColor: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.78)

  property bool animateCaret: false
  property int caretEpoch: 0
  property var _trackedItems: []

  function bumpCaret() {
    caretEpoch += 1
  }

  function disconnectTracked() {
    const items = _trackedItems || []
    for (let i = 0; i < items.length; ++i) {
      const item = items[i]
      if (!item) continue
      try {
        item.xChanged.disconnect(bumpCaret)
        item.yChanged.disconnect(bumpCaret)
        item.widthChanged.disconnect(bumpCaret)
        item.heightChanged.disconnect(bumpCaret)
      } catch (e) {
      }
    }
    _trackedItems = []
  }

  function syncTrackedAncestors() {
    disconnectTracked()
    if ((!root.open && !root.visible) || !root.anchorItem) return
    const stop = root.anchorWindow ? root.anchorWindow.contentItem : null
    const seen = []
    function walk(start, boundary) {
      let cur = start
      for (let hops = 0; cur && cur !== boundary && hops < 16; ++hops) {
        if (seen.indexOf(cur) === -1) {
          seen.push(cur)
          cur.xChanged.connect(bumpCaret)
          cur.yChanged.connect(bumpCaret)
          cur.widthChanged.connect(bumpCaret)
          cur.heightChanged.connect(bumpCaret)
        }
        cur = cur.parent
      }
    }
    if (root.targetTile) walk(root.targetTile, root.anchorItem)
    walk(root.anchorItem, stop)
    _trackedItems = seen
    bumpCaret()
  }

  readonly property real targetCaret: {
    void root.caretEpoch
    void Commons.I18n.rightToLeft
    if (!root.open && !root.visible) return 0
    const edgeLen = horiz ? surface.width : surface.height
    if (!(edgeLen > 0)) return 0
    const win = root.anchorWindow
    const anchor = root.anchorItem
    if (!win || !win.contentItem || !anchor) return edgeLen / 2
    const origin = win.contentItem.mapFromItem(anchor, 0, 0)
    const tile = root.targetTile
    const tileCenter = tile
      ? (horiz ? anchor.mapFromItem(tile, tile.width / 2, 0).x : anchor.mapFromItem(tile, 0, tile.height / 2).y)
      : (horiz ? anchor.width / 2 : anchor.height / 2)
    return Model.caretOffset(
      horiz ? origin.x : origin.y,
      horiz ? anchor.width : anchor.height,
      tileCenter,
      horiz ? root.contentWidth : root.contentHeight,
      horiz ? win.width : win.height,
      root.margin,
      surface.radius,
      root.collarSpan
    )
  }
  property real caretCenter: targetCaret
  Behavior on caretCenter {
    enabled: !Style.reduceMotion && root.animateCaret
    NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
  }

  onWorkspaceChanged: hoveredWindow = null
  onAnchorItemChanged: syncTrackedAncestors()
  onAnchorWindowChanged: syncTrackedAncestors()
  onTargetTileChanged: syncTrackedAncestors()
  onBarPosChanged: bumpCaret()
  onOpenChanged: {
    if (!open) animateCaret = false
    else Qt.callLater(function() { if (root.open) root.animateCaret = true })
    syncTrackedAncestors()
  }
  onVisibleChanged: {
    if (!visible) {
      hoveredWindow = null
      animateCaret = false
    }
    syncTrackedAncestors()
  }
  Component.onCompleted: syncTrackedAncestors()
  Component.onDestruction: disconnectTracked()

  property var _appCache: ({})
  property int _appCacheSize: 0

  // Use the same theme index and fallback as the Omarchy dock, memoized by
  // candidate IDs so hovering across tiles avoids repeated heuristic lookups.
  function resolve(win) {
    const ids = Model.appCandidates(win)
    const key = ids.join("|")
    if (key && Object.prototype.hasOwnProperty.call(_appCache, key)) return _appCache[key]
    let entry = null
    for (let i = 0; !entry && i < ids.length; ++i)
      entry = DesktopEntries.heuristicLookup(ids[i])
    const icons = entry && entry.icon ? [entry.icon, ...ids] : ids
    const library = root.bar?.shell?.appLibrary
    const icon = library ? library.iconSource(icons) : Quickshell.iconPath(icons[0] || "", "application-x-executable")
    const resolved = {icon: icon, name: entry?.name || ids[0] || ""}
    if (key) {
      if (_appCacheSize > 128) {
        _appCache = {}
        _appCacheSize = 0
      }
      _appCache[key] = resolved
      _appCacheSize += 1
    }
    return resolved
  }

  component Caption: Text {
    textFormat: Text.PlainText
    color: root.ink
    font.family: Style.font.family
    font.pixelSize: Style.font.bodySmall
    elide: Text.ElideRight
    maximumLineCount: 1
  }

  Item {
    id: frameRoot
    width: parent.width
    implicitHeight: surface.height + root.verticalCollarInset
    height: implicitHeight
    // Keep physical screen alignment for the sliding caret in RTL locales.
    LayoutMirroring.enabled: false

    BorderSurface {
      id: surface
      x: root.barPos === "left" ? root.collarRise : 0
      y: root.barPos === "top" ? root.collarRise : 0
      width: Math.max(0, frameRoot.width - root.horizontalCollarInset)
      height: column.implicitHeight + contentTopInset + contentBottomInset
      radius: root.cardRadius
      color: root.cardSurface
      borderSpec: Border.flat(root.cardBorderColor, 1)

      Column {
        id: column
        x: surface.contentLeftInset
        y: surface.contentTopInset
        width: Math.max(0, surface.width - surface.contentLeftInset - surface.contentRightInset)
        topPadding: Style.space(8)

        Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

        ClippingRectangle {
          id: desktop
          anchors.horizontalCenter: parent.horizontalCenter
          readonly property real maxHeight: Util.clamp(root.availableCardHeight - root.verticalContentInset
            - root.verticalCollarInset - surface.contentTopInset - surface.contentBottomInset
            - column.topPadding - footer.height, 0, Style.space(270))
          readonly property var rects: Model.tileRects(root.frames, width, height, Style.space(6))
          width: Math.min(parent.width - Style.space(16), Math.floor(maxHeight * root.aspect))
          height: Math.round(width / root.aspect)
          radius: Style.space(10)
          color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.06)
          LayoutMirroring.enabled: false

          Image {
            id: wallpaperImage
            objectName: "workspacePreviewWallpaper"
            anchors.fill: parent
            readonly property string wallpaperUrl: root.bar ? "file://" + root.bar.stateHome + "/omarchy/current/background" : ""
            readonly property int bgRevision: root.bar && "backgroundRevision" in root.bar ? root.bar.backgroundRevision : 0
            property bool _reloading: false
            source: _reloading ? "" : wallpaperUrl
            sourceSize: Qt.size(Math.max(1, Math.round(Style.space(360) * 2)), Math.max(1, Math.round(Style.space(270) * 2)))
            asynchronous: true
            cache: false
            fillMode: Image.PreserveAspectCrop

            function reloadWallpaper() {
              if (!wallpaperUrl) return
              _reloading = true
              Qt.callLater(function() { wallpaperImage._reloading = false })
            }

            onBgRevisionChanged: reloadWallpaper()

            Connections {
              target: root
              function onTintChanged() { wallpaperImage.reloadWallpaper() }
            }
          }

          Rectangle {
            anchors.fill: parent
            color: Qt.rgba(root.tint.r, root.tint.g, root.tint.b, 0.50)
          }

          Rectangle {
            anchors.centerIn: parent
            visible: !root.frames.length
            width: Style.space(40)
            height: width
            radius: Style.space(10)
            color: Qt.tint(Qt.rgba(root.tint.r, root.tint.g, root.tint.b, 0.78),
              Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.10))

            Caption {
              anchors.centerIn: parent
              text: root.number
              font.pixelSize: Style.font.title
              font.weight: Font.DemiBold
              opacity: 0.90
            }
          }

          Repeater {
            model: root.frames

            Rectangle {
              id: frame
              required property var modelData
              required property int index
              readonly property var rect: desktop.rects[index] || ({x: 0, y: 0, width: 0, height: 0})
              readonly property var app: root.resolve(modelData.window)
              readonly property bool focused: modelData.window === root.primary
              readonly property bool hovered: tileHover.hovered
              readonly property bool labeled: app.name !== "" && width >= Style.space(52) && height >= Style.space(52)
              readonly property real labelHeight: labeled ? caption.implicitHeight + Style.space(4) : 0
              readonly property real iconPad: labeled ? Style.space(14) : Style.space(8)
              readonly property real iconSize: Math.floor(Util.clamp(Math.min(width, height - labelHeight) - iconPad, 0, Style.space(44)))
              readonly property color baseSurface: Qt.rgba(root.tint.r, root.tint.g, root.tint.b,
                modelData.layer === 1 ? 0.86 : focused ? 0.78 : 0.72)

              x: rect.x
              y: rect.y
              width: rect.width
              height: rect.height
              radius: Math.min(Style.space(8), Math.max(Style.space(3), Math.floor(Math.min(width, height) / 4)))
              color: focused
                ? Qt.tint(baseSurface, Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, hovered ? 0.40 : 0.30))
                : Qt.tint(baseSurface, Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                    hovered ? (modelData.layer === 1 ? 0.24 : 0.18) : (modelData.layer === 1 ? 0.15 : 0.08)))

              Behavior on color {
                enabled: !Style.reduceMotion
                ColorAnimation { duration: Style.duration(120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
              }

              HoverHandler {
                id: tileHover
                onHoveredChanged: {
                  if (hovered) root.hoveredWindow = frame.modelData.window
                  else if (root.hoveredWindow === frame.modelData.window) root.hoveredWindow = null
                }
              }

              Column {
                anchors.centerIn: parent
                width: Math.max(0, parent.width - Style.space(8))
                spacing: Style.space(4)

                Image {
                  anchors.horizontalCenter: parent.horizontalCenter
                  visible: frame.iconSize >= Style.space(12)
                  source: frame.app.icon
                  width: frame.iconSize
                  height: width
                  sourceSize: Qt.size(Style.space(88), Style.space(88))
                  asynchronous: true
                  fillMode: Image.PreserveAspectFit
                  smooth: true
                  opacity: frame.focused || frame.hovered ? 1 : 0.9
                }

                Caption {
                  id: caption
                  width: parent.width
                  visible: frame.labeled
                  horizontalAlignment: Text.AlignHCenter
                  text: frame.app.name
                  font.pixelSize: frame.width < Style.space(100) ? Style.font.bodySmall : Style.font.body
                  font.weight: frame.focused ? Font.DemiBold : Font.Normal
                  opacity: frame.focused || frame.hovered ? 1 : 0.9
                }
              }
            }
          }
        }

        RowLayout {
          id: footer
          anchors.horizontalCenter: parent.horizontalCenter
          width: parent.width - Style.space(16)
          height: implicitHeight + Style.space(16)
          spacing: Style.space(6)
          LayoutMirroring.enabled: Commons.I18n.rightToLeft
          LayoutMirroring.childrenInherit: true

          Image {
            visible: !!root.activeApp
            source: root.activeApp ? root.activeApp.icon : ""
            Layout.preferredWidth: Style.space(15)
            Layout.preferredHeight: Style.space(15)
            sourceSize: Qt.size(Style.space(30), Style.space(30))
            asynchronous: true
            fillMode: Image.PreserveAspectFit
            smooth: true
          }

          Caption {
            visible: !!root.activeApp && root.activeApp.name !== ""
            Layout.fillWidth: root.activeTitle === ""
            Layout.maximumWidth: root.activeTitle === "" ? Number.POSITIVE_INFINITY : footer.width * 0.46
            text: root.activeApp ? root.activeApp.name : ""
            font.pixelSize: Style.font.bodySmall
            font.weight: Font.DemiBold
          }

          Caption {
            visible: root.activeTitle !== "" || !root.activeApp || root.activeApp.name === ""
            Layout.fillWidth: true
            text: root.activeWindow ? (root.activeTitle || String(root.activeWindow.title || "")) : strings.t("preview.empty")
            opacity: 0.88
            font.pixelSize: Style.font.bodySmall
          }

          Caption {
            text: root.current ? strings.t("preview.current") : strings.t("preview.switch")
            opacity: 0.86
            font.pixelSize: Style.font.caption
          }
        }
      }

      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.chosen()
      }
    }

    // Smooth cubic collar caret reaching from the card's bar-facing edge
    // toward the previewed workspace pill, sliding cleanly on hover or scroll.
    Shape {
      id: collar
      readonly property real span: root.collarSpan
      readonly property real rise: root.collarRise
      readonly property real overlap: root.collarOverlap
      readonly property real edgeLen: root.horiz ? surface.width : surface.height

      visible: edgeLen >= surface.radius * 2 + span + 4
      z: 2
      width: span
      height: rise + overlap
      preferredRendererType: Shape.CurveRenderer
      x: {
        if (root.horiz) return surface.x + root.caretCenter - span / 2
        if (root.barPos === "left") return surface.x + (overlap - rise) / 2 - span / 2
        return surface.x + surface.width + (rise - overlap) / 2 - span / 2
      }
      y: {
        if (root.barPos === "top") return surface.y - rise
        if (root.barPos === "bottom") return surface.y + surface.height - overlap
        return surface.y + root.caretCenter - (rise + overlap) / 2
      }
      rotation: root.barPos === "bottom" ? 180 : (root.barPos === "left" ? -90 : (root.barPos === "right" ? 90 : 0))

      // Fill masks the card's 1px border directly under the caret so the
      // outline bends continuously up into the peak without a base seam.
      ShapePath {
        strokeWidth: 0
        fillColor: root.cardSurface
        startX: 0
        startY: collar.rise + collar.overlap
        PathLine { x: 0; y: collar.rise + 0.5 }
        PathCubic {
          control1X: collar.span * 0.25; control1Y: collar.rise + 0.5
          control2X: collar.span * 0.375; control2Y: 0.6
          x: collar.span * 0.5; y: 0.6
        }
        PathCubic {
          control1X: collar.span * 0.625; control1Y: 0.6
          control2X: collar.span * 0.75; control2Y: collar.rise + 0.5
          x: collar.span; y: collar.rise + 0.5
        }
        PathLine { x: collar.span; y: collar.rise + collar.overlap }
        PathLine { x: 0; y: collar.rise + collar.overlap }
      }

      ShapePath {
        strokeWidth: 1.25
        strokeColor: root.caretBorderColor
        fillColor: "transparent"
        capStyle: ShapePath.FlatCap
        startX: 0
        startY: collar.rise + 0.5
        PathCubic {
          control1X: collar.span * 0.25; control1Y: collar.rise + 0.5
          control2X: collar.span * 0.375; control2Y: 0.6
          x: collar.span * 0.5; y: 0.6
        }
        PathCubic {
          control1X: collar.span * 0.625; control1Y: 0.6
          control2X: collar.span * 0.75; control2Y: collar.rise + 0.5
          x: collar.span; y: collar.rise + 0.5
        }
      }
    }
  }
}
