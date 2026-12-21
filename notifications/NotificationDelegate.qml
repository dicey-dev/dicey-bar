import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import ".."
import "../NotificationIslandModel.js" as IslandModel

// Individual notification card or collapsed group stack inside NotificationWaterfall.
// Derives open/close cascade geometry from controller.progress (one reversible
// master timeline) and renders calm resting surfaces with behind-card swipe reveal.
Item {
  id: cardDelegate
  objectName: "waterfallCardDelegate"

  required property var bar
  required property var controller
  required property var listView
  required property int index
  required property string entryId
  required property string kind
  required property string groupId
  required property int groupCount
  required property bool groupExpanded
  required property bool isGroupLead
  required property int groupMemberIndex
  required property real gapAfter
  required property string revision
  required property real expandedWidth
  required property real swipeMargin
  required property real minCardHeight
  required property real cardRadius
  required property real cardPadX
  required property real cardPadY
  required property bool compactLayout
  required property real groupPeekRoom
  required property real anchorStartWidth
  required property real anchorStartHeight
  required property real anchorStartRadius
  required property bool blurActive
  required property double nowSeconds
  required property bool bottomBar
  property string stickyGroupId: ""

  signal delegateCreated()
  signal delegateDestroyed(var delegateRef)
  signal swipeCommitted(var keys)

  readonly property var entry: {
    let _rev = revision
    return listView && listView.entryMap ? (listView.entryMap[entryId] || null) : null
  }
  readonly property string itemKey: entry && entry.item ? entry.item.key : ""
  function _deferDismissKeys(keys) {
    let targetController = controller
    if (!targetController || !keys || keys.length === 0) return
    Qt.callLater(function() { targetController.commitDismissedKeys(keys) })
  }

  onItemKeyChanged: {
    // When a retained slot (such as an expanded group's stable `"group:<id>"`
    // lead) transitions to a different notification, defer any already-committed
    // dismissal via the surviving controller so mutating inbox never re-enters
    // displayEntries while syncEntryModel() is mid-update.
    if (itemKey !== "" && (swipeDismissing || swipeDragging || Math.abs(swipeX) > 0.5)) {
      swipeReleaseAnim.stop()
      if (swipeDismissing && _pendingDismissKeys.length > 0) {
        let keys = _pendingDismissKeys
        _pendingDismissKeys = []
        _deferDismissKeys(keys)
      }
      swipeDragging = false
      swipeDismissing = false
      swipeDir = 0
      swipeX = 0
    }
  }
  readonly property bool isCollapsedGroup: kind === "group"
  // Honest stack depth: 2 items -> 1 peek lip (2 cards total), 3 items -> 2 lips
  // (3 cards total), >3 items -> 2 lips (3 cards total) + centered overflow dots.
  readonly property int peekLipCount: isCollapsedGroup ? Math.max(0, Math.min(2, groupCount - 1)) : 0
  readonly property bool hasGroupOverflow: isCollapsedGroup && groupCount > 3
  readonly property real lipStep: Style.space(5)
  readonly property real overflowIndicatorRoom: hasGroupOverflow ? Style.space(10) : 0
  readonly property real effectivePeekRoom: isCollapsedGroup ? (peekLipCount * lipStep + overflowIndicatorRoom) : 0
  readonly property bool isGroupTopVisual: groupExpanded && (bottomBar ? groupMemberIndex >= groupCount - 1 : groupMemberIndex === 0)
  readonly property bool isGroupBottomVisual: groupExpanded && (bottomBar ? groupMemberIndex === 0 : groupMemberIndex >= groupCount - 1)
  readonly property bool hasInlineGroupHeader: groupExpanded && isGroupTopVisual
  readonly property real headerBarHeight: Style.space(30)
  readonly property real headerGap: Style.space(8)
  readonly property real inlineHeaderRoom: hasInlineGroupHeader ? (headerBarHeight + headerGap) : 0
  readonly property bool critical: !!(entry && entry.item && entry.item.urgency === IslandModel.CRITICAL)
  readonly property bool kbFocused: !!(controller && controller.keyboardActive && controller.focusedId === entryId)
  readonly property real effectiveMinCardHeight: groupExpanded
    ? (compactLayout ? Style.space(62) : Style.space(68))
    : minCardHeight
  readonly property real cardHeight: Math.max(effectiveMinCardHeight, Math.ceil(entryCardBody.implicitHeight + cardPadY * 2))
  readonly property real surfaceSlotHeight: cardHeight + effectivePeekRoom

  // Viewport-relative rank so closing a scrolled list collapses the visible
  // cards smoothly in place without jumping contentY back to the top.
  readonly property real approxStep: Math.max(1, minCardHeight + Style.space(10))
  readonly property int visibleRank: {
    if (!listView) return index
    let rel = bottomBar
      ? (listView.contentY + listView.height) - (y + surfaceSlotHeight)
      : (y - listView.contentY)
    if (rel < minCardHeight * 0.5) return 0
    return Math.max(1, Math.round(rel / approxStep))
  }
  readonly property bool isVisualAnchor: visibleRank === 0

  readonly property real masterP: controller ? controller.progress : 1
  readonly property real trackP: isVisualAnchor
    ? (controller ? controller.anchorProgress : 1)
    : IslandModel.cardProgress(masterP, visibleRank)

  readonly property real boundedTravel: isVisualAnchor
    ? 0
    : Math.min(Style.space(96), visibleRank * Style.space(48))

  // Staggered waterfall unfold progress when a group expands (0 -> 1 on newly
  // unfolded siblings; stays 1 for ordinary scroll-mounted delegates).
  property real _unfoldP: 1.0
  property real _headerRevealP: hasInlineGroupHeader ? 1.0 : 0.0

  onHasInlineGroupHeaderChanged: {
    headerRevealAnim.stop()
    if (!hasInlineGroupHeader) {
      _headerRevealP = 0.0
      return
    }
    let dur = Style.duration(220)
    if (dur <= 0 || Style.reduceMotion || !_layoutReady) {
      _headerRevealP = 1.0
      return
    }
    _headerRevealP = 0.0
    headerRevealAnim.from = 0.0
    headerRevealAnim.to = 1.0
    headerRevealAnim.duration = dur
    headerRevealAnim.start()
  }

  NumberAnimation {
    id: headerRevealAnim
    target: cardDelegate
    property: "_headerRevealP"
    easing.type: Easing.Bezier
    easing.bezierCurve: Style.easeOut
  }

  SequentialAnimation {
    id: unfoldAnim
    PauseAnimation { id: unfoldDelay; duration: 0 }
    NumberAnimation {
      id: unfoldTrack
      target: cardDelegate
      property: "_unfoldP"
      from: 0.0
      to: 1.0
      duration: Style.duration(260)
      easing.type: Easing.Bezier
      easing.bezierCurve: Style.easeOut
    }
  }

  // Two-finger horizontal swipe-to-dismiss state with generous travel and
  // progressive resistance so light touchpad wiggles never trigger accidental
  // dismissal while deliberate swipes feel weighty and smooth.
  property real swipeX: 0
  property bool swipeDragging: false
  property bool swipeDismissing: false
  property int swipeDir: 0
  property var _pendingDismissKeys: []
  readonly property real swipeThreshold: Math.min(Style.space(220), expandedWidth * 0.34)
  readonly property bool swipeArmed: Math.abs(swipeX) >= swipeThreshold
  readonly property real swipeFade: swipeDismissing
    ? Math.max(0, 1 - Math.abs(swipeX) / Math.max(1, expandedWidth + Style.space(48)))
    : Math.max(0.35, 1 - Math.abs(swipeX) / Math.max(1, expandedWidth * 0.92))

  function applySwipeDelta(dx) {
    if (swipeDismissing || !controller || !controller.panelActive) return false
    swipeReleaseAnim.stop()
    swipeDragging = true
    let maxSlide = expandedWidth + Style.space(64)
    // Progressive give: calm controllable follow up to 55% of threshold, then
    // noticeable elastic resistance before commit so pulling back feels natural.
    let progress = Math.abs(swipeX) / Math.max(1, swipeThreshold)
    let damping = progress > 0.55 ? 0.55 : 0.78
    let effectiveDx = dx * damping
    swipeX = Math.max(-maxSlide, Math.min(maxSlide, swipeX + effectiveDx))
    if (Math.abs(swipeX) >= swipeThreshold) {
      commitSwipeDismiss(swipeX >= 0 ? 1 : -1)
      return true
    }
    return false
  }

  function cancelSwipe() {
    if (swipeDismissing) return
    swipeDragging = false
    let dur = Style.duration(200)
    if (dur <= 0 || Math.abs(swipeX) < 0.5) {
      swipeReleaseAnim.stop()
      swipeX = 0
      return
    }
    swipeReleaseAnim.stop()
    swipeReleaseAnim.from = swipeX
    swipeReleaseAnim.to = 0
    swipeReleaseAnim.duration = dur
    swipeReleaseAnim.start()
  }

  function commitSwipeDismiss(dir) {
    if (swipeDismissing) return
    swipeDragging = false
    swipeDir = dir >= 0 ? 1 : -1
    swipeDismissing = true
    // Capture exact notification keys at commit time so async animations can
    // never dismiss a replacement row.
    let keys = []
    if (entry) {
      if (entry.kind === "group" && entry.items && entry.items.length > 0) {
        keys = entry.items.map(function(m) { return m.key })
      } else if (entry.item && entry.item.key) {
        keys = [entry.item.key]
      }
    }
    _pendingDismissKeys = keys
    let targetX = swipeDir * (expandedWidth + Style.space(56))
    let dur = Style.duration(210)
    if (dur <= 0) {
      swipeX = targetX
      _finishSwipeDismiss()
      return
    }
    swipeReleaseAnim.stop()
    swipeReleaseAnim.from = swipeX
    swipeReleaseAnim.to = targetX
    swipeReleaseAnim.duration = dur
    swipeReleaseAnim.start()
  }

  function _finishSwipeDismiss() {
    let keys = _pendingDismissKeys
    _pendingDismissKeys = []
    if (keys && keys.length > 0) swipeCommitted(keys)
  }

  NumberAnimation {
    id: swipeReleaseAnim
    target: cardDelegate
    property: "swipeX"
    easing.type: Easing.Bezier
    easing.bezierCurve: Style.easeOut
    onFinished: {
      if (cardDelegate.swipeDismissing) cardDelegate._finishSwipeDismiss()
    }
  }

  // FLIP vertical glide: QQuickListView owns `cardDelegate.y` directly (so
  // layout, contentHeight, and variable-height seams stay 100% exact with zero
  // overlap), while `visualContent.y` smoothly animates away any logical layout
  // displacement (`y - listView.originY`) back to 0.
  readonly property real _layoutY: y - (listView ? listView.originY : 0)
  property real _prevLayoutY: 0
  property real _glideOffsetY: 0
  property bool _layoutReady: false

  on_LayoutYChanged: {
    let cur = _layoutY
    if (!_layoutReady) {
      _prevLayoutY = cur
      return
    }
    let delta = _prevLayoutY - cur
    _prevLayoutY = cur
    let dur = Style.duration(280)
    if (dur <= 0 || Style.reduceMotion || !(controller && controller.panelActive) || Math.abs(delta) < 0.5) {
      glideAnim.stop()
      _glideOffsetY = 0
      return
    }
    glideAnim.stop()
    let oldVisualY = cur + _glideOffsetY + delta
    if (listView && listView.height > 0) {
      let vTop = listView.contentY - listView.originY
      let vBottom = vTop + listView.height
      // Skip offscreen-to-offscreen shifts on the same side of the viewport.
      if ((oldVisualY > vBottom && cur > vBottom)
          || (oldVisualY + height < vTop && cur + height < vTop)) {
        _glideOffsetY = 0
        return
      }
      // When entering the viewport from far offscreen (e.g. collapsing a huge
      // group), glide from just outside the viewport edge instead of streaking.
      let margin = Style.space(60)
      if (oldVisualY > vBottom + margin && cur <= vBottom) oldVisualY = vBottom + margin
      else if (oldVisualY < vTop - height - margin && cur + height >= vTop) oldVisualY = vTop - height - margin
    }
    let nextOffset = oldVisualY - cur
    if (Math.abs(nextOffset) < 0.5) {
      _glideOffsetY = 0
      return
    }
    _glideOffsetY = nextOffset
    glideAnim.from = nextOffset
    glideAnim.to = 0
    glideAnim.duration = dur
    glideAnim.start()
  }

  NumberAnimation {
    id: glideAnim
    target: cardDelegate
    property: "_glideOffsetY"
    easing.type: Easing.Bezier
    easing.bezierCurve: Style.easeOut
  }

  Component.onCompleted: {
    _prevLayoutY = _layoutY
    // Trigger staggered waterfall unfold strictly for newly expanded group siblings
    // (never for delegates mounted later while scrolling a long inbox).
    let justExpanded = !Style.reduceMotion
      && groupExpanded && !isGroupLead
      && controller && controller.panelActive
      && controller.lastExpandedGroupId === groupId
      && (Date.now() - controller.lastExpandedAt) < 160
      && Style.duration(260) > 0
    if (justExpanded) {
      _unfoldP = 0.0
      let stepRank = Math.max(0, Math.min(5, groupMemberIndex - 1))
      unfoldDelay.duration = Math.round(Style.duration(stepRank * 42))
      unfoldTrack.duration = Style.duration(260)
      unfoldAnim.start()
    }
    delegateCreated()
    Qt.callLater(function() {
      if (!cardDelegate) return
      cardDelegate._prevLayoutY = cardDelegate._layoutY
      cardDelegate._layoutReady = true
    })
  }
  Component.onDestruction: {
    swipeReleaseAnim.stop()
    glideAnim.stop()
    unfoldAnim.stop()
    headerRevealAnim.stop()
    if (swipeDismissing && _pendingDismissKeys.length > 0) {
      let keys = _pendingDismissKeys
      _pendingDismissKeys = []
      _deferDismissKeys(keys)
    }
    delegateDestroyed(cardDelegate)
  }

  z: -visibleRank
  width: listView ? listView.width : expandedWidth
  height: inlineHeaderRoom + surfaceSlotHeight + gapAfter

  // Visual wrapper carries the FLIP vertical glide offset so `cardDelegate.y`
  // remains strictly authoritative for ListView's layout engine.
  Item {
    id: visualContent
    objectName: "delegateVisualContent"
    width: parent.width
    height: parent.height
    y: cardDelegate._glideOffsetY

  // Inline top-of-group header rendered above the first card of an expanded
  // group; hands off seamlessly to NotificationWaterfall's sticky overlay once
  // scrolled past the viewport top edge.
  NotificationGroupHeader {
    id: inlineGroupHeader
    visible: cardDelegate.hasInlineGroupHeader && cardDelegate.trackP > 0.15
    opacity: (cardDelegate.stickyGroupId === cardDelegate.groupId ? 0 : (cardDelegate.trackP * cardDelegate._headerRevealP))
    bar: cardDelegate.bar
    item: cardDelegate.entry ? cardDelegate.entry.item : null
    groupId: cardDelegate.groupId
    groupCount: cardDelegate.groupCount
    pinned: false
    blurActive: cardDelegate.blurActive
    interactive: cardDelegate.stickyGroupId !== cardDelegate.groupId
      && !!(cardDelegate.controller && cardDelegate.controller.panelActive)
    cardRadius: cardDelegate.cardRadius
    padX: cardDelegate.cardPadX
    width: cardDelegate.expandedWidth
    height: cardDelegate.headerBarHeight
    x: Math.round((parent.width - width) / 2)
    y: Math.round((1 - cardDelegate._headerRevealP) * Style.space(-6))
    onCollapseClicked: {
      if (cardDelegate.controller && cardDelegate.controller.panelActive)
        cardDelegate.controller.collapseGroup(cardDelegate.groupId)
    }
  }

  // Continuous vertical accent rail in the left gutter linking all cards of an
  // expanded group into one clear visual chapter, terminating cleanly before
  // the wider inter-group gap. Inner rounded rect extends past non-cap ends
  // inside a clipped container so adjacent delegates join seamlessly with zero
  // semi-transparent overlap knots.
  Item {
    id: expandedGroupRail
    objectName: "expandedGroupRail"
    readonly property bool useGutter: cardDelegate.swipeMargin >= Style.space(14)
    readonly property real railTop: cardDelegate.isGroupTopVisual ? Style.space(8) : 0
    readonly property real railBottom: cardDelegate.isGroupBottomVisual
      ? (cardDelegate.inlineHeaderRoom + cardDelegate.surfaceSlotHeight - Style.space(10))
      : cardDelegate.height

    visible: cardDelegate.groupExpanded && cardDelegate.trackP > 0.25 && railBottom > railTop
    opacity: IslandModel.easeOutCubic(IslandModel.segment(cardDelegate.trackP, 0.30, 0.92)) * cardDelegate._unfoldP
    x: useGutter
      ? (cardMotionLayer.x - Style.space(10))
      : (cardMotionLayer.x + Style.space(3))
    y: railTop
    width: Style.space(3)
    height: Math.max(0, railBottom - railTop)
    clip: true
    z: useGutter ? 0 : 5

    Rectangle {
      width: parent.width
      y: cardDelegate.isGroupTopVisual ? 0 : -width
      height: parent.height
        + (cardDelegate.isGroupTopVisual ? 0 : width)
        + (cardDelegate.isGroupBottomVisual ? 0 : width)
      radius: width / 2
      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.56)
    }
  }

  // Subtle behind-card dismissal reveal strip visible only while swiping.
  Rectangle {
    id: swipeRevealStrip
    visible: Math.abs(cardDelegate.swipeX) > 2
    width: cardDelegate.expandedWidth
    height: cardDelegate.cardHeight
    x: Math.round((parent.width - width) / 2)
    y: cardDelegate.inlineHeaderRoom + (cardDelegate.isCollapsedGroup && cardDelegate.bottomBar ? cardDelegate.effectivePeekRoom : 0)
    radius: cardDelegate.cardRadius
    color: cardDelegate.swipeArmed
      ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.18)
      : Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b, 0.06)
    border.width: 1
    border.color: cardDelegate.swipeArmed
      ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.40)
      : Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b, 0.12)
    opacity: Math.min(1, Math.abs(cardDelegate.swipeX) / Math.max(1, cardDelegate.swipeThreshold * 0.65))
      * (cardDelegate.swipeDismissing ? cardDelegate.swipeFade : 1)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: cardDelegate.swipeX >= 0 ? parent.left : undefined
      anchors.right: cardDelegate.swipeX < 0 ? parent.right : undefined
      anchors.leftMargin: Style.space(18)
      anchors.rightMargin: Style.space(18)
      textFormat: Text.PlainText
      text: cardDelegate.isCollapsedGroup
        ? ("Dismiss " + cardDelegate.groupCount)
        : "Dismiss"
      color: cardDelegate.swipeArmed
        ? Commons.Color.urgent
        : Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b, 0.70)
      font.family: cardDelegate.bar.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: cardDelegate.swipeArmed
    }
  }

  // Unified motion layer moves the card surface and collapsed group peek edges together.
  Item {
    id: cardMotionLayer
    width: cardDelegate.expandedWidth
    height: cardDelegate.surfaceSlotHeight
    x: Math.round((parent.width - width) / 2)
    y: cardDelegate.inlineHeaderRoom
    opacity: (cardDelegate.isVisualAnchor ? 1 : cardDelegate.trackP) * cardDelegate.swipeFade * cardDelegate._unfoldP
    scale: (cardDelegate.isVisualAnchor ? 1 : (0.95 + 0.05 * cardDelegate.trackP)) * (0.96 + 0.04 * cardDelegate._unfoldP)
    transform: [
      Translate { x: cardDelegate.swipeX },
      Translate {
        y: (cardDelegate.isVisualAnchor
            ? 0
            : (1 - cardDelegate.trackP) * (cardDelegate.bottomBar ? 1 : -1) * cardDelegate.boundedTravel)
          + (1 - cardDelegate._unfoldP) * (cardDelegate.bottomBar ? 1 : -1)
            * Math.min(Style.space(48), Math.max(1, cardDelegate.groupMemberIndex) * Style.space(18))
      }
    ]

    // Subtle stacked peek edges clipped strictly to the exposed lip outside
    // cardSurface so translucent glass cards never show inner overlap seams.
    // Count matches real stack size: 2 items -> 1 lip (2 cards), 3+ -> 2 lips (3 cards).
    Repeater {
      model: cardDelegate.peekLipCount

      Item {
        id: peekClip
        objectName: "groupPeekLip"
        required property int index
        readonly property int depth: index + 1
        readonly property real lipStep: cardDelegate.lipStep
        readonly property real seamOverlap: depth === 1 ? 1 : 0
        z: -depth
        visible: cardDelegate.trackP > 0.25
        opacity: Math.max(0, Math.min(0.92, (cardDelegate.trackP - 0.25) / 0.55))
        x: 0
        width: parent.width
        y: cardDelegate.bottomBar
          ? (cardSurface.y - depth * lipStep)
          : (cardSurface.y + cardSurface.height + (depth - 1) * lipStep - seamOverlap)
        height: lipStep + seamOverlap
        clip: true

        Rectangle {
          width: Math.max(1, cardSurface.width - 2 * Style.space(10) * peekClip.depth)
          height: cardSurface.height
          x: Math.round((peekClip.width - width) / 2)
          y: (cardSurface.y + (cardDelegate.bottomBar ? -1 : 1) * peekClip.lipStep * peekClip.depth) - peekClip.y
          radius: cardSurface.radius
          color: Qt.rgba(cardDelegate.bar.background.r, cardDelegate.bar.background.g, cardDelegate.bar.background.b,
                         cardDelegate.blurActive ? 0.46 : 0.96)
          border.width: 1
          border.color: Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b,
                                (cardDelegate.blurActive ? 0.22 : 0.12) - 0.04 * peekClip.depth)
        }
      }
    }

    // Subtle 3-dot overflow indicator beneath the 3rd stacked card when a
    // collapsed group holds more than 3 notifications (4+).
    Row {
      id: groupOverflowDots
      objectName: "groupOverflowIndicator"
      visible: cardDelegate.hasGroupOverflow && cardDelegate.trackP > 0.25
      opacity: Math.max(0, Math.min(1, (cardDelegate.trackP - 0.25) / 0.55))
      anchors.horizontalCenter: parent.horizontalCenter
      y: cardDelegate.bottomBar
        ? Math.round((cardDelegate.overflowIndicatorRoom - height) / 2)
        : Math.round(cardSurface.y + cardSurface.height + cardDelegate.peekLipCount * cardDelegate.lipStep
                     + (cardDelegate.overflowIndicatorRoom - height) / 2 + Style.space(1))
      spacing: Style.space(5)

      Repeater {
        model: 3
        Rectangle {
          required property int index
          anchors.verticalCenter: parent.verticalCenter
          width: index === 1 ? Style.space(4) : Style.space(3)
          height: width
          radius: width / 2
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b,
                         index === 1 ? 0.82 : 0.48)
        }
      }
    }

    Rectangle {
      id: cardSurface
      objectName: "waterfallCardSurface"
      width: cardDelegate.isVisualAnchor
        ? Math.round(cardDelegate.anchorStartWidth + (cardDelegate.expandedWidth - cardDelegate.anchorStartWidth) * cardDelegate.trackP)
        : cardDelegate.expandedWidth
      height: cardDelegate.isVisualAnchor
        ? Math.round(cardDelegate.anchorStartHeight + (cardDelegate.cardHeight - cardDelegate.anchorStartHeight) * cardDelegate.trackP)
        : cardDelegate.cardHeight
      x: Math.round((parent.width - width) / 2)
      y: cardDelegate.isVisualAnchor && cardDelegate.bottomBar
        ? (parent.height - height)
        : (cardDelegate.isCollapsedGroup && cardDelegate.bottomBar ? cardDelegate.effectivePeekRoom : 0)
      radius: cardDelegate.isVisualAnchor
        ? (cardDelegate.anchorStartRadius + (cardDelegate.cardRadius - cardDelegate.anchorStartRadius) * cardDelegate.trackP)
        : cardDelegate.cardRadius
      color: Qt.rgba(cardDelegate.bar.background.r, cardDelegate.bar.background.g, cardDelegate.bar.background.b,
                     cardDelegate.blurActive ? 0.56 : 0.96)
      Behavior on color { ColorAnimation { duration: Style.duration(140) } }
      border.width: cardDelegate.kbFocused ? Math.max(2, Style.space(2)) : 1
      border.color: cardDelegate.kbFocused
        ? Commons.Color.accent
        : (cardDelegate.critical
            ? Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.78)
            : (cardHover.hovered
                ? Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b,
                          cardDelegate.blurActive ? 0.36 : 0.24)
                : Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b,
                          cardDelegate.blurActive ? 0.25 : 0.14)))
      clip: true

      Behavior on border.color { ColorAnimation { duration: Style.duration(110) } }

      // Luminous upper frosted-glass sheen letting bright vapor color shine through.
      Rectangle {
        anchors.fill: parent
        radius: parent.radius
        visible: cardDelegate.blurActive
        gradient: Gradient {
          GradientStop {
            position: 0.0
            color: Qt.rgba(1, 1, 1, 0.085)
          }
          GradientStop {
            position: 0.52
            color: Qt.rgba(1, 1, 1, 0.018)
          }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }

      // Crisp light-facing top specular hairline (accent-tinted on expanded group
      // lead cards so the start of each expanded cluster anchors clearly).
      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: parent.radius
        anchors.rightMargin: parent.radius
        height: 1
        color: cardDelegate.groupExpanded && cardDelegate.isGroupLead
          ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.55)
          : (cardDelegate.blurActive
              ? Qt.rgba(1, 1, 1, 0.22)
              : Qt.rgba(cardDelegate.bar.foreground.r, cardDelegate.bar.foreground.g, cardDelegate.bar.foreground.b, 0.08))
        opacity: cardDelegate.trackP
      }

      // Calm hover / press surface lift (no heavy accent stripe on ordinary cards).
      Rectangle {
        anchors.fill: parent
        radius: parent.radius
        color: cardDelegate.critical ? Commons.Color.urgent : cardDelegate.bar.foreground
        opacity: cardPointer.pressed
          ? 0.08
          : (cardHover.hovered ? 0.045 : (cardDelegate.critical ? 0.04 : 0))
        Behavior on opacity { NumberAnimation { duration: Style.duration(90) } }
      }

      // Parent HoverHandler stays hovered even while pointer is over child buttons.
      HoverHandler {
        id: cardHover
        enabled: !!(cardDelegate.controller && cardDelegate.controller.panelActive)
      }

      MouseArea {
        id: cardPointer
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onClicked: function(mouse) {
          if (!cardDelegate.controller || !cardDelegate.controller.panelActive || cardDelegate.swipeDismissing)
            return
          if (mouse.button === Qt.LeftButton)
            cardDelegate.controller.activateEntry(cardDelegate.entry)
          else
            cardDelegate.controller.dismissEntry(cardDelegate.entry)
        }
      }

      // Inner content stays fixed at expandedWidth so text never reflows while
      // card #0 morphs from/to the resting clock pill.
      Item {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        width: cardDelegate.expandedWidth
        height: cardDelegate.cardHeight
        opacity: cardDelegate.isVisualAnchor
          ? IslandModel.easeOutCubic(IslandModel.segment(cardDelegate.trackP, 0.35, 0.90))
          : 1

        NotificationIslandCard {
          id: entryCardBody
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: cardDelegate.cardPadX
          anchors.rightMargin: cardDelegate.cardPadX
          bar: cardDelegate.bar
          item: cardDelegate.entry ? cardDelegate.entry.item : null
          nowSeconds: cardDelegate.nowSeconds
          expandedMode: true
          compact: cardDelegate.compactLayout
          groupCount: cardDelegate.groupCount
          groupExpanded: cardDelegate.groupExpanded
          isGroupLead: cardDelegate.isGroupLead
          groupMemberIndex: cardDelegate.groupMemberIndex
          onGroupToggleClicked: {
            if (cardDelegate.controller && cardDelegate.controller.panelActive && cardDelegate.entry)
              cardDelegate.controller.toggleGroup(cardDelegate.groupId)
          }
        }
      }
    }
  }
  }
}
