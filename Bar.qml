import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BarModel.js" as BarModel
import "NotificationIslandModel.js" as IslandModel
import "displays" as Displays
import "notifications" as Notifications
import "widgets" as Widgets

Item {
  id: root

  // The omarchy-shell host injects omarchyPath from OMARCHY_PATH.
  // Third-party bars are created by an asynchronous Loader and receive these
  // values immediately afterward from omarchy-shell. They cannot be `required`
  // here: QML validates required properties before Loader.onLoaded can inject
  // them, which prevents the bar from starting after a shell restart.
  property string omarchyPath: ""
  // Injected by the host shell so bar slots can resolve enabled widgets.
  property var barWidgetRegistry: null
  // Injected by the host shell every time shell.json is reloaded. Holds the
  // `bar:` subtree: position, centerAnchor, layout. The host owns file IO;
  // the bar just renders whatever it's handed. The bar font follows the
  // OS-level fontconfig monospace binding — it is not stored in shell.json.
  property var barConfig: ({})
  // Injected by the host shell. Used for shell-wide actions such as opening
  // settings and persisting inline widget state.
  property var shell: null
  // Third-party bars receive their host context just after the asynchronous
  // Loader constructs them. Do not create module slots until then: otherwise
  // they resolve against an empty registry once and reserve blank bar space.
  readonly property bool hostReady: omarchyPath !== "" && barWidgetRegistry !== null
    && Util.isPlainObject(barConfig) && Object.keys(barConfig).length > 0
  // Manifest for the active bar option. Present for custom bars and useful for
  // diagnostics; the built-in bar does not otherwise need it.
  property var manifest: null
  // Mirrors the on-disk `bar-off` flag so the user can hide the bar without
  // killing the entire shell. Hidden panels stay mapped but park off-screen
  // without an exclusion zone; updated by the FileView watcher further down.
  property bool barHidden: false
  property string home: Quickshell.env("HOME")
  property string stateHome: home + "/.local/state"
  property string omarchyConfigDir: home + "/.config/omarchy"
  property var fallbackBarConfig: ({
    position: "top",
    transparent: false,
    centerAnchor: "omarchy.clock",
    layout: { left: [], centerBegin: [], center: [], centerEnd: [], right: [], tray: [] }
  })
  property var layoutConfig: fallbackBarConfig.layout
  property string centerAnchor: ""
  property bool requestedTransparent: false
  property bool useTransparentForeground: false
  property bool transparent: false
  // One bar surface exists per monitor and each reports into these counts, so a
  // pointer crossing from one monitor's bar to another's stays counted however
  // the enter and leave interleave. Each BarPanel owns its own center-island
  // expansion state so hovering one monitor never expands another monitor's bar;
  // centerSectionRevealHeld stays true while any monitor's center island is
  // open so stock omarchy.indicators expands its inactive icons when revealed.
  property int barHoverCount: 0
  // True while the pointer is over any bar, widgets included.
  readonly property bool barHovered: barHoverCount > 0
  property int centerRevealHeldCount: 0
  readonly property bool centerSectionRevealHeld: centerRevealHeldCount > 0
  property bool centerHoverRevealSuppressed: false
  property int barConfigSerial: 0
  property string position: "top"
  // Resolves through fontconfig at paint time (Style.font.family defaults
  // to "monospace"), so changing the system font (via `omarchy-font-set`)
  // updates the bar without a reload.
  property string fontFamily: Style.font.family
  // Bound to the central Color singleton so the bar tracks shell.toml's
  // [bar] section. Property names kept for the rest of this file's bindings.
  property color themeForeground: Commons.Color.bar.text
  property color themeContrastForeground: Commons.Color.background
  property color transparentForeground: Commons.Color.bar.text
  property color foreground: themeForeground
  property color barForeground: useTransparentForeground ? transparentForeground : themeForeground
  property bool foregroundAnimationEnabled: true
  property color background: Commons.Color.bar.background
  // Apply translucency to island paint only. Rectangle.opacity would also
  // fade its child widgets, making bar text and icons hard to read.
  property color islandBackground: Qt.rgba(background.r, background.g, background.b, 0.95)
  property color urgent: Commons.Color.bar.active
  // Shared Docked Collar surface tokens so built-in and external popups inherit
  // the bar islands' material and subtle hairline instead of a harsh 2px frame.
  // Keep popups near-opaque (0.98) so bright windows behind large panels never
  // bleed through and hurt readability while matching the 0.95 islands' tone.
  readonly property color dockedPopupSurface: Qt.rgba(background.r, background.g, background.b, 0.98)
  readonly property color dockedPopupBorderColor: Qt.rgba(themeForeground.r, themeForeground.g, themeForeground.b, 0.16)
  readonly property color dockedIslandBorderColor: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.26)
  readonly property color dockedGlowColor: Commons.Color.accent
  readonly property var dockedPopupBorderSpec: Border.flat(dockedPopupBorderColor, 1)
  readonly property int dockedPopupGap: Style.space(3)
  readonly property int dockedPopupRadius: Math.max(Style.cornerRadius, Style.space(8))

  Behavior on barForeground { enabled: root.foregroundAnimationEnabled; ColorAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic } }
  Behavior on background { ColorAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic } }
  Behavior on urgent { ColorAnimation { duration: Style.duration(250); easing.type: Easing.OutCubic } }
  property var tooltipTarget: null
  property var pendingTooltipTarget: null
  property string tooltipText: ""
  property string pendingTooltipText: ""
  property bool tooltipShown: false
  property int tooltipRequest: 0
  property var activePopout: null
  property var barDragSource: null
  property var barDragTarget: null
  property string barDragTargetRegion: ""
  property var barDragTargetGeometry: null
  property bool barDragAfter: false
  property var barDragWindow: null
  property var barDragScreen: null
  property url barDragImageUrl: ""
  property real barDragSceneX: 0
  property real barDragSceneY: 0
  property real barDragScreenX: 0
  property real barDragScreenY: 0
  property real barDragOffsetX: 0
  property real barDragOffsetY: 0
  property bool barMoveActive: false
  property string barMoveCandidate: ""
  property var barMoveWindow: null
  property var barMoveScreen: null
  property var clickTargets: []
  property var moduleSlots: []

  function registerClickTarget(target) {
    if (!target || clickTargets.indexOf(target) !== -1) return
    var next = clickTargets.slice()
    next.push(target)
    clickTargets = next
  }

  function unregisterClickTarget(target) {
    var next = clickTargets.filter(function(item) { return item !== target })
    clickTargets = next
  }

  function registerModuleSlot(slot) {
    if (!slot || moduleSlots.indexOf(slot) !== -1) return
    var next = moduleSlots.slice()
    next.push(slot)
    moduleSlots = next
  }

  function unregisterModuleSlot(slot) {
    var next = moduleSlots.filter(function(item) { return item !== slot })
    moduleSlots = next
  }

  function debugBarGeometry() {
    var out = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      var point = { x: slot.x, y: slot.y }
      try {
        point = slot.mapToItem(null, 0, 0)
      } catch (e) {
      }
      out.push({
        id: slot.moduleName,
        section: slot.region,
        x: Math.round(point.x),
        y: Math.round(point.y),
        width: Math.round(slot.width),
        height: Math.round(slot.height),
        visible: slot.visible === true && slot.width > 0 && slot.height > 0,
        itemVisible: slot.activeItem.visible === true,
        itemWidth: Math.round(slot.activeItem.implicitWidth || 0),
        itemHeight: Math.round(slot.activeItem.implicitHeight || 0)
      })
    }
    return out
  }

  function targetWindow(target) {
    return target && target.QsWindow ? target.QsWindow.window : null
  }

  function targetBelongsToWindow(target, window) {
    return !!target && !!window && targetWindow(target) === window
  }

  function slotWindow(slot) {
    if (!slot) return null
    return targetWindow(slot.activeItem) || targetWindow(slot)
  }

  function sameWindow(left, right) {
    if (!left || !right) return false
    if (left === right) return true
    return !!left.screen && !!right.screen && !!left.screen.name && !!right.screen.name && left.screen.name === right.screen.name
  }

  function targetTooltipHovered(target) {
    return !!target && target.visible !== false && target.opacity !== 0 && target.tooltipHovered === true
  }

  function clearTooltip() {
    tooltipTimer.stop()
    pendingTooltipTarget = null
    pendingTooltipText = ""
    tooltipTarget = null
    tooltipText = ""
    tooltipShown = false
  }

  function clearBarDrag() {
    barDragSource = null
    barDragWindow = null
    barDragScreen = null
    barDragImageUrl = ""
    barDragTarget = null
    barDragTargetRegion = ""
    barDragTargetGeometry = null
    barDragAfter = false
    barDragSceneX = 0
    barDragSceneY = 0
    barDragScreenX = 0
    barDragScreenY = 0
    barDragOffsetX = 0
    barDragOffsetY = 0
  }

  function windowScreenPoint(scenePoint, window) {
    var x = scenePoint ? scenePoint.x : 0
    var y = scenePoint ? scenePoint.y : 0
    if (!window || !window.screen) return { x: x, y: y }

    if (root.position === "bottom")
      y += Math.max(0, window.screen.height - window.height)
    else if (root.position === "right")
      x += Math.max(0, window.screen.width - window.width)

    return { x: x, y: y }
  }

  function barDragScreenPoint(scenePoint) {
    return windowScreenPoint(scenePoint, barDragWindow)
  }

  function dropMarkerRect(drop) {
    if (!drop) return null

    var thickness = Style.spacing.xs
    if (drop.slot) {
      try {
        var slot = drop.slot
        var slotPoint = slot.mapToItem(null, 0, 0)
        var screenPoint = barDragScreenPoint(slotPoint)
        if (vertical) {
          return {
            x: screenPoint.x,
            y: screenPoint.y + (drop.after ? slot.height : 0) - thickness / 2,
            width: slot.width,
            height: thickness
          }
        }

        return {
          x: screenPoint.x + (drop.after ? slot.width : 0) - thickness / 2,
          y: screenPoint.y,
          width: thickness,
          height: slot.height
        }
      } catch (e) {
        return null
      }
    }

    if (drop.rect) {
      var rect = drop.rect
      var zoneScreen = barDragScreenPoint({ x: rect.x, y: rect.y })
      if (vertical) {
        return {
          x: zoneScreen.x,
          y: zoneScreen.y + rect.height / 2 - thickness / 2,
          width: rect.width,
          height: thickness
        }
      }

      return {
        x: zoneScreen.x + rect.width / 2 - thickness / 2,
        y: zoneScreen.y,
        width: thickness,
        height: rect.height
      }
    }

    return null
  }

  // Split the screen along its diagonals (in normalized space, so widescreens
  // don't bias toward left/right): whichever triangle holds the cursor names
  // the candidate edge.
  function nearestScreenEdge(point, screen) {
    var nx = screen.width > 0 ? Util.clamp(point.x / screen.width, 0, 1) : 0.5
    var ny = screen.height > 0 ? Util.clamp(point.y / screen.height, 0, 1) : 0.5

    var edge = "top"
    var best = ny
    if (1 - ny < best) { edge = "bottom"; best = 1 - ny }
    if (nx < best) { edge = "left"; best = nx }
    if (1 - nx < best) { edge = "right"; best = 1 - nx }
    return edge
  }

  function beginBarMove(window) {
    barMoveWindow = window
    barMoveScreen = window ? window.screen : null
    barMoveCandidate = position
    barMoveActive = true
  }

  function updateBarMove(screenPoint) {
    if (!barMoveActive || !barMoveScreen) return
    barMoveCandidate = nearestScreenEdge(screenPoint, barMoveScreen)
  }

  function clearBarMove() {
    barMoveActive = false
    barMoveCandidate = ""
    barMoveWindow = null
    barMoveScreen = null
  }

  function finishBarMove() {
    var edge = barMoveCandidate
    if (!barMoveActive || !edge || edge === position) {
      clearBarMove()
      return
    }

    clearBarMove()
    setBarPosition(edge)
  }

  function setBarPosition(value) {
    var next = normalizePosition(value)
    if (root.shell && typeof root.shell.mutateShellConfig === "function") {
      root.shell.mutateShellConfig(function(config) {
        if (!Util.isPlainObject(config.bar)) config.bar = {}
        config.bar.position = next
      })
    } else {
      root.position = next
    }
  }

  function captureBarDragGhost(slot) {
    var item = slot && slot.activeItem ? slot.activeItem : null
    barDragImageUrl = ""
    if (!item || typeof item.grabToImage !== "function") return

    var grabWidth = Math.max(1, Math.ceil(item.width || item.implicitWidth || slot.width || 1))
    var grabHeight = Math.max(1, Math.ceil(item.height || item.implicitHeight || slot.height || 1))
    item.grabToImage(function(result) {
      if (root.barDragSource !== slot || !result || !result.url) return
      root.barDragImageUrl = result.url
    }, Qt.size(grabWidth, grabHeight))
  }

  Component {
    id: popoutSlideComponent
    Translate {
      objectName: "diceyPopoutSlide"
      property Item card: null
      property QtObject barRef: null
      readonly property real progress: card && card.shown !== undefined ? card.shown : 1
      readonly property real travel: Style.reduceMotion ? 0 : Style.space(8)
      readonly property string pos: barRef ? barRef.position : "top"
      x: pos === "left" ? -(1 - progress) * travel : (pos === "right" ? (1 - progress) * travel : 0)
      y: pos === "bottom" ? (1 - progress) * travel : (pos === "top" ? -(1 - progress) * travel : 0)
    }
  }

  // Live theme-reactive docked chrome for KeyboardPanel and PopupCard surfaces
  // (built-in and external plugins alike), keeping each panel's own width.
  Component {
    id: dockedChromeComponent
    Item {
      id: chrome
      objectName: "diceyDockedChrome"
      visible: false
      width: 0
      height: 0
      property var panel: null
      property Item card: null
      property QtObject barRef: null
      readonly property bool preview: panel instanceof Widgets.WorkspacePreview

      Binding {
        target: chrome.panel
        property: "gap"
        value: chrome.barRef ? chrome.barRef.dockedPopupGap : Style.space(3)
        when: chrome.panel !== null && chrome.barRef !== null && "gap" in chrome.panel
      }
      Binding {
        target: chrome.panel
        property: "borderSpec"
        value: chrome.barRef && !chrome.preview ? chrome.barRef.dockedPopupBorderSpec : Border.none()
        when: chrome.panel !== null && chrome.barRef !== null && "borderSpec" in chrome.panel
      }
      Binding {
        target: chrome.card
        property: "color"
        value: chrome.preview ? chrome.panel.glassSurface
          : chrome.barRef ? chrome.barRef.dockedPopupSurface : Commons.Color.popups.background
        when: chrome.card !== null && chrome.barRef !== null
      }
      Binding {
        target: chrome.card
        property: "radius"
        value: chrome.barRef ? chrome.barRef.dockedPopupRadius : Math.max(Style.cornerRadius, Style.space(8))
        when: chrome.card !== null && chrome.barRef !== null
      }
    }
  }

  // Soft GPU drop shadow behind KeyboardPanel cards + subtle ambient glow
  // radiating from the active icon across the docked gap onto the collar.
  Component {
    id: dockedShadowComponent
    Item {
      id: shadowHost
      objectName: "diceyDockedShadow"
      property var panel: null
      property Item card: null
      property QtObject barRef: null

      readonly property string pos: barRef ? barRef.position : (panel && panel.barPos ? panel.barPos : "top")
      readonly property bool horiz: pos === "top" || pos === "bottom"
      readonly property real shown: card && card.shown !== undefined ? card.shown : (card ? card.opacity : 0)
      readonly property real travel: Style.reduceMotion ? 0 : Style.space(8)
      readonly property real cardScale: 0.97 + 0.03 * shown
      readonly property color glowTint: barRef ? barRef.dockedGlowColor : Commons.Color.accent
      readonly property real anchorCenterX: {
        if (!panel || !card) return card ? card.x + card.width / 2 : 0
        if ("anchorScreenPos" in panel && "anchorW" in panel) return panel.anchorScreenPos.x + panel.anchorW / 2
        return card.x + (panel.growOrigin ? panel.growOrigin.x : card.width / 2)
      }
      readonly property real anchorCenterY: {
        if (!panel || !card) return card ? card.y + card.height / 2 : 0
        if ("anchorScreenPos" in panel && "anchorH" in panel) return panel.anchorScreenPos.y + panel.anchorH / 2
        return card.y + (panel.growOrigin ? panel.growOrigin.y : card.height / 2)
      }

      visible: card !== null && shown > 0.001
      opacity: card ? card.opacity : 0
      z: card ? card.z - 1 : -1
      anchors.fill: parent

      RectangularShadow {
        x: shadowHost.card ? shadowHost.card.x : 0
        y: shadowHost.card ? shadowHost.card.y : 0
        width: shadowHost.card ? shadowHost.card.width : 0
        height: shadowHost.card ? shadowHost.card.height : 0
        radius: shadowHost.card ? shadowHost.card.radius : Style.space(8)
        offset.x: shadowHost.pos === "left" ? Style.space(4) : (shadowHost.pos === "right" ? -Style.space(4) : 0)
        offset.y: shadowHost.pos === "bottom" ? -Style.space(4) : Style.space(6)
        blur: Style.space(24)
        spread: 0
        color: Qt.rgba(0, 0, 0, 0.56)
        transform: [
          Scale {
            origin.x: shadowHost.panel && shadowHost.panel.growOrigin ? shadowHost.panel.growOrigin.x : width / 2
            origin.y: shadowHost.panel && shadowHost.panel.growOrigin ? shadowHost.panel.growOrigin.y : 0
            xScale: shadowHost.cardScale
            yScale: shadowHost.cardScale
          },
          Translate {
            x: shadowHost.pos === "left" ? -(1 - shadowHost.shown) * shadowHost.travel
              : (shadowHost.pos === "right" ? (1 - shadowHost.shown) * shadowHost.travel : 0)
            y: shadowHost.pos === "bottom" ? (1 - shadowHost.shown) * shadowHost.travel
              : (shadowHost.pos === "top" ? -(1 - shadowHost.shown) * shadowHost.travel : 0)
          }
        ]
      }

      // Soft ambient accent bloom radiating from the active bar icon across
      // the docked gap so island and panel share a warm light bridge.
      RectangularShadow {
        readonly property real bloomW: shadowHost.horiz ? Style.space(56) : Style.space(4)
        readonly property real bloomH: shadowHost.horiz ? Style.space(4) : Style.space(56)
        x: shadowHost.horiz
          ? shadowHost.anchorCenterX - bloomW / 2
          : (shadowHost.pos === "left" ? (shadowHost.card ? shadowHost.card.x - Style.space(3) : 0)
             : (shadowHost.card ? shadowHost.card.x + shadowHost.card.width - Style.space(1) : 0))
        y: shadowHost.horiz
          ? (shadowHost.pos === "top" ? (shadowHost.card ? shadowHost.card.y - Style.space(3) : 0)
             : (shadowHost.card ? shadowHost.card.y + shadowHost.card.height - Style.space(1) : 0))
          : shadowHost.anchorCenterY - bloomH / 2
        width: bloomW
        height: bloomH
        radius: Math.min(width, height) / 2
        blur: Style.space(18)
        spread: Style.space(2)
        color: Qt.rgba(shadowHost.glowTint.r, shadowHost.glowTint.g, shadowHost.glowTint.b, 0.34)
      }
    }
  }

  // Smooth cubic collar caret reaching from the open KeyboardPanel's bar-facing
  // edge toward the clicked icon, tracking card geometry through opens and morphs.
  Component {
    id: dockedCollarComponent
    Item {
      id: collar
      objectName: "diceyDockedCollar"
      property var panel: null
      property Item card: null
      property QtObject barRef: null

      readonly property string pos: barRef ? barRef.position : (panel && panel.barPos ? panel.barPos : "top")
      readonly property bool horiz: pos === "top" || pos === "bottom"
      readonly property real span: Style.space(20)
      readonly property real rise: Style.space(4)
      readonly property real overlap: 1.5
      readonly property real cardRadius: card ? card.radius : Style.space(8)
      readonly property real edgeLength: card ? (horiz ? card.width : card.height) : 0
      readonly property real minCenter: cardRadius + span / 2 + 2
      readonly property real maxCenter: edgeLength - cardRadius - span / 2 - 2
      readonly property real rawCenter: {
        if (!panel || !card) return edgeLength / 2
        if ("anchorScreenPos" in panel && "anchorW" in panel && "anchorH" in panel) {
          return horiz
            ? (panel.anchorScreenPos.x + panel.anchorW / 2) - card.x
            : (panel.anchorScreenPos.y + panel.anchorH / 2) - card.y
        }
        return panel.growOrigin ? (horiz ? panel.growOrigin.x : panel.growOrigin.y) : edgeLength / 2
      }
      readonly property real clampedCenter: maxCenter >= minCenter
        ? Math.max(minCenter, Math.min(maxCenter, rawCenter))
        : edgeLength / 2
      readonly property real shown: card && card.shown !== undefined ? card.shown : (card ? card.opacity : 0)
      readonly property real travel: Style.reduceMotion ? 0 : Style.space(8)
      readonly property real cardScale: 0.97 + 0.03 * shown

      visible: card !== null && shown > 0.001 && maxCenter >= minCenter
      opacity: card ? card.opacity : 0
      z: card ? card.z + 1 : 1
      width: span
      height: rise + overlap
      x: {
        if (!card) return 0
        if (horiz) return card.x + clampedCenter - span / 2
        if (pos === "left") return card.x + (overlap - rise) / 2 - span / 2
        return card.x + card.width + (rise - overlap) / 2 - span / 2
      }
      y: {
        if (!card) return 0
        if (pos === "top") return card.y - rise
        if (pos === "bottom") return card.y + card.height - overlap
        return card.y + clampedCenter - (rise + overlap) / 2
      }
      rotation: pos === "bottom" ? 180 : (pos === "left" ? -90 : (pos === "right" ? 90 : 0))
      transform: [
        Scale {
          origin.x: collar.width / 2
          origin.y: collar.rise
          xScale: collar.cardScale
          yScale: collar.cardScale
        },
        Translate {
          x: collar.pos === "left" ? -(1 - collar.shown) * collar.travel
            : (collar.pos === "right" ? (1 - collar.shown) * collar.travel : 0)
          y: collar.pos === "bottom" ? (1 - collar.shown) * collar.travel
            : (collar.pos === "top" ? -(1 - collar.shown) * collar.travel : 0)
        }
      ]

      Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        // Fill covers the card's 1px border directly under the collar so the
        // hairline bends continuously up into the collar without a base seam.
        ShapePath {
          strokeWidth: 0
          fillColor: collar.barRef ? collar.barRef.dockedPopupSurface : Commons.Color.popups.background
          startX: 0
          startY: collar.rise + collar.overlap
          PathLine { x: 0; y: collar.rise + 0.5 }
          PathCubic {
            control1X: collar.span * 0.25; control1Y: collar.rise + 0.5
            control2X: collar.span * 0.375; control2Y: 0.5
            x: collar.span * 0.5; y: 0.5
          }
          PathCubic {
            control1X: collar.span * 0.625; control1Y: 0.5
            control2X: collar.span * 0.75; control2Y: collar.rise + 0.5
            x: collar.span; y: collar.rise + 0.5
          }
          PathLine { x: collar.span; y: collar.rise + collar.overlap }
          PathLine { x: 0; y: collar.rise + collar.overlap }
        }

        ShapePath {
          strokeWidth: 1
          strokeColor: collar.barRef
            ? Qt.rgba(collar.barRef.dockedGlowColor.r, collar.barRef.dockedGlowColor.g, collar.barRef.dockedGlowColor.b, 0.42)
            : "transparent"
          fillColor: "transparent"
          capStyle: ShapePath.FlatCap
          startX: 0
          startY: collar.rise + 0.5
          PathCubic {
            control1X: collar.span * 0.25; control1Y: collar.rise + 0.5
            control2X: collar.span * 0.375; control2Y: 0.5
            x: collar.span * 0.5; y: 0.5
          }
          PathCubic {
            control1X: collar.span * 0.625; control1Y: 0.5
            control2X: collar.span * 0.75; control2Y: collar.rise + 0.5
            x: collar.span; y: collar.rise + 0.5
          }
        }
      }
    }
  }

  function hasPopoutSlideTransform(card) {
    if (!card || !card.transform) return false
    for (var i = 0; i < card.transform.length; i++) {
      if (card.transform[i] && card.transform[i].objectName === "diceyPopoutSlide") return true
    }
    return false
  }

  function hasNamedChild(container, name) {
    if (!container) return false
    var lists = [container.data, container.resources, container.children]
    for (var l = 0; l < lists.length; l++) {
      var list = lists[l]
      if (!list || typeof list.length !== "number") continue
      for (var i = 0; i < list.length; i++) {
        if (list[i] && list[i].objectName === name) return true
      }
    }
    return false
  }

  function findPanelCard(panel) {
    if (!panel) return null
    // KeyboardPanel and PopupCard shadow QQuickWindow.contentItem with
    // `default property alias contentItem: contentHolder.children`. Walk up
    // from a child inside contentHolder (or loadedContent) to reach `card`.
    var seed = null
    if (panel.contentItem && typeof panel.contentItem.length === "number" && panel.contentItem.length > 0) {
      seed = panel.contentItem[0]
    } else if ("loadedContent" in panel && panel.loadedContent) {
      seed = panel.loadedContent
    }
    var cur = seed
    for (var hop = 0; hop < 5 && cur; hop++) {
      if ("shown" in cur && typeof cur.shown === "number") return cur
      cur = cur.parent
    }
    if (panel.contentItem && panel.contentItem.children) {
      var kids = panel.contentItem.children
      for (var i = 0; i < kids.length; i++) {
        var child = kids[i]
        if (child && "shown" in child && typeof child.shown === "number") return child
      }
    }
    return null
  }

  function attachDockedChromeToPanel(panel, isKeyboardPanel) {
    var card = findPanelCard(panel)
    var host = card ? card.parent : null
    if (!card || !host) return false
    try {
      if (!hasNamedChild(host, "diceyDockedChrome")) {
        dockedChromeComponent.createObject(host, { panel: panel, card: card, barRef: root })
      }
      if (isKeyboardPanel) {
        if ("transform" in card && !hasPopoutSlideTransform(card)) {
          var tr = popoutSlideComponent.createObject(card, { card: card, barRef: root })
          if (tr) {
            var list = []
            for (var j = 0; j < card.transform.length; j++) list.push(card.transform[j])
            list.push(tr)
            card.transform = list
          }
        }
        if (!hasNamedChild(host, "diceyDockedShadow")) {
          dockedShadowComponent.createObject(host, { panel: panel, card: card, barRef: root })
        }
        if (!hasNamedChild(host, "diceyDockedCollar")) {
          dockedCollarComponent.createObject(host, { panel: panel, card: card, barRef: root })
        }
      }
      return true
    } catch (e) {
      return false
    }
  }

  function enhancePopoutMotion(node, depth, seen) {
    if (!node || depth > 4) return false
    if (seen.indexOf(node) !== -1) return false
    seen.push(node)

    var attached = false
    try {
      // Full-screen KeyboardPanel surfaces get docked chrome, slide glide, and
      // the collar caret; tight PopupCard surfaces get docked chrome only so
      // nothing clips outside their PopupWindow bounds.
      if ("cardOrigin" in node && "growOrigin" in node && node.contentItem) {
        return attachDockedChromeToPanel(node, true)
      }
      if ("triggerMode" in node && "borderSpec" in node && node.contentItem) {
        return attachDockedChromeToPanel(node, false)
      }
      if ("item" in node && node.item && enhancePopoutMotion(node.item, depth + 1, seen)) attached = true
      var lists = [node.data, node.resources, node.children]
      for (var l = 0; l < lists.length; l++) {
        var list = lists[l]
        if (!list || typeof list.length !== "number") continue
        for (var i = 0; i < list.length; i++) {
          if (enhancePopoutMotion(list[i], depth + 1, seen)) attached = true
        }
      }
    } catch (e) {
    }
    return attached
  }

  function activePopoutIslandRegion(window) {
    var owner = activePopout
    if (!owner || !window) return ""
    var slots = moduleSlots
    for (var i = 0; i < slots.length; i++) {
      var slot = slots[i]
      if (!slot || slot.activeItem !== owner) continue
      if (!sameWindow(slotWindow(slot), window)) continue
      var reg = slot.region
      if (reg === "tray") {
        for (var j = 0; j < slots.length; j++) {
          var host = slots[j]
          if (host && host.hostsTraySection && sameWindow(slotWindow(host), window)) {
            reg = host.region
            break
          }
        }
      }
      if (reg === "centerBegin" || reg === "centerEnd") return "center"
      return reg
    }
    return ""
  }

  function centerFlankOwnerWindow(owner) {
    if (!owner) return null
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || slot.activeItem !== owner) continue
      var isFlank = slot.region === "centerBegin" || slot.region === "centerEnd"
      return isFlank ? slotWindow(slot) : null
    }
    return null
  }

  property var _enhancedPopouts: []

  function requestPopout(owner) {
    if (activePopout === owner) return
    if (activePopout) {
      if ("closeForPopoutSwitch" in activePopout) activePopout.closeForPopoutSwitch()
      else if ("close" in activePopout) activePopout.close()
    }
    activePopout = owner
    if (owner && _enhancedPopouts.indexOf(owner) === -1) {
      if (enhancePopoutMotion(owner, 0, [])) {
        var next = _enhancedPopouts.filter(function(item) { return !!item })
        next.push(owner)
        _enhancedPopouts = next
      }
    }
  }

  function releasePopout(owner) {
    if (activePopout === owner) activePopout = null
  }

  // Where the open panel's card stands, and in which section of the bar, so
  // a panel taking over in the same section can start its card from there.
  property var popoutCard: null

  // The section a panel's widget sits in, the center island's pieces counted
  // as one, as keyboard switching between panels counts them.
  function popoutSectionOf(owner) {
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) return BarModel.navigationRegions(slot.region).join(" ")
    }
    return ""
  }

  // Reported by the open panel. Only a screen name and four numbers are kept,
  // whoever reports them; the section comes from the bar's own layout.
  function notePopoutCard(card) {
    popoutCard = card ? { screen: String(card.screen || ""), section: popoutSectionOf(activePopout),
                          x: Number(card.x) || 0, y: Number(card.y) || 0,
                          width: Number(card.width) || 0, height: Number(card.height) || 0 } : null
  }

  // The last card, copied, for a panel taking over in the same section: one
  // switching across the bar opens fresh instead of flying the card over it.
  function popoutCardFor(owner) {
    var card = popoutCard
    if (!card || !card.section || card.section !== popoutSectionOf(owner)) return null
    return { screen: card.screen, x: card.x, y: card.y, width: card.width, height: card.height }
  }

  // A widget is being dragged that could go into the tray section, so the
  // tray's drawer opens (and appears even when the tray is empty) to show where.
  readonly property bool traySectionDragActive: !!barDragSource && !barDragSource.hostsTraySection

  // An open panel from a widget in the tray section keeps the tray's drawer
  // open, so the panel's widget stays on screen under it.
  readonly property bool traySectionPopoutOpen: {
    var owner = activePopout
    if (!owner) return false
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) return slot.region === "tray"
    }
    return false
  }

  readonly property bool vertical: position === "left" || position === "right"
  readonly property int barSize: vertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal
  // Separate the floating islands from the top edge, matching the old Waybar
  // treatment without affecting bars placed on other edges.
  readonly property int topIslandMargin: Style.space(5)

  // Reported to KeyboardPanel and PopupCard so menus anchor cleanly below the
  // floating top islands instead of overlapping their bottom edge.
  function barSizeFor(screenName) {
    return barSize + (position === "top" ? topIslandMargin : 0)
  }

  function normalizePosition(value) {
    return BarModel.normalizePosition(value)
  }

  // Apply tray-pinning on top of the shared layout normalization so the
  // bar host and scriptable config helpers can't drift on entry shape. Every
  // section current Omarchy writes is kept: centerBegin and centerEnd are the
  // center island's flanks, and tray is drawn inside the tray's drawer.
  function normalizeLayout(layout) {
    var normalized = Util.normalizeLayout(Util.isPlainObject(layout) ? layout : fallbackBarConfig.layout)
    var out = {}
    for (var i = 0; i < BarModel.sections.length; i++) {
      var section = BarModel.sections[i]
      var entries = Array.isArray(normalized[section]) ? normalized[section] : []
      out[section] = section === "left" || section === "center" || section === "right"
        ? pinTrayToInner(entries, section) : entries
    }
    return BarModel.mergeDisplayEntries(out)
  }

  // The tray drawer reveals inward (away from the bar edge). Place it at the
  // section's inner edge: start of the right section, end of the left/center
  // sections. The drawer's reserved space then sits next to the bar center,
  // not stranded mid-section.
  function pinTrayToInner(entries, section) {
    return BarModel.pinTrayToInner(entries, section)
  }

  function applyBarConfig() {
    var config = Util.isPlainObject(barConfig) ? barConfig : fallbackBarConfig

    position = normalizePosition(config.position)
    setRequestedTransparency(config.transparent === true)
    centerAnchor = Util.canonicalWidgetId(config.centerAnchor || "")

    // layoutEntries feeds plain JS arrays to the module Repeaters, and QML
    // cannot diff those: reassigning layoutConfig rebuilds every widget on
    // every monitor. When a shell.json write only changed inline widget
    // settings, patch the live layout and running widgets in place instead.
    var next = normalizeLayout(config.layout)
    var delta = BarModel.inlineSettingsDelta(layoutConfig, next)
    if (delta) {
      applySettingsDelta(delta)
      return
    }
    layoutConfig = next
    barConfigSerial++
  }

  function applySettingsDelta(delta) {
    for (var i = 0; i < delta.length; i++) {
      var change = delta[i]
      var previous = layoutConfig[change.region][change.index]
      layoutConfig[change.region][change.index] = change.entry
      // The center island's lists (centerIsland) hold the same entry objects;
      // swap the new one in there too, so slots built later see it. Edited in
      // place, so no list is rebuilt.
      var lists = [
        root.centerIsland.before.entries,
        root.centerIsland.centerBefore,
        root.centerIsland.anchor,
        root.centerIsland.centerAfter,
        root.centerIsland.after.entries
      ]
      for (var l = 0; l < lists.length; l++) {
        var at = lists[l].indexOf(previous)
        if (at !== -1) lists[l][at] = change.entry
      }
      var settings = entrySettings(change.entry)
      for (var s = 0; s < moduleSlots.length; s++) {
        var slot = moduleSlots[s]
        if (!slot || slot.region !== change.region || slot.moduleName !== entryId(change.entry)) continue
        var item = slot.activeItem
        if (item && "settings" in item) item.settings = settings
      }
    }
  }

  onBarConfigChanged: {
    _backdropBlurOverride = undefined
    applyBarConfig()
  }

  function layoutEntries(region) {
    var serial = barConfigSerial
    var entries = layoutConfig ? layoutConfig[region] : null
    return Array.isArray(entries) ? entries : []
  }

  // The center island's anchor group and hover-revealed flanks
  // (BarModel.centerIsland), rebuilt only when the layout itself changes.
  readonly property var centerIsland: {
    var serial = barConfigSerial
    return BarModel.centerIsland(layoutConfig, centerAnchor)
  }

  // Tab order for the panels in one bar region. Scoped to a single bar surface
  // so tabbing walks the bar the open panel belongs to instead of hopping the
  // panel to another monitor's copy of the same widget.
  // The center island's sections count as one, in the order they read.
  function panelNavigationSlots(region, window) {
    var regions = BarModel.navigationRegions(region)
    var slots = []
    for (var r = 0; r < regions.length; r++) {
      var entries = layoutEntries(regions[r])
      for (var i = 0; i < entries.length; i++) {
        var id = entryId(entries[i])
        for (var j = 0; j < moduleSlots.length; j++) {
          var slot = moduleSlots[j]
          if (!slot || slot.region !== regions[r] || slot.moduleName !== id) continue
          if (window && !sameWindow(slotWindow(slot), window)) continue
          var item = slot.activeItem
          if (!item || item.visible !== true || slot.visible !== true || slot.width <= 0 || slot.height <= 0) continue
          if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
          slots.push(slot)
          break
        }
      }
    }
    return slots
  }

  // The Nth panel in a bar region, counted the way the bar reads: layout order,
  // and only the panels actually on screen. A widget with no panel (the tray)
  // and one that is hiding itself are passed over, so the number lands on the
  // Nth panel icon the user can see rather than the Nth layout entry.
  // One-based, because it exists for hotkeys; anything else lands on no slot.
  //
  // Counting any bar surface is enough: every monitor lays its bar out from the
  // one layout, and summoning the id routes through pickPanelSlot, which opens
  // the focused monitor's copy whichever surface was counted.
  function panelWidgetIdAt(region, index) {
    var slots = panelNavigationSlots(String(region || ""), null)
    var slot = slots[Math.round(Number(index)) - 1]
    return slot ? String(slot.moduleName || "") : ""
  }

  function switchPanelFrom(owner, direction) {
    if (!owner) return false

    var currentSlot = null
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (slot && slot.activeItem === owner) {
        currentSlot = slot
        break
      }
    }
    if (!currentSlot) return false

    var slots = panelNavigationSlots(currentSlot.region, slotWindow(currentSlot))
    if (slots.length < 2) return false

    var currentIndex = -1
    for (var j = 0; j < slots.length; j++) {
      if (slots[j] === currentSlot) {
        currentIndex = j
        break
      }
    }
    if (currentIndex < 0) return false

    var step = direction < 0 ? -1 : 1
    var nextSlot = slots[(currentIndex + step + slots.length) % slots.length]
    if (!nextSlot || !nextSlot.activeItem || nextSlot.activeItem === owner) return false

    nextSlot.activeItem.open()
    return true
  }

  // Every live instance of a widget id. A bar surface is built per monitor, so
  // a widget that appears once in the layout is still live once per screen.
  function moduleWidgets(pluginId) {
    var id = String(pluginId || "")
    var items = []
    if (!id) return items
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem || slot.moduleName !== id) continue
      items.push(slot.activeItem)
    }
    return items
  }

  function slotScreenName(slot) {
    var window = slotWindow(slot)
    return window && window.screen ? String(window.screen.name || "") : ""
  }

  // The output Hyprland has focused, which is where a keyboard-summoned panel
  // belongs. Empty until Hyprland reports one, which leaves panel routing on
  // its per-monitor fallback rather than guessing at an output.
  function focusedScreenName() {
    var monitor = Hyprland.focusedMonitor
    return monitor ? String(monitor.name || "") : ""
  }

  // Resolve the live bar-widget instance for a plugin id (e.g. "omarchy.bluetooth").
  // Only widgets that expose popup open/close methods count; plain indicators
  // (clock, workspaces, tray) return null. Used by shell.summon/toggle so
  // panel hotkeys route through the bar instead of a per-target IPC handler
  // that only reaches whichever per-monitor instance claimed the target.
  function isDisplaysWidgetId(id) {
    var key = String(id || "")
    return key === root.displaysWidgetId || key === "omarchy.monitor"
  }

  function findPanelWidget(pluginId) {
    var id = String(pluginId || "")
    if (!id) return null
    var wantDisplays = isDisplaysWidgetId(id)
    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || !slot.activeItem) continue
      if (slot.moduleName !== id && !(wantDisplays && isDisplaysWidgetId(slot.moduleName))) continue
      var item = slot.activeItem
      if (typeof item.open !== "function" || typeof item.close !== "function" || item.opened === undefined) continue
      candidates.push({ slot: slot, screenName: slotScreenName(slot), opened: item.opened === true })
    }
    // One copy per monitor; a center flank's copy is zero-size while the
    // island is collapsed. See BarModel.pickPanelSlot for which one a hotkey
    // acts on.
    var chosen = BarModel.pickPanelSlot(candidates, focusedScreenName())
    return chosen ? chosen.activeItem : null
  }

  function summonBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.open !== "function") return false
    item.open()
    return true
  }

  function hideBarWidget(pluginId) {
    var item = findPanelWidget(pluginId)
    if (!item || typeof item.close !== "function") return false
    item.close()
    return true
  }

  function isBarWidgetOpen(pluginId) {
    var item = findPanelWidget(pluginId)
    return !!item && item.opened === true
  }

  function entrySettings(entry) {
    return BarModel.entrySettings(entry)
  }

  function entryId(entry) {
    return BarModel.entryId(entry)
  }

  function moduleString(entry, key, fallback) {
    return BarModel.moduleString(entry, key, fallback)
  }

  function canonicalWidgetId(name) {
    return Util.canonicalWidgetId(name)
  }

  function expandPath(path) {
    return BarModel.expandPath(path, home)
  }

  function customModuleSafeName(name) {
    return BarModel.customModuleSafeName(name)
  }

  function customModuleType(entry) {
    return BarModel.customModuleType(entry)
  }

  function customModuleSource(entry) {
    var source = BarModel.customModulePath(entry, home, omarchyConfigDir)
    return source ? Util.fileUrl(source) : ""
  }

  Component.onCompleted: {
    applyBarConfig()
    if (hostReady) {
      syncBackdropBlurRule()
      syncNotificationShortcuts()
    }
  }

  function adjustCenterRevealHeld(delta) {
    centerRevealHeldCount = Math.max(0, centerRevealHeldCount + delta)
  }

  function setBarHovered(hovered) {
    barHoverCount = Math.max(0, barHoverCount + (hovered ? 1 : -1))
  }

  function run(command) {
    if (!command) return

    Util.execDetached(command)
  }

  function toggleTransparency() {
    var nextTransparent = !(root.requestedTransparent === true)
    if (root.shell && typeof root.shell.mutateShellConfig === "function") {
      root.shell.mutateShellConfig(function(config) {
        if (!Util.isPlainObject(config.bar)) config.bar = {}
        config.bar.transparent = nextTransparent
      })
    } else {
      root.setRequestedTransparency(nextTransparent)
    }
  }

  function rawLayoutSection(config, region) {
    if (!Util.isPlainObject(config.bar)) config.bar = {}
    if (!Util.isPlainObject(config.bar.layout)) config.bar.layout = {}
    if (!Array.isArray(config.bar.layout[region])) config.bar.layout[region] = []

    return config.bar.layout[region]
  }

  function rawEntryIndex(entries, name) {
    for (var i = 0; i < entries.length; i++) {
      if (root.entryId(entries[i]) === name) return i
    }

    return -1
  }

  function moveModuleInConfig(config, fromRegion, fromName, toRegion, beforeName) {
    var fromEntries = rawLayoutSection(config, fromRegion)
    var toEntries = rawLayoutSection(config, toRegion)
    var fromIndex = rawEntryIndex(fromEntries, fromName)
    if (fromIndex < 0) return false

    var toIndex = beforeName ? rawEntryIndex(toEntries, beforeName) : toEntries.length
    if (toIndex < 0) toIndex = toEntries.length

    if (fromRegion === toRegion && fromIndex === toIndex) return false

    var movedEntry = fromEntries[fromIndex]
    fromEntries.splice(fromIndex, 1)

    if (fromRegion === toRegion && fromIndex < toIndex) toIndex -= 1
    if (toIndex < 0) toIndex = 0
    if (toIndex > toEntries.length) toIndex = toEntries.length
    if (fromRegion === toRegion && fromIndex === toIndex) {
      fromEntries.splice(fromIndex, 0, movedEntry)
      return false
    }

    toEntries.splice(toIndex, 0, movedEntry)
    return true
  }

  function dropBarModule(source, toRegion, beforeName) {
    if (!source || !source.region || !source.moduleName || !toRegion) return false
    if (toRegion === "tray" && source.hostsTraySection) return false
    if (source.region === toRegion && source.moduleName === beforeName) return false
    if (!root.shell || typeof root.shell.mutateShellConfig !== "function") return false

    var changed = false
    root.shell.mutateShellConfig(function(config) {
      changed = moveModuleInConfig(config, source.region, source.moduleName, toRegion, beforeName)
    })
    return changed
  }

  function zoneRectInScene(item) {
    if (!item || !item.visible || item.width <= 0 || item.height <= 0) return null
    try {
      var pt = item.mapToItem(null, 0, 0)
      return { x: pt.x, y: pt.y, width: item.width, height: item.height }
    } catch (e) {
      return null
    }
  }

  function traySectionZoneRect(traySlot) {
    if (!traySlot || !traySlot.hostsTraySection || !traySlot.activeItem) return null
    var item = traySlot.activeItem
    if (!item.visible || traySlot.width <= 0 || traySlot.height <= 0) return null
    try {
      if ("sectionShown" in item) {
        var shown = item.sectionShown
        if (!shown || shown.width <= 0 || shown.height <= 0) return null
        var pt = item.mapToItem(null, shown.x, shown.y)
        return { x: pt.x, y: pt.y, width: shown.width, height: shown.height }
      }
      return zoneRectInScene(item.sectionHost)
    } catch (e) {
      return null
    }
  }

  function moduleDropAtScene(scenePoint, sourceSlot) {
    var sourceWindow = root.slotWindow(sourceSlot) || root.barDragWindow
    if (sourceWindow && sourceWindow.contentItem) {
      var barPoint = sourceWindow.contentItem.mapFromItem(null, scenePoint.x, scenePoint.y)
      if (barPoint.x < 0 || barPoint.x > sourceWindow.contentItem.width ||
          barPoint.y < 0 || barPoint.y > sourceWindow.contentItem.height)
        return null
    }

    // The tray cannot go into its own drawer.
    var intoTraySection = !sourceSlot || !sourceSlot.hostsTraySection
    var traySlot = null
    var candidates = []
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || slot === sourceSlot || !slot.visible || slot.width <= 0 || slot.height <= 0) continue
      if (sourceWindow && !root.sameWindow(root.slotWindow(slot), sourceWindow)) continue
      if (slot.region === "tray" && !intoTraySection) continue
      if (intoTraySection && slot.hostsTraySection) traySlot = slot

      var slotPoint = { x: slot.x, y: slot.y }
      try {
        slotPoint = slot.mapToItem(null, 0, 0)
      } catch (e) {
      }

      candidates.push({
        slot: slot,
        region: slot.region,
        x: slotPoint.x,
        y: slotPoint.y,
        width: slot.width,
        height: slot.height
      })
    }

    var zones = sourceWindow ? {
      begin: zoneRectInScene(sourceWindow.centerBeginZoneItem),
      center: zoneRectInScene(sourceWindow.centerBoxZoneItem),
      end: zoneRectInScene(sourceWindow.centerEndZoneItem),
      tray: intoTraySection ? traySectionZoneRect(traySlot) : null
    } : null

    return BarModel.resolveDropTarget(candidates, zones, scenePoint, root.vertical)
  }

  function visibleModuleSlot(region, name, sourceSlot) {
    var sourceWindow = root.slotWindow(sourceSlot) || root.barDragWindow
    for (var i = 0; i < moduleSlots.length; i++) {
      var slot = moduleSlots[i]
      if (!slot || slot === sourceSlot || slot.region !== region || slot.moduleName !== name ||
          !slot.visible || slot.width <= 0 || slot.height <= 0) continue
      if (sourceWindow && !root.sameWindow(root.slotWindow(slot), sourceWindow)) continue
      return slot
    }

    return null
  }

  function firstVisibleModuleName(region, sourceSlot) {
    var entries = layoutEntries(region)
    for (var i = 0; i < entries.length; i++) {
      var name = entryId(entries[i])
      if (visibleModuleSlot(region, name, sourceSlot)) return name
    }

    return ""
  }

  function nextVisibleModuleName(region, afterName, sourceSlot) {
    var entries = layoutEntries(region)
    var found = false
    for (var i = 0; i < entries.length; i++) {
      var name = entryId(entries[i])
      if (!found) {
        found = name === afterName
        continue
      }

      if (visibleModuleSlot(region, name, sourceSlot)) return name
    }

    return ""
  }

  function dropBarModuleAtTarget(sourceSlot, targetSlot, targetRegion, afterTarget) {
    if (!sourceSlot) return false

    if (targetSlot) {
      var beforeName = afterTarget ? nextVisibleModuleName(targetSlot.region, targetSlot.moduleName, sourceSlot) : targetSlot.moduleName
      return dropBarModule(sourceSlot, targetSlot.region, beforeName)
    }

    if (targetRegion) {
      var zoneBeforeName = afterTarget ? "" : firstVisibleModuleName(targetRegion, sourceSlot)
      return dropBarModule(sourceSlot, targetRegion, zoneBeforeName)
    }

    return false
  }

  function moduleTargetClickable(target) {
    return target
      && target.visible !== false
      && target.opacity !== 0
      && target.interactive !== false
      && target.pressable !== false
      && target.concealed !== true
      && typeof target.triggerPress === "function"
  }

  function moduleClickTargetAt(slot, localX, localY) {
    var slotWin = slotWindow(slot)
    for (var i = clickTargets.length - 1; i >= 0; i--) {
      var target = clickTargets[i]
      if (!moduleTargetClickable(target)) continue
      if (slotWin && targetWindow(target) !== slotWin) continue

      // Honors clipping: a folded tray drawer keeps its widgets laid out
      // under the icons beside it.
      try {
        if (itemContainsPoint(target, slot, localX, localY)) return target
      } catch (e) {
        continue
      }
    }

    if (moduleTargetClickable(slot.activeItem)) return slot.activeItem
    return null
  }

  // Manual hit tests must honor the clipping Qt's own hit test does. Omarchy
  // 4.5 has this as Util.itemContainsPoint; 4.0.6 does not.
  function itemContainsPoint(target, source, x, y) {
    if (!target || !target.contains(target.mapFromItem(source, x, y))) return false
    for (var item = target; item; item = item.parent) {
      if (!item.visible || item.opacity === 0 || !item.enabled) return false
      if (item.clip && !item.contains(item.mapFromItem(source, x, y))) return false
    }
    return true
  }

  function pressModuleClickTarget(slot, button, localX, localY) {
    var target = moduleClickTargetAt(slot, localX, localY)
    if (!target) return false

    target.triggerPress(button)
    return true
  }

  function colorHex(colorValue) {
    var c = colorValue
    if (typeof c === "string") c = Qt.color(c)
    function hexChannel(value) {
      var s = Math.round(Util.clamp(value, 0, 1) * 255).toString(16)
      return s.length < 2 ? "0" + s : s
    }
    return "#" + hexChannel(c.r) + hexChannel(c.g) + hexChannel(c.b)
  }

  function setRequestedTransparency(value) {
    var nextTransparent = value === true
    requestedTransparent = nextTransparent
    if (!nextTransparent) {
      foregroundAnimationEnabled = false
      useTransparentForeground = false
      transparent = false
      transparentForeground = themeForeground
      restoreForegroundAnimation()
      return
    }
    scheduleTransparentForegroundRefresh()
  }

  function restoreForegroundAnimation() {
    Qt.callLater(function() {
      Qt.callLater(function() { root.foregroundAnimationEnabled = true })
    })
  }

  function scheduleTransparentForegroundRefresh() {
    if (!requestedTransparent) {
      transparentForeground = themeForeground
      return
    }
    transparentForegroundTimer.restart()
  }

  function refreshTransparentForeground() {
    if (!requestedTransparent || transparentForegroundProc.running) return

    transparentForegroundProc.command = [
      "omarchy-bar-text-color",
      root.position,
      String(root.barSize),
      colorHex(root.themeForeground),
      colorHex(root.themeContrastForeground)
    ]
    transparentForegroundProc.running = true
  }

  onRequestedTransparentChanged: scheduleTransparentForegroundRefresh()
  onPositionChanged: scheduleTransparentForegroundRefresh()
  onThemeForegroundChanged: scheduleTransparentForegroundRefresh()
  onThemeContrastForegroundChanged: scheduleTransparentForegroundRefresh()

  Timer {
    id: transparentForegroundTimer
    interval: 120
    repeat: false
    onTriggered: root.refreshTransparentForeground()
  }

  Process {
    id: transparentForegroundProc
    stdout: SplitParser {
      onRead: function(line) {
        var value = String(line || "").trim()
        if (!/^#[0-9A-Fa-f]{6}$/.test(value)) return

        root.foregroundAnimationEnabled = false
        root.transparentForeground = value
        if (root.requestedTransparent) {
          root.useTransparentForeground = true
          root.transparent = true
        }
        root.restoreForegroundAnimation()
      }
    }
  }

  property int backgroundRevision: 0

  FileView {
    path: root.stateHome + "/omarchy/current"
    watchChanges: true
    printErrors: false
    onFileChanged: {
      root.backgroundRevision = root.backgroundRevision + 1
      if (root.requestedTransparent) root.scheduleTransparentForegroundRefresh()
    }
  }

  function runProcess(process) {
    if (!process.running)
      process.running = true
  }

  function showTooltip(target, text) {
    clearTooltip()

    if (!targetTooltipHovered(target) || !text) {
      tooltipRequest += 1
      return
    }

    var request = tooltipRequest + 1
    tooltipRequest = request
    pendingTooltipTarget = target
    pendingTooltipText = text

    Qt.callLater(function() {
      if (request !== tooltipRequest) return
      if (!targetTooltipHovered(pendingTooltipTarget)) {
        clearTooltip()
        return
      }
      tooltipTarget = pendingTooltipTarget
      tooltipText = pendingTooltipText
      pendingTooltipTarget = null
      pendingTooltipText = ""
      tooltipTimer.restart()
    })
  }

  function hideTooltip(target) {
    if (tooltipTarget !== target && pendingTooltipTarget !== target) return

    tooltipRequest += 1
    clearTooltip()
  }

  Timer {
    id: tooltipTimer
    interval: 400
    onTriggered: {
      if (root.targetTooltipHovered(root.tooltipTarget)) root.tooltipShown = true
      else root.clearTooltip()
    }
  }

  Connections {
    target: root.tooltipShown ? root.tooltipTarget : null
    ignoreUnknownSignals: true
    function onTooltipHoveredChanged() {
      if (!root.targetTooltipHovered(root.tooltipTarget)) root.hideTooltip(root.tooltipTarget)
    }
    function onVisibleChanged() {
      if (!root.targetTooltipHovered(root.tooltipTarget)) root.hideTooltip(root.tooltipTarget)
    }
    function onOpacityChanged() {
      if (!root.targetTooltipHovered(root.tooltipTarget)) root.hideTooltip(root.tooltipTarget)
    }
    function onDestroyed() {
      root.clearTooltip()
    }
  }

  // Presence of the `bar-off` flag = bar hidden. Watching the parent toggles
  // directory because FileView can't observe a file that doesn't exist yet,
  // and the flag is created/removed by `omarchy-toggle-bar`.
  Process {
    id: barHiddenProbe
    running: true
    command: ["bash", "-c", "[[ -f $HOME/.local/state/omarchy/toggles/bar-off ]] && echo yes || echo no"]
    stdout: SplitParser { onRead: function(line) { root.barHidden = String(line).trim() === "yes" } }
  }
  FileView {
    path: root.home + "/.local/state/omarchy/toggles"
    watchChanges: true
    printErrors: false
    onFileChanged: barHiddenProbe.running = true
  }

  // The directory watch can permanently stop delivering events after flag
  // changes land in quick succession, stranding the bar off screen until the
  // shell restarts. `omarchy-toggle-bar` nudges the active bar through this
  // target after flipping the flag, so the probe re-reads it even when the
  // watch has gone quiet.
  // A plain IpcHandler rather than Omarchy 4.5's ShellIpc, which 4.0.6 does
  // not have; omarchy-shell falls back to qs ipc for it.
  IpcHandler {
    target: "omarchy.bar"

    // Start rather than restart: a probe already in flight was launched by the
    // directory watch after the flag flipped, so its answer is current, and
    // killing it here can swallow the result entirely.
    function syncHidden(): void {
      barHiddenProbe.running = true
    }
  }

  // Compute fullscreen workspace IDs once per bar instead of scanning
  // Hyprland.toplevels.values independently on every monitor's BarPanel.
  readonly property var fullscreenWorkspaces: BarModel.fullscreenWorkspaceMap(Hyprland.toplevels.values)

  // Hyprland's window list does not follow fullscreen on its own, and each
  // BarPanel reads it to drop its input under a fullscreen window.
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && event.name === "fullscreen") Hyprland.refreshToplevels()
    }
  }

  Variants {
    model: root.hostReady ? Quickshell.screens : []

    delegate: Component {
      BarPanel {
        required property var modelData

        screen: modelData
      }
    }
  }

  Variants {
    model: root.barDragSource && root.barDragScreen ? [root.barDragScreen] : []

    delegate: Component {
      DragGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  Variants {
    model: root.barMoveActive && root.barMoveScreen ? [root.barMoveScreen] : []

    delegate: Component {
      BarMoveGhostPanel {
        required property var modelData

        screen: modelData
        ghostScreen: modelData
      }
    }
  }

  component BarPanel: PanelWindow {
    id: barWindow

    // Per-monitor center-island hover & expand state so hovering the center
    // island on one monitor expands only that monitor's island, never others.
    property bool panelBarHovered: false
    property bool panelCenterHovered: false
    property bool panelCenterExpanded: false
    property bool panelCenterRevealHeld: false
    property bool _countedRevealHeld: false
    property var centerBeginZoneItem: null
    property var centerBoxZoneItem: null
    property var centerEndZoneItem: null
    readonly property string activePopoutRegion: root.activePopoutIslandRegion(barWindow)
    readonly property bool panelHasActivePopout: activePopoutRegion !== ""
    readonly property bool panelHasCenterFlankPopout: root.sameWindow(root.centerFlankOwnerWindow(root.activePopout), barWindow)
    readonly property bool widgetDragActive: root.barDragSource !== null && root.sameWindow(root.barDragWindow, barWindow)

    function _syncRevealHeldCount() {
      var want = panelCenterRevealHeld
      if (want === _countedRevealHeld) return
      _countedRevealHeld = want
      root.adjustCenterRevealHeld(want ? 1 : -1)
    }

    onPanelCenterRevealHeldChanged: _syncRevealHeldCount()
    Component.onDestruction: {
      if (_countedRevealHeld) {
        _countedRevealHeld = false
        root.adjustCenterRevealHeld(-1)
      }
    }

    function expandCenter() {
      if (root.islandPanelMode && barWindow.screen && root.islandScreen === String(barWindow.screen.name || "")) return
      panelCenterRevealTimer.stop()
      panelCenterCollapseTimer.stop()
      panelCenterRevealHeld = true
      if (Style.reduceMotion) {
        panelCenterExpanded = true
      } else if (!panelCenterExpanded) {
        // Defer one tick after unhiding flanks so layout + glyph upload finish
        // before the ease-out animation clock starts (no dropped opening frames).
        Qt.callLater(function() {
          if (barWindow && barWindow.panelCenterRevealHeld
              && (barWindow.panelCenterHovered || barWindow.panelHasCenterFlankPopout || barWindow.widgetDragActive))
            barWindow.panelCenterExpanded = true
        })
      }
    }

    function collapseCenter() {
      panelCenterExpanded = false
      if (Style.reduceMotion) {
        panelCenterCollapseTimer.stop()
        panelCenterRevealHeld = false
      } else {
        panelCenterCollapseTimer.restart()
      }
    }

    function setCenterHovered(hovered) {
      panelCenterHovered = hovered
      if (hovered) expandCenter()
      else panelCenterRevealTimer.restart()
    }

    function setPanelBarHovered(hovered) {
      if (panelBarHovered === hovered) return
      panelBarHovered = hovered
      root.setBarHovered(hovered)
      if (!hovered) panelCenterRevealTimer.restart()
    }

    onPanelHasCenterFlankPopoutChanged: {
      if (panelHasCenterFlankPopout) expandCenter()
      else if (!panelCenterHovered && !panelBarHovered && !panelHasActivePopout && !widgetDragActive) panelCenterRevealTimer.restart()
    }

    onPanelHasActivePopoutChanged: {
      if (!panelHasActivePopout && !panelCenterHovered && !panelBarHovered && !widgetDragActive) panelCenterRevealTimer.restart()
    }

    onWidgetDragActiveChanged: {
      if (widgetDragActive) expandCenter()
      else if (!panelCenterHovered && !panelBarHovered && !panelHasActivePopout) panelCenterRevealTimer.restart()
    }

    Timer {
      id: panelCenterRevealTimer
      interval: 120
      onTriggered: if (!barWindow.panelCenterHovered && !barWindow.panelBarHovered && !barWindow.panelHasActivePopout && !barWindow.widgetDragActive) barWindow.collapseCenter()
    }

    // Keep panelCenterRevealHeld true until the collapse glide finishes so
    // stock omarchy.indicators never snaps its width to 0 on frame 1.
    Timer {
      id: panelCenterCollapseTimer
      interval: 230
      onTriggered: if (!barWindow.panelCenterExpanded) barWindow.panelCenterRevealHeld = false
    }

    // Hiding parks the bar just past its screen edge instead of unmapping it.
    // Unmapping frees the layer surface and the whole scene graph, so every
    // reveal has to rebuild them — new surface, re-shaped glyphs, re-uploaded
    // textures — which measures ~150ms against ~20ms to tear down. Parking
    // keeps the surface alive, so showing is only a margin change.
    visible: !remapGuard.remapping
    exclusionMode: root.barHidden ? ExclusionMode.Ignore : ExclusionMode.Auto

    // While this window's widget or bar-move drag is live, keep its input.
    readonly property bool dragActive: (root.barDragSource !== null && root.sameWindow(root.barDragWindow, barWindow)) ||
      (root.barMoveActive && root.sameWindow(root.barMoveWindow, barWindow))

    // Whether the active workspace on this screen holds a real fullscreen
    // window.
    readonly property bool underFullscreen: {
      var monitor = Hyprland.monitorFor(screen)
      var workspace = monitor ? monitor.activeWorkspace : null
      return !!workspace && !!root.fullscreenWorkspaces[workspace.id]
    }

    // Under a fullscreen window the bar takes no input. Hyprland 0.56 lifts
    // every layer on the monitor back above fullscreen whenever a window on
    // any other workspace leaves fullscreen, or the layer remaps, and the bar
    // would then take the clicks meant for the top of the fullscreen window.
    mask: underFullscreen && !dragActive ? noInputRegion : null

    Region {
      id: noInputRegion
    }

    ScaleSafeRemap {
      id: remapGuard
      window: barWindow
    }

    margins {
      top: root.position === "top" ? root.topIslandMargin + (root.barHidden ? -root.barSize : 0) : 0
      bottom: root.barHidden && root.position === "bottom" ? -root.barSize : 0
      left: root.barHidden && root.position === "left" ? -root.barSize : 0
      right: root.barHidden && root.position === "right" ? -root.barSize : 0
    }

    anchors {
      top: root.position === "top" || root.vertical
      bottom: root.position === "bottom" || root.vertical
      left: root.position === "left" || !root.vertical
      right: root.position === "right" || !root.vertical
    }

    implicitWidth: root.vertical ? root.barSize : 0
    implicitHeight: root.vertical ? 0 : root.barSize
    // Horizontal bars use floating islands, so their layer surface stays
    // clear. Keep the standard solid surface for vertical bars, whose module
    // layout is intentionally inherited unchanged from the stock plugin.
    color: root.vertical && !root.transparent ? root.background : "transparent"
    surfaceFormat.opaque: false
    WlrLayershell.namespace: "omarchy-bar"
    WlrLayershell.layer: WlrLayer.Top

    Loader {
      anchors.fill: parent
      sourceComponent: root.vertical ? verticalBar : horizontalBar

      // A child of the loader, not a sibling of the sections: an ancestor stays
      // hovered while the pointer is over a widget, where a sibling would lose
      // hover to the section the pointer entered.
      HoverHandler {
        onHoveredChanged: barWindow.setPanelBarHovered(hovered)
        // Unplugging a monitor destroys its bar without a leave event, which
        // would strand this surface's tally and hold the peek open for good.
        Component.onDestruction: if (hovered) barWindow.setPanelBarHovered(false)
      }
    }

    PopupWindow {
      id: tooltipWindow

      visible: root.tooltipShown && root.tooltipTarget !== null && root.tooltipText !== "" && root.targetBelongsToWindow(root.tooltipTarget, barWindow)
      color: "transparent"
      implicitWidth: Math.ceil(tooltipBubble.implicitWidth)
      implicitHeight: Math.ceil(tooltipBubble.implicitHeight)

      // Each show maps a fresh surface at a whole-number scale before Qt receives
      // the output's fractional one. Keep the bubble transparent until it matches the bar.
      readonly property bool scaleReady: visible && Math.round(devicePixelRatio * 120) === Math.round(barWindow.devicePixelRatio * 120)
      property bool revealed: false

      // Only hiding resets it: at a whole-number scale the ratio dips to 1 after the first frame.
      onVisibleChanged: if (!visible) revealed = false
      onScaleReadyChanged: if (scaleReady) Qt.callLater(function() {
        if (tooltipWindow && tooltipWindow.scaleReady) tooltipWindow.revealed = true
      })

      anchor {
        id: tooltipAnchor
        window: barWindow
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Right
        rect.width: 1
        rect.height: 1

        onAnchoring: {
          var target = root.tooltipTarget
          if (!root.targetBelongsToWindow(target, barWindow)) return

          var popupWidth = tooltipWindow.implicitWidth
          var popupHeight = tooltipWindow.implicitHeight
          var localX = target.width / 2 - popupWidth / 2
          var localY = target.height + 6

          if (root.position === "bottom") {
            localY = -popupHeight - 6
          } else if (root.position === "left") {
            localX = target.width + 6
            localY = target.height / 2 - popupHeight / 2
          } else if (root.position === "right") {
            localX = -popupWidth - 6
            localY = target.height / 2 - popupHeight / 2
          }

          var point = barWindow.contentItem.mapFromItem(target, localX, localY)
          tooltipAnchor.rect.x = Math.round(point.x)
          tooltipAnchor.rect.y = Math.round(point.y)
        }
      }

      BorderSurface {
        id: tooltipBubble
        opacity: tooltipWindow.revealed ? 1 : 0
        implicitWidth: tooltipLabel.implicitWidth + 20
        implicitHeight: tooltipLabel.implicitHeight + 14
        color: Commons.Color.tooltip.background
        borderSpec: Border.surfaceSpec("tooltip", "border", Commons.Color.tooltip.border, 1)
        radius: Style.cornerRadius

        Behavior on opacity {
          NumberAnimation {
            duration: Style.duration(140)
            easing.type: Easing.Bezier
            easing.bezierCurve: Style.easeOut
          }
        }

        Text {
          textFormat: Text.PlainText
          id: tooltipLabel
          anchors.centerIn: parent
          text: tooltipWindow.visible ? root.tooltipText : ""
          color: Commons.Color.tooltip.text
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
        }
      }
    }

    Component {
      id: horizontalBar

      Item {
        id: horizontalBarRoot
        anchors.fill: parent

        readonly property string activePopoutRegion: barWindow.activePopoutRegion

        // Use configured entries for island visibility. A child's effective
        // visible becomes false when this window unmaps; binding its parent
        // back to that value latches the whole island off after remapping.
        // Paint an island only once its widgets have width, though: while the
        // bar is built or its widgets reload, an island with nothing loaded
        // yet would otherwise flash as an empty pill. Color, unlike visible,
        // leaves the children's effective visibility alone, so it cannot latch.
        // Keep the three Waybar-era groups visually distinct while retaining
        // the Quickshell widgets and their popouts. The padding, radius, and
        // edge offsets intentionally match the saved island-style Waybar CSS.
        Rectangle {
          id: leftIsland
          visible: leftModules.entries.length > 0
          width: leftModules.width + Style.space(20)
          height: parent.height - Style.space(2)
          radius: Style.space(6)
          color: leftModules.width > 0 ? root.islandBackground : "transparent"
          border.width: 1
          border.color: leftModules.width > 0 && horizontalBarRoot.activePopoutRegion === "left"
            ? root.dockedIslandBorderColor : "transparent"
          anchors.left: parent.left
          anchors.leftMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter

          Behavior on border.color {
            ColorAnimation {
              duration: Style.duration(200)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: Math.max(0, parent.radius - 1)
            opacity: leftModules.width > 0 && horizontalBarRoot.activePopoutRegion === "left" ? 1 : 0
            visible: opacity > 0
            gradient: Gradient {
              GradientStop { position: 0.0; color: root.position === "bottom" ? Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) : "transparent" }
              GradientStop { position: 1.0; color: root.position === "bottom" ? "transparent" : Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) }
            }
            Behavior on opacity {
              NumberAnimation { duration: Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }

          LeftModules {
            id: leftModules
            anchors.left: parent.left
            anchors.leftMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        readonly property bool centerPointerHovered: centerPillHover.hovered || centerModules.hovered
        onCenterPointerHoveredChanged: barWindow.setCenterHovered(centerPointerHovered)

        // Paint the center island pill as a sibling behind IslandCenterModules
        // so resizing the pill never moves any widget ancestor or fires
        // per-frame TransformWatcher updates on center-island panels.
        Rectangle {
          id: centerIsland
          visible: centerModules.entries.length > 0 || centerModules.dragTrayActive === true
          width: centerModules.visualWidth + Style.space(20)
          height: parent.height - Style.space(2)
          radius: Style.space(6)
          color: centerModules.width > 0 ? root.islandBackground : "transparent"
          border.width: 1
          border.color: centerModules.width > 0 && horizontalBarRoot.activePopoutRegion === "center"
            ? root.dockedIslandBorderColor : "transparent"
          anchors.horizontalCenter: parent.horizontalCenter
          anchors.horizontalCenterOffset: Math.round(centerModules.visualCenterOffset)
          anchors.verticalCenter: parent.verticalCenter
          z: 0

          Behavior on border.color {
            ColorAnimation {
              duration: Style.duration(200)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: Math.max(0, parent.radius - 1)
            opacity: centerModules.width > 0 && horizontalBarRoot.activePopoutRegion === "center" ? 1 : 0
            visible: opacity > 0
            gradient: Gradient {
              GradientStop { position: 0.0; color: root.position === "bottom" ? Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) : "transparent" }
              GradientStop { position: 1.0; color: root.position === "bottom" ? "transparent" : Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) }
            }
            Behavior on opacity {
              NumberAnimation { duration: Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }

          // Feathered Meniscus ambient edge highlight for parked/unseen notifications.
          readonly property bool showMeniscus: root.islandEnabled
            && centerModules.width > 0
            && !notificationIsland.open
            && (root.islandInboxCount > 0 || root.islandDnd)
          readonly property color meniscusTone: root.islandHasCriticalUnseen && !root.islandDnd
            ? Commons.Color.urgent
            : Commons.Color.accent
          readonly property real meniscusAlpha: root.islandDnd
            ? 0.45
            : (root.islandUnseenCount > 0 ? 0.95 : 0.42)

          Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: Style.space(2)
            anchors.rightMargin: Style.space(2)
            anchors.bottom: root.position === "bottom" ? undefined : parent.bottom
            anchors.top: root.position === "bottom" ? parent.top : undefined
            height: Math.round(parent.height * 0.5)
            radius: Math.max(0, parent.radius - 1)
            visible: centerIsland.showMeniscus
            opacity: centerIsland.showMeniscus ? (root.islandUnseenCount > 0 && !root.islandDnd ? 0.16 : 0.05) : 0
            gradient: Gradient {
              GradientStop {
                position: 0.0
                color: root.position === "bottom"
                  ? Qt.rgba(centerIsland.meniscusTone.r, centerIsland.meniscusTone.g, centerIsland.meniscusTone.b, 1.0)
                  : "transparent"
              }
              GradientStop {
                position: 1.0
                color: root.position === "bottom"
                  ? "transparent"
                  : Qt.rgba(centerIsland.meniscusTone.r, centerIsland.meniscusTone.g, centerIsland.meniscusTone.b, 1.0)
              }
            }
            Behavior on opacity { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
          }

          Rectangle {
            id: meniscusLine
            readonly property real targetFraction: root.islandInboxCount > 0
              ? IslandModel.meniscusFraction(root.islandInboxCount)
              : 0.35
            readonly property real spanRatio: Math.min(0.92, 0.42 + targetFraction * 0.50)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: root.position === "bottom" ? undefined : parent.bottom
            anchors.top: root.position === "bottom" ? parent.top : undefined
            height: Math.max(2, Style.space(2))
            width: centerIsland.showMeniscus
              ? Math.max(Style.space(28), Math.round((parent.width - Style.space(8)) * spanRatio))
              : 0
            radius: height / 2
            visible: width > 0
            opacity: centerIsland.showMeniscus ? centerIsland.meniscusAlpha : 0
            gradient: Gradient {
              orientation: Gradient.Horizontal
              GradientStop { position: 0.0; color: "transparent" }
              GradientStop { position: 0.18; color: centerIsland.meniscusTone }
              GradientStop { position: 0.82; color: centerIsland.meniscusTone }
              GradientStop { position: 1.0; color: "transparent" }
            }
            Behavior on width {
              NumberAnimation { duration: Style.duration(260); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
            Behavior on opacity { NumberAnimation { duration: Style.duration(200); easing.type: Easing.OutCubic } }
          }

          HoverHandler { id: centerPillHover }

          // 2-finger touchpad scroll toward screen center over the clock island
          // opens the notification waterfall (collision-free with Omarchy defaults).
          WheelHandler {
            id: centerPullWheel
            enabled: root.islandEnabled && !notificationIsland.open && !root.barHidden
            acceptedDevices: PointerDevice.TouchPad | PointerDevice.Mouse
            property real pullAccum: 0
            onWheel: function(event) {
              var dy = event.pixelDelta && event.pixelDelta.y !== 0
                ? event.pixelDelta.y
                : (event.angleDelta ? event.angleDelta.y * 0.45 : 0)
              if (dy === 0) return
              // Downward pull on top bar (negative pixelDelta.y with natural scroll
              // or positive angleDelta/pixelDelta depending on config) — accept
              // inward vertical pull cleanly.
              var pull = root.position === "bottom" ? dy : -dy
              if (pull <= 0) {
                pullAccum = 0
                return
              }
              pullAccum += pull
              centerPullReset.restart()
              if (pullAccum >= 48) {
                pullAccum = 0
                centerPullReset.stop()
                barWindow.collapseCenter()
                root.openNotificationPanel("pull", barWindow.screen)
                event.accepted = true
              }
            }
          }

          Timer {
            id: centerPullReset
            interval: 280
            onTriggered: centerPullWheel.pullAccum = 0
          }

          CenterGestureArea {
            anchors.fill: parent
          }
        }

        IslandCenterModules {
          id: centerModules
          barWindowRef: barWindow
          visible: entries.length > 0 || dragTrayActive
          anchors.centerIn: parent
          z: 1
          opacity: notificationIsland.open ? 0 : 1
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
          }
        }

        NotificationBackdrop {
          id: notificationBackdrop
          bar: root
          screen: barWindow.screen
          screenName: barWindow.screen ? String(barWindow.screen.name || "") : ""
          active: notificationIsland.open && notificationIsland.panelMode && !notificationIsland.closingWaterfall
          onDismissed: notificationIsland.beginReverseWaterfallClose()
        }

        NotificationIsland {
          id: notificationIsland
          bar: root
          anchorItem: centerIsland
          screen: barWindow.screen
          screenName: barWindow.screen ? String(barWindow.screen.name || "") : ""
          screenHeight: barWindow.screen ? barWindow.screen.height : 0
        }

        Rectangle {
          id: rightIsland
          visible: rightModules.entries.length > 0
          width: rightModules.width + Style.space(20)
          height: parent.height - Style.space(2)
          radius: Style.space(6)
          color: rightModules.width > 0 ? root.islandBackground : "transparent"
          border.width: 1
          border.color: rightModules.width > 0 && horizontalBarRoot.activePopoutRegion === "right"
            ? root.dockedIslandBorderColor : "transparent"
          anchors.right: parent.right
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter

          Behavior on border.color {
            ColorAnimation {
              duration: Style.duration(200)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: Math.max(0, parent.radius - 1)
            opacity: rightModules.width > 0 && horizontalBarRoot.activePopoutRegion === "right" ? 1 : 0
            visible: opacity > 0
            gradient: Gradient {
              GradientStop { position: 0.0; color: root.position === "bottom" ? Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) : "transparent" }
              GradientStop { position: 1.0; color: root.position === "bottom" ? "transparent" : Qt.rgba(root.dockedGlowColor.r, root.dockedGlowColor.g, root.dockedGlowColor.b, 0.12) }
            }
            Behavior on opacity {
              NumberAnimation { duration: Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
          }

          RightModules {
            id: rightModules
            anchors.right: parent.right
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
          }
        }
      }
    }

    Component {
      id: verticalBar

      Item {
        anchors.fill: parent

        CenterModules {
          barWindowRef: barWindow
          anchors.fill: parent
        }

        LeftModules {
          anchors.top: parent.top
          anchors.topMargin: Style.space(8)
          anchors.horizontalCenter: parent.horizontalCenter
        }

        RightModules {
          anchors.bottom: parent.bottom
          anchors.bottomMargin: Style.space(8)
          anchors.horizontalCenter: parent.horizontalCenter
        }
      }
    }
  }

  Component { id: emptyModuleComponent; Item { implicitWidth: 0; implicitHeight: 0; visible: false } }

  // The tray section's widgets, drawn inside the tray's drawer by the slot
  // that holds the tray (ModuleSlot.hostsTraySection). During a widget drag,
  // opens a visible drop pocket even when the tray section is empty so users
  // can drag widgets into an empty tray without editing shell.json. Declared
  // out here: a module list holds module slots, so one declared inside
  // ModuleSlot would make the types a cycle.
  Component {
    id: traySectionComponent
    Item {
      id: traySectionRoot

      property string fixedEdge: "center"
      property var hostSlot: null
      readonly property var hostWindow: hostSlot ? root.slotWindow(hostSlot) : null
      readonly property bool dragActive: root.traySectionDragActive && root.sameWindow(root.barDragWindow, hostWindow)
      readonly property real dragPocketExtent: Math.max(Style.bar.iconSlot, Style.space(24))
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

      Rectangle {
        id: trayDropPocket
        visible: traySectionRoot.dragActive
        anchors.fill: parent
        anchors.topMargin: root.vertical ? 0 : Style.space(2)
        anchors.bottomMargin: root.vertical ? 0 : Style.space(2)
        anchors.leftMargin: root.vertical ? Style.space(2) : 0
        anchors.rightMargin: root.vertical ? Style.space(2) : 0
        radius: Style.space(4)
        color: root.barDragTargetRegion === "tray"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "tray"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)

        Text {
          visible: root.vertical ? traySectionRoot.contentHeight <= 0 : traySectionRoot.contentWidth <= 0
          anchors.centerIn: parent
          text: "+"
          textFormat: Text.PlainText
          font.pixelSize: Style.font.caption
          color: root.barDragTargetRegion === "tray"
            ? Commons.Color.accent
            : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.5)
        }
      }

      ModuleList {
        id: traySectionList
        entries: root.layoutEntries("tray")
        region: "tray"
        fixedEdge: traySectionRoot.fixedEdge
        inTraySection: true
        anchors.centerIn: parent
      }
    }
  }

  // Displays: a bar widget (`dicey.displays` in the bar layout) and the one
  // service behind every screen's copy of it, which also re-applies the
  // remembered display settings when monitors connect.
  readonly property string displaysWidgetId: "dicey.displays"
  readonly property var displayService: displayServiceItem
  Displays.DisplayService { id: displayServiceItem; bar: root }
  Component { id: displaysWidgetComponent; Displays.DisplaysWidget { } }

  // Notification island: expands the center pill when a notification arrives.
  // When the user disables `omarchy.notifications`, our temporary headless
  // NotificationDaemon takes over org.freedesktop.Notifications so no host
  // toast duplicates the island. Otherwise the island reads Omarchy's
  // live.json snapshot read-only without starting a second server.
  // `bar.notificationIsland: false` in shell.json turns the island off.
  readonly property bool islandEnabled: !(Util.isPlainObject(barConfig) && barConfig.notificationIsland === false)
  readonly property bool notificationShortcutsEnabled: islandEnabled
    && !(Util.isPlainObject(barConfig) && barConfig.notificationShortcuts === false)
  property var _backdropBlurOverride: undefined
  readonly property bool notificationBackdropBlur: _backdropBlurOverride !== undefined
    ? !!_backdropBlurOverride
    : !!(Util.isPlainObject(barConfig) && barConfig.notificationBackdropBlur === true)
  readonly property var notificationService: notificationServiceItem.serverActive
    ? notificationServiceItem
    : (root.shell ? root.shell.firstPartyServiceFor("omarchy.notifications") : null)
  readonly property bool islandDnd: !!(notificationService && notificationService.doNotDisturb)
  property var islandInbox: []
  property var islandSeenKeys: ({})
  readonly property int islandInboxCount: IslandModel.activeCount(islandInbox)
  readonly property int islandUnseenCount: IslandModel.unseenCount(islandInbox, islandSeenKeys)
  readonly property bool islandHasCriticalUnseen: IslandModel.hasCriticalUnseen(islandInbox, islandSeenKeys)
  property var islandItem: null
  // Newest first; islandItem is its head. Length is the exact count of unique
  // active notifications in the open island (no lossy cap at 3).
  property var islandStack: []
  property bool islandExpanded: false
  property bool islandPanelMode: false
  property int islandCloseSerial: 0
  property string islandScreen: ""
  property int islandSerial: 0
  property var islandSeen: null
  property string islandActivateKey: ""
  property int islandHostCount: -1
  property var islandHovered: []
  property bool _backdropBlurRuleApplied: false
  property var _activeBlurBackdrops: []
  property bool _blurEverSynced: false
  property int _blurSeq: 0
  readonly property bool _wantsLiveBackdropBlur: hostReady && notificationBackdropBlur && _activeBlurBackdrops.length > 0
  property bool _shortcutsEverSynced: false
  property int _shortcutSeq: 0

  onHostReadyChanged: {
    if (!hostReady) return
    syncBackdropBlurRule()
    syncNotificationShortcuts()
  }
  onNotificationBackdropBlurChanged: syncBackdropBlurRule()
  onNotificationShortcutsEnabledChanged: syncNotificationShortcuts()

  function setNotificationBackdropBlur(enabled) {
    var next = !!enabled
    _backdropBlurOverride = next
    if (root.shell && typeof root.shell.mutateShellConfig === "function") {
      root.shell.mutateShellConfig(function(config) {
        if (!Util.isPlainObject(config.bar)) config.bar = {}
        config.bar.notificationBackdropBlur = next
      })
    }
    syncBackdropBlurRule()
  }

  function toggleNotificationBackdropBlur() {
    setNotificationBackdropBlur(!notificationBackdropBlur)
  }

  function setBackdropBlurActive(win, active) {
    var next = _activeBlurBackdrops.filter(function(w) { return w !== win })
    if (active) next.push(win)
    if (next.length === _activeBlurBackdrops.length) return
    _activeBlurBackdrops = next
    syncBackdropBlurRule()
  }

  readonly property string _blurLockPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/dicey-bar-notif-blur.lock"
  readonly property string _blurSeqPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/dicey-bar-notif-blur.seq"

  function _nextBlurSeq() {
    _blurSeq += 1
    return String(Date.now()) + String(10000 + (_blurSeq % 90000))
  }

  // Elevate Hyprland's blur to lush 3-pass frosted glass ONLY while the
  // notification backdrop is mapped with blur enabled, and cleanly restore the
  // user's exact previous blur settings when it closes or the bar unloads.
  function _runBackdropBlurSync(want) {
    Util.execArgv(["bash", "-c",
      "lock=$1; seqfile=$2; seq=$3; want=$4\n" +
      "exec 9>\"$lock\" 2>/dev/null && flock -x 9 || true\n" +
      "prev=$(cat \"$seqfile\" 2>/dev/null || echo 0)\n" +
      "if [[ $prev =~ ^[0-9]+$ && $seq =~ ^[0-9]+$ ]] && (( 10#$seq < 10#$prev )); then exit 0; fi\n" +
      "printf '%s\\n' \"$seq\" >\"$seqfile\"\n" +
      "if [[ $want == 1 ]]; then\n" +
      "  hyprctl eval '" +
      "local keys = {\"enabled\",\"size\",\"passes\",\"vibrancy\",\"brightness\",\"noise\",\"new_optimizations\",\"xray\"}; " +
      "if not _G._dicey_saved_blur then " +
      "  local s = {}; for _, k in ipairs(keys) do s[k] = hl.get_config(\"decoration:blur:\" .. k) end; _G._dicey_saved_blur = s " +
      "end; " +
      "local s = _G._dicey_saved_blur; " +
      "hl.config({ decoration = { blur = { " +
      "  enabled = true, " +
      "  size = math.max(s.size or 0, 10), " +
      "  passes = math.max(s.passes or 0, 3), " +
      "  vibrancy = math.max(s.vibrancy or 0, 0.22), " +
      "  brightness = math.min(s.brightness or 1.0, 0.84), " +
      "  noise = math.max(s.noise or 0, 0.015), " +
      "  new_optimizations = true, " +
      "  xray = false " +
      "} } }); " +
      "if not _G._dicey_blur_rule then " +
      "  _G._dicey_blur_rule = true; " +
      "  hl.layer_rule({ match = { namespace = \"^dicey-bar-notification-backdrop$\" }, blur = true, ignore_alpha = 0.01 }) " +
      "end' >/dev/null 2>&1 || true\n" +
      "else\n" +
      "  hyprctl eval 'local s = _G._dicey_saved_blur; if s then _G._dicey_saved_blur = nil; hl.config({ decoration = { blur = s } }) end' >/dev/null 2>&1 || true\n" +
      "fi\n",
      "dicey-notif-blur-sync",
      _blurLockPath,
      _blurSeqPath,
      _nextBlurSeq(),
      want ? "1" : "0"])
  }

  function syncBackdropBlurRule() {
    if (!hostReady) return
    if (_wantsLiveBackdropBlur) {
      if (_backdropBlurRuleApplied) return
      _blurEverSynced = true
      _backdropBlurRuleApplied = true
      _runBackdropBlurSync(true)
    } else if (_blurEverSynced) {
      _blurEverSynced = false
      _backdropBlurRuleApplied = false
      _runBackdropBlurSync(false)
    }
  }

  function releaseBackdropBlur() {
    if (!_blurEverSynced) return
    _blurEverSynced = false
    _backdropBlurRuleApplied = false
    _runBackdropBlurSync(false)
  }

  readonly property string _shortcutLockPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/dicey-bar-notif-shortcuts.lock"
  readonly property string _shortcutSeqPath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/dicey-bar-notif-shortcuts.seq"

  function _nextShortcutSeq() {
    _shortcutSeq += 1
    return String(Date.now()) + String(10000 + (_shortcutSeq % 90000))
  }

  // Register or release collision-free SUPER+N (visible in Omarchy's SUPER+K
  // keybindings menu) and 4-finger swipe UP live in Hyprland without editing
  // user config files. Deferred until hostReady so notificationShortcuts:false
  // is honored; detached scripts serialize on one flock and drop stale ops via
  // a monotonic sequence so teardown/opt-out can never race with registration.
  function _runNotificationShortcutSync(want) {
    Util.execArgv(["bash", "-c",
      "lock=$1; seqfile=$2; seq=$3; want=$4\n" +
      "exec 9>\"$lock\" 2>/dev/null && flock -x 9 || true\n" +
      "prev=$(cat \"$seqfile\" 2>/dev/null || echo 0)\n" +
      "if [[ $prev =~ ^[0-9]+$ && $seq =~ ^[0-9]+$ ]] && (( 10#$seq < 10#$prev )); then exit 0; fi\n" +
      "printf '%s\\n' \"$seq\" >\"$seqfile\"\n" +
      "if [[ $want == 1 ]]; then\n" +
      "  has_super_n=$(hyprctl binds 2>/dev/null | awk '\n" +
      "    /^bind/ { if (m == 64 && tolower(k) == \"n\") found=1; m=\"\"; k=\"\"; next }\n" +
      "    /^\\tmodmask: / { m=$2 }\n" +
      "    /^\\tkey: / { k=$NF }\n" +
      "    END { if (m == 64 && tolower(k) == \"n\") found=1; print found ? 1 : 0 }\n" +
      "  ')\n" +
      "  if [[ $has_super_n == 0 ]]; then\n" +
      "    bind_out=$(hyprctl eval 'if not _G._dicey_notif_bind then hl.bind(\"SUPER + N\", hl.dsp.global(\"dicey:notifications.toggle\"), { description = \"Toggle notification waterfall\" }) end' 2>&1 || true)\n" +
      "    if [[ $bind_out == \"ok\" ]]; then\n" +
      "      hyprctl eval '_G._dicey_notif_bind = true' >/dev/null 2>&1 || true\n" +
      "    fi\n" +
      "  fi\n" +
      "  gesture_out=$(hyprctl eval 'if not _G._dicey_notif_gesture then hl.gesture({ fingers = 4, direction = \"up\", action = function() hl.dispatch(hl.dsp.global(\"dicey:notifications.toggle\")) end }) end' 2>&1 || true)\n" +
      "  if [[ $gesture_out == \"ok\" ]]; then\n" +
      "    hyprctl eval '_G._dicey_notif_gesture = true' >/dev/null 2>&1 || true\n" +
      "  fi\n" +
      "else\n" +
      "  hyprctl eval 'if _G._dicey_notif_bind then _G._dicey_notif_bind = nil; pcall(hl.unbind, \"SUPER + N\") end; if _G._dicey_notif_gesture then _G._dicey_notif_gesture = nil; pcall(hl.gesture, { fingers = 4, direction = \"up\", action = \"unset\" }) end' >/dev/null 2>&1 || true\n" +
      "fi\n",
      "dicey-notif-shortcuts-sync",
      _shortcutLockPath,
      _shortcutSeqPath,
      _nextShortcutSeq(),
      want ? "1" : "0"])
  }

  function syncNotificationShortcuts() {
    if (!hostReady) return
    if (notificationShortcutsEnabled) {
      _shortcutsEverSynced = true
      _runNotificationShortcutSync(true)
    } else if (_shortcutsEverSynced) {
      _shortcutsEverSynced = false
      _runNotificationShortcutSync(false)
    }
  }

  function releaseNotificationShortcuts() {
    if (!_shortcutsEverSynced) return
    _shortcutsEverSynced = false
    _runNotificationShortcutSync(false)
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      if (event && event.name === "configreloaded") {
        root._backdropBlurRuleApplied = false
        root._blurEverSynced = false
        root.syncBackdropBlurRule()
        root.syncNotificationShortcuts()
      }
    }
  }

  Component.onDestruction: {
    releaseNotificationShortcuts()
    releaseBackdropBlur()
  }

  // Collision-free Hyprland GlobalShortcut for 4-finger swipe UP or SUPER+N.
  // qmllint disable unresolved-type required
  GlobalShortcut {
    appid: "dicey"
    name: "notifications.toggle"
    description: "Toggle Dicey Bar notification waterfall"
    onPressed: root.toggleNotificationPanel("gesture", null)
  }
  // qmllint enable unresolved-type required

  Notifications.NotificationService {
    id: notificationServiceItem
    bar: root
    onArrived: function(entry) { root.onLocalNotificationArrived(entry) }
    onSilentArrived: function(entry) { root.onLocalNotificationSilentArrived(entry) }
    onParked: function(key) { root.onLocalNotificationParked(key) }
    onClosed: function(key) { root.onLocalNotificationClosed(key) }
    onToggleWaterfallRequested: function(source) { root.toggleNotificationPanel(source, null) }
    onServerActiveChanged: {
      // Switching feed source resets snapshot tracking and drops stale keys.
      root.islandSeen = null
      root.islandActivateKey = ""
      root.islandInbox = []
      root.islandSeenKeys = ({})
      if (root.islandItem || root.islandPanelMode) root.closeIsland()
    }
  }

  onIslandEnabledChanged: {
    islandSeen = null
    islandActivateKey = ""
    if (!islandEnabled) {
      islandInbox = []
      islandSeenKeys = ({})
      closeIsland()
    }
  }

  function markInboxSeen(rows) {
    var next = {}
    for (var k in islandSeenKeys) next[k] = islandSeenKeys[k]
    var list = rows || islandInbox || []
    for (var i = 0; i < list.length; i++) {
      if (list[i] && list[i].key) next[list[i].key] = true
    }
    islandSeenKeys = next
  }

  function markKeyUnseen(key) {
    if (!key || !islandSeenKeys[key]) return
    var next = {}
    for (var k in islandSeenKeys) {
      if (k !== key) next[k] = islandSeenKeys[k]
    }
    islandSeenKeys = next
  }

  function syncIslandPause() {
    notificationServiceItem.setPaused(islandHovered.length > 0 || islandExpanded || islandPanelMode)
  }

  function setIslandExpanded(expanded) {
    var next = !!expanded && (
      (islandItem !== null && (islandStack || []).length > 1)
      || (islandPanelMode && (islandStack || []).length >= 1)
    )
    if (next === islandExpanded) return
    islandExpanded = next
    if (next) markInboxSeen(islandStack)
    syncIslandPause()
    if (next) {
      islandHold.stop()
    } else if (islandHovered.length === 0 && islandItem && !islandPanelMode) {
      islandHold.interval = 1500
      islandHold.restart()
    }
  }

  function onLocalNotificationArrived(entry) {
    if (!islandEnabled) return
    var parsed = IslandModel.row(entry)
    if (!parsed) return
    markKeyUnseen(parsed.key)
    if (!IslandModel.isEphemeral(parsed)) {
      islandInbox = IslandModel.stacked(islandInbox, [parsed])
    }
    var base = islandInbox.length > 0 ? islandInbox : islandStack
    openIsland([parsed], base)
  }

  function onLocalNotificationSilentArrived(entry) {
    if (!islandEnabled) return
    var parsed = IslandModel.row(entry)
    if (!parsed || IslandModel.isEphemeral(parsed)) return
    islandInbox = IslandModel.stacked(islandInbox, [parsed])
    // Restored rows older than MAX_AGE_SECONDS start seen (quiet meniscus);
    // fresh DND/silenced arrivals start unseen (vivid meniscus).
    var now = Date.now() / 1000
    if (parsed.ts > 0 && now - parsed.ts > IslandModel.MAX_AGE_SECONDS) {
      markInboxSeen([parsed])
    } else {
      markKeyUnseen(parsed.key)
    }
    if (islandExpanded || islandPanelMode) {
      updateIslandStack(islandInbox.slice())
    }
  }

  function onLocalNotificationParked(key) {
    if (!key) return
    if (islandExpanded || islandPanelMode || islandHovered.length > 0) return
    if (islandItem && islandItem.key === key && !islandHold.running) {
      closeIsland()
    }
  }

  function onLocalNotificationClosed(key) {
    if (!key) return
    var nextInbox = IslandModel.removeKey(islandInbox, key)
    if (nextInbox.length !== islandInbox.length) islandInbox = nextInbox
    if (!islandItem && !islandPanelMode) return
    var kept = IslandModel.removeKey(islandStack, key)
    if (kept.length !== islandStack.length) updateIslandStack(kept)
  }

  // Both feeds can remove the lead card or reduce an expanded stack to one.
  function updateIslandStack(rows) {
    if (!rows.length) {
      if (islandPanelMode) {
        islandStack = []
        islandItem = null
        islandExpanded = false
        syncIslandPause()
        return
      }
      closeIsland()
      return
    }
    var headChanged = !islandItem || rows[0].key !== islandItem.key
      || IslandModel.revisionOf(rows[0]) !== IslandModel.revisionOf(islandItem)
    islandStack = rows
    islandItem = rows[0]
    if (islandPanelMode) {
      if (!islandExpanded) setIslandExpanded(true)
      else markInboxSeen(rows)
    } else if (rows.length === 1) {
      setIslandExpanded(false)
    }
    if (headChanged) islandSerial++
  }

  // `text` is null when the snapshot could not be read: keep what was seen,
  // so the next good read does not treat recent rows as new again.
  function readNotificationSnapshot(text) {
    var activate = islandActivateKey
    var hostCount = islandHostCount
    islandActivateKey = ""
    islandHostCount = -1
    if (text === null || notificationServiceItem.serverActive) return
    var rows = IslandModel.parseLive(text)
    // invokeLast targets whichever toast is newest on screen when it runs.
    // The snapshot omits transient toasts and still lists held or leaving
    // ones, so ask only when it agrees with the host's own toast count and
    // its newest row is the island's; otherwise the click just closes.
    if (IslandModel.mayActivate(rows, activate, hostCount))
      Util.execArgv(["omarchy-shell", "notifications", "invokeLast"])
    var result = IslandModel.arrivals(islandSeen, rows, Date.now() / 1000)
    islandSeen = result.seen
    islandInbox = rows.slice().reverse()
    var kept = IslandModel.reconcileStack(islandStack, rows)
    if (result.show) openIsland(result.fresh, kept)
    else if (islandItem || islandPanelMode) updateIslandStack(kept)
  }

  // The newest fresh row leads, even when an existing key is replaced.
  function openIsland(fresh, kept) {
    if (!islandItem && !islandPanelMode) {
      var screenName = focusedScreenName()
      if (!screenName && Quickshell.screens.length) screenName = String(Quickshell.screens[0].name || "")
      islandScreen = screenName
    }
    updateIslandStack(IslandModel.stacked(kept || islandStack, fresh))
    if (!islandExpanded && !islandPanelMode) {
      islandHold.interval = IslandModel.holdMs(islandItem.urgency)
      islandHold.restart()
    }
  }

  function openNotificationPanel(source, targetScreen) {
    if (!islandEnabled || barHidden || vertical) return
    var screenName = targetScreen && targetScreen.name
      ? String(targetScreen.name)
      : focusedScreenName()
    if (!screenName && Quickshell.screens.length) screenName = String(Quickshell.screens[0].name || "")
    if (!screenName) return
    islandHold.stop()
    islandScreen = screenName
    var rows = islandInbox.slice()
    islandStack = rows
    islandItem = rows.length ? rows[0] : null
    islandExpanded = rows.length > 0
    islandPanelMode = true
    markInboxSeen(rows)
    syncIslandPause()
    islandSerial++
  }

  function toggleNotificationPanel(source, targetScreen) {
    if (!islandEnabled || barHidden || vertical) return
    if (islandPanelMode || islandExpanded) {
      islandCloseSerial++
      return
    }
    openNotificationPanel(source, targetScreen)
  }

  function finishClosePanel() {
    closeIsland()
  }

  function closeIsland() {
    islandHold.stop()
    islandPanelMode = false
    islandExpanded = false
    islandItem = null
    islandStack = []
    syncIslandPause()
  }

  function dismissIsland(key, keepOpen) {
    if (!key || !IslandModel.hasKey(islandStack, key)) return
    if (!keepOpen) {
      islandInbox = IslandModel.removeKey(islandInbox, key)
      closeIsland()
    }
    // The local daemon emits closed(key). In snapshot mode hide only our card.
    if (notificationServiceItem.serverActive) notificationServiceItem.dismiss(key)
    else if (keepOpen) onLocalNotificationClosed(key)
  }

  function dismissGroup(keys) {
    if (!Array.isArray(keys) || keys.length === 0) return
    if (notificationServiceItem.serverActive) {
      notificationServiceItem.dismissKeys(keys)
    } else {
      islandInbox = IslandModel.removeKeys(islandInbox, keys)
      updateIslandStack(IslandModel.removeKeys(islandStack, keys))
    }
  }

  function clearAllNotifications() {
    islandInbox = []
    islandSeenKeys = ({})
    if (notificationServiceItem.serverActive) {
      notificationServiceItem.clearAll()
    }
    if (islandPanelMode || islandExpanded) {
      islandCloseSerial++
    } else {
      closeIsland()
    }
  }

  function toggleDnd() {
    if (notificationService) {
      notificationService.setDoNotDisturb(!notificationService.doNotDisturb)
    }
  }

  function activateIsland(key) {
    if (!key || !IslandModel.hasKey(islandStack, key)) return
    islandInbox = IslandModel.removeKey(islandInbox, key)
    closeIsland()
    if (notificationServiceItem.serverActive) {
      notificationServiceItem.activate(key)
      return
    }
    if (islandCount.running) return
    islandActivateKey = key
    islandHostCount = -1
    islandCount.running = true
  }

  Process {
    id: islandCount
    command: ["omarchy-shell", "notifications", "count"]
    stdout: StdioCollector { id: islandCountOutput }
    onExited: function(code) {
      var out = String(islandCountOutput.text || "").trim()
      root.islandHostCount = code === 0 && /^[0-9]{1,4}$/.test(out) ? Number(out) : -1
      notificationSnapshot.reload()
    }
  }

  function setIslandHovered(window, hovered) {
    var next = islandHovered.filter(function(other) { return other !== window })
    if (hovered) next.push(window)
    islandHovered = next
    syncIslandPause()
    // Leaving the pill gives a short grace before it closes.
    if (!hovered && next.length === 0 && !islandExpanded && islandItem && !islandHold.running) {
      islandHold.interval = 1500
      islandHold.restart()
    }
  }

  Timer {
    id: islandHold
    onTriggered: if (root.islandHovered.length === 0 && !root.islandExpanded) root.closeIsland()
  }

  FileView {
    id: notificationSnapshot
    path: root.islandEnabled && !notificationServiceItem.serverActive
      ? root.stateHome + "/omarchy/notifications/live.json" : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readNotificationSnapshot(text())
    onLoadFailed: root.readNotificationSnapshot(null)
  }

  // Workspaces: Dicey Bar's own switcher takes over `omarchy.workspaces`.
  Component { id: workspacesWidgetComponent; Widgets.Workspaces { } }

  component DragGhostPanel: PanelWindow {
    id: ghostWindow

    required property var ghostScreen
    readonly property bool screenMatches: root.barDragScreen === ghostScreen ||
      (root.barDragScreen && ghostScreen && root.barDragScreen.name && ghostScreen.name && root.barDragScreen.name === ghostScreen.name)
    readonly property bool active: root.barDragSource && root.barDragScreen && screenMatches
    readonly property var sourceItem: root.barDragSource ? root.barDragSource.activeItem : null
    readonly property int ghostPadding: Style.space(1)
    readonly property int ghostWidth: sourceItem ? Math.max(1, Math.ceil(sourceItem.width)) : 1
    readonly property int ghostHeight: sourceItem ? Math.max(1, Math.ceil(sourceItem.height)) : 1

    visible: active && sourceItem !== null
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-drag-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only drag feedback. Keep the input region empty so the ghost can
    // sit under the cursor without stealing the MouseArea's active pointer grab.
    mask: Region {}

    Item {
      visible: ghostWindow.visible
      x: Math.round(root.barDragScreenX - root.barDragOffsetX - ghostWindow.ghostPadding)
      y: Math.round(root.barDragScreenY - root.barDragOffsetY - ghostWindow.ghostPadding)
      width: ghostWindow.ghostWidth + ghostWindow.ghostPadding * 2
      height: ghostWindow.ghostHeight + ghostWindow.ghostPadding * 2

      BorderSurface {
        anchors.fill: parent
        color: root.transparent ? "transparent" : root.background
        borderSpec: Border.flat(root.barForeground, 1)
        radius: Math.min(Style.cornerRadius, height / 2)
        opacity: root.transparent ? 0.45 : 0.94
      }

      Image {
        anchors.fill: parent
        anchors.margins: ghostWindow.ghostPadding
        source: root.barDragImageUrl
        fillMode: Image.Stretch
        smooth: true
        opacity: 0.84
      }
    }

    Rectangle {
      readonly property var targetRect: root.barDragTargetGeometry

      visible: ghostWindow.active && targetRect !== null
      x: targetRect ? Math.round(targetRect.x) : 0
      y: targetRect ? Math.round(targetRect.y) : 0
      width: targetRect ? targetRect.width : 0
      height: targetRect ? targetRect.height : 0
      color: Commons.Color.accent
      radius: Math.min(width, height) / 2
    }
  }

  component BarMoveGhostPanel: PanelWindow {
    id: moveGhostWindow

    required property var ghostScreen
    readonly property bool screenMatches: root.barMoveScreen === ghostScreen ||
      (root.barMoveScreen && ghostScreen && root.barMoveScreen.name && ghostScreen.name && root.barMoveScreen.name === ghostScreen.name)
    visible: root.barMoveActive && screenMatches
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "omarchy-bar-move-ghost"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }

    // Visual-only preview of the candidate edge. Keep the input region empty
    // so the overlay never steals the gesture area's active pointer grab.
    mask: Region {}

    // One fixed-geometry slab per edge, crossfaded on candidate changes.
    // Resizing a single slab between edges repaints mid-transition and
    // flickers; fading between static ones does not.
    Repeater {
      model: ["top", "bottom", "left", "right"]

      BorderSurface {
        id: edgeSlab

        required property string modelData
        readonly property bool edgeVertical: modelData === "left" || modelData === "right"
        readonly property int edgeSize: edgeVertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal

        x: modelData === "right" ? parent.width - edgeSize : 0
        y: modelData === "bottom" ? parent.height - edgeSize : 0
        width: edgeVertical ? edgeSize : parent.width
        height: edgeVertical ? parent.height : edgeSize
        color: root.transparent ? "transparent" : root.background
        borderSpec: Border.flat(root.barForeground, 1)
        visible: opacity > 0
        opacity: root.barMoveCandidate === modelData ? (root.transparent ? 0.45 : 0.7) : 0

        Behavior on opacity {
          NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
      }
    }
  }

  component LeftModules: ModuleList {
    entries: root.layoutEntries("left")
    region: "left"
    fixedEdge: "start"
  }

  component RightModules: ModuleList {
    entries: root.layoutEntries("right")
    region: "right"
    fixedEdge: "end"
  }

  // The center sections on a vertical bar: `center` stays anchored around
  // `centerAnchor` (or centered as a group), with `centerBegin` and `centerEnd`
  // above and below it, always shown.
  component CenterModules: Item {
    id: centerRoot

    property var barWindowRef: null
    readonly property var island: root.centerIsland
    readonly property bool dragTrayActive: barWindowRef ? barWindowRef.widgetDragActive : false
    readonly property real dragPocketExtent: Math.max(Style.bar.iconSlot, Style.space(24))
    readonly property real restingHeight: verticalCenterBefore.height + verticalAnchor.height + verticalCenterAfter.height

    Component.onCompleted: {
      if (barWindowRef) {
        barWindowRef.centerBeginZoneItem = verticalBeginZone
        barWindowRef.centerBoxZoneItem = verticalCenterBoxZone
        barWindowRef.centerEndZoneItem = verticalEndZone
      }
    }
    Component.onDestruction: {
      if (barWindowRef) {
        if (barWindowRef.centerBeginZoneItem === verticalBeginZone) barWindowRef.centerBeginZoneItem = null
        if (barWindowRef.centerBoxZoneItem === verticalCenterBoxZone) barWindowRef.centerBoxZoneItem = null
        if (barWindowRef.centerEndZoneItem === verticalEndZone) barWindowRef.centerEndZoneItem = null
      }
    }

    CenterGestureArea { anchors.fill: parent }

    HoverHandler {
      onHoveredChanged: if (centerRoot.barWindowRef) centerRoot.barWindowRef.setCenterHovered(hovered)
    }

    Item {
      id: verticalCenterBoxZone
      readonly property bool emptyDragPocket: centerRoot.dragTrayActive && centerRoot.restingHeight <= 0
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width
      y: emptyDragPocket ? Math.round((parent.height - height) / 2) : (verticalAnchor.y - verticalCenterBefore.height)
      height: emptyDragPocket ? centerRoot.dragPocketExtent : centerRoot.restingHeight
    }

    Item {
      id: verticalBeginZone
      anchors.bottom: verticalCenterBoxZone.top
      anchors.bottomMargin: centerRoot.dragTrayActive ? Style.space(4) : 0
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width
      height: centerRoot.dragTrayActive ? Math.max(verticalBefore.height, centerRoot.dragPocketExtent) : verticalBefore.height

      Rectangle {
        visible: centerRoot.dragTrayActive
        anchors.fill: parent
        anchors.margins: Style.space(2)
        radius: Style.space(4)
        color: root.barDragTargetRegion === "centerBegin"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "centerBegin"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)
      }

      ModuleList {
        id: verticalBefore
        entries: centerRoot.island.before.entries
        regions: centerRoot.island.before.regions
        region: "centerBegin"
        fixedEdge: "end"
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
      }
    }

    ModuleList {
      id: verticalCenterBefore
      entries: centerRoot.island.centerBefore
      region: "center"
      fixedEdge: "end"
      anchors.bottom: verticalAnchor.top
      anchors.horizontalCenter: verticalAnchor.horizontalCenter
    }

    ModuleList {
      id: verticalAnchor
      entries: centerRoot.island.anchor
      region: "center"
      anchors.centerIn: parent
    }

    ModuleList {
      id: verticalCenterAfter
      entries: centerRoot.island.centerAfter
      region: "center"
      fixedEdge: "start"
      anchors.top: verticalAnchor.bottom
      anchors.horizontalCenter: verticalAnchor.horizontalCenter
    }

    Item {
      id: verticalEndZone
      anchors.top: verticalCenterBoxZone.bottom
      anchors.topMargin: centerRoot.dragTrayActive ? Style.space(4) : 0
      anchors.horizontalCenter: parent.horizontalCenter
      width: parent.width
      height: centerRoot.dragTrayActive ? Math.max(verticalAfter.height, centerRoot.dragPocketExtent) : verticalAfter.height

      Rectangle {
        visible: centerRoot.dragTrayActive
        anchors.fill: parent
        anchors.margins: Style.space(2)
        radius: Style.space(4)
        color: root.barDragTargetRegion === "centerEnd"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "centerEnd"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)
      }

      ModuleList {
        id: verticalAfter
        entries: centerRoot.island.after.entries
        regions: centerRoot.island.after.regions
        region: "centerEnd"
        fixedEdge: "start"
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
      }
    }
  }

  // A compact variant of CenterModules for the floating island. `center` stays
  // always visible at rest (pinned around `centerAnchor` when set, or centered
  // as one group), while `centerBegin` and `centerEnd` reveal smoothly via
  // constant-position clip curtains. The sibling `centerIsland` pill hugs each
  // side's actual width so neither the anchor nor resting `center` widgets
  // shift during expansion and zero TransformWatchers fire per frame.
  component IslandCenterModules: Item {
    id: islandCenterRoot

    property var barWindowRef: null
    property bool ready: false
    Component.onCompleted: {
      if (barWindowRef) {
        barWindowRef.centerBeginZoneItem = beforeFlank
        barWindowRef.centerBoxZoneItem = centerBoxZone
        barWindowRef.centerEndZoneItem = afterFlank
      }
      Qt.callLater(function() { ready = true })
    }
    Component.onDestruction: {
      if (barWindowRef) {
        if (barWindowRef.centerBeginZoneItem === beforeFlank) barWindowRef.centerBeginZoneItem = null
        if (barWindowRef.centerBoxZoneItem === centerBoxZone) barWindowRef.centerBoxZoneItem = null
        if (barWindowRef.centerEndZoneItem === afterFlank) barWindowRef.centerEndZoneItem = null
      }
    }

    readonly property var island: root.centerIsland
    // Every entry the island can show, so it hides only when all are gone.
    readonly property var entries: island.before.entries.concat(island.centerBefore, island.anchor, island.centerAfter, island.after.entries)
    readonly property bool dragTrayActive: barWindowRef ? barWindowRef.widgetDragActive : false
    readonly property real dragPocketWidth: Math.max(Style.bar.iconSlot, Style.space(24))
    readonly property real dragPocketGap: dragTrayActive ? Style.space(4) : 0
    readonly property bool showNotifBadge: root.islandEnabled
      && (root.islandInboxCount > 0 || root.islandDnd)
    readonly property real notifBadgeReserve: showNotifBadge ? (centerNotifBadge.width + Style.space(2)) : 0
    readonly property real restingWidth: centerBeforeModules.width + centerAnchorModules.width + centerAfterModules.width + notifBadgeReserve
    // At rest the island hugs `center`. Once hovered or during a widget drag on
    // THIS monitor, reveal `centerBegin` and `centerEnd` on their own sides
    // without moving `centerAnchor` off the physical display center.
    readonly property bool flanksExpanded: (barWindowRef ? barWindowRef.panelCenterExpanded : false) || restingWidth <= 0
    property real flankProgress: flanksExpanded ? 1 : 0
    readonly property bool flanksVisible: (barWindowRef ? barWindowRef.panelCenterRevealHeld : false) || flanksExpanded || flankProgress > 0.001
    readonly property real flankOpacity: Math.max(0, Math.min(1, (flankProgress - 0.08) / 0.92))
    readonly property real beforeFlankTargetWidth: dragTrayActive ? Math.max(beforeAnchor.width, dragPocketWidth) : beforeAnchor.width
    readonly property real afterFlankTargetWidth: dragTrayActive ? Math.max(afterAnchor.width, dragPocketWidth) : afterAnchor.width
    readonly property real beforeFlankWidth: beforeFlankTargetWidth * flankProgress
    readonly property real afterFlankWidth: afterFlankTargetWidth * flankProgress
    readonly property real emptyCenterHalf: centerBoxZone.emptyDragPocket ? dragPocketWidth / 2 : 0
    readonly property real beforeGapWidth: beforeFlankWidth > 0 ? dragPocketGap * flankProgress : 0
    readonly property real afterGapWidth: afterFlankWidth > 0 ? dragPocketGap * flankProgress : 0
    property real animatedAnchorWidth: centerAnchorModules.width
    readonly property real visualLeftExtent: animatedAnchorWidth / 2 + centerBeforeModules.width + emptyCenterHalf + beforeFlankWidth + beforeGapWidth
    readonly property real visualRightExtent: animatedAnchorWidth / 2 + centerAfterModules.width + notifBadgeReserve + emptyCenterHalf + afterFlankWidth + afterGapWidth
    readonly property real visualWidth: visualLeftExtent + visualRightExtent
    readonly property real visualCenterOffset: (visualRightExtent - visualLeftExtent) / 2
    readonly property bool hovered: beforeFlankHover.hovered || centerBeforeHover.hovered || centerAnchorHover.hovered || centerAfterHover.hovered || notifBadgeHover.containsMouse || afterFlankHover.hovered

    Behavior on flankProgress {
      enabled: islandCenterRoot.ready
      NumberAnimation {
        duration: Style.duration(islandCenterRoot.flanksExpanded ? 240 : 200)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    Behavior on animatedAnchorWidth {
      enabled: islandCenterRoot.ready && centerAnchorModules.width > 0
      NumberAnimation {
        duration: Style.duration(200)
        easing.type: Easing.Bezier
        easing.bezierCurve: Style.easeOut
      }
    }

    // Keep implicitWidth tied to resting `center` (or flanks/drag pockets when
    // `center` is absent) so hovering flanks never resizes this item or shifts
    // child coords, and an empty center island still opens drop pockets on drag.
    implicitWidth: restingWidth > 0 ? restingWidth : (beforeFlankWidth + afterFlankWidth + (centerBoxZone.emptyDragPocket ? dragPocketWidth : 0))
    implicitHeight: Math.max(
      beforeAnchor.height,
      centerBeforeModules.height,
      centerAnchorModules.height,
      centerAfterModules.height,
      afterAnchor.height,
      dragTrayActive ? root.barSize : 0
    )
    width: implicitWidth
    height: implicitHeight

    Item {
      id: centerBoxZone
      readonly property bool emptyDragPocket: islandCenterRoot.dragTrayActive && islandCenterRoot.restingWidth <= 0
      x: emptyDragPocket ? Math.round((parent.width - width) / 2) : (centerAnchorModules.x - centerBeforeModules.width)
      width: emptyDragPocket ? islandCenterRoot.dragPocketWidth : islandCenterRoot.restingWidth
      height: parent.height
      anchors.verticalCenter: parent.verticalCenter

      Rectangle {
        visible: centerBoxZone.emptyDragPocket
        anchors.fill: parent
        anchors.topMargin: Style.space(2)
        anchors.bottomMargin: Style.space(2)
        radius: Style.space(4)
        color: root.barDragTargetRegion === "center"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "center"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)
      }
    }

    Item {
      id: beforeFlank
      anchors.right: centerBoxZone.left
      anchors.rightMargin: islandCenterRoot.dragPocketGap * islandCenterRoot.flankProgress
      anchors.verticalCenter: parent.verticalCenter
      width: islandCenterRoot.beforeFlankWidth
      height: parent.height
      clip: true

      HoverHandler { id: beforeFlankHover }

      Rectangle {
        id: beforeTrayPocket
        visible: islandCenterRoot.dragTrayActive && islandCenterRoot.flanksVisible
        anchors.fill: parent
        anchors.topMargin: Style.space(2)
        anchors.bottomMargin: Style.space(2)
        radius: Style.space(4)
        opacity: islandCenterRoot.flankOpacity
        color: root.barDragTargetRegion === "centerBegin"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "centerBegin"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)

        Text {
          visible: beforeAnchor.width <= 0
          anchors.centerIn: parent
          text: "+"
          textFormat: Text.PlainText
          font.pixelSize: Style.font.caption
          color: root.barDragTargetRegion === "centerBegin"
            ? Commons.Color.accent
            : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.5)
        }
      }

      ModuleList {
        id: beforeAnchor
        layoutVisible: islandCenterRoot.flanksVisible
        // Load providers such as Weather before hover so their first icon paint
        // is immediate, while the hidden Loader keeps the resting island compact.
        keepLoaded: true
        entries: islandCenterRoot.island.before.entries
        regions: islandCenterRoot.island.before.regions
        region: "centerBegin"
        fixedEdge: "end"
        // Hover-revealed flanks already hide their widgets until the island opens,
        // so tell widgets like Omarchy 4.6's omarchy.indicators not to require a
        // second hover inside the blank flank.
        inTraySection: islandCenterRoot.island.anchor.length > 0
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        opacity: islandCenterRoot.flankOpacity
      }
    }

    ModuleList {
      id: centerBeforeModules
      entries: islandCenterRoot.island.centerBefore
      region: "center"
      fixedEdge: "end"
      anchors.right: centerAnchorModules.left
      anchors.verticalCenter: parent.verticalCenter

      HoverHandler { id: centerBeforeHover }
    }

    ModuleList {
      id: centerAnchorModules
      entries: islandCenterRoot.island.anchor
      region: "center"
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.verticalCenter: parent.verticalCenter

      HoverHandler { id: centerAnchorHover }
    }

    ModuleList {
      id: centerAfterModules
      entries: islandCenterRoot.island.centerAfter
      region: "center"
      fixedEdge: "start"
      anchors.left: centerAnchorModules.right
      anchors.verticalCenter: parent.verticalCenter

      HoverHandler { id: centerAfterHover }
    }

    // Refined, borderless inline notification count integrated beside the clock
    // with a hairline separator (no heavy boxy chip border).
    Item {
      id: centerNotifBadge
      visible: islandCenterRoot.showNotifBadge
      anchors.left: centerAfterModules.right
      anchors.leftMargin: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter
      height: Math.max(Style.space(18), centerNotifBadgeRow.implicitHeight + Style.space(4))
      width: visible ? (notifHairline.width + Style.space(12) + centerNotifBadgeRow.implicitWidth + Style.space(8)) : 0
      readonly property bool urgent: root.islandHasCriticalUnseen && !root.islandDnd
      readonly property bool unseen: root.islandUnseenCount > 0 && !root.islandDnd
      readonly property color tone: urgent ? Commons.Color.urgent : Commons.Color.accent

      Rectangle {
        id: notifHairline
        anchors.left: parent.left
        anchors.leftMargin: Style.space(5)
        anchors.verticalCenter: parent.verticalCenter
        width: 1
        height: Style.space(11)
        radius: 0.5
        color: Qt.rgba(root.barForeground.r, root.barForeground.g, root.barForeground.b, 0.20)
      }

      Rectangle {
        id: centerNotifPill
        anchors.left: notifHairline.right
        anchors.leftMargin: Style.space(4)
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        height: parent.height
        radius: Style.space(4)
        color: notifBadgeHover.containsMouse
          ? Qt.rgba(root.barForeground.r, root.barForeground.g, root.barForeground.b, 0.10)
          : "transparent"

        Behavior on color {
          ColorAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
        }

        Row {
          id: centerNotifBadgeRow
          anchors.centerIn: parent
          spacing: Style.space(4)

          Item {
            visible: centerNotifBadge.unseen || centerNotifBadge.urgent
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(8)
            height: Style.space(8)

            Rectangle {
              anchors.centerIn: parent
              width: Style.space(8)
              height: width
              radius: width / 2
              color: Qt.rgba(centerNotifBadge.tone.r, centerNotifBadge.tone.g, centerNotifBadge.tone.b, 0.24)
            }

            Rectangle {
              anchors.centerIn: parent
              width: Style.space(4)
              height: width
              radius: width / 2
              color: centerNotifBadge.tone
            }
          }

          Text {
            visible: root.islandDnd
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "\u{f009b}"
            color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.85)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Text {
            visible: root.islandInboxCount > 0
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: String(root.islandInboxCount)
            color: centerNotifBadge.urgent
              ? Commons.Color.urgent
              : (centerNotifBadge.unseen
                  ? Commons.Color.accent
                  : Qt.rgba(root.barForeground.r, root.barForeground.g, root.barForeground.b, 0.64))
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: centerNotifBadge.unseen || centerNotifBadge.urgent
          }
        }
      }

      MouseArea {
        id: notifBadgeHover
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: function(mouse) {
          mouse.accepted = true
          if (islandCenterRoot.barWindowRef) islandCenterRoot.barWindowRef.collapseCenter()
          root.toggleNotificationPanel("badge", islandCenterRoot.barWindowRef ? islandCenterRoot.barWindowRef.screen : null)
        }
      }
    }

    Item {
      id: afterFlank
      anchors.left: centerBoxZone.right
      anchors.leftMargin: islandCenterRoot.dragPocketGap * islandCenterRoot.flankProgress
      anchors.verticalCenter: parent.verticalCenter
      width: islandCenterRoot.afterFlankWidth
      height: parent.height
      clip: true

      HoverHandler { id: afterFlankHover }

      Rectangle {
        id: afterTrayPocket
        visible: islandCenterRoot.dragTrayActive && islandCenterRoot.flanksVisible
        anchors.fill: parent
        anchors.topMargin: Style.space(2)
        anchors.bottomMargin: Style.space(2)
        radius: Style.space(4)
        opacity: islandCenterRoot.flankOpacity
        color: root.barDragTargetRegion === "centerEnd"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.07)
        border.width: 1
        border.color: root.barDragTargetRegion === "centerEnd"
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.65)
          : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.22)

        Text {
          visible: afterAnchor.width <= 0
          anchors.centerIn: parent
          text: "+"
          textFormat: Text.PlainText
          font.pixelSize: Style.font.caption
          color: root.barDragTargetRegion === "centerEnd"
            ? Commons.Color.accent
            : Qt.rgba(root.themeForeground.r, root.themeForeground.g, root.themeForeground.b, 0.5)
        }
      }

      ModuleList {
        id: afterAnchor
        layoutVisible: islandCenterRoot.flanksVisible
        keepLoaded: true
        entries: islandCenterRoot.island.after.entries
        regions: islandCenterRoot.island.after.regions
        region: "centerEnd"
        fixedEdge: "start"
        inTraySection: islandCenterRoot.island.anchor.length > 0
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        opacity: islandCenterRoot.flankOpacity
      }
    }
  }

  component CenterGestureArea: MouseArea {
    id: gestureArea

    property bool dragging: false
    property bool suppressClick: false
    property real pressedX: 0
    property real pressedY: 0
    readonly property real dragThreshold: Style.space(4)

    acceptedButtons: Qt.LeftButton
    cursorShape: dragging ? Qt.ClosedHandCursor : Qt.ArrowCursor
    pressAndHoldInterval: 200

    function startDrag(x, y) {
      if (dragging) return
      dragging = true
      root.beginBarMove(root.targetWindow(gestureArea))
      var scenePoint = gestureArea.mapToItem(null, x, y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onPressed: function(mouse) {
      dragging = false
      suppressClick = false
      pressedX = mouse.x
      pressedY = mouse.y
    }

    onPressAndHold: function(mouse) {
      startDrag(mouse.x, mouse.y)
    }

    onPositionChanged: function(mouse) {
      if (!(mouse.buttons & Qt.LeftButton)) return

      if (!dragging) {
        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance < dragThreshold) return
        startDrag(mouse.x, mouse.y)
        return
      }

      var scenePoint = gestureArea.mapToItem(null, mouse.x, mouse.y)
      root.updateBarMove(root.windowScreenPoint(scenePoint, root.barMoveWindow))
    }

    onReleased: function(mouse) {
      if (!dragging) return
      dragging = false
      suppressClick = true
      root.finishBarMove()
      mouse.accepted = true
    }

    onCanceled: {
      dragging = false
      suppressClick = false
      root.clearBarMove()
    }

    onClicked: function(mouse) {
      if (suppressClick) {
        suppressClick = false
        mouse.accepted = true
      }
    }

    onDoubleClicked: function(mouse) {
      if (suppressClick) {
        suppressClick = false
        return
      }
      if (mouse.button === Qt.LeftButton) {
        root.toggleTransparency()
        mouse.accepted = true
      }
    }
  }

  component ModuleList: Loader {
    id: moduleListRoot

    property var entries: []
    // Each entry's own section, where a list mixes them (the center island's
    // flanks); `region` otherwise.
    property var regions: []
    property string region: ""
    property string fixedEdge: "center"
    property bool inTraySection: false
    property bool keepLoaded: false
    property bool layoutVisible: true

    visible: layoutVisible && entries.length > 0
    // Hidden lists do not build their modules unless they opt in: the
    // compact island flanks set keepLoaded so provider-backed icons are ready
    // when hover reveals them.
    // Effective visibility also changes when a monitor remaps its bar surface.
    // Keep widget instances and their pending confirmation alive during that.
    active: (layoutVisible || keepLoaded) && entries.length > 0
    sourceComponent: root.vertical ? verticalModuleList : horizontalModuleList
    width: item ? item.implicitWidth : 0
    height: item ? item.implicitHeight : 0

    Component {
      id: horizontalModuleList

      Row {
        spacing: 0

        Repeater {
          model: moduleListRoot.entries

          ModuleSlot {
            required property var modelData
            required property int index
            entry: modelData
            region: moduleListRoot.regions[index] || moduleListRoot.region
            fixedEdge: moduleListRoot.fixedEdge
            inTraySection: moduleListRoot.inTraySection
          }
        }
      }
    }

    Component {
      id: verticalModuleList

      Column {
        spacing: 0

        Repeater {
          model: moduleListRoot.entries

          ModuleSlot {
            required property var modelData
            required property int index
            entry: modelData
            region: moduleListRoot.regions[index] || moduleListRoot.region
            fixedEdge: moduleListRoot.fixedEdge
            inTraySection: moduleListRoot.inTraySection
          }
        }
      }
    }
  }

  component ModuleSlot: Item {
    id: slot

    required property var entry
    property string region: ""
    property string fixedEdge: "center"
    property bool inTraySection: false
    readonly property string moduleName: root.entryId(entry)
    readonly property var moduleSettings: root.entrySettings(entry)
    readonly property string customType: root.customModuleType(entry)
    // Re-evaluate when the registry mutates (Component reference changes,
    // plugin enabled/disabled, etc.). Reading the `widgets` property creates
    // the binding dependency — the wrapped function call alone wouldn't.
    readonly property var registryComponent: {
      var w = root.barWidgetRegistry.widgets
      if (customType) return null
      var registryName = root.canonicalWidgetId(moduleName)
      // Dicey Bar's built-in Displays panel takes over `omarchy.monitor` and
      // also answers the standalone `dicey.displays` id.
      if (root.isDisplaysWidgetId(registryName)) return displaysWidgetComponent
      if (registryName === "omarchy.workspaces") return workspacesWidgetComponent
      return w[registryName] ? w[registryName].component : null
    }
    readonly property bool qmlCustom: customType === "qml"
    readonly property bool commandCustom: customType === "command"
    readonly property bool registered: registryComponent !== null
    readonly property var activeItem: moduleLoader.item
    readonly property bool hovered: moduleHover.hovered
    readonly property bool dragSource: root.barDragSource === slot
    readonly property bool panelOpen: root.activePopout === slot.activeItem
    property bool panelChromeAlive: false
    property bool hoverClickable: false
    property var _lastInjectedItem: null
    onPanelOpenChanged: {
      if (panelOpen) {
        panelChromeUnloadTimer.stop()
        panelChromeAlive = true
      } else if (panelChromeAlive) {
        if (Style.duration(220) <= 0) panelChromeAlive = false
        else panelChromeUnloadTimer.restart()
      }
    }
    Timer {
      id: panelChromeUnloadTimer
      interval: Math.max(1, Style.duration(220))
      onTriggered: if (!slot.panelOpen) slot.panelChromeAlive = false
    }
    // Modules bigger than the mark they want (a text label in a padded slot,
    // a multi-line stack on a vertical bar) can say how long the open-panel
    // dot should be along the bar, so it tracks what the module paints
    // instead of a fraction of whatever slot it happens to fill.
    readonly property real panelIndicatorExtent: {
      if (!panelChromeAlive) return 0
      var key = root.vertical ? "openPanelIndicatorHeight" : "openPanelIndicatorWidth"
      var hint = activeItem && key in activeItem ? activeItem[key] : undefined
      if (hint !== undefined && hint !== null && hint > 0) return Math.round(hint)
      return Math.max(Style.space(10), Math.round((root.vertical ? slot.height : slot.width) * 0.55))
    }
    implicitWidth: activeItem && activeItem.visible ? (root.vertical ? root.barSize : activeItem.implicitWidth) : 0
    implicitHeight: activeItem && activeItem.visible ? activeItem.implicitHeight : 0
    width: implicitWidth
    height: implicitHeight
    z: modulePointer.dragging ? 100 : 0

    function updateHoverClickable() {
      if (!moduleHover.hovered) {
        hoverClickable = false
        return
      }
      var pt = moduleHover.point.position
      hoverClickable = root.moduleClickTargetAt(slot, pt.x, pt.y) !== null
    }

    Component.onCompleted: root.registerModuleSlot(slot)
    Component.onDestruction: {
      if (root.barDragSource === slot) root.clearBarDrag()
      root.unregisterModuleSlot(slot)
    }

    HoverHandler {
      id: moduleHover
      onHoveredChanged: slot.updateHoverClickable()
      onPointChanged: if (hovered) slot.updateHoverClickable()
    }

    Loader {
      active: slot.dragSource
      anchors.fill: parent
      sourceComponent: Component {
        BorderSurface {
          anchors.fill: parent
          anchors.margins: Style.space(1)
          color: root.transparent ? "transparent" : root.background
          borderSpec: Border.flat(root.barForeground, 1)
          radius: Math.min(Style.cornerRadius, height / 2)
          opacity: root.transparent ? 0.22 : 0.32
        }
      }
    }

    Loader {
      id: moduleLoader
      active: true
      sourceComponent: slot.qmlCustom ? null : (slot.registered ? slot.registryComponent : (slot.commandCustom ? customCommandModuleComponent : emptyModuleComponent))
      source: slot.qmlCustom ? root.customModuleSource(slot.entry) : ""
      anchors.fill: parent
      opacity: slot.dragSource ? 0.22 : 1.0
      onLoaded: {
        slot._lastInjectedItem = item
        slot.injectProps()
      }
    }

    // The tray widget offers an area in its drawer for the tray section
    // (`sectionHost`); fill it with that section's widgets.
    readonly property bool hostsTraySection: region !== "tray" && !!activeItem && "sectionHost" in activeItem

    function traySectionContains(x, y) {
      var area = hostsTraySection ? activeItem.sectionHost : null
      return !!area && area.width > 0 && area.height > 0 && root.itemContainsPoint(area, slot, x, y)
    }
    Loader {
      id: traySectionLoader
      readonly property Item host: slot.hostsTraySection ? slot.activeItem.sectionHost : null
      parent: host || slot
      active: !!host
      sourceComponent: traySectionComponent
    }

    Binding {
      target: traySectionLoader.item
      property: "fixedEdge"
      when: !!traySectionLoader.item
      value: slot.hostsTraySection && "sectionEdge" in slot.activeItem ? slot.activeItem.sectionEdge : "center"
    }

    Binding {
      target: traySectionLoader.item
      property: "hostSlot"
      when: !!traySectionLoader.item
      value: slot
    }

    // Lazy-load the open-panel spotlight (behind icon, z: -1) and glowing rail
    // (above icon, z: 50) so idle slots do not hold a gradient Rectangle,
    // RectangularShadow, and three Behaviors each.
    Loader {
      id: openPanelSpotlightLoader
      anchors.fill: parent
      z: -1
      active: slot.panelChromeAlive
      sourceComponent: openPanelSpotlightComponent
    }

    Component {
      id: openPanelSpotlightComponent
      // Soft upward spotlight illuminating the clicked icon above its active rail.
      Rectangle {
        id: spotlightRect
        property bool mounted: false
        Component.onCompleted: Qt.callLater(function() { mounted = true })
        anchors.fill: parent
        anchors.margins: Style.space(2)
        radius: Style.space(4)
        opacity: mounted && slot.panelOpen && !slot.dragSource ? 1 : 0
        visible: opacity > 0
        gradient: Gradient {
          GradientStop {
            position: 0.0
            color: root.position === "bottom"
              ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
              : "transparent"
          }
          GradientStop {
            position: 1.0
            color: root.position === "bottom"
              ? "transparent"
              : Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
          }
        }

        Behavior on opacity {
          NumberAnimation {
            duration: Style.duration(200)
            easing.type: Easing.Bezier
            easing.bezierCurve: Style.easeOut
          }
        }
      }
    }

    Loader {
      id: openPanelIndicatorLoader
      anchors.fill: parent
      z: 50
      active: slot.panelChromeAlive
      sourceComponent: openPanelIndicatorComponent
    }

    Component {
      id: openPanelIndicatorComponent
      Item {
        id: indicatorHost
        property bool mounted: false
        Component.onCompleted: Qt.callLater(function() { mounted = true })
        anchors.fill: parent

        Rectangle {
          id: openPanelIndicator

          readonly property int inset: Style.space(2)
          readonly property bool openNow: indicatorHost.mounted && slot.panelOpen && !slot.dragSource
          // A multi-target widget can point at the particular tile being previewed.
          property real offset: slot.activeItem && "openPanelIndicatorOffset" in slot.activeItem
            ? slot.activeItem.openPanelIndicatorOffset : 0
          Behavior on offset {
            enabled: openPanelIndicator.opacity > 0
            NumberAnimation { duration: Style.duration(110); easing.type: Easing.OutCubic }
          }
          property real revealScale: openNow ? 1 : 0.35

          visible: opacity > 0
          opacity: openNow ? 0.95 : 0
          color: Commons.Color.accent
          radius: Math.min(width, height) / 2
          width: root.vertical ? Style.space(2) : slot.panelIndicatorExtent
          height: root.vertical ? slot.panelIndicatorExtent : Style.space(2)
          // The mark sits on the module's inner edge — the one facing the
          // desktop — so it underlines a top bar, overlines a bottom one, and
          // points inward from a left or right one. It reads as pointing at the
          // panel that opens on that side.
          x: root.vertical
            ? (root.position === "left" ? parent.width - width - inset : inset)
            : Math.round((parent.width - width) / 2 + offset)
          y: root.vertical
            ? Math.round((parent.height - height) / 2 + offset)
            : (root.position === "top" ? parent.height - height - inset : inset)
          transform: Scale {
            origin.x: openPanelIndicator.width / 2
            origin.y: openPanelIndicator.height / 2
            xScale: root.vertical ? 1 : openPanelIndicator.revealScale
            yScale: root.vertical ? openPanelIndicator.revealScale : 1
          }

          RectangularShadow {
            anchors.fill: parent
            radius: parent.radius
            blur: Style.space(10)
            spread: Style.space(1)
            color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.72)
            z: -1
          }

          Behavior on opacity {
            NumberAnimation {
              duration: Style.duration(180)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }

          Behavior on revealScale {
            NumberAnimation {
              duration: Style.duration(200)
              easing.type: Easing.Bezier
              easing.bezierCurve: Style.easeOut
            }
          }
        }
      }
    }

    MouseArea {
      id: modulePointer

      property bool dragging: false
      property bool suppressClick: false
      property real pressedX: 0
      property real pressedY: 0
      readonly property bool canReorder: root.shell && typeof root.shell.mutateShellConfig === "function"
      readonly property real dragThreshold: Style.space(4)

      anchors.fill: parent
      acceptedButtons: Qt.LeftButton
      enabled: slot.visible && slot.width > 0 && slot.height > 0
      propagateComposedEvents: true
      cursorShape: slot.hoverClickable ? Qt.PointingHandCursor : Qt.ArrowCursor
      // Do not assign drag.target here: ModuleSlot is owned by Row/Column
      // positioners, and mutating slot.x/slot.y can leave stale offsets that
      // make neighboring modules overlap after a small aborted drag.

      onPressed: function(mouse) {
        // A press on a widget in the tray's drawer belongs to that widget's
        // own slot, underneath this one, so it drags that widget, not the tray.
        if (slot.traySectionContains(mouse.x, mouse.y)) {
          mouse.accepted = false
          return
        }
        dragging = false
        suppressClick = false
        pressedX = mouse.x
        pressedY = mouse.y
        root.clearBarDrag()
      }

      onPositionChanged: function(mouse) {
        if (!canReorder || !(mouse.buttons & Qt.LeftButton)) return

        var distance = Math.abs(mouse.x - pressedX) + Math.abs(mouse.y - pressedY)
        if (distance >= dragThreshold) {
          if (!dragging) {
            root.barDragWindow = root.targetWindow(slot.activeItem) || root.targetWindow(slot)
            root.barDragScreen = root.barDragWindow ? root.barDragWindow.screen : null
            root.barDragOffsetX = pressedX
            root.barDragOffsetY = pressedY
            root.captureBarDragGhost(slot)
            root.barDragSource = slot
          }
          dragging = true
          root.hideTooltip(slot.activeItem)
        }

        if (dragging) {
          var scenePoint = slot.mapToItem(null, mouse.x, mouse.y)
          var screenPoint = root.barDragScreenPoint(scenePoint)
          root.barDragSceneX = scenePoint.x
          root.barDragSceneY = scenePoint.y
          root.barDragScreenX = screenPoint.x
          root.barDragScreenY = screenPoint.y

          var drop = root.moduleDropAtScene(scenePoint, slot)
          root.barDragTarget = drop && drop.slot ? drop.slot : null
          root.barDragTargetRegion = drop ? (drop.region || (drop.slot ? drop.slot.region : "")) : ""
          root.barDragAfter = drop ? !!drop.after : false
          root.barDragTargetGeometry = drop ? root.dropMarkerRect(drop) : null
        }
      }

      onReleased: function(mouse) {
        var wasDragging = dragging
        var targetSlot = root.barDragTarget
        var targetRegion = root.barDragTargetRegion
        var afterTarget = root.barDragAfter

        if (wasDragging) {
          var finalDrop = root.moduleDropAtScene(slot.mapToItem(null, mouse.x, mouse.y), slot)
          targetSlot = finalDrop && finalDrop.slot ? finalDrop.slot : null
          targetRegion = finalDrop ? (finalDrop.region || (finalDrop.slot ? finalDrop.slot.region : "")) : ""
          afterTarget = finalDrop ? !!finalDrop.after : false
          suppressClick = true
        }

        dragging = false
        root.clearBarDrag()

        if (wasDragging && (targetSlot || targetRegion)) {
          root.dropBarModuleAtTarget(slot, targetSlot, targetRegion, afterTarget)
          mouse.accepted = true
        } else if (!wasDragging) {
          mouse.accepted = false
        }
      }

      onCanceled: {
        dragging = false
        suppressClick = false
        root.clearBarDrag()
      }

      onClicked: function(mouse) {
        if (suppressClick) {
          suppressClick = false
          mouse.accepted = true
          return
        }

        if (!root.pressModuleClickTarget(slot, mouse.button, mouse.x, mouse.y)) mouse.accepted = false
      }
    }

    onActiveItemChanged: {
      if (activeItem && activeItem !== _lastInjectedItem) {
        _lastInjectedItem = activeItem
        Qt.callLater(injectProps)
      }
    }
    onModuleSettingsChanged: injectProps()
    onFixedEdgeChanged: injectProps()
    onInTraySectionChanged: injectProps()

    function injectProps() {
      var target = activeItem
      if (!target) return
      // Ahead of bar: a widget can start laying itself out the moment it has
      // a bar, as omarchy.indicators does when reporting active states.
      if ("fixedEdge" in target) target.fixedEdge = fixedEdge
      if ("inTraySection" in target) target.inTraySection = inTraySection
      if ("bar" in target) target.bar = root
      if ("moduleName" in target) target.moduleName = moduleName
      if ("settings" in target) target.settings = moduleSettings
    }

    Component {
      id: customCommandModuleComponent
      CustomCommandModule { entry: slot.entry }
    }
  }

  component CustomCommandModule: WidgetButton {
    id: customRoot

    required property var entry
    readonly property string moduleName: root.entryId(entry)
    readonly property var settings: root.entrySettings(entry)
    property string outputText: ""
    property string outputTooltip: ""
    property bool outputActive: false

    function setting(name, fallback) {
      var value = settings ? settings[name] : undefined
      return value === undefined || value === null ? fallback : value
    }

    function update(raw) {
      var data = Util.parseModuleJson(raw)
      var klass = data.class || data.alt || ""

      outputText = data.text || String(raw || "").trim()
      outputTooltip = data.tooltip || String(setting("tooltip", ""))
      outputActive = klass === "active" || (Array.isArray(klass) && klass.indexOf("active") !== -1)
    }

    bar: root
    text: outputText || String(setting("text", ""))
    tooltipText: outputTooltip || String(setting("tooltip", ""))
    active: outputActive
    keepSpace: setting("keepSpace", false) === true
    horizontalMargin: Number(setting("horizontalMargin", 7.5))
    verticalPadding: Number(setting("verticalPadding", 6))
    fontSize: Number(setting("fontSize", 12))

    onPressed: function(button) {
      var command = ""
      if (button === Qt.RightButton)
        command = String(setting("onRightClick", ""))
      else if (button === Qt.MiddleButton)
        command = String(setting("onMiddleClick", ""))
      else
        command = String(setting("onClick", ""))

      if (command) root.run(command)
    }

    Process {
      id: customProc
      command: ["bash", "-c", String(customRoot.setting("exec", ""))]
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: customRoot.update(text)
      }
    }

    Timer {
      interval: Math.max(1, Number(customRoot.setting("interval", 5))) * 1000
      running: !root.barHidden && String(customRoot.setting("exec", "")) !== ""
      repeat: true
      triggeredOnStart: true
      onTriggered: root.runProcess(customProc)
    }
  }
}
