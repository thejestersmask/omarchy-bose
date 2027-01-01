import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import "Model.js" as Model

Item {
  id: root

  property var settings: ({})
  property bool active: false
  readonly property var rawDevices: Bluetooth.devices ? Bluetooth.devices.values : []
  property int deviceRevision: 0

  property var discoveredBoseAddresses: []
  property var discoveryCapture: Model.emptyProcessOutput()
  property bool discoveryQueued: false

  readonly property var boseDevices: {
    var _ = deviceRevision
    return Model.boseDeviceRows(rawDevices, discoveredBoseAddresses)
  }
  property string selectedAddress: ""
  property string selectedDeviceSignature: ""
  property bool allowDisconnectedPreferred: false
  property var previousConnectedMap: ({})
  property var vendorStatusCache: ({})
  property var vendorStatus: Model.emptyStatus()
  property string vendorStatusAddress: ""
  property string vendorState: "idle"
  property string pendingMode: ""
  property int pendingCnc: -1
  property var pendingEq: []
  property int pendingVerificationAttempts: 0
  property int consecutiveStatusFailures: 0
  property var queuedAction: null
  property var pendingBluetoothActions: ({})
  property string vendorError: ""
  property string actionStatus: ""
  property var statusCapture: Model.emptyProcessOutput()
  property var actionCapture: Model.emptyProcessOutput()
  property var selectionLoadCapture: Model.emptyProcessOutput()
  property bool statusTimedOut: false
  property bool actionTimedOut: false
  property bool selectionLoadTimedOut: false
  property bool selectionSaveTimedOut: false

  property bool selectionLoaded: false
  property string preferredAddress: ""
  property string selectionPersistedAddress: ""
  property string selectionSavingAddress: ""
  property int selectionSaveAttempts: 0

  readonly property var connectedDevices: boseDevices.filter(function(device) { return device.connected })
  readonly property var selectedDevice: Model.deviceForAddress(boseDevices, selectedAddress)
  readonly property bool vendorMatchesSelection: selectedDevice
    && vendorStatus.reachable
    && vendorStatusAddress === selectedDevice.address
  readonly property int battery: selectedDevice
    ? (vendorMatchesSelection && vendorStatus.battery >= 0
      ? vendorStatus.battery : selectedDevice.battery)
    : -1
  readonly property string selectedMode: pendingMode !== ""
    ? pendingMode : (vendorMatchesSelection ? vendorStatus.mode : "")
  readonly property string selectedModeLabel: pendingMode !== ""
    ? Model.modeLabel(pendingMode)
    : (vendorMatchesSelection ? vendorStatus.modeLabel : "")
  readonly property int displayedCnc: pendingCnc >= 0
    ? pendingCnc : (vendorMatchesSelection ? vendorStatus.cnc : -1)
  readonly property var modeOptions: vendorMatchesSelection ? vendorStatus.modeOptions : []
  readonly property var displayedEqBands: pendingEq.length === 3
    ? Model.equalizerBandsWithValues(vendorStatus.eqBands, pendingEq)
    : (vendorMatchesSelection ? vendorStatus.eqBands : [])
  readonly property var eqPresets: Model.equalizerPresets()
  readonly property string selectedEqPreset: Model.equalizerPresetId(displayedEqBands)
  readonly property var batteryRows: Model.batteryRows(selectedDevice, vendorStatus)
  readonly property bool vendorAvailable: vendorMatchesSelection
  readonly property bool vendorLoading: vendorState === "loading"
  readonly property bool vendorStale: vendorState === "stale"
  readonly property bool cncAvailable: vendorMatchesSelection && vendorStatus.cncAvailable
  readonly property bool eqAvailable: vendorMatchesSelection && vendorStatus.eqAvailable
  readonly property string bridgePath: decodeURIComponent(
    Qt.resolvedUrl("bridge.py").toString().replace(/^file:\/\//, ""))
  readonly property string stateHome: Quickshell.env("HOME")
  readonly property int pollIntervalMs: {
    var seconds = Number(setting("pollIntervalSec", 15))
    if (!isFinite(seconds)) seconds = 15
    return Math.max(5, Math.min(120, seconds)) * 1000
  }

  // Watch individual BlueZ device property changes so boseDevices updates
  // immediately on connect/disconnect/battery events even when Bluetooth.devices
  // list membership itself does not change.
  Instantiator {
    model: root.rawDevices
    delegate: Connections {
      required property var modelData
      target: modelData
      ignoreUnknownSignals: true
      function onConnectedChanged() { root.deviceRevision++ }
      function onBatteryChanged() { root.deviceRevision++ }
      function onBatteryAvailableChanged() { root.deviceRevision++ }
      function onPairedChanged() { root.deviceRevision++ }
      function onBondedChanged() { root.deviceRevision++ }
      function onTrustedChanged() { root.deviceRevision++ }
      function onNameChanged() { root.deviceRevision++ }
      function onDeviceNameChanged() { root.deviceRevision++ }
    }
  }

  function refreshDiscovery() {
    if (discoveryProcess.running) {
      discoveryQueued = true
      return
    }
    discoveryQueued = false
    discoveryCapture = Model.emptyProcessOutput()
    discoveryProcess.command = ["/usr/bin/python3", "-I", bridgePath, "scan"]
    discoveryProcess.running = true
  }

  function captureOutput(capture, process, value, isStderr) {
    var next = Model.appendProcessOutput(capture, value, isStderr)
    if (next.exceeded && !capture.exceeded) process.running = false
    return next
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function findDevice(address) {
    return Model.deviceForAddress(boseDevices, address)
  }

  function findRawDevice(address) {
    var wanted = Model.normalizeAddress(address)
    if (!wanted) return null
    for (var i = 0; i < rawDevices.length; i++) {
      var d = rawDevices[i]
      if (d && Model.normalizeAddress(d.address) === wanted) return d
    }
    return null
  }

  function pendingBluetoothAction(address) {
    var key = Model.normalizeAddress(address)
    return key && pendingBluetoothActions[key] ? String(pendingBluetoothActions[key]) : ""
  }

  function setPendingBluetoothAction(address, action) {
    var key = Model.normalizeAddress(address)
    if (!key) return
    var next = Object.assign({}, pendingBluetoothActions)
    if (action) next[key] = action
    else delete next[key]
    pendingBluetoothActions = next
    if (action) btActionTimeout.restart()
  }

  function syncPendingBluetoothActions() {
    var next = Object.assign({}, pendingBluetoothActions)
    var changed = false
    for (var addr in next) {
      var action = next[addr]
      var dev = findDevice(addr)
      if ((action === "connecting" && dev && dev.connected)
          || (action === "disconnecting" && (!dev || !dev.connected))) {
        delete next[addr]
        changed = true
      }
    }
    if (changed) pendingBluetoothActions = next
  }

  function connectDevice(address) {
    var addr = Model.normalizeAddress(address)
    if (!Model.isMac(addr)) return false
    var dev = findDevice(addr)
    if (!dev || dev.connected) return false
    if (btActionProcess.running) return false
    select(addr)
    vendorError = ""
    setPendingBluetoothAction(addr, "connecting")
    btActionAddress = addr
    btActionKind = "connect"
    btActionTimedOut = false
    btActionCapture = Model.emptyProcessOutput()
    btActionProcess.command = ["omarchy-bluetooth", "connect", "--", addr]
    btActionProcess.running = true
    return true
  }

  function disconnectDevice(address) {
    var addr = Model.normalizeAddress(address)
    if (!Model.isMac(addr)) return false
    var dev = findDevice(addr)
    if (!dev || !dev.connected) return false
    if (btActionProcess.running) return false
    vendorError = ""
    setPendingBluetoothAction(addr, "disconnecting")
    btActionAddress = addr
    btActionKind = "disconnect"
    btActionTimedOut = false
    btActionCapture = Model.emptyProcessOutput()
    btActionProcess.command = ["omarchy-bluetooth", "disconnect", "--", addr]
    btActionProcess.running = true
    return true
  }

  function pruneDisconnectedCache() {
    var connectedSet = {}
    for (var i = 0; i < boseDevices.length; i++) {
      if (boseDevices[i].connected)
        connectedSet[Model.normalizeAddress(boseDevices[i].address)] = true
    }
    var nextCache = {}
    var changed = false
    for (var addr in vendorStatusCache) {
      if (connectedSet[addr]) nextCache[addr] = vendorStatusCache[addr]
      else changed = true
    }
    if (changed) vendorStatusCache = nextCache
  }

  function restoreCachedVendor(address, fallbackState) {
    var key = Model.normalizeAddress(address)
    var cached = key ? vendorStatusCache[key] : null
    if (cached && cached.reachable) {
      vendorStatus = cached
      vendorStatusAddress = address
      vendorState = "ready"
      return true
    }
    clearVendor(fallbackState || "idle")
    return false
  }

  function parsePersistedAddress(raw) {
    try {
      var obj = JSON.parse(String(raw || ""))
      var addr = String(obj && obj.selectedAddress || "").toUpperCase()
      if (/^(?:[0-9A-F]{2}:){5}[0-9A-F]{2}$/.test(addr)) return addr
    } catch (e) {}
    return ""
  }

  function loadSelection(raw) {
    if (selectionLoaded) return
    var addr = parsePersistedAddress(raw)
    preferredAddress = addr
    selectionPersistedAddress = addr
    selectionLoaded = true
    reconcileDevices()
  }

  function runSelectionLoad() {
    if (selectionLoadProcess.running) return
    selectionLoadCapture = Model.emptyProcessOutput()
    selectionLoadTimedOut = false
    selectionLoadProcess.command = [
      "/usr/bin/python3", "-I", bridgePath, "selection-load"
    ]
    selectionLoadProcess.running = true
  }

  function flushSelection() {
    if (!selectionLoaded || selectionSaveProcess.running
        || preferredAddress === selectionPersistedAddress) return
    var args = ["selection-save"]
    if (preferredAddress) args.push("--mac", preferredAddress.toUpperCase())
    selectionSavingAddress = preferredAddress
    selectionSaveTimedOut = false
    selectionSaveProcess.command = ["/usr/bin/python3", "-I", bridgePath].concat(args)
    selectionSaveProcess.running = true
  }

  function reconcileDevices() {
    syncPendingBluetoothActions()
    pruneDisconnectedCache()

    // Detect newly connected Bose devices so connecting another pair while
    // viewing a disconnected device (or while closed) automatically focuses it.
    var currentConnected = {}
    var newlyConnectedAddress = ""
    for (var i = 0; i < boseDevices.length; i++) {
      var dev = boseDevices[i]
      if (!dev.connected) continue
      var key = Model.normalizeAddress(dev.address)
      currentConnected[key] = true
      if (!previousConnectedMap[key] && newlyConnectedAddress === "")
        newlyConnectedAddress = dev.address
    }
    previousConnectedMap = currentConnected

    if (newlyConnectedAddress !== "") {
      var currentSel = findDevice(selectedAddress)
      if (!currentSel || !currentSel.connected) {
        allowDisconnectedPreferred = false
        if (Model.normalizeAddress(selectedAddress) !== Model.normalizeAddress(newlyConnectedAddress)) {
          selectedAddress = newlyConnectedAddress
          return
        }
      }
    }

    var target = Model.preferredDevice(
      boseDevices,
      selectedAddress,
      selectionLoaded ? preferredAddress : "",
      active && allowDisconnectedPreferred)

    var nextAddress = target ? target.address : ""
    var nextSignature = target ? target.address + ":" + (target.connected ? "connected" : "paired") : ""
    var stateChanged = nextSignature !== selectedDeviceSignature
    selectedDeviceSignature = nextSignature
    if (nextAddress !== selectedAddress) {
      selectedAddress = nextAddress
    } else if (stateChanged) {
      vendorGeneration++
      consecutiveStatusFailures = 0
      queuedAction = null
      clearPending()
      if (!target || !target.connected) {
        clearVendor("idle")
      } else {
        allowDisconnectedPreferred = false
        restoreCachedVendor(target.address, active ? "loading" : "idle")
      }
      refreshVendor()
    }
  }

  function select(address) {
    var selected = findDevice(address)
    if (!selected) return
    allowDisconnectedPreferred = !selected.connected
    if (selected.connected) {
      if (preferredAddress !== selected.address) selectionSaveAttempts = 0
      preferredAddress = selected.address
      if (selectionLoaded) selectionSaveTimer.restart()
    }
    if (selected.address !== selectedAddress) selectedAddress = selected.address
  }

  function command(args) {
    if (!selectedDevice || !selectedDevice.connected) return []
    return ["/usr/bin/python3", "-I", bridgePath, "--mac", selectedDevice.address].concat(args)
  }

  function clearPending() {
    pendingMode = ""
    pendingCnc = -1
    pendingEq = []
    pendingVerificationAttempts = 0
  }

  function retryPendingChange() {
    if (pendingMode === "" && pendingCnc < 0 && pendingEq.length !== 3) {
      pendingVerificationAttempts = 0
      return
    }
    if (pendingVerificationAttempts < 2) {
      pendingVerificationAttempts++
      verificationRefresh.restart()
      return
    }
    clearPending()
    actionStatus = "Device did not confirm the requested change"
    actionMessageTimer.restart()
  }

  function clearVendor(state) {
    vendorStatus = Model.emptyStatus()
    vendorStatusAddress = ""
    vendorState = state || "idle"
  }

  function manualRefresh() {
    consecutiveStatusFailures = 0
    refreshDiscovery()
    refreshVendor()
  }

  function refreshVendor() {
    if (!active || !selectedDevice || !selectedDevice.connected) {
      refreshQueued = false
      if (!selectedDevice || !selectedDevice.connected) clearVendor("idle")
      clearPending()
      vendorError = ""
      return
    }
    if (vendorStatusAddress !== selectedDevice.address) {
      restoreCachedVendor(selectedDevice.address, "loading")
    }
    if (statusProcess.running || actionProcess.running) {
      refreshQueued = true
      return
    }
    refreshQueued = false
    vendorState = vendorAvailable ? vendorState : "loading"
    vendorError = ""
    statusCapture = Model.emptyProcessOutput()
    statusTimedOut = false
    statusRequestAddress = selectedDevice.address
    statusRequestGeneration = vendorGeneration
    statusProcess.command = command(["status"])
    statusProcess.running = true
  }

  function clearPendingKind(kind) {
    if (kind === "mode") pendingMode = ""
    else if (kind === "cnc") pendingCnc = -1
    else if (kind === "eq") pendingEq = []
  }

  function dispatchAction(spec) {
    if (!spec || !active || !selectedDevice || !selectedDevice.connected || !vendorAvailable)
      return false
    actionStatus = ""
    vendorError = ""
    actionCapture = Model.emptyProcessOutput()
    actionTimedOut = false
    actionSuccessText = spec.successText
    actionRequestKind = spec.kind || ""
    actionRequestAddress = selectedDevice.address
    actionRequestGeneration = vendorGeneration
    actionProcess.command = command(spec.args)
    actionProcess.running = true
    return true
  }

  function runAction(kind, args, successText) {
    if (!active || !selectedDevice || !selectedDevice.connected || !vendorAvailable) return false
    var spec = { kind: kind, args: args, successText: successText }
    // User actions preempt background status polling so clicks are never
    // rejected while a periodic refresh is in flight.
    if (statusProcess.running) {
      vendorGeneration++
      refreshQueued = false
      statusProcess.running = false
      queuedAction = spec
      preemptActionTimer.restart()
      return true
    }
    if (preemptActionTimer.running) {
      queuedAction = spec
      preemptActionTimer.restart()
      return true
    }
    if (actionProcess.running) {
      queuedAction = spec
      return true
    }
    queuedAction = null
    return dispatchAction(spec)
  }

  function setMode(mode) {
    if (!mode) return
    if (runAction("mode", ["mode", mode], "Mode: " + Model.modeLabel(mode))) pendingMode = mode
  }

  function setCnc(value) {
    if (!cncAvailable) return
    var level = Math.max(0, Math.min(vendorStatus.cncMax, Math.round(value)))
    if (runAction("cnc", ["cnc", String(level)], "Cancellation: " + level + "/" + vendorStatus.cncMax)) pendingCnc = level
  }

  function setEqualizer(values, successText) {
    if (!eqAvailable || !values || values.length !== 3) return false
    var normalized = []
    for (var i = 0; i < 3; i++) {
      var value = Number(values[i])
      var band = vendorStatus.eqBands[i]
      if (!isFinite(value) || Math.round(value) !== value
          || value < band.minimum || value > band.maximum) return false
      normalized.push(value)
    }
    if (Model.equalizerValuesMatch(displayedEqBands, normalized)) return true
    var message = successText || "Equalizer updated"
    if (!runAction("eq", [
      "eq", String(normalized[0]), String(normalized[1]), String(normalized[2])
    ], message)) return false
    pendingEq = normalized
    return true
  }

  function resetEqualizer() {
    return setEqualizer([0, 0, 0], "Equalizer reset")
  }

  function clearActionStatus() {
    actionStatus = ""
  }

  property bool refreshQueued: false
  property string statusRequestAddress: ""
  property string actionRequestAddress: ""
  property string actionRequestKind: ""
  property string actionSuccessText: ""
  property string btActionAddress: ""
  property string btActionKind: ""
  property bool btActionTimedOut: false
  property var btActionCapture: Model.emptyProcessOutput()
  property int vendorGeneration: 0
  property int statusRequestGeneration: -1
  property int actionRequestGeneration: -1

  onBoseDevicesChanged: reconcileDevices()
  onSelectedAddressChanged: {
    vendorGeneration++
    consecutiveStatusFailures = 0
    queuedAction = null
    preemptActionTimer.stop()
    var selected = findDevice(selectedAddress)
    var isConnected = selected ? selected.connected : false
    selectedDeviceSignature = selectedAddress ? selectedAddress + ":" + (isConnected ? "connected" : "paired") : ""
    refreshQueued = false
    if (statusProcess.running) statusProcess.running = false
    if (actionProcess.running) actionProcess.running = false
    if (isConnected) restoreCachedVendor(selectedAddress, active ? "loading" : "idle")
    else clearVendor("idle")
    clearPending()
    vendorError = ""
    actionStatus = ""
    // The selectedDevice binding updates after this property handler.
    Qt.callLater(refreshVendor)
  }
  onActiveChanged: {
    vendorGeneration++
    queuedAction = null
    preemptActionTimer.stop()
    if (active) {
      consecutiveStatusFailures = 0
      reconcileDevices()
      if (selectedDevice && selectedDevice.connected)
        restoreCachedVendor(selectedDevice.address, "loading")
      refreshDiscovery()
      refreshVendor()
    } else {
      allowDisconnectedPreferred = false
      refreshQueued = false
      if (statusProcess.running) statusProcess.running = false
      if (actionProcess.running) actionProcess.running = false
      clearPending()
      vendorError = ""
      actionStatus = ""
      // Re-reconcile so closing after inspecting a disconnected device
      // immediately restores the connected device for the bar tooltip.
      reconcileDevices()
    }
  }

  Timer {
    id: vendorTimer
    interval: Model.pollIntervalWithBackoff(root.pollIntervalMs, root.consecutiveStatusFailures)
    repeat: true
    running: root.active
    onTriggered: root.refreshVendor()
  }

  Timer {
    id: preemptActionTimer
    interval: 100
    repeat: false
    onTriggered: {
      if (!root.queuedAction || actionProcess.running || statusProcess.running) return
      var next = root.queuedAction
      root.queuedAction = null
      root.dispatchAction(next)
    }
  }

  Timer {
    id: btActionTimeout
    interval: 25000
    repeat: false
    onTriggered: {
      if (btActionProcess.running) {
        root.btActionTimedOut = true
        btActionProcess.running = false
      }
      root.pendingBluetoothActions = ({})
    }
  }

  Timer {
    id: discoveryDebounce
    interval: 800
    repeat: false
    onTriggered: root.refreshDiscovery()
  }

  Timer {
    id: discoveryTimer
    interval: 30000
    repeat: true
    running: root.active
    onTriggered: root.refreshDiscovery()
  }

  onRawDevicesChanged: discoveryDebounce.restart()

  Timer {
    id: verificationRefresh
    interval: 700 + root.pendingVerificationAttempts * 700
    repeat: false
    onTriggered: root.refreshVendor()
  }

  Timer {
    id: actionMessageTimer
    interval: 2600
    repeat: false
    onTriggered: root.clearActionStatus()
  }

  Timer {
    id: selectionSaveTimer
    interval: root.selectionSaveAttempts === 0
      ? 250 : Math.min(4000, 500 * Math.pow(2, root.selectionSaveAttempts - 1))
    repeat: false
    onTriggered: root.flushSelection()
  }

  Timer {
    interval: 5000
    repeat: false
    running: selectionLoadProcess.running
    onTriggered: {
      root.selectionLoadTimedOut = true
      selectionLoadProcess.running = false
      root.loadSelection("")
    }
  }

  Timer {
    interval: 5000
    repeat: false
    running: selectionSaveProcess.running
    onTriggered: {
      root.selectionSaveTimedOut = true
      selectionSaveProcess.running = false
    }
  }

  Timer {
    interval: 20000
    repeat: false
    running: statusProcess.running
    onTriggered: {
      root.statusTimedOut = true
      statusProcess.running = false
    }
  }

  Timer {
    interval: 20000
    repeat: false
    running: actionProcess.running
    onTriggered: {
      root.actionTimedOut = true
      actionProcess.running = false
    }
  }

  Timer {
    interval: 10000
    repeat: false
    running: discoveryProcess.running
    onTriggered: discoveryProcess.running = false
  }

  Process {
    id: selectionLoadProcess
    clearEnvironment: true
    environment: ({ HOME: root.stateHome })
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.selectionLoadCapture = root.captureOutput(
          root.selectionLoadCapture, selectionLoadProcess, value, false)
      }
    }
    onExited: function(exitCode) {
      root.loadSelection(
        exitCode === 0
          && !root.selectionLoadTimedOut
          && !root.selectionLoadCapture.exceeded
        ? root.selectionLoadCapture.stdout : "")
    }
  }

  Process {
    id: selectionSaveProcess
    clearEnvironment: true
    environment: ({ HOME: root.stateHome })
    command: []
    onExited: function(exitCode) {
      var submitted = root.selectionSavingAddress
      var result = Model.selectionSaveCompleted(
        root.preferredAddress,
        root.selectionPersistedAddress,
        submitted,
        root.selectionSaveAttempts,
        exitCode === 0 && !root.selectionSaveTimedOut)
      root.selectionSavingAddress = ""
      root.selectionPersistedAddress = result.persistedAddress
      root.selectionSaveAttempts = result.attempts
      if (result.retry) selectionSaveTimer.restart()
    }
  }

  Process {
    id: discoveryProcess
    clearEnvironment: true
    environment: ({})
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.discoveryCapture = root.captureOutput(
          root.discoveryCapture, discoveryProcess, value, false)
      }
    }
    stderr: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.discoveryCapture = root.captureOutput(
          root.discoveryCapture, discoveryProcess, value, true)
      }
    }
    onExited: function(exitCode) {
      var capture = root.discoveryCapture
      if (exitCode === 0 && !capture.exceeded) {
        var addrs = Model.parseDiscoveryAddresses(capture.stdout)
        if (addrs !== null
            && !Model.sameAddresses(addrs, root.discoveredBoseAddresses))
          root.discoveredBoseAddresses = addrs
      }
      if (root.discoveryQueued && root.active) root.refreshDiscovery()
      else root.discoveryQueued = false
    }
  }

  Process {
    id: statusProcess
    clearEnvironment: true
    environment: ({})
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.statusCapture = root.captureOutput(
          root.statusCapture, statusProcess, value, false)
      }
    }
    stderr: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.statusCapture = root.captureOutput(
          root.statusCapture, statusProcess, value, true)
      }
    }
    onExited: function(exitCode) {
      if (root.queuedAction && !actionProcess.running) {
        preemptActionTimer.restart()
        return
      }
      var capture = root.statusCapture
      var output = capture.stdout
      var error = capture.stderr
      var selected = root.selectedDevice
      if (root.statusRequestGeneration !== root.vendorGeneration
          || !root.active || !selected || !selected.connected
          || root.statusRequestAddress !== selected.address) {
        if (root.active && root.refreshQueued && selected && selected.connected)
          root.refreshVendor()
        return
      }
      var failure = ""
      if (capture.exceeded) {
        failure = "Bose status exceeded size limit"
      } else if (root.statusTimedOut) {
        failure = "Bose status request timed out"
      } else if (exitCode !== 0) {
        failure = Model.errorForProcess(error || output)
      } else {
        try {
          var parsed = Model.parseBridgeStatus(output)
          if (!parsed.reachable || parsed.address !== root.statusRequestAddress.toUpperCase())
            throw new Error("Bose returned status for a different device")
          var nextCache = Object.assign({}, root.vendorStatusCache)
          nextCache[parsed.address] = parsed
          root.vendorStatusCache = nextCache
          root.vendorStatus = parsed
          root.vendorStatusAddress = root.statusRequestAddress
          root.vendorState = "ready"
          root.vendorError = ""
          root.consecutiveStatusFailures = 0

          var pendingMismatch = false
          if (root.pendingMode !== "" && parsed.mode === root.pendingMode)
            root.pendingMode = ""
          else if (root.pendingMode !== "") pendingMismatch = true
          if (root.pendingCnc >= 0 && parsed.cnc === root.pendingCnc)
            root.pendingCnc = -1
          else if (root.pendingCnc >= 0) pendingMismatch = true
          if (root.pendingEq.length === 3
              && parsed.eqAvailable
              && Model.equalizerValuesMatch(parsed.eqBands, root.pendingEq))
            root.pendingEq = []
          else if (root.pendingEq.length === 3) pendingMismatch = true

          if (pendingMismatch) root.retryPendingChange()
          else root.pendingVerificationAttempts = 0
        } catch (parseError) {
          failure = String(parseError)
        }
      }
      if (failure !== "") {
        root.consecutiveStatusFailures++
        root.vendorError = Model.errorForProcess(failure)
        if (root.vendorMatchesSelection) root.vendorState = "stale"
        else root.clearVendor("error")
        root.retryPendingChange()
      }
      if (root.refreshQueued) root.refreshVendor()
    }
  }

  Process {
    id: actionProcess
    clearEnvironment: true
    environment: ({})
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.actionCapture = root.captureOutput(
          root.actionCapture, actionProcess, value, false)
      }
    }
    stderr: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.actionCapture = root.captureOutput(
          root.actionCapture, actionProcess, value, true)
      }
    }
    onExited: function(exitCode) {
      var selected = root.selectedDevice
      if (root.actionRequestGeneration !== root.vendorGeneration
          || !root.active || !selected || !selected.connected
          || root.actionRequestAddress !== selected.address) {
        root.queuedAction = null
        return
      }
      if (root.queuedAction) {
        var next = root.queuedAction
        root.queuedAction = null
        if ((exitCode !== 0 || root.actionCapture.exceeded)
            && root.actionRequestKind !== ""
            && root.actionRequestKind !== next.kind) {
          root.clearPendingKind(root.actionRequestKind)
        }
        root.dispatchAction(next)
        return
      }
      if (exitCode === 0 && !root.actionCapture.exceeded) {
        root.vendorError = ""
        root.consecutiveStatusFailures = 0
        root.actionStatus = root.actionSuccessText
        root.pendingVerificationAttempts = 0
        actionMessageTimer.restart()
        verificationRefresh.restart()
      } else {
        root.clearPending()
        var output = root.actionCapture.stderr || root.actionCapture.stdout
        root.vendorError = root.actionCapture.exceeded
          ? "Bose control exceeded size limit"
          : (root.actionTimedOut
            ? "Bose control request timed out" : Model.errorForProcess(output))
        actionMessageTimer.restart()
        verificationRefresh.restart()
      }
    }
  }

  Component.onCompleted: {
    runSelectionLoad()
    reconcileDevices()
    refreshDiscovery()
  }

  Process {
    id: btActionProcess
    command: []
    stdout: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.btActionCapture = root.captureOutput(
          root.btActionCapture, btActionProcess, value, false)
      }
    }
    stderr: SplitParser {
      splitMarker: ""
      onRead: function(value) {
        root.btActionCapture = root.captureOutput(
          root.btActionCapture, btActionProcess, value, true)
      }
    }
    onExited: function(exitCode) {
      var addr = root.btActionAddress
      var kind = root.btActionKind
      root.btActionAddress = ""
      root.btActionKind = ""
      btActionTimeout.stop()
      if (addr) root.setPendingBluetoothAction(addr, "")
      if (exitCode !== 0) {
        var detail = root.btActionTimedOut
          ? (kind === "connect" ? "Timed out connecting to Bluetooth device" : "Timed out disconnecting Bluetooth device")
          : Model.errorForProcess(root.btActionCapture.stderr || root.btActionCapture.stdout)
        if (Model.normalizeAddress(root.selectedAddress) === Model.normalizeAddress(addr))
          root.vendorError = detail
      }
    }
  }

  Component.onDestruction: {
    if (discoveryProcess.running) discoveryProcess.running = false
    if (statusProcess.running) statusProcess.running = false
    if (actionProcess.running) actionProcess.running = false
    if (btActionProcess.running) btActionProcess.running = false
    if (selectionLoadProcess.running) selectionLoadProcess.running = false
    if (selectionSaveProcess.running) selectionSaveProcess.running = false
  }
}
