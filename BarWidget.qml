// HomeView in the bar: a house icon that fills with the accent
// color while something on its tiles is on, and turns the urgent color when
// Home Assistant can't be reached. A left click opens the small view with
// the tiles picked for the bar; a right click opens (or focuses) HomeView.
// Everything goes through the homeview command, which holds the token.

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons

Panel {
  id: root
  moduleName: "kushpaffer.homeview"
  ipcTarget: "kushpaffer.homeview"

  property var info: null
  property bool missing: false
  readonly property bool configured: !missing && !!info && info.configured === true
  readonly property bool online: configured && info.online === true
  readonly property string level: missing ? "missing" : !info ? "loading" : !configured ? "setup" : online ? "ok" : "down"
  readonly property var tiles: info && info.tiles ? info.tiles : []
  readonly property int onCount: tiles.filter(function(t) { return root.isOn(t) }).length

  // The tiles by room, like Home Assistant: floors by level, rooms by name,
  // and within a room the order the user gave them. The blocks and tiles
  // stay put between refreshes and only their states change, so nothing
  // flickers under the pointer.
  property var tileById: ({})
  property var tileIndex: ({})
  property var sections: []
  property string sectionsKey: ""
  // The room whose single lights are open below its tiles.
  property string expanded: ""
  // Every Home Assistant HomeView knows; the list opens from the title.
  readonly property var homes: info && Array.isArray(info.homes) ? info.homes : []
  readonly property var currentHome: homes.find(function(h) { return h.id === root.homeId })
                                    || homes.find(function(h) { return h.current }) || null
  property bool homesOpen: false
  // The home everything here belongs to. Reads and commands name it with
  // --home, and answers for another home are dropped, so after a switch
  // nothing meant for the old home reaches the new one or the other way
  // round. generation counts switches; a read started before one is stale.
  property string homeId: ""
  property int generation: 0
  // Our own switch is on its way until `homes use` has run; only reads that
  // start after that may follow a switch made in the window.
  property bool switchPending: false
  property double switchDoneAt: 0
  function switchHome(id) {
    root.homesOpen = false
    if (root.homeId === id) return
    root.leaveHome(id)
    root.switchPending = true
    root.run(["homes", "use", id])
  }
  function leaveHome(id) {
    root.generation++
    root.homeId = id
    // Whatever was waiting for the old home goes: queued commands,
    // thermostat targets, an armed unlock, switched states, the picker.
    root.queue = []
    sendTargets.stop()
    root.targets = ({})
    root.armedLock = ""
    root.ran = ""
    root.optimistic = ({})
    root.entities = []
    root.stopEditing()
    root.expanded = ""
    root.info = null
  }
  function addHome() {
    root.homesOpen = false
    root.run(["homes", "add"])
    // Its address and token are entered in the window.
    root.openApp()
  }
  onTilesChanged: {
    const byId = {}, index = {}
    root.tiles.forEach(function(t, i) { byId[t.id] = t; index[t.id] = i })
    root.tileById = byId
    root.tileIndex = index
    const rooms = [], byRoom = {}
    root.tiles.forEach(function(t) {
      const room = t.area || ""
      if (!byRoom[room]) {
        byRoom[room] = { area: room, floor: t.floor || "", level: t.floorLevel === undefined ? 1000 : t.floorLevel, ids: [] }
        rooms.push(byRoom[room])
      }
      byRoom[room].ids.push(t.id)
    })
    rooms.sort(function(a, b) {
      if (a.level !== b.level) return a.level - b.level
      if (a.floor !== b.floor) return a.floor.localeCompare(b.floor)
      if ((a.area === "") !== (b.area === "")) return a.area === "" ? 1 : -1
      return a.area.localeCompare(b.area)
    })
    const list = rooms.map(function(r) {
      return { key: r.floor + "/" + r.area, title: r.area !== "" ? r.area : (rooms.length > 1 ? strings.t("otherRoom") : ""), ids: r.ids }
    })
    const key = JSON.stringify(list)
    if (key !== root.sectionsKey) {
      root.sectionsKey = key
      root.sections = list
    }
    if (root.expanded !== "" && !byId[root.expanded]) root.expanded = ""
  }

  // Tiles switched a moment ago show their new state at once; the next
  // answer from Home Assistant replaces the guess.
  property var optimistic: ({})
  property bool editing: false
  property bool adding: false
  property string carried: ""
  property var entities: []
  // Unlocking takes a second click within three seconds.
  property string armedLock: ""

  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(fg, 1.55)
  readonly property color urgent: Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
  readonly property string glyphFont: "JetBrainsMono Nerd Font"

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function num(v, d) { return Commons.I18n.formatNumber(v, d) }
  function isOn(t) { return root.optimistic[t.id] !== undefined ? root.optimistic[t.id].on : t.on === true }
  function isPending(t) { return root.optimistic[t.id] !== undefined }
  function reportedOn(id) {
    for (const t of root.tiles) {
      if (t.id === id) return t.on === true
      for (const m of (t.memberStates || [])) if (m.id === id) return m.on === true
    }
    return false
  }
  function markPending(id, on) {
    const next = Object.assign({}, root.optimistic)
    // from: what Home Assistant said at the click. If it already was the
    // wanted state (a quick click back), an earlier call may still flip
    // it, so only a later report or 6 seconds confirm it.
    next[id] = { on: on, from: root.reportedOn(id), since: Date.now() }
    root.optimistic = next
  }
  // Keeps a switched tile's new state until Home Assistant reports it (a
  // Hue room can take seconds, and answers meanwhile still say the old
  // state), or until 12 seconds have passed.
  function prunePending() {
    const actual = {}
    root.tiles.forEach(function(t) {
      actual[t.id] = t.on === true
      ;(t.memberStates || []).forEach(function(m) { actual[m.id] = m.on === true })
    })
    const now = Date.now(), next = {}
    let changed = false
    for (const id in root.optimistic) {
      const p = root.optimistic[id]
      const confirmed = actual[id] === p.on && (p.from !== p.on || now - p.since > 6000)
      if (!confirmed && now - p.since < 12000) next[id] = p
      else changed = true
    }
    if (changed) root.optimistic = next
  }
  function temp(v, unit) { return root.num(v, Math.round(v) === v ? 0 : 1) + " " + (unit || "°C") }

  function stateText(t) {
    if (t.missing) return strings.t("state.missing")
    const s = t.state, dc = t.deviceClass || "", on = root.isOn(t)
    if (s === "unavailable") return strings.t("state.unavailable")
    if (s === "unknown" && t.kind !== "action") return strings.t("state.unknown")
    if (root.isPending(t)) return on ? strings.t("state.turningOn") : strings.t("state.turningOff")
    switch (t.kind) {
    case "toggle":
      if (t.domain === "light" && on && t.dimmable && root.optimistic[t.id] === undefined) return root.num(t.brightness, 0) + " %"
      return on ? strings.t("state.on") : strings.t("state.off")
    case "climate": {
      const mode = strings.t("climate." + s) !== "climate." + s ? strings.t("climate." + s) : s
      const parts = []
      if (t.current !== undefined) parts.push(root.temp(t.current, t.unit))
      if (t.target !== undefined && s !== "off") parts.push("→ " + root.temp(root.targetOf(t), t.unit))
      else parts.push(mode)
      return parts.join(" ")
    }
    case "cover":
      if (t.position !== undefined && s === "open") return strings.t("cover.openAt").arg(root.num(t.position, 0))
      return strings.t("cover." + s) !== "cover." + s ? strings.t("cover." + s) : s
    case "media":
      if (t.title) return t.title
      return strings.t("media." + s) !== "media." + s ? strings.t("media." + s) : s
    case "lock":
      if (root.armedLock === t.id) return strings.t("lock.confirm")
      return strings.t("lock." + s) !== "lock." + s ? strings.t("lock." + s) : s
    case "action":
      return t.domain === "script" && on ? strings.t("state.running") : strings.t("state.run")
    }
    if (t.domain === "binary_sensor") {
      if (["door", "window", "opening", "garage_door"].indexOf(dc) >= 0) return on ? strings.t("cover.open") : strings.t("cover.closed")
      if (["motion", "occupancy", "presence"].indexOf(dc) >= 0) return on ? strings.t("state.detected") : strings.t("state.clear")
      return on ? strings.t("state.on") : strings.t("state.off")
    }
    if (t.domain === "person" || t.domain === "device_tracker")
      return s === "home" ? strings.t("state.home") : s === "not_home" ? strings.t("state.away") : s
    if (t.current !== undefined) return root.temp(t.current, t.unit)
    const n = Number(s)
    if (s !== "" && isFinite(n))
      return root.num(n, Math.abs(n) >= 100 || Math.round(n) === n ? 0 : 1) + (t.unit ? " " + t.unit : "")
    return s + (t.unit ? " " + t.unit : "")
  }

  function glyph(t) {
    if (!t || t.missing) return "\u{F0028}"
    const on = root.isOn(t), dc = t.deviceClass || ""
    switch (t.domain) {
    case "light":
      if (t.group) return on ? "\u{F1253}" : "\u{F1254}"
      return on ? "\u{F0335}" : "\u{F0336}"
    case "switch": case "input_boolean": return on ? "\u{F0521}" : "\u{F0522}"
    case "fan": return "\u{F0210}"
    case "climate": case "water_heater": return "\u{F0393}"
    case "cover": return on ? "\u{F111C}" : "\u{F111B}"
    case "lock": return on ? "\u{F033F}" : "\u{F033E}"
    case "media_player": return on ? "\u{F040A}" : "\u{F04C3}"
    case "scene": return "\u{F03D8}"
    case "script": return "\u{F0BC2}"
    case "automation": return "\u{F06A9}"
    case "button": case "input_button": return "\u{F12A8}"
    case "person": case "device_tracker": return "\u{F0004}"
    case "weather": return "\u{F0595}"
    case "binary_sensor":
      if (dc === "motion" || dc === "occupancy" || dc === "presence") return "\u{F0D91}"
      if (dc === "door" || dc === "window" || dc === "opening" || dc === "garage_door") return "\u{F081A}"
      return "\u{F0208}"
    case "sensor":
      if (dc === "temperature") return "\u{F050F}"
      if (dc === "humidity" || dc === "moisture") return "\u{F058E}"
      if (dc === "power" || dc === "energy" || dc === "current" || dc === "voltage") return "\u{F0241}"
      if (dc === "battery") return "\u{F0079}"
      return "\u{F029A}"
    }
    return "\u{F02DC}"
  }

  // What a click on the tile does, or "" when it only shows something.
  function primaryAction(t) {
    if (t.missing || t.available !== true) return ""
    if (t.kind === "toggle" || t.kind === "action" || t.kind === "cover") return "toggle"
    if (t.kind === "media") return "playpause"
    if (t.kind === "climate") return "toggle"
    if (t.kind === "lock") return t.state === "locked" ? "unlock" : "lock"
    return ""
  }

  function activate(t) {
    const action = root.primaryAction(t)
    if (action === "") return
    if (action === "unlock" && root.armedLock !== t.id) {
      root.armedLock = t.id
      disarm.restart()
      return
    }
    root.armedLock = ""
    if (t.kind === "action") {
      root.ran = t.id
      ranTimer.restart()
    }
    // Sent as the state it should end in, judged by what the tile shows,
    // so a quick second click switches back instead of toggling twice.
    if (t.kind === "toggle" || t.kind === "climate") {
      const target = !root.isOn(t)
      root.markPending(t.id, target)
      root.run(["call", t.id, target ? "on" : "off"])
      return
    }
    root.run(["call", t.id, action])
  }

  // Pending thermostat targets, sent when the clicks stop.
  property var targets: ({})
  function targetOf(t) { return root.targets[t.id] !== undefined ? root.targets[t.id] : t.target }
  function nudge(t, direction) {
    const step = t.step || 0.5
    const value = Math.max(t.minTemp, Math.min(t.maxTemp, Math.round((root.targetOf(t) + direction * step) / step) * step))
    const next = Object.assign({}, root.targets)
    next[t.id] = value
    root.targets = next
    sendTargets.restart()
  }

  // homeview commands run one after another; the tiles refresh after the last.
  property var queue: []
  function run(args) {
    // Commands about tiles and devices are bound to the home they came from.
    if (root.homeId !== "" && ["call", "tiles", "entities"].indexOf(args[0]) >= 0)
      args = args.concat(["--home", root.homeId])
    root.queue = root.queue.concat([args])
    if (!runner.running) root.runNext()
  }
  function runNext() {
    if (root.queue.length === 0) { root.refresh(); return }
    runner.command = ["homeview"].concat(root.queue[0])
    root.queue = root.queue.slice(1)
    runner.running = true
  }

  function refresh() {
    if (!reader.running) {
      reader.generation = root.generation
      reader.startedAt = Date.now()
      reader.running = true
    } else {
      root.refreshAgain = true
    }
  }
  property bool refreshAgain: false

  function moveTile(id, to) { root.run(["tiles", "popup", "move", id, String(to)]) }
  function removeTile(id) { root.run(["tiles", "popup", "remove", id]) }
  function toggleTile(id) {
    if (root.tiles.some(function(t) { return t.id === id })) root.removeTile(id)
    else root.run(["tiles", "popup", "add", id])
  }

  function startAdding() {
    root.adding = true
    if (!entityReader.running) {
      entityReader.generation = root.generation
      entityReader.running = true
    }
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.focusSearch() })
  }
  function stopEditing() {
    root.editing = false
    root.adding = false
    root.carried = ""
  }

  function openApp() {
    root.close()
    // Detached, since the app outlives this click.
    Quickshell.execDetached(["omarchy-launch-or-focus", "^homeview$", "uwsm-app -- homeview open"])
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: {
    if (opened) {
      refresh()
      Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
    } else {
      stopEditing()
      root.homesOpen = false
    }
  }

  // homeview prints its JSON even when Home Assistant is down (and exits 1
  // then), so stdout is read whatever the exit code. At most 4 MiB of it is
  // collected. 127 means homeview isn't installed.
  Process {
    id: reader
    property int generation: 0
    property double startedAt: 0
    // The home is passed as an argument ($1), never spliced into the script.
    command: ["sh", "-c", "command -v homeview >/dev/null || exit 127; homeview status --json --view popup ${1:+--home \"$1\"} | head -c 4194304", "sh", root.homeId]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        // Started before a switch: it describes the old home.
        if (reader.generation !== root.generation) { root.refreshAgain = true; return }
        try {
          const answer = JSON.parse(String(text || "").trim().split("\n").pop())
          if (root.homeId !== "" && answer.home !== undefined && answer.home !== root.homeId) {
            root.refreshAgain = true
            return
          }
          root.info = answer
          if (root.homeId === "" && typeof answer.home === "string") root.homeId = answer.home
          root.missing = false
          // Another home was picked in the window: follow it, once nothing
          // for this one is still on its way.
          const picked = Array.isArray(answer.homes) ? answer.homes.find(function(h) { return h.current }) : null
          if (picked && picked.id !== root.homeId && !root.switchPending && reader.startedAt > root.switchDoneAt
              && root.queue.length === 0 && !runner.running) {
            root.leaveHome(picked.id)
            root.refreshAgain = true
            return
          }
        } catch (e) {
          root.info = null
        }
        root.prunePending()
        if (!runner.running && root.queue.length === 0 && !sendTargets.running) root.targets = ({})
      }
    }
    onExited: function(code) {
      if (code === 127) root.missing = true
      if (root.refreshAgain) { root.refreshAgain = false; root.refresh() }
    }
  }

  Process {
    id: entityReader
    property int generation: 0
    command: ["sh", "-c", "homeview entities --json ${1:+--home \"$1\"} | head -c 8388608", "sh", root.homeId]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (entityReader.generation !== root.generation) return
        try {
          const list = JSON.parse(String(text || "").trim())
          root.entities = Array.isArray(list) ? list.slice(0, 5000) : []
        } catch (e) {
          root.entities = []
        }
      }
    }
  }

  Process {
    id: runner
    onExited: {
      if (runner.command[1] === "homes" && runner.command[2] === "use") {
        root.switchPending = false
        root.switchDoneAt = Date.now()
      }
      root.runNext()
    }
  }

  Timer {
    id: sendTargets
    interval: 700
    onTriggered: {
      for (const id in root.targets) {
        const t = root.tiles.find(function(x) { return x.id === id })
        if (t && t.target !== root.targets[id]) root.run(["call", id, "temperature", String(root.targets[id])])
      }
    }
  }
  Timer { id: disarm; interval: 3000; onTriggered: root.armedLock = "" }
  // A scene leaves no state to show, so its tile says it ran.
  property string ran: ""
  Timer { id: ranTimer; interval: 2500; onTriggered: root.ran = "" }

  // Every 20 s for the icon, every 3 s while the view is open.
  Timer {
    interval: root.opened ? 3000 : 20000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    slotSize: Style.bar.statusSlot
    active: root.level === "down"
    tooltipText: ""

    iconComponent: Component {
      HouseGlyph {
        width: 16
        height: 16
        ink: root.level === "down" ? root.urgent : root.fg
        lit: root.online && root.onCount > 0
        opacity: root.level === "setup" || root.level === "missing" || root.level === "loading" ? 0.45 : 1
      }
    }

    onPressed: function(b) {
      if (b === Qt.RightButton) root.openApp()
      else if (b === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(400))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(640))

    content: PanelKeyCatcher {
      id: catcher
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      blocked: root.adding
      onCloseRequested: root.editing ? root.stopEditing() : root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") root.refresh()
        else if (t === "o" || t === "O") root.openApp()
        else if ((t === "e" || t === "E") && root.online) root.editing ? root.stopEditing() : root.editing = true
        else if ((t === "h" || t === "H") && root.homes.length > 0) root.homesOpen = !root.homesOpen
      }

      function focusSearch() { if (searchLoader.item) searchLoader.item.forceActiveFocus() }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: flick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            // The arrow says the title opens the list of homes.
            title: (root.currentHome && root.currentHome.title ? root.currentHome.title
                    : root.info && root.info.locationName ? root.info.locationName : "Home Assistant")
                   + (root.homes.length > 0 ? (root.homesOpen ? "  \u25B4" : "  \u25BE") : "")
            detail: root.level === "ok" ? (root.onCount > 0 ? strings.tn("onCount", root.onCount).arg(root.num(root.onCount, 0)) : strings.t("allOff"))
                                        : strings.t("level." + root.level)
            meta: root.online && root.info.version ? "Home Assistant " + root.info.version : ""
            foreground: root.fg
            fontFamily: root.fontFamily
            // A click on the house or the name opens the list of homes; the
            // buttons on the right keep their own clicks.
            MouseArea {
              x: 0
              y: 0
              width: hero.width - hero.trailingInset
              height: hero.height
              enabled: root.homes.length > 0
              cursorShape: Qt.PointingHandCursor
              onClicked: root.homesOpen = !root.homesOpen
            }
            iconComponent: Component {
              HouseGlyph {
                width: Style.font.display
                height: Style.font.display
                ink: root.level === "down" ? root.urgent : root.fg
                lit: root.online && root.onCount > 0
                opacity: root.level === "ok" || root.level === "down" ? 1 : 0.45
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(2)
                PanelActionButton {
                  visible: root.online
                  iconText: root.editing ? "\u{F012C}" : "\u{F03EB}"
                  tooltipText: root.editing ? strings.t("done") : strings.t("edit")
                  foreground: root.editing ? root.accent : hero.foreground
                  fontFamily: root.glyphFont
                  onClicked: root.editing ? root.stopEditing() : root.editing = true
                }
                PanelActionButton {
                  visible: !root.missing
                  iconText: "\u{F03CC}"
                  tooltipText: strings.t("openApp")
                  foreground: hero.foreground
                  fontFamily: root.glyphFont
                  onClicked: root.openApp()
                }
              }
            }
          }

          // The list of homes, under the title that opens it.
          Column {
            visible: root.homesOpen
            width: parent.width
            spacing: Style.space(2)
            Repeater {
              model: root.homesOpen ? root.homes : []
              HomeRow {
                required property var modelData
                home: modelData
              }
            }
            HomeRow {
              home: ({ id: "", title: strings.t("addHome"), host: strings.t("addHomeHint") })
              adder: true
            }
          }

          Caption {
            visible: root.level === "down" || root.level === "setup" || root.level === "missing"
            text: root.level === "missing" ? strings.t("missing")
                : root.level === "setup" ? strings.t("setupHint")
                : root.info && root.info.errorCode === "auth" ? strings.t("authHint")
                : strings.t("unreachable").arg(root.info && root.info.error ? root.info.error : "")
            color: root.level === "down" ? root.urgent : root.dim
            font.pixelSize: Style.font.bodySmall
          }

          // The tiles, two to a row.
          Column {
            visible: root.online && !root.adding
            width: parent.width
            spacing: Style.space(10)

            Repeater {
              model: root.sections
              Column {
                id: room
                required property var modelData
                width: parent.width
                spacing: Style.space(6)

                PanelSectionHeader {
                  visible: room.modelData.title !== ""
                  text: room.modelData.title
                  foreground: root.fg
                  fontFamily: root.fontFamily
                }

                Grid {
                  id: grid
                  width: parent.width
                  columns: 2
                  spacing: Style.space(8)
                  readonly property real cell: (width - spacing) / 2

                  Repeater {
                    model: room.modelData.ids
                    PopupTile {
                      required property string modelData
                      tile: root.tileById[modelData] || ({ id: modelData, missing: true })
                      neighbors: room.modelData.ids
                      width: grid.cell
                    }
                  }
                }

                // A room's single lights, after a right click on it.
                Column {
                  readonly property var group: root.tileById[root.expanded] || ({})
                  readonly property var lights: group.memberStates || []
                  visible: root.expanded !== "" && room.modelData.ids.indexOf(root.expanded) >= 0 && !root.editing
                  width: parent.width
                  spacing: Style.space(4)
                  Repeater {
                    // By count, so rows stay put while their states refresh.
                    model: parent.visible ? parent.lights.length : 0
                    MemberRow {
                      required property int index
                      light: parent.lights[index] || ({})
                    }
                  }
                }
              }
            }
          }

          Caption {
            visible: root.online && root.tiles.length === 0 && !root.editing
            text: strings.t("empty")
          }

          // Edit mode: what to do, and a way to add.
          Column {
            visible: root.editing && root.online && !root.adding
            width: parent.width
            spacing: Style.space(8)
            Caption {
              text: root.carried !== "" ? strings.t("edit.drop") : strings.t("edit.hint")
              color: root.carried !== "" ? root.accent : root.dim
            }
            WideButton {
              label: "\u{F0415}  " + strings.t("addTile")
              onClicked: root.startAdding()
            }
          }

          // Adding: search every entity, click to add or remove.
          Column {
            visible: root.adding
            width: parent.width
            spacing: Style.space(8)

            PanelSectionHeader {
              text: strings.t("addTitle")
              foreground: root.fg
              fontFamily: root.fontFamily
            }
            Rectangle {
              width: parent.width
              height: Style.space(34)
              radius: Style.cornerRadius
              color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.07)
              border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.6)
              Text {
                anchors.fill: parent
                anchors.leftMargin: Style.space(10)
                verticalAlignment: Text.AlignVCenter
                visible: searchLoader.item && searchLoader.item.text === ""
                textFormat: Text.PlainText
                text: strings.t("searchPlaceholder")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Loader {
                id: searchLoader
                active: root.adding
                anchors.fill: parent
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                sourceComponent: FilterInput {
                  verticalAlignment: TextInput.AlignVCenter
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  Keys.onEscapePressed: root.adding = false
                  Keys.onReturnPressed: if (results.matches.length > 0) root.toggleTile(results.matches[0].id)
                }
              }
            }

            Column {
              id: results
              width: parent.width
              spacing: Style.space(2)
              readonly property string query: searchLoader.item ? searchLoader.item.text.trim().toLowerCase() : ""
              readonly property var matches: {
                const words = results.query.split(/\s+/).filter(function(w) { return w !== "" })
                return root.entities.filter(function(e) {
                  const hay = (String(e.name) + " " + String(e.id) + " " + String(e.area || "")).toLowerCase()
                  return words.every(function(w) { return hay.indexOf(w) >= 0 })
                }).slice(0, 40)
              }
              Repeater {
                model: results.matches
                EntityRow {
                  required property var modelData
                  entity: modelData
                }
              }
              Caption {
                visible: results.matches.length === 0
                text: entityReader.running ? strings.t("loading") : strings.t("noMatches")
              }
            }

            WideButton {
              label: strings.t("done")
              onClicked: root.adding = false
            }
          }

          Caption {
            visible: root.online && !root.editing
            text: root.tiles.some(function(t) { return t.memberStates && t.memberStates.length > 0 })
                  ? strings.t("popupHintRooms") : strings.t("popupHint")
          }
        }
      }
    }
  }

  // A house with its window cut out; the whole house takes the accent
  // color while something on the tiles is on.
  component HouseGlyph: Canvas {
    id: house
    property color ink: root.fg
    property bool lit: false
    onInkChanged: requestPaint()
    onLitChanged: requestPaint()
    readonly property color accentColor: root.accent
    onAccentColorChanged: requestPaint()
    onWidthChanged: requestPaint()
    onPaint: {
      const ctx = getContext("2d")
      ctx.reset()
      ctx.scale(width / 16, height / 16)
      ctx.fillStyle = house.lit ? root.accent : house.ink
      ctx.beginPath()
      ctx.moveTo(8, 0.8); ctx.lineTo(15.4, 7.4); ctx.lineTo(13.6, 7.4); ctx.lineTo(13.6, 15)
      ctx.lineTo(2.4, 15); ctx.lineTo(2.4, 7.4); ctx.lineTo(0.6, 7.4)
      ctx.closePath()
      ctx.fill()
      ctx.globalCompositeOperation = "destination-out"
      ctx.fillRect(6.3, 8.4, 3.4, 3.4)
      ctx.globalCompositeOperation = "source-over"
    }
  }

  component Caption: Text {
    width: parent ? parent.width : 0
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WordWrap
  }

  component WideButton: Rectangle {
    id: wb
    property string label: ""
    signal clicked()
    width: parent ? parent.width : 0
    height: Style.space(32)
    radius: Style.cornerRadius
    color: wbArea.containsMouse ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.22)
                                : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.07)
    Behavior on color { ColorAnimation { duration: Style.duration(180) } }
    Text {
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: wb.label
      color: root.fg
      font.family: root.glyphFont
      font.pixelSize: Style.font.body
    }
    MouseArea {
      id: wbArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: wb.clicked()
    }
  }

  component SmallButton: Rectangle {
    id: sb
    property string glyph: ""
    property bool danger: false
    signal clicked()
    width: Style.space(24)
    height: Style.space(24)
    radius: Math.min(Style.cornerRadius, width / 2)
    opacity: enabled ? 1 : 0.3
    color: sbArea.containsMouse ? (sb.danger ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.25)
                                             : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.16))
                                : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08)
    Behavior on color { ColorAnimation { duration: Style.duration(180) } }
    Text {
      anchors.centerIn: parent
      text: sb.glyph
      color: sb.danger && sbArea.containsMouse ? root.urgent : root.fg
      font.family: root.glyphFont
      font.pixelSize: Style.font.body
    }
    MouseArea {
      id: sbArea
      anchors.fill: parent
      hoverEnabled: true
      enabled: sb.enabled
      cursorShape: Qt.PointingHandCursor
      onClicked: sb.clicked()
    }
  }

  // One tile in the small view: icon, name, state; a click switches it.
  component PopupTile: Rectangle {
    id: pt
    property var tile: ({})
    // The tiles of its room; arrows move it among them.
    property var neighbors: []
    readonly property int position: root.tileIndex[tile.id] === undefined ? 0 : root.tileIndex[tile.id]
    readonly property int place: neighbors.indexOf(tile.id)
    // Counted once here: while Home Assistant's answer is being swapped in, a
    // tile can briefly lack memberStates, and the text below must not trip on it.
    readonly property int memberCount: tile && Array.isArray(tile.memberStates) ? tile.memberStates.length : 0
    readonly property bool hasMembers: memberCount > 0
    readonly property bool on: (root.isOn(tile) || root.ran === tile.id) && tile.available === true
    readonly property bool clickable: root.editing || root.primaryAction(tile) !== ""
    readonly property bool dimmable: !root.editing && tile.domain === "light" && tile.dimmable === true && tile.available === true
    readonly property bool climate: !root.editing && tile.kind === "climate" && tile.available === true && tile.target !== undefined
    height: Style.space(dimmable || climate ? 84 : 58)
    radius: Style.cornerRadius
    color: on ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.16)
              : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, ptArea.containsMouse && pt.clickable ? 0.10 : 0.06)
    // Fades rather than switches, which sudden small redraws make flicker
    // on some (DisplayLink) monitors.
    Behavior on color { ColorAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
    border.width: root.carried === tile.id || root.expanded === tile.id ? 2 : 0
    border.color: root.accent

    MouseArea {
      id: ptArea
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      cursorShape: pt.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: function(mouse) {
        if (mouse.button === Qt.RightButton) {
          if (!root.editing && pt.hasMembers) root.expanded = root.expanded === pt.tile.id ? "" : pt.tile.id
          return
        }
        if (!root.editing) { root.activate(pt.tile); return }
        if (root.carried === "") root.carried = pt.tile.id
        else {
          if (root.carried !== pt.tile.id) root.moveTile(root.carried, pt.position)
          root.carried = ""
        }
      }
    }

    Column {
      anchors.fill: parent
      anchors.margins: Style.space(10)
      spacing: Style.space(6)
      opacity: pt.tile.available === true || root.editing ? 1 : 0.5

      Row {
        width: parent.width
        spacing: Style.space(8)
        Text {
          id: ptGlyph
          anchors.verticalCenter: parent.verticalCenter
          text: root.glyph(pt.tile)
          color: pt.on ? root.accent : pt.tile.missing ? root.urgent : root.fg
          font.family: root.glyphFont
          font.pixelSize: Style.font.display * 0.75
        }
        Column {
          width: parent.width - ptGlyph.width - parent.spacing - (editRow.visible ? editRow.width + parent.spacing : 0)
          anchors.verticalCenter: parent.verticalCenter
          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: pt.tile.missing ? pt.tile.id : pt.tile.name
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
          }
          Text {
            width: parent.width
            textFormat: Text.PlainText
            // The room too, since several things are often called the same.
            text: root.ran === pt.tile.id ? strings.t("state.activated")
                : root.stateText(pt.tile) + (pt.hasMembers ? " · " + strings.tn("lights", pt.memberCount).arg(root.num(pt.memberCount, 0)) : "")
            color: pt.on || root.armedLock === pt.tile.id ? root.accent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }
        Row {
          id: editRow
          visible: root.editing
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          SmallButton { glyph: "\u{F0141}"; enabled: pt.place > 0; onClicked: root.moveTile(pt.tile.id, root.tileIndex[pt.neighbors[pt.place - 1]]) }
          SmallButton { glyph: "\u{F0142}"; enabled: pt.place < pt.neighbors.length - 1; onClicked: root.moveTile(pt.tile.id, root.tileIndex[pt.neighbors[pt.place + 1]]) }
          SmallButton { glyph: "\u{F0156}"; danger: true; onClicked: root.removeTile(pt.tile.id) }
        }
      }

      PanelSlider {
        visible: pt.dimmable
        bar: root.bar
        width: parent.width
        minimum: 0
        maximum: 100
        step: 1
        integer: true
        value: root.isOn(pt.tile) ? (pt.tile.brightness || 0) : 0
        onReleased: function(v) {
          if ((v > 0) !== root.reportedOn(pt.tile.id)) root.markPending(pt.tile.id, v > 0)
          root.run(["call", pt.tile.id, "brightness", String(Math.round(v))])
        }
      }

      Row {
        visible: pt.climate
        spacing: Style.space(4)
        SmallButton { glyph: "\u{F0374}"; onClicked: root.nudge(pt.tile, -1) }
        SmallButton { glyph: "\u{F0415}"; onClicked: root.nudge(pt.tile, 1) }
      }
    }
  }

  // One entity in the add list; a check shows it is already a tile.
  component HomeRow: Rectangle {
    id: hr
    property var home: ({})
    property bool adder: false
    readonly property bool current: hr.home.current === true
    width: parent ? parent.width : 0
    height: Style.space(40)
    radius: Style.cornerRadius
    color: hrArea.containsMouse ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08)
         : hr.current ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.10) : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(180) } }
    Row {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)
      Text {
        id: hrGlyph
        anchors.verticalCenter: parent.verticalCenter
        text: hr.adder ? "\u{F0415}" : "\u{F02DC}"
        color: hr.current ? root.accent : root.fg
        font.family: root.glyphFont
        font.pixelSize: Style.font.subtitle
      }
      Column {
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - hrGlyph.width - hrMark.width - parent.spacing * 2
        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: String(hr.home.title || hr.home.host || strings.t("newHome"))
          color: hr.current ? root.accent : root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: hr.current
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          visible: text !== ""
          textFormat: Text.PlainText
          text: hr.adder ? String(hr.home.host) : String(hr.home.host || strings.t("notSetUp"))
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideMiddle
        }
      }
      Text {
        id: hrMark
        anchors.verticalCenter: parent.verticalCenter
        text: hr.current ? "\u{F012C}" : ""
        color: root.accent
        font.family: root.glyphFont
        font.pixelSize: Style.font.body
      }
    }
    MouseArea {
      id: hrArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: hr.adder ? root.addHome() : root.switchHome(hr.home.id)
    }
  }

  component EntityRow: Rectangle {
    id: er
    property var entity: ({})
    readonly property bool added: root.tiles.some(function(t) { return t.id === er.entity.id })
    width: parent ? parent.width : 0
    height: Style.space(40)
    radius: Style.cornerRadius
    color: erArea.containsMouse ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08) : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(180) } }
    Row {
      anchors.fill: parent
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)
      Text {
        id: erGlyph
        anchors.verticalCenter: parent.verticalCenter
        text: root.glyph(er.entity)
        color: er.added ? root.accent : root.fg
        font.family: root.glyphFont
        font.pixelSize: Style.font.subtitle
      }
      Column {
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - erGlyph.width - erMark.width - parent.spacing * 2
        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: String(er.entity.name)
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }
        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: (er.entity.area ? String(er.entity.area) + " · " : "") + String(er.entity.id)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideMiddle
        }
      }
      Text {
        id: erMark
        anchors.verticalCenter: parent.verticalCenter
        text: er.added ? "\u{F012C}" : "\u{F0415}"
        color: er.added ? root.accent : root.dim
        font.family: root.glyphFont
        font.pixelSize: Style.font.body
      }
    }
    MouseArea {
      id: erArea
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.toggleTile(er.entity.id)
    }
  }

  // One light of a room: switch and brightness of its own.
  component MemberRow: Rectangle {
    id: mr
    property var light: ({})
    readonly property bool available: light.available === true
    readonly property bool on: root.isOn(light) && available
    width: parent ? parent.width : 0
    height: Style.space(light.dimmable ? 62 : 40)
    radius: Style.cornerRadius
    color: on ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.10) : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)

    Column {
      anchors.fill: parent
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      anchors.topMargin: Style.space(6)
      spacing: Style.space(4)
      opacity: mr.available ? 1 : 0.45

      Item {
        width: parent.width
        height: Style.space(28)
        Text {
          id: mrGlyph
          anchors.verticalCenter: parent.verticalCenter
          text: root.glyph(mr.light)
          color: mr.on ? root.accent : root.fg
          font.family: root.glyphFont
          font.pixelSize: Style.font.subtitle
        }
        Column {
          anchors.left: mrGlyph.right
          anchors.leftMargin: Style.space(8)
          anchors.right: mrSwitch.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: String(mr.light.name || mr.light.id || "")
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
          Text {
            width: parent.width
            textFormat: Text.PlainText
            // Several lights often share a name, so the id tells them apart.
            text: !mr.available ? strings.t("state.unavailable") : String(mr.light.id || "")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }
        }
        ToggleSwitch {
          id: mrSwitch
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          interactive: mr.available
          checked: mr.on
          foreground: root.fg
          accent: root.accent
          onToggled: root.activate(mr.light)
        }
      }

      PanelSlider {
        visible: mr.light.dimmable === true
        enabled: mr.available
        bar: root.bar
        width: parent.width
        minimum: 0
        maximum: 100
        step: 1
        integer: true
        value: mr.on ? (mr.light.brightness || 0) : 0
        onReleased: function(v) {
          if ((v > 0) !== root.reportedOn(mr.light.id)) root.markPending(mr.light.id, v > 0)
          root.run(["call", mr.light.id, "brightness", String(Math.round(v))])
        }
      }
    }
  }
}
