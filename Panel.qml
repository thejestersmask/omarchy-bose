import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "thejestersmask.bose"
  ipcTarget: "thejestersmask.bose"
  manageIpc: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property var service: boseService
  readonly property bool previewMode: moduleName === "preview"
  property bool hideWhenDisconnected: !!setting("hideWhenDisconnected", true)
  readonly property bool vertical: bar ? bar.vertical : false
  readonly property int barSize: bar ? bar.barSize : (vertical ? Style.bar.sizeVertical : Style.bar.sizeHorizontal)
  readonly property color foreground: bar ? bar.foreground : Commons.Color.popups.text
  readonly property color popupBackground: Commons.Color.popups.background
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.45)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property real barIconSize: Math.min(Style.space(13), Math.max(Style.space(10), barSize - Style.space(10)))
  readonly property bool hasDevice: service.boseDevices.length > 0
  readonly property bool hasConnectedDevice: service.connectedDevices.length > 0
  readonly property string tooltipText: Model.formatTooltip(
    hasDevice,
    service.selectedDevice,
    service.battery,
    service.selectedModeLabel,
    strings.t("tooltip.noDevices", "Bose - no paired devices"),
    strings.t("hero.defaultTitle", "Bose")
  )

  property bool cursorActive: false
  property string cursorKey: ""
  property string view: "main"
  readonly property var cursorRows: view === "main" ? Model.cursorRows(
    service.boseDevices, service.modeOptions, service.vendorAvailable,
    service.cncAvailable, service.eqAvailable) : []
  readonly property int cursorIndex: Model.rowIndex(cursorRows, cursorKey)

  visible: previewMode || !hideWhenDisconnected || hasConnectedDevice || opened
  implicitWidth: visible ? (vertical ? barSize : button.implicitWidth) : 0
  implicitHeight: visible ? (vertical ? button.implicitHeight : barSize) : 0

  function normalizeCursor() {
    if (cursorRows.length === 0) {
      cursorKey = ""
      return
    }
    if (cursorIndex < 0) cursorKey = cursorRows[0].key
  }

  function cursorItemForKey(key) {
    if (!key) return null
    if (key.indexOf("device:") === 0) {
      var addr = key.substring(7)
      for (var i = 0; i < deviceRepeater.count; i++) {
        var dItem = deviceRepeater.itemAt(i)
        if (dItem && dItem.modelData && dItem.modelData.address === addr) return dItem
      }
    } else if (key.indexOf("mode:") === 0) {
      var modeId = key.substring(5)
      for (var m = 0; m < modeRepeater.count; m++) {
        var mItem = modeRepeater.itemAt(m)
        if (mItem && mItem.modelData && mItem.modelData.id === modeId) return mItem
      }
    } else if (key === "cnc") {
      return cncCard
    } else if (key === "eq") {
      return eqCard
    }
    return null
  }

  function scrollCursorIntoView() {
    var item = cursorItemForKey(cursorKey)
    if (!item || !flickable) return
    Qt.callLater(function() {
      if (!item || !flickable) return
      var margin = Style.space(8)
      var pt = item.mapToItem(flickable.contentItem, 0, 0)
      var top = pt.y
      var bottom = top + item.height
      var viewTop = flickable.contentY
      var viewBottom = viewTop + flickable.height
      var maxY = Math.max(0, flickable.contentHeight - flickable.height)
      if (top < viewTop + margin) flickable.contentY = Math.max(0, top - margin)
      else if (bottom > viewBottom - margin) flickable.contentY = Math.min(maxY, bottom + margin - flickable.height)
    })
  }

  function moveCursor(dx, dy) {
    if (view === "equalizer" && eqLoader.item) {
      eqLoader.item.moveCursor(dx, dy)
      return
    }
    pointerGate.reset()
    if (!cursorActive) {
      cursorActive = true
      normalizeCursor()
      scrollCursorIntoView()
      return
    }
    if (cursorRows.length === 0) return

    var current = cursorIndex >= 0 ? cursorRows[cursorIndex] : null
    if (dx !== 0 && current) {
      if (current.kind === "mode") {
        var nextMode = current.index + (dx > 0 ? 1 : -1)
        if (nextMode >= 0 && nextMode < service.modeOptions.length) {
          cursorKey = "mode:" + service.modeOptions[nextMode].id
          service.setMode(service.modeOptions[nextMode].id)
          scrollCursorIntoView()
        }
      } else if (current.kind === "cnc") {
        service.setCnc(service.displayedCnc + (dx > 0 ? 1 : -1))
      }
      return
    }
    if (dy !== 0) {
      var nextIndex = (Math.max(0, cursorIndex) + dy + cursorRows.length) % cursorRows.length
      cursorKey = cursorRows[nextIndex].key
      scrollCursorIntoView()
    }
  }

  function activateCursor() {
    if (view === "equalizer" && eqLoader.item) {
      eqLoader.item.activateCursor()
      return
    }
    if (!cursorActive || cursorRows.length === 0) return
    var current = cursorIndex >= 0 ? cursorRows[cursorIndex] : null
    if (!current) return
    if (current.kind === "device") {
      var dev = root.service.findDevice(current.id)
      if (dev && !dev.connected && root.service.selectedAddress === dev.address) {
        root.service.connectDevice(dev.address)
      } else {
        root.service.select(current.id)
      }
    } else if (current.kind === "mode") {
      root.service.setMode(current.id)
    } else if (current.kind === "eq") {
      root.openEqualizer()
    }
  }

  function openEqualizer() {
    if (!service.eqAvailable) return
    view = "equalizer"
    cursorActive = true
    flickable.contentY = 0
  }

  function closeEqualizer() {
    view = "main"
    cursorActive = true
    cursorKey = "eq"
    Qt.callLater(function() {
      flickable.contentY = Math.max(0, flickable.contentHeight - flickable.height)
    })
  }

  function equalizerSummary() {
    var bands = service.displayedEqBands
    if (!bands || bands.length !== 3) return ""
    return strings.t("eq.summary", "Bass %1  |  Mid %2  |  Treble %3")
      .arg(Model.formatEqualizerValue(bands[0].value))
      .arg(Model.formatEqualizerValue(bands[1].value))
      .arg(Model.formatEqualizerValue(bands[2].value))
  }

  function batteryRowLabel(rawLabel) {
    if (rawLabel === "Left") return strings.t("battery.left", "Left")
    if (rawLabel === "Right") return strings.t("battery.right", "Right")
    if (rawLabel === "Case") return strings.t("battery.case", "Case")
    if (rawLabel === "Earbuds") return strings.t("battery.earbuds", "Earbuds")
    if (rawLabel === "Headphones") return strings.t("battery.headphones", "Headphones")
    return rawLabel
  }

  function deviceStatusText(dev) {
    if (!dev) return ""
    var pending = service.pendingBluetoothAction(dev.address)
    if (pending === "connecting") return strings.t("status.connecting", "Connecting…")
    if (pending === "disconnecting") return strings.t("status.disconnecting", "Disconnecting…")
    var state = dev.connected
      ? strings.t("status.connected", "Connected")
      : (dev.paired
        ? strings.t("status.paired", "Paired")
        : strings.t("status.known", "Known"))
    var level = dev.address === service.selectedAddress && service.battery >= 0
      ? service.battery : dev.battery
    return level >= 0 ? state + " · " + Commons.I18n.formatNumber(level) + "%" : state
  }

  function selectDevice(index) {
    if (index < 0 || index >= service.boseDevices.length) return
    cursorActive = true
    cursorKey = "device:" + service.boseDevices[index].address
    service.select(service.boseDevices[index].address)
  }

  function selectMode(index) {
    if (index < 0 || index >= service.modeOptions.length) return
    cursorActive = true
    cursorKey = "mode:" + service.modeOptions[index].id
    service.setMode(service.modeOptions[index].id)
  }

  onCursorRowsChanged: normalizeCursor()
  onOpenedChanged: {
    if (opened) {
      cursorActive = false
      pointerGate.reset()
      flickable.contentY = 0
      Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
    } else {
      view = "main"
    }
  }

  Service {
    id: boseService
    settings: root.settings
    active: root.opened
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: column
  }

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { service.manualRefresh(); return "ok" }
    function select(address: string): string {
      if (!service.findDevice(address)) return "not_found"
      service.select(address)
      return "ok"
    }
    function connect(address: string): string {
      return service.connectDevice(address || service.selectedAddress) ? "ok" : "error"
    }
    function disconnect(address: string): string {
      return service.disconnectDevice(address || service.selectedAddress) ? "ok" : "error"
    }
    function mode(name: string): string {
      if (!name) return "error"
      service.setMode(name)
      return "ok"
    }
    function status(): string {
      return JSON.stringify({
        selectedAddress: service.selectedAddress,
        selectedLabel: service.selectedDevice ? service.selectedDevice.label : "",
        connected: !!(service.selectedDevice && service.selectedDevice.connected),
        connectedCount: service.connectedDevices.length,
        deviceCount: service.boseDevices.length,
        battery: service.battery,
        mode: service.selectedMode,
        cnc: service.displayedCnc,
        eqAvailable: service.eqAvailable,
        vendorState: service.vendorState,
        error: service.vendorError
      })
    }
  }

  Connections {
    target: root.service
    function onSelectedAddressChanged() { root.view = "main" }
    function onEqAvailableChanged() {
      if (!root.service.eqAvailable) root.view = "main"
    }
  }

  Component {
    id: heroIcon
    BoseIcon {
      iconSize: Style.space(42)
      variant: "logo"
      color: root.foreground
    }
  }

  Component {
    id: barIcon
    Item {
      BoseIcon {
        width: root.barIconSize
        height: root.barIconSize
        iconWidth: width
        iconHeight: iconWidth * 0.557
        anchors.centerIn: parent
        variant: "mark"
        color: root.barForeground
      }
    }
  }

  Component {
    id: equalizerPage
    EqualizerPage {
      service: root.service
      strings: strings
      foreground: root.foreground
      background: root.popupBackground
      accent: root.accent
      urgent: root.urgent
      dim: root.dim
      fontFamily: root.fontFamily
      cursorActive: root.cursorActive
      onCursorEngaged: root.cursorActive = true
      onBackRequested: root.closeEqualizer()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    iconComponent: barIcon
    tooltipText: root.tooltipText
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) service.manualRefresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened && root.hasDevice
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(390))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(680))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { root.moveCursor(dx, dy) }
      onActivateRequested: root.activateCursor()
      onCloseRequested: {
        if (root.view === "equalizer") root.closeEqualizer()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") {
          service.manualRefresh()
        } else if ((t === "c" || t === "C") && service.selectedDevice && !service.selectedDevice.connected) {
          service.connectDevice(service.selectedDevice.address)
        }
      }

      Flickable {
        id: flickable
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        WheelScroll {
          flickable: flickable
          gate: pointerGate
        }

        Column {
          id: column
          width: flickable.width
          spacing: Style.space(12)

          PanelHero {
            width: parent.width
            visible: root.view === "main"
            iconComponent: heroIcon
            title: service.selectedDevice ? service.selectedDevice.label : strings.t("hero.defaultTitle", "Bose")
            meta: {
              if (!service.selectedDevice) return strings.t("status.pairedDevice", "Paired device")
              var pending = service.pendingBluetoothAction(service.selectedDevice.address)
              if (pending === "connecting") return strings.t("status.connecting", "Connecting…")
              if (pending === "disconnecting") return strings.t("status.disconnecting", "Disconnecting…")
              if (!service.selectedDevice.connected) return strings.t("status.disconnected", "Disconnected")
              if (service.vendorStale)
                return strings.t("status.stale", "%1 - Status stale").arg(
                  service.selectedModeLabel || strings.t("status.connected", "Connected"))
              if (service.vendorAvailable)
                return service.selectedModeLabel || strings.t("status.connected", "Connected")
              if (service.vendorLoading)
                return strings.t("status.loading", "Loading Bose controls")
              if (service.vendorError !== "")
                return strings.t("status.unavailable", "Bose controls unavailable")
              return strings.t("status.connected", "Connected")
            }
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Text {
            textFormat: Text.PlainText
            visible: root.view === "main" && service.actionStatus !== ""
            width: parent.width
            text: service.actionStatus
            color: root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            wrapMode: Text.Wrap
          }

          PanelSeparator {
            visible: root.view === "main" && service.boseDevices.length > 1
            foreground: root.foreground
          }

          Column {
            visible: root.view === "main" && service.boseDevices.length > 1
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("section.devices", "BOSE DEVICES")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              id: deviceRepeater
              model: service.boseDevices
              CursorSurface {
                id: deviceCard
                required property var modelData
                required property int index
                readonly property bool isSelected: service.selectedAddress === modelData.address
                readonly property string btPending: service.pendingBluetoothAction(modelData.address)

                width: parent ? parent.width : 0
                implicitHeight: Style.space(48)
                current: isSelected
                hasCursor: root.cursorActive && root.cursorKey === "device:" + modelData.address
                foreground: root.foreground
                accent: root.accent

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onPositionChanged: function(mouse) {
                    if (pointerGate.moved(deviceCard, mouse)) {
                      root.cursorActive = true
                      root.cursorKey = "device:" + modelData.address
                    }
                  }
                  onClicked: root.selectDevice(index)
                }

                RowLayout {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(10)

                  BoseIcon {
                    width: Style.space(22)
                    height: Style.space(22)
                    iconSize: width
                    variant: modelData.earbuds ? "earbuds" : "headphones"
                    fontFamily: root.fontFamily
                    color: modelData.connected
                      ? (deviceCard.isSelected ? root.accent : root.foreground)
                      : root.dim
                    Layout.alignment: Qt.AlignVCenter
                  }

                  Column {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: Style.space(2)

                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      text: modelData.label
                      color: modelData.connected || deviceCard.isSelected ? root.foreground : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: deviceCard.isSelected
                      elide: Text.ElideRight
                    }

                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      text: root.deviceStatusText(modelData)
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }

                  Button {
                    visible: !modelData.connected
                    text: deviceCard.btPending === "connecting"
                      ? strings.t("action.connecting", "Connecting…")
                      : strings.t("action.connect", "Connect")
                    bordered: true
                    enabled: deviceCard.btPending === ""
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    Layout.alignment: Qt.AlignVCenter
                    onClicked: service.connectDevice(modelData.address)
                  }
                }
              }
            }
          }

          PanelSeparator {
            visible: root.view === "main" && service.selectedDevice !== null
            foreground: root.foreground
          }

          Column {
            width: parent.width
            visible: root.view === "main" && service.selectedDevice !== null && service.selectedDevice.connected
            spacing: Style.space(8)

            PanelSectionHeader {
              text: strings.t("section.battery", "BATTERY")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              model: service.batteryRows

              Item {
                required property var modelData
                width: parent ? parent.width : 0
                implicitHeight: Style.space(22)

                Row {
                  anchors.fill: parent
                  spacing: Style.space(12)

                  Text {
                    id: batteryLabel
                    textFormat: Text.PlainText
                    width: Style.space(88)
                    text: root.batteryRowLabel(modelData.label)
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideRight
                    anchors.verticalCenter: parent.verticalCenter
                  }

                  Rectangle {
                    width: Math.max(0, parent.width - batteryLabel.width - batteryValue.width - parent.spacing * 2)
                    height: Style.space(6)
                    radius: Style.cornerRadius > 0 ? height / 2 : 0
                    color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.14)
                    anchors.verticalCenter: parent.verticalCenter

                    Rectangle {
                      width: modelData.level >= 0 ? Math.round(parent.width * Math.min(1, modelData.level / 100)) : 0
                      height: parent.height
                      radius: parent.radius
                      color: Style.selectedStateColor(root.foreground, root.accent)

                      Behavior on width {
                        NumberAnimation {
                          duration: Style.duration(160)
                          easing.type: Easing.OutCubic
                        }
                      }
                    }
                  }

                  Text {
                    id: batteryValue
                    textFormat: Text.PlainText
                    width: Style.space(42)
                    text: modelData.level >= 0 ? Commons.I18n.formatNumber(modelData.level) + "%" : "-"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    horizontalAlignment: Text.AlignRight
                    anchors.verticalCenter: parent.verticalCenter
                  }
                }
              }
            }
          }

          PanelSeparator {
            visible: root.view === "main"
              && service.selectedDevice !== null && service.selectedDevice.connected
              && (service.vendorAvailable || service.vendorError !== "")
            foreground: root.foreground
          }

          Column {
            visible: root.view === "main"
              && service.vendorAvailable && service.modeOptions.length > 0
            width: parent.width
            spacing: Style.space(7)

            PanelSectionHeader {
              text: strings.t("section.listeningMode", "LISTENING MODE")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            Repeater {
              id: modeRepeater
              model: service.modeOptions
              CursorSurface {
                id: modeCard
                required property var modelData
                required property int index
                width: parent ? parent.width : 0
                implicitHeight: Style.space(44)
                current: service.selectedMode === modelData.id
                hasCursor: root.cursorActive && root.cursorKey === "mode:" + modelData.id
                foreground: root.foreground
                accent: root.accent

                Row {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(10)
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(10)
                  BoseIcon {
                    width: Style.space(22)
                    height: Style.space(22)
                    iconSize: width
                    variant: Model.modeIconVariant(modelData.id)
                    color: modelData.id === service.selectedMode ? root.accent : root.dim
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Column {
                    width: Math.max(0, parent.width - parent.spacing - Style.space(30))
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(1)
                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      text: modelData.label
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                      elide: Text.ElideRight
                    }
                    Text {
                      textFormat: Text.PlainText
                      width: parent.width
                      text: modelData.detail
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onPositionChanged: function(mouse) {
                    if (pointerGate.moved(modeCard, mouse)) {
                      root.cursorActive = true
                      root.cursorKey = "mode:" + modelData.id
                    }
                  }
                  onClicked: root.selectMode(index)
                }
              }
            }
          }

          Column {
            visible: root.view === "main"
              && service.vendorAvailable && service.cncAvailable
            width: parent.width
            spacing: Style.space(6)

            PanelSectionHeader {
              text: strings.t("section.noiseControl", "NOISE CONTROL")
              foreground: root.foreground
              fontFamily: root.fontFamily
            }

            CursorSurface {
              id: cncCard
              width: parent.width
              implicitHeight: Style.space(56)
              hasCursor: root.cursorActive && root.cursorKey === "cnc"
              foreground: root.foreground
              accent: root.accent

              Row {
                anchors.fill: parent
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(10)

                BoseIcon {
                  width: Style.space(22)
                  height: Style.space(22)
                  iconSize: width
                  variant: "noise"
                  color: root.foreground
                  anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                  width: Math.max(0, parent.width - parent.spacing - Style.space(30))
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(3)
                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: strings.t("noise.cancellation", "Cancellation")
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    text: strings.t("noise.rangeHint", "%1/%2  ·  0 is none, %2 is maximum")
                      .arg(Commons.I18n.formatNumber(service.displayedCnc))
                      .arg(Commons.I18n.formatNumber(service.vendorStatus.cncMax))
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }
              }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
                onPositionChanged: function(mouse) {
                  if (pointerGate.moved(cncCard, mouse)) {
                    root.cursorActive = true
                    root.cursorKey = "cnc"
                  }
                }
              }
            }

            PanelSlider {
              id: cncSlider
              property real draft: -1
              bar: root.bar
              width: parent.width - Style.space(12)
              anchors.horizontalCenter: parent.horizontalCenter
              minimum: 0
              maximum: service.vendorStatus.cncMax
              step: 1
              integer: true
              value: draft >= 0 ? draft : service.displayedCnc
              onMoved: function(value) { draft = value }
              onReleased: function(value) {
                service.setCnc(value)
                draft = -1
              }
            }
          }

          PanelSeparator {
            visible: root.view === "main" && service.eqAvailable
            foreground: root.foreground
          }

          CursorSurface {
            id: eqCard
            visible: root.view === "main" && service.eqAvailable
            width: parent.width
            implicitHeight: Style.space(54)
            hasCursor: root.cursorActive && root.cursorKey === "eq"
            foreground: root.foreground
            accent: root.accent
            bordered: true

            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              spacing: Style.space(11)

              BoseIcon {
                width: Style.space(24)
                height: Style.space(24)
                iconSize: width
                variant: "equalizer"
                color: root.foreground
                Layout.alignment: Qt.AlignVCenter
              }

              Column {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: Style.space(2)

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: strings.t("eq.button", "EQ")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  font.bold: true
                  elide: Text.ElideRight
                }
                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: root.equalizerSummary()
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }
              }

              Text {
                textFormat: Text.PlainText
                text: Commons.I18n.rightToLeft ? "󰅁" : "󰅂"
                color: eqCard.hasCursor ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                Layout.alignment: Qt.AlignVCenter
              }
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onPositionChanged: function(mouse) {
                if (pointerGate.moved(eqCard, mouse)) {
                  root.cursorActive = true
                  root.cursorKey = "eq"
                }
              }
              onClicked: root.openEqualizer()
            }
          }

          RowLayout {
            visible: root.view === "main"
              && !service.vendorAvailable && service.selectedDevice !== null
            width: parent.width
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              Layout.fillWidth: true
              text: {
                if (!service.selectedDevice) return ""
                var pending = service.pendingBluetoothAction(service.selectedDevice.address)
                if (pending === "connecting") return strings.t("status.connecting", "Connecting…")
                if (!service.selectedDevice.connected) return strings.t("status.disconnected", "Disconnected")
                if (service.vendorLoading) return strings.t("status.loadingEllipsis", "Loading Bose controls…")
                return strings.t("status.unavailable", "Bose controls unavailable")
              }
              color: service.selectedDevice && (!service.selectedDevice.connected || service.vendorLoading)
                ? root.dim
                : root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }

            Button {
              visible: service.selectedDevice !== null && !service.selectedDevice.connected
              readonly property string btPending: service.selectedDevice
                ? service.pendingBluetoothAction(service.selectedDevice.address) : ""
              text: btPending === "connecting"
                ? strings.t("action.connecting", "Connecting…")
                : strings.t("action.connect", "Connect")
              bordered: true
              enabled: btPending === ""
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: if (service.selectedDevice) service.connectDevice(service.selectedDevice.address)
            }

            Button {
              visible: service.selectedDevice !== null && service.selectedDevice.connected && !service.vendorLoading
              text: strings.t("action.refresh", "Refresh")
              bordered: true
              foreground: root.foreground
              accent: root.accent
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: service.manualRefresh()
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: root.view === "main" && service.vendorError !== ""
            width: parent.width
            text: service.vendorError
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }

          Loader {
            id: eqLoader
            visible: active
            active: root.view === "equalizer"
            width: parent.width
            sourceComponent: equalizerPage
          }
        }
      }
    }
  }
}
