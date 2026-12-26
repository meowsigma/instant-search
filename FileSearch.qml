import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "SearchLogic.js" as SearchLogic

Item {
  id: root

  component PlainText: Text {
    textFormat: Text.PlainText
    font.family: root.fontFamily
  }

  property string homeDir: Quickshell.env("HOME") || ""
  readonly property string configPath: root.homeDir ? root.homeDir + "/.config/omarchy/instant-search.json" : ""
  property var userConfig: ({ fileManager: "auto", extraExcludes: [] })
  property var shell: null
  property var manifest: null

  property bool opened: false
  property string filterText: ""
  property bool includeHidden: false
  property int selectedIndex: 0
  property bool cursorActive: false

  property bool plocateDone: true
  property bool fdDone: true
  property bool probePending: false
  property int activeGen: 0
  property int pasteGen: 0

  property var activeTerms: []
  property var activeLowerTerms: []
  property string activeExactLower: ""
  property bool activeEffectiveHidden: false
  property string scopedFdRoot: ""
  property bool scopedFdAnchored: false
  property bool fdDeferredByProbe: false

  property var directItems: []
  property var plocateItems: []
  property var fdItems: []
  property var results: []
  property string feedbackKey: ""

  property var plocateRunner: null
  property var fdRunner: null
  property var probeRunner: null
  property var pasteRunner: null

  readonly property string trimmedQuery: root.filterText.trim()
  readonly property bool hasQuery: trimmedQuery.length >= 2 || trimmedQuery === "/" || trimmedQuery === "~"
  readonly property bool autoHidden: SearchLogic.wantsHidden(root.activeTerms)
  readonly property bool effectiveHidden: root.includeHidden || root.autoHidden

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  FileView {
    path: root.configPath
    onLoaded: root.userConfig = SearchLogic.parseUserConfig(text())
    onLoadFailed: root.userConfig = ({ fileManager: "auto", extraExcludes: [] })
  }

  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color border: Commons.Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Commons.Color.menu.scrim
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  readonly property int cornerRadius: Style.cornerRadius
  property string fontFamily: Style.font.menuFamily
  property int contentMargin: Style.spacing.panelPadding
  property int headerHeight: Math.max(Style.space(38), Style.font.heading + Style.spacing.controlPaddingY * 2)
  property int rowHeight: Math.max(Style.space(48), Style.font.body + Style.font.caption + Style.spacing.controlPaddingY * 2 + Style.space(4))
  property int footerHeight: Math.max(Style.space(24), Style.font.caption + Style.spacing.controlPaddingY)
  property int contentSpacing: Style.spacing.sm
  property int cardWidth: Math.max(1, Math.min(Style.space(760), panel.width > 0 ? panel.width - Style.gapsOut * 2 : Style.space(760)))
  property int cardHeight: Math.max(1, Math.min(Style.space(560), panel.height > 0 ? panel.height - Style.gapsOut * 2 : Style.space(560)))

  // Core noise directories excluded from every fd walk.
  readonly property var coreFdExcludes: [
    ".cache", ".cargo", ".rustup", ".git", "node_modules",
    ".venv", "venv", "target", ".npm", ".bun",
    "__pycache__", ".pytest_cache", ".ruff_cache", ".mypy_cache", ".next",
    "Library", "Temp", "Obj"
  ]

  // Generic bulk state/browser directories excluded on unscoped full-home walks.
  // Users can add machine-specific excludes in ~/.config/omarchy/instant-search.json.
  readonly property var homeBulkExcludes: [
    ".local/share/Steam", ".local/share/Trash", ".local/share/baloo",
    ".local/share/uv", ".local/share/mise", ".local/share/pnpm",
    ".config/BraveSoftware", ".config/chromium", ".config/google-chrome",
    ".mozilla"
  ]

  Component.onDestruction: {
    plocateTimer.stop()
    fdTimer.stop()
    feedbackTimer.stop()
    root.cancelAllProcesses()
  }

  // One ephemeral Process per run with an immutable runGen so buffered stdout
  // or exit signals from a canceled run can never contaminate a newer query.
  Component {
    id: commandRunnerComponent

    Process {
      id: proc
      required property string kind
      required property int runGen
      property bool streamDone: false
      property bool processExited: false
      property string collectedStdout: ""
      property int exitCode: 0
      property int exitStatus: 0
      property bool canceled: false

      function finalize() {
        if (!streamDone || !processExited) return
        root.onRunnerFinished(proc)
        proc.destroy()
      }

      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          proc.collectedStdout = text
          proc.streamDone = true
          proc.finalize()
        }
      }

      onExited: function(code, status) {
        proc.exitCode = code
        proc.exitStatus = status
        proc.processExited = true
        proc.finalize()
      }
    }
  }

  function stopRunner(runner) {
    if (!runner) return
    runner.canceled = true
    runner.running = false
  }

  function cancelSearchProcesses() {
    plocateTimer.stop()
    fdTimer.stop()
    root.probePending = false
    root.fdDeferredByProbe = false
    stopRunner(root.plocateRunner); root.plocateRunner = null
    stopRunner(root.fdRunner); root.fdRunner = null
    stopRunner(root.probeRunner); root.probeRunner = null
  }

  function cancelAllProcesses() {
    root.cancelSearchProcesses()
    root.pasteGen++
    stopRunner(root.pasteRunner); root.pasteRunner = null
  }

  function spawnRunner(kind, gen, argv) {
    var proc = commandRunnerComponent.createObject(root, {
      kind: kind,
      runGen: gen,
      command: argv
    })
    if (!proc) return null
    proc.running = true
    return proc
  }

  function open(payloadJson) {
    root.opened = true
    root.feedbackKey = ""
    root.selectedIndex = 0
    root.cursorActive = false
    root.filterText = ""
    if (searchInput.text !== "") searchInput.text = ""
    root.clearResults()
    Qt.callLater(function() { searchInput.forceActiveFocus() })
  }

  function close() {
    root.opened = false
    feedbackTimer.stop()
    root.feedbackKey = ""
    root.activeGen++
    root.cancelAllProcesses()
    root.activeTerms = []
    root.activeLowerTerms = []
    root.activeExactLower = ""
    root.directItems = []
    root.plocateItems = []
    root.fdItems = []
    root.results = []
    root.plocateDone = true
    root.fdDone = true
    root.selectedIndex = 0
    root.cursorActive = false
  }

  function dismiss() {
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "meowsigma.instant-search")
    else
      root.close()
  }

  function toggle() {
    if (root.opened) root.dismiss()
    else root.open("{}")
  }

  function clearResults() {
    root.activeGen++
    root.cancelSearchProcesses()
    root.activeTerms = []
    root.activeLowerTerms = []
    root.activeExactLower = ""
    root.scopedFdRoot = ""
    root.scopedFdAnchored = false
    root.directItems = []
    root.plocateItems = []
    root.fdItems = []
    root.results = []
    root.plocateDone = true
    root.fdDone = true
    root.selectedIndex = 0
    root.cursorActive = false
  }

  function handleQueryEdit(nextFilter) {
    root.feedbackKey = ""
    if (root.filterText !== nextFilter) root.filterText = nextFilter
    if (!root.hasQuery) {
      root.clearResults()
      return
    }
    plocateTimer.restart()
    fdTimer.restart()
  }

  function setFilter(nextFilter) {
    // Update filterText before searchInput.text so onTextChanged never double-triggers.
    root.filterText = nextFilter
    if (searchInput.text !== nextFilter) searchInput.text = nextFilter
    root.handleQueryEdit(nextFilter)
  }

  function requestPaste(primarySelection) {
    root.pasteGen++
    var gen = root.pasteGen
    stopRunner(root.pasteRunner)
    var pasteCmd = primarySelection
      ? "timeout 1s wl-paste --primary --type text --no-newline 2>/dev/null | head -c 4096"
      : "timeout 1s wl-paste --type text --no-newline 2>/dev/null | head -c 4096"
    root.pasteRunner = spawnRunner("paste", gen, ["bash", "-c", pasteCmd])
  }

  function insertPastedText(raw) {
    if (!root.opened) return
    var clean = SearchLogic.sanitizePaste(raw)
    if (!clean) return
    var cur = searchInput.text
    var hasSel = searchInput.selectedText.length > 0
    var start = hasSel ? Math.min(searchInput.selectionStart, searchInput.selectionEnd) : searchInput.cursorPosition
    var end = hasSel ? Math.max(searchInput.selectionStart, searchInput.selectionEnd) : searchInput.cursorPosition
    var next = cur.slice(0, start) + clean + cur.slice(end)
    if (next.length > SearchLogic.MAX_QUERY_LEN) next = next.slice(0, SearchLogic.MAX_QUERY_LEN)
    var caret = Math.min(start + clean.length, next.length)
    root.setFilter(next)
    searchInput.cursorPosition = caret
    searchInput.forceActiveFocus()
  }

  function toggleHidden() {
    root.includeHidden = !root.includeHidden
    searchInput.forceActiveFocus()
    if (root.hasQuery) {
      plocateTimer.stop()
      fdTimer.stop()
      root.startFastSearch()
      root.startFdSearch()
    }
  }

  function buildPlocateCommand(terms, allowHidden) {
    var limit = allowHidden ? "80" : "200"
    var cmd = ["nice", "-n", "19", "ionice", "-c", "3", "plocate", "-e", "-i", "-N", "-l", limit, "--"]
    for (var i = 0; i < terms.length; i++) cmd.push(SearchLogic.escapePlocatePattern(terms[i]))
    return cmd
  }

  function buildFdCommand(terms, allowHidden, searchRoot, externalMaxDepth) {
    var cmd = [
      "nice", "-n", "19", "ionice", "-c", "3",
      "fd", "-j", "4", "--one-file-system", "--color=never",
      "-F", "-i", "-p", "--no-ignore", "--max-results", "80"
    ]
    if (allowHidden) cmd.push("-H")
    if (externalMaxDepth > 0) {
      cmd.push("--max-depth")
      cmd.push(String(externalMaxDepth))
    }
    var i
    for (i = 0; i < root.coreFdExcludes.length; i++) {
      cmd.push("--exclude")
      cmd.push(root.coreFdExcludes[i])
    }
    // Only apply bulk home exclusions on unscoped full-home walks.
    if (searchRoot === root.homeDir) {
      for (i = 0; i < root.homeBulkExcludes.length; i++) {
        cmd.push("--exclude")
        cmd.push(root.homeBulkExcludes[i])
      }
      var extras = (root.userConfig && root.userConfig.extraExcludes) || []
      for (i = 0; i < extras.length; i++) {
        cmd.push("--exclude")
        cmd.push(extras[i])
      }
    }
    for (i = 1; i < terms.length; i++) {
      cmd.push("--and=" + terms[i])
    }
    cmd.push("--")
    cmd.push(terms[0])
    cmd.push(searchRoot)
    return cmd
  }

  function buildProbeCommand(absPath) {
    var script = 'p=$1; '
      + 'if [ -e "$p" ]; then '
      + '  if [ -d "$p" ]; then printf "EXACT:%s/\\n" "$p"; else printf "EXACT:%s\\n" "$p"; fi; '
      + 'fi; '
      + 'd="$p"; '
      + 'while [ -n "$d" ] && [ "$d" != "/" ]; do '
      + '  if [ -d "$d" ]; then printf "ROOT:%s\\n" "$d"; exit 0; fi; '
      + '  d=${d%/*}; '
      + 'done; '
      + 'printf "ROOT:/\\n"'
    return ["bash", "-c", script, "bash", absPath]
  }

  function startFastSearch() {
    if (!root.opened || !root.hasQuery) {
      root.clearResults()
      return
    }
    var terms = SearchLogic.splitTerms(root.trimmedQuery, root.homeDir)
    if (terms.length === 0) {
      root.clearResults()
      return
    }

    root.activeGen++
    var gen = root.activeGen
    stopRunner(root.plocateRunner); root.plocateRunner = null
    stopRunner(root.fdRunner); root.fdRunner = null
    stopRunner(root.probeRunner); root.probeRunner = null

    root.activeTerms = terms
    root.activeLowerTerms = terms.map(function(t) { return t.toLowerCase() })
    root.activeExactLower = terms.length === 1 ? terms[0].toLowerCase() : ""
    root.activeEffectiveHidden = root.includeHidden || SearchLogic.wantsHidden(terms)
    root.scopedFdRoot = ""
    root.scopedFdAnchored = false
    root.fdDeferredByProbe = false
    root.directItems = []
    root.plocateItems = []
    root.fdItems = []
    root.plocateDone = false
    root.fdDone = false

    root.plocateRunner = spawnRunner("plocate", gen, root.buildPlocateCommand(terms, root.activeEffectiveHidden))

    var probe = SearchLogic.resolvePathProbe(root.trimmedQuery, terms, root.homeDir)
    if (probe) {
      root.probePending = true
      root.scopedFdAnchored = probe.anchored
      root.probeRunner = spawnRunner("probe", gen, root.buildProbeCommand(probe.absPath))
    } else {
      root.probePending = false
    }
  }

  function startFdSearch() {
    if (!root.opened || !root.hasQuery || root.activeTerms.length === 0) return
    if (root.probePending) {
      // Wait for the ~2ms probe to report the scoped directory root so fd runs once.
      root.fdDeferredByProbe = true
      return
    }
    root.fdDeferredByProbe = false

    var gen = root.activeGen
    stopRunner(root.fdRunner); root.fdRunner = null

    var searchRoot = root.homeDir || "/"
    var externalMaxDepth = 0
    if (root.scopedFdAnchored && root.scopedFdRoot) {
      if (SearchLogic.isInsideDir(root.scopedFdRoot, root.homeDir)) {
        searchRoot = root.scopedFdRoot
      } else if (root.scopedFdRoot !== "/") {
        // Anchored path outside ~: shallow walk inside its existing parent only.
        searchRoot = root.scopedFdRoot
        externalMaxDepth = 2
      } else {
        // Non-existent top-level absolute path: skip home walk, let plocate handle it.
        root.fdDone = true
        root.rebuildMerged()
        return
      }
    }

    root.fdDone = false
    root.fdRunner = spawnRunner(
      "fd",
      gen,
      root.buildFdCommand(root.activeTerms, root.activeEffectiveHidden, searchRoot, externalMaxDepth)
    )
  }

  function onRunnerFinished(proc) {
    if (proc.kind === "paste") {
      if (root.pasteRunner === proc) root.pasteRunner = null
      if (!proc.canceled && proc.runGen === root.pasteGen && proc.exitStatus === 0) {
        root.insertPastedText(proc.collectedStdout)
      }
      return
    }

    if (proc.kind === "plocate" && root.plocateRunner === proc) root.plocateRunner = null
    if (proc.kind === "fd" && root.fdRunner === proc) root.fdRunner = null
    if (proc.kind === "probe" && root.probeRunner === proc) root.probeRunner = null

    if (proc.canceled || !root.opened || proc.runGen !== root.activeGen) return
    var normalExit = proc.exitStatus === 0

    if (proc.kind === "probe") {
      root.probePending = false
      if (normalExit) {
        var parsed = SearchLogic.parseProbeOutput(proc.collectedStdout)
        if (parsed.exactLine) {
          root.directItems = SearchLogic.parseLines(
            parsed.exactLine,
            root.activeLowerTerms,
            root.activeExactLower,
            "direct",
            root.homeDir,
            1,
            true
          )
          root.rebuildMerged()
        }
        if (parsed.rootDir && SearchLogic.isSafeAbsPath(parsed.rootDir)) {
          root.scopedFdRoot = parsed.rootDir
        }
      }
      if (root.fdDeferredByProbe) root.startFdSearch()
      return
    }

    if (proc.kind === "plocate") {
      if (normalExit) {
        root.plocateItems = SearchLogic.parseLines(
          proc.collectedStdout,
          root.activeLowerTerms,
          root.activeExactLower,
          "index",
          root.homeDir,
          60,
          root.activeEffectiveHidden
        )
      }
      root.plocateDone = true
      root.rebuildMerged()
      return
    }

    if (proc.kind === "fd") {
      if (normalExit) {
        root.fdItems = SearchLogic.parseLines(
          proc.collectedStdout,
          root.activeLowerTerms,
          root.activeExactLower,
          "live",
          root.homeDir,
          80,
          root.activeEffectiveHidden
        )
      }
      root.fdDone = true
      root.rebuildMerged()
    }
  }

  function rebuildMerged() {
    var merged = SearchLogic.mergeAndRank(root.directItems, root.fdItems, root.plocateItems, 80)
    root.results = merged
    if (merged.length === 0) {
      root.selectedIndex = 0
      root.cursorActive = false
    } else {
      if (root.selectedIndex >= merged.length) root.selectedIndex = merged.length - 1
      if (root.selectedIndex < 0) root.selectedIndex = 0
      root.cursorActive = true
    }
    Qt.callLater(function() {
      if (root.opened && root.results.length > 0)
        resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    })
  }

  function select(delta) {
    var count = root.results.length
    if (count === 0) return
    pointerGate.reset()
    if (!root.cursorActive) {
      root.cursorActive = true
      root.selectedIndex = delta < 0 ? count - 1 : 0
    } else {
      root.selectedIndex = (root.selectedIndex + delta + count) % count
    }
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
  }

  function selectPage(delta) {
    var count = root.results.length
    if (count === 0) return
    pointerGate.reset()
    var page = Math.max(1, Math.floor(resultList.height / root.rowHeight))
    var next = root.selectedIndex + delta * page
    if (next < 0) next = 0
    if (next >= count) next = count - 1
    root.cursorActive = true
    root.selectedIndex = next
    resultList.positionViewAtIndex(next, ListView.Contain)
  }

  function selectedItem() {
    if (root.selectedIndex < 0 || root.selectedIndex >= root.results.length) return null
    return root.results[root.selectedIndex]
  }

  function openItem(item) {
    if (!item || !SearchLogic.isSafeAbsPath(item.path)) return
    root.dismiss()
    // xdg-open rejects `--`; leading `/` guarantees it is never parsed as an option or URL scheme.
    Util.execArgv(["xdg-open", item.path])
  }

  function revealItem(item) {
    if (!item || !SearchLogic.isSafeAbsPath(item.path)) return
    root.dismiss()
    var fm = (root.userConfig && root.userConfig.fileManager) || "auto"
    var parentDir = SearchLogic.splitPath(item.path).dir || "/"
    if (fm === "dolphin") {
      Util.execArgv(["env", "QT_QPA_PLATFORMTHEME=kde", "dolphin", "--select", "--", item.path])
    } else if (fm === "nautilus") {
      Util.execArgv(["nautilus", "--select", "--", item.path])
    } else if (fm === "nemo") {
      Util.execArgv(["nemo", "--", item.path])
    } else if (fm === "thunar") {
      Util.execArgv(["thunar", "--", item.path])
    } else if (fm === "xdg-open") {
      Util.execArgv(["xdg-open", parentDir])
    } else {
      var uri = SearchLogic.fileUriFromPath(item.path)
      var script = 'p=$1; u=$2; d=$3; '
        + 'def=$(xdg-mime query default inode/directory 2>/dev/null || true); '
        + 'case "$def" in *dolphin*) exec env QT_QPA_PLATFORMTHEME=kde dolphin --select -- "$p" ;; esac; '
        + 'if command -v gdbus >/dev/null 2>&1 && gdbus call --session '
        + '  --dest org.freedesktop.FileManager1 '
        + '  --object-path /org/freedesktop/FileManager1 '
        + '  --method org.freedesktop.FileManager1.ShowItems "[\x27$u\x27]" "" >/dev/null 2>&1; then exit 0; fi; '
        + 'exec xdg-open "$d"'
      Util.execArgv(["bash", "-c", script, "bash", item.path, uri, parentDir])
    }
  }

  function copyItemPath(item) {
    if (!item || !SearchLogic.isSafeAbsPath(item.path)) return
    Util.execArgv(["wl-copy", "--", item.path])
    root.feedbackKey = "search.copied"
    feedbackTimer.restart()
    searchInput.forceActiveFocus()
  }

  function drillIntoItem(item) {
    var next = SearchLogic.drillInText(item)
    if (!next) return
    root.setFilter(next)
    searchInput.cursorPosition = next.length
    searchInput.forceActiveFocus()
  }

  function hiddenLabelText() {
    if (root.includeHidden) return strings.t("search.hidden.on")
    if (root.autoHidden) return strings.t("search.hidden.auto")
    return strings.t("search.hidden.off")
  }

  function badgeLabel(source) {
    if (source === "direct") return strings.t("search.tag.direct")
    if (source === "live") return strings.t("search.tag.live")
    return strings.t("search.tag.index")
  }

  function statusSummary() {
    if (root.feedbackKey) return strings.t(root.feedbackKey)
    if (!root.hasQuery) return strings.t("search.keys")
    if (!root.plocateDone && !root.fdDone && root.results.length === 0) return strings.t("search.searching")
    var countStr = strings.tn("search.status.count", root.results.length).arg(Commons.I18n.formatNumber(root.results.length))
    if (!root.fdDone) return strings.t("search.status.updating").arg(countStr)
    return countStr
  }

  Timer {
    id: plocateTimer
    interval: 60
    repeat: false
    onTriggered: root.startFastSearch()
  }

  Timer {
    id: fdTimer
    interval: 150
    repeat: false
    onTriggered: root.startFdSearch()
  }

  Timer {
    id: feedbackTimer
    interval: 1500
    repeat: false
    onTriggered: root.feedbackKey = ""
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: card
  }

  OverlayWindow {
    id: panel
    shown: root.opened
    WlrLayershell.namespace: "instant-search"

    onContentRevealedChanged: {
      if (contentRevealed && root.opened) searchInput.forceActiveFocus()
    }

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea {
        anchors.fill: parent
        onClicked: searchInput.forceActiveFocus()
      }

      Column {
        id: mainColumn
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: root.contentSpacing

        // Header / Search bar
        Rectangle {
          id: headerBar
          width: parent.width
          height: root.headerHeight
          radius: root.cornerRadius
          color: "transparent"

          Row {
            anchors.fill: parent
            spacing: Style.spacing.sm

            PlainText {
              id: searchIcon
              text: "󰍉"
              color: root.foreground
              opacity: 0.72
              font.pixelSize: Style.font.heading
              anchors.verticalCenter: parent.verticalCenter
            }

            Item {
              width: Math.max(0, parent.width - hiddenPill.width - searchIcon.width - Style.spacing.sm * 2)
              height: parent.height
              anchors.verticalCenter: parent.verticalCenter
              clip: true

              PlainText {
                anchors.fill: parent
                verticalAlignment: Text.AlignVCenter
                text: strings.t("search.placeholder")
                color: root.foreground
                opacity: 0.55
                font.pixelSize: Style.font.heading
                elide: Text.ElideRight
                visible: searchInput.text.length === 0 && !searchInput.preeditText
              }

              TextInput {
                id: searchInput
                anchors.fill: parent
                verticalAlignment: TextInput.AlignVCenter
                focus: true
                color: root.foreground
                selectionColor: root.selectedBackground
                selectedTextColor: root.selectedText
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                selectByMouse: true
                maximumLength: SearchLogic.MAX_QUERY_LEN

                onTextChanged: {
                  if (root.filterText !== text) root.handleQueryEdit(text)
                }

                Keys.onPressed: function(event) {
                  var ctrl = (event.modifiers & Qt.ControlModifier) !== 0
                  var shift = (event.modifiers & Qt.ShiftModifier) !== 0
                  var altOrMeta = (event.modifiers & (Qt.AltModifier | Qt.MetaModifier)) !== 0

                  if (event.key === Qt.Key_Escape) {
                    if (text.length > 0) root.setFilter("")
                    else root.dismiss()
                    event.accepted = true
                  } else if (altOrMeta) {
                    event.accepted = true
                  } else if ((ctrl && event.key === Qt.Key_V) || (shift && event.key === Qt.Key_Insert)) {
                    root.requestPaste(false)
                    event.accepted = true
                  } else if (ctrl && !shift && event.key === Qt.Key_H) {
                    root.toggleHidden()
                    event.accepted = true
                  } else if (ctrl && !shift && event.key === Qt.Key_U) {
                    root.setFilter("")
                    event.accepted = true
                  } else if (ctrl && event.key === Qt.Key_C && selectedText.length === 0) {
                    var copyTarget = root.selectedItem()
                    if (copyTarget) root.copyItemPath(copyTarget)
                    event.accepted = true
                  } else if (ctrl && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                    var revealTarget = root.selectedItem()
                    if (revealTarget) root.revealItem(revealTarget)
                    event.accepted = true
                  } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    var openTarget = root.selectedItem()
                    if (openTarget) root.openItem(openTarget)
                    event.accepted = true
                  } else if (event.key === Qt.Key_Tab && !ctrl && !shift) {
                    var drillTarget = root.selectedItem()
                    if (drillTarget) root.drillIntoItem(drillTarget)
                    event.accepted = true
                  } else if (event.key === Qt.Key_Up || (ctrl && !shift && event.key === Qt.Key_P)) {
                    root.select(-1)
                    event.accepted = true
                  } else if (event.key === Qt.Key_Down || (ctrl && !shift && event.key === Qt.Key_N)) {
                    root.select(1)
                    event.accepted = true
                  } else if (event.key === Qt.Key_PageUp) {
                    root.selectPage(-1)
                    event.accepted = true
                  } else if (event.key === Qt.Key_PageDown) {
                    root.selectPage(1)
                    event.accepted = true
                  }
                }
              }

              // Route middle-click paste through the bounded/sanitized paste pipeline.
              MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.MiddleButton
                onPressed: function(mouse) {
                  searchInput.forceActiveFocus()
                  root.requestPaste(true)
                  mouse.accepted = true
                }
              }
            }

            Rectangle {
              id: hiddenPill
              height: Style.space(26)
              width: hiddenLabel.implicitWidth + Style.space(16)
              radius: Style.cornerRadius
              color: root.includeHidden ? root.selectedBackground : "transparent"
              border.width: 1
              border.color: root.effectiveHidden ? root.selectedText : root.border
              anchors.verticalCenter: parent.verticalCenter
              opacity: root.effectiveHidden ? 1 : 0.7

              PlainText {
                id: hiddenLabel
                anchors.centerIn: parent
                text: root.hiddenLabelText()
                color: root.includeHidden ? root.selectedText : root.foreground
                font.pixelSize: Style.font.caption
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.toggleHidden()
              }
            }
          }
        }

        Rectangle {
          id: topDivider
          width: parent.width
          height: 1
          color: root.border
          opacity: 0.45
        }

        // Results area
        Item {
          width: parent.width
          height: Math.max(0, mainColumn.height - headerBar.height - topDivider.height - bottomDivider.height - footerText.height - root.contentSpacing * 4)

          ListView {
            id: resultList
            anchors.fill: parent
            model: root.results
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            spacing: Style.space(2)
            visible: root.results.length > 0

            WheelScroll {
              flickable: resultList
              stepHeight: root.rowHeight
              gate: pointerGate
            }

            delegate: Rectangle {
              id: row
              required property int index
              required property var modelData
              readonly property bool hasCursor: root.cursorActive && index === root.selectedIndex

              width: resultList.width
              height: root.rowHeight
              radius: root.cornerRadius
              color: hasCursor ? root.selectedBackground : "transparent"

              MouseArea {
                id: rowMouse
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onPositionChanged: function(mouse) {
                  if (!pointerGate.moved(rowMouse, mouse)) return
                  root.cursorActive = true
                  root.selectedIndex = row.index
                }
                onClicked: function(mouse) {
                  root.cursorActive = true
                  root.selectedIndex = row.index
                  if (mouse.button === Qt.RightButton) root.revealItem(row.modelData)
                  else if (mouse.button === Qt.MiddleButton) root.copyItemPath(row.modelData)
                  else root.openItem(row.modelData)
                }
              }

              Row {
                anchors.fill: parent
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(8)
                spacing: Style.spacing.sm

                PlainText {
                  id: kindIcon
                  text: row.modelData.isDir ? "󰉋" : "󰈔"
                  color: row.hasCursor ? root.selectedText : root.foreground
                  opacity: row.modelData.isDir ? 0.9 : 0.62
                  font.pixelSize: Style.font.body
                  anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                  width: Math.max(0, parent.width - kindIcon.width - actionsRow.width - Style.spacing.sm * 2)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Row {
                    width: parent.width
                    spacing: Style.space(6)

                    PlainText {
                      width: Math.max(0, Math.min(implicitWidth, parent.width - sourceBadge.width - Style.space(6)))
                      text: row.modelData.name
                      color: row.hasCursor ? root.selectedText : root.foreground
                      font.pixelSize: Style.font.body
                      font.bold: true
                      elide: Text.ElideMiddle
                    }

                    PlainText {
                      id: sourceBadge
                      text: root.badgeLabel(row.modelData.source)
                      color: row.hasCursor ? root.selectedText : root.foreground
                      opacity: row.modelData.source === "index" ? 0.42 : 0.72
                      font.pixelSize: Style.font.caption
                      anchors.verticalCenter: parent.verticalCenter
                    }
                  }

                  PlainText {
                    width: parent.width
                    text: row.modelData.dir
                    color: row.hasCursor ? root.selectedText : root.foreground
                    opacity: row.hasCursor ? 0.8 : 0.56
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideLeft
                  }
                }

                // Fixed-width container with opacity toggle avoids text jitter on hover/cursor movement.
                Row {
                  id: actionsRow
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(4)
                  opacity: row.hasCursor ? 1 : 0

                  PanelActionButton {
                    iconText: "󰉋"
                    tooltipText: strings.t("search.action.folder")
                    foreground: root.selectedText
                    hoverColor: root.selectedText
                    fontFamily: root.fontFamily
                    fontSize: Style.font.body
                    enabled: row.hasCursor
                    onClicked: root.revealItem(row.modelData)
                  }

                  PanelActionButton {
                    iconText: "󰆏"
                    tooltipText: strings.t("search.action.copy")
                    foreground: root.selectedText
                    hoverColor: root.selectedText
                    fontFamily: root.fontFamily
                    fontSize: Style.font.body
                    enabled: row.hasCursor
                    onClicked: root.copyItemPath(row.modelData)
                  }
                }
              }
            }
          }

          // Empty / hint states
          Column {
            anchors.centerIn: parent
            width: Math.max(0, parent.width - Style.space(40))
            spacing: Style.space(8)
            visible: root.results.length === 0

            PlainText {
              text: !root.hasQuery ? "󰍉" : (root.plocateDone && root.fdDone ? "󰈉" : "󰑐")
              color: root.foreground
              opacity: 0.55
              font.pixelSize: Style.font.displayLarge
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
            }

            PlainText {
              text: !root.hasQuery
                ? strings.t("search.hint.title")
                : ((!root.plocateDone || !root.fdDone) ? strings.t("search.searching") : strings.t("search.empty").arg(root.filterText))
              color: root.foreground
              opacity: 0.85
              font.pixelSize: Style.font.title
              horizontalAlignment: Text.AlignHCenter
              width: parent.width
              elide: Text.ElideRight
            }

            PlainText {
              visible: !root.hasQuery
              text: strings.t("search.hint.body")
              color: root.foreground
              opacity: 0.55
              font.pixelSize: Style.font.caption
              horizontalAlignment: Text.AlignHCenter
              wrapMode: Text.WordWrap
              width: parent.width
            }
          }
        }

        Rectangle {
          id: bottomDivider
          width: parent.width
          height: 1
          color: root.border
          opacity: 0.45
        }

        // Footer
        PlainText {
          id: footerText
          width: parent.width
          height: root.footerHeight
          verticalAlignment: Text.AlignVCenter
          text: root.statusSummary()
          color: root.foreground
          opacity: root.feedbackKey ? 0.95 : 0.58
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }
    }
  }
}
