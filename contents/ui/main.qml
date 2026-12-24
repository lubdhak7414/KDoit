import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as Controls
import QtQuick.Window
import QtQml.Models
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components 3.0 as PlasmaComponents
import org.kde.plasma.extras 2.0 as PlasmaExtras
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    property var navigationStack: []
    property var currentModel: taskModel
    property string currentTitle: plasmoid.configuration.listTitle || i18n("K Do it!")
    property string searchText: ""
    property bool searchActive: false
    property var lastDeleted: null
    property int _updateTrigger: 0

    property string categoryFilter: ""
    property var distinctCategories: []
    property var managedCategories: []
    property var _prevManagedCategories: []
    property bool _categoriesInitialized: false
    property bool isFiltering: searchText.length > 0 || plasmoid.configuration.hideCompleted || categoryFilter !== ""

    property var selectedIndices: ({})
    property int _lastClickedIndex: -1
    property string _activeSublistUuid: ""
    property bool _undoVisible: false
    property string _writerSource: ""
    property string _readerSource: ""

    function toggleSelect(index) {
        var copy = Object.assign({}, selectedIndices)
        if (copy[index])
            delete copy[index]
        else
            copy[index] = true
        selectedIndices = copy
        _lastClickedIndex = index
    }

    function rangeSelect(index) {
        if (_lastClickedIndex < 0) {
            toggleSelect(index)
            return
        }
        var lo = Math.min(_lastClickedIndex, index)
        var hi = Math.max(_lastClickedIndex, index)
        var copy = Object.assign({}, selectedIndices)
        for (var i = lo; i <= hi; i++) {
            if (i < 0 || i >= currentModel.count)
                continue
            var it = currentModel.get(i)
            if (matchesFilter(it.title, it.done, it.category || ""))
                copy[i] = true
        }
        selectedIndices = copy
        _lastClickedIndex = index
    }

    function selectOnly(index) {
        var keys = Object.keys(selectedIndices)
        if (keys.length === 1 && parseInt(keys[0]) === index) {
            clearSelection()
            return
        }
        var copy = {}
        copy[index] = true
        selectedIndices = copy
        _lastClickedIndex = index
    }

    function clearSelection() {
        selectedIndices = {}
        _lastClickedIndex = -1
    }

    function selectedCount() {
        return Object.keys(selectedIndices).length
    }

    // The selection is kept by row index, so drop it whenever rows shift
    // (e.g. a task added at the top) or the filter changes what is visible;
    // otherwise "Delete selected" would hit other or hidden tasks.
    Connections {
        target: root.currentModel
        function onRowsInserted() { root.clearSelection() }
        function onRowsRemoved() { root.clearSelection() }
        function onRowsMoved() { root.clearSelection() }
        function onModelReset() { root.clearSelection() }
    }
    onSearchTextChanged: clearSelection()
    onCategoryFilterChanged: clearSelection()

    function deleteSelected() {
        var indices = Object.keys(selectedIndices).map(Number)
        if (indices.length === 0)
            return
        var removed = []
        if (isSublistView()) {
            indices.sort(function(a, b) { return b - a })
            for (var i = 0; i < indices.length; i++) {
                var idx = indices[i]
                if (idx >= 0 && idx < sublistModel.count) {
                    var st = sublistModel.get(idx)
                    removed.push({ index: idx, task: {
                        uuid: st.uuid, title: st.title, done: st.done,
                        priority: 0, category: "", createdAt: "", dueDate: "", sublist: []
                    }})
                    sublistModel.remove(idx)
                }
            }
            syncSublist()
        } else {
            for (var i = 0; i < indices.length; i++) {
                var idx = indices[i]
                if (idx >= 0 && idx < currentModel.count) {
                    var t = currentModel.get(idx)
                    var subCopy = taskModel.normalizeSublist(t.sublist)
                    removed.push({ index: idx, task: {
                        uuid: t.uuid,
                        title: t.title, done: t.done, priority: t.priority,
                        category: t.category, createdAt: t.createdAt,
                        modifiedAt: t.modifiedAt,
                        dueDate: t.dueDate, sublist: subCopy
                    }})
                }
            }
            currentModel.removeTasks(indices)
        }
        clearSelection()
        _updateTrigger++
        updateDistinctCategories()
        lastDeleted = { type: isSublistView() ? "multi-sublist" : "multi", items: removed }
        undoTimer.restart()
        _undoVisible = true
    }

    property int visibleCount: {
        var _t = _updateTrigger
        var _h = plasmoid.configuration.hideCompleted
        var _s = searchText
        var _cf = categoryFilter
        var n = 0
        for (var i = 0; i < currentModel.count; i++) {
            var item = currentModel.get(i)
            if (matchesFilter(item.title, item.done, item.category || ""))
                n++
        }
        return n
    }

    // On the desktop always embed the full UI. In panels, let Plasma choose:
    // below the full view's minimum size (e.g. a 40px thick panel) it shows the
    // compact icon, which opens the full view in a popup. These must match the
    // Layout.minimumWidth/Height of fullRepresentation below.
    preferredRepresentation: Plasmoid.formFactor === PlasmaCore.Types.Planar ? fullRepresentation : null
    switchWidth: Kirigami.Units.gridUnit * 16
    switchHeight: Kirigami.Units.gridUnit * 20

    // Keep the theme background by default; in edit mode the desktop offers a
    // "show background" toggle so users can switch to a transparent look.
    Plasmoid.backgroundHints: PlasmaCore.Types.DefaultBackground | PlasmaCore.Types.ConfigurableBackground

    // On Wayland a panel is a layer-shell surface that never takes keyboard
    // focus. While a text field in the embedded view is active, ask the panel
    // for keyboard focus (AcceptingInputStatus), otherwise stay ActiveStatus.
    // Not needed on the desktop, where the view is a normal window, nor when the
    // view is shown in a popup (which gets keyboard focus itself; flipping the
    // status there makes the panel move focus around).
    property Item _inputItem: null
    property bool _inputSettling: false
    // True when the full view lives in the same window as the applet (embedded
    // in the panel) rather than in a separate popup window.
    readonly property bool _fullEmbedded: fullRepresentationItem !== null
                                          && fullRepresentationItem.Window.window === root.Window.window
    readonly property bool _wantsKeyboard: _inputItem !== null
                                           && Plasmoid.formFactor !== PlasmaCore.Types.Planar
                                           && _fullEmbedded
    Plasmoid.status: _wantsKeyboard ? PlasmaCore.Types.AcceptingInputStatus
                                    : PlasmaCore.Types.ActiveStatus

    // Becoming AcceptingInputStatus makes the panel move focus to the next item
    // in its focus chain, so give it back to the field once that has happened.
    on_WantsKeyboardChanged: {
        if (!_wantsKeyboard)
            return
        _inputSettling = true
        Qt.callLater(function () {
            if (root._inputItem)
                root._inputItem.forceActiveFocus()
            root._inputSettling = false
        })
    }

    function _focusChanged(item) {
        if (item && item.hasOwnProperty("inputMethodComposing") && item.hasOwnProperty("echoMode"))
            _inputItem = item
        else if (!_inputSettling)
            _inputItem = null
    }

    Plasmoid.icon: "view-task"

    Plasma5Support.DataSource {
        id: writer
        engine: "executable"
        connectedSources: []
        onNewData: function(source, data) {
            disconnectSource(source)
            if (source === root._writerSource) {
                writeWatchdog.stop()
                root._writerSource = ""
            }
            taskModel.shellResult(source, data["exit code"], data.stdout || "", data.stderr || "")
        }
        function run(cmd) {
            root._writerSource = cmd
            writeWatchdog.restart()
            connectSource(cmd)
        }
    }

    // A ListModel cannot hold child objects, so the write watchdog lives here.
    Timer {
        id: writeWatchdog
        interval: 15000
        onTriggered: {
            if (root._writerSource !== "") {
                writer.disconnectSource(root._writerSource)
                root._writerSource = ""
            }
            taskModel.shellTimeout()
        }
    }

    Plasma5Support.DataSource {
        id: fileReader
        engine: "executable"
        connectedSources: []
        onNewData: function(source, data) {
            disconnectSource(source)
            if (source === root._readerSource) {
                readWatchdog.stop()
                root._readerSource = ""
            }
            taskModel.loadFromShell(data["exit code"], data.stdout || "", source)
        }
        function run(path) {
            var cmd = taskModel._readCmd(path)
            root._readerSource = cmd
            readWatchdog.restart()
            connectSource(cmd)
        }
    }

    Timer {
        id: readWatchdog
        interval: 15000
        onTriggered: {
            if (root._readerSource !== "") {
                fileReader.disconnectSource(root._readerSource)
                root._readerSource = ""
            }
            taskModel.readTimeout()
        }
    }

    Plasma5Support.DataSource {
        id: mtimeChecker
        engine: "executable"
        connectedSources: []
        onNewData: function(source, data) {
            disconnectSource(source)
            taskModel.pollResult(data["exit code"], data.stdout || "")
        }
        function check(path) { connectSource(taskModel._statCmd(path)) }
    }

    Plasma5Support.DataSource {
        id: mdReader
        engine: "executable"
        connectedSources: []
        onNewData: function(source, data) {
            disconnectSource(source)
            if (data["exit code"] === 0) {
                var result = taskModel.importFromMarkdown(data.stdout)
                if (result.imported > 0 || result.updated > 0) {
                    root._updateTrigger++
                    root.updateDistinctCategories()
                }
            } else {
                console.warn("KDoit markdown import: file read failed")
            }
        }
        function run(path) { connectSource("cat '" + path.replace(/'/g, "'\\''") + "'") }
    }

    Timer {
        id: fileWatcher
        interval: 3000
        repeat: true
        running: plasmoid.configuration.syncEnabled
        onTriggered: {
            if (taskModel._path !== "") mtimeChecker.check(taskModel._path)
        }
    }

    TaskModel {
        id: taskModel
        cfg: Plasmoid.configuration
        onRunShellCmd: function(cmd) { writer.run(cmd) }
        onRequestFileLoad: function(path) { fileReader.run(path) }
        onModelReloaded: {
            root.updateDistinctCategories()
            root._updateTrigger++
            root.dismissUndo()
            root.clearSelection()
            // If the user is viewing a sublist, refresh it from the updated task model
            // so remote sublist changes don't get overwritten by the stale snapshot.
            // Use UUID lookup -deletion propagation may have shifted model indices.
            if (root.isSublistView() && root._activeSublistUuid !== "") {
                var newIdx = -1
                for (var n = 0; n < taskModel.count; n++) {
                    if (taskModel.get(n).uuid === root._activeSublistUuid) { newIdx = n; break }
                }
                if (newIdx < 0) {
                    root.goBack()
                } else {
                    var task = taskModel.get(newIdx)
                    root.currentTitle = task.title
                    var sub = taskModel.normalizeSublist(task.sublist)
                    sublistModel.clear()
                    for (var i = 0; i < sub.length; i++)
                        sublistModel.append(root.makeSublistRow(sub[i].uuid, sub[i].title, sub[i].done === true))
                }
            }
        }
        Component.onCompleted: root.updateDistinctCategories()
    }

    Connections {
        target: plasmoid.configuration
        function onManagedCategoriesChanged() {
            root._onManagedCategoriesChanged()
        }
        function onListTitleChanged() {
            if (!root.isSublistView())
                root.currentTitle = plasmoid.configuration.listTitle || i18n("K Do it!")
        }
        function onStoragePathChanged() {
            taskModel.storagePathChanged()
        }
        function onMarkdownExportChanged() {
            if (taskModel.exportError !== "")
                taskModel.retryExports()
        }
        function onMarkdownPathChanged() {
            if (taskModel.exportError !== "")
                taskModel.retryExports()
        }
        function onEnableIcsExportChanged() {
            if (taskModel.exportError !== "")
                taskModel.retryExports()
        }
        function onHideCompletedChanged() {
            root.clearSelection()
        }
    }

    ListModel {
        id: sublistModel
    }

    function makeSublistRow(uuid, title, done) {
        return {
            uuid: uuid,
            title: title,
            done: done,
            priority: 0,
            category: "",
            createdAt: "",
            dueDate: "",
            sublist: []
        }
    }

    function syncSublist() {
        if (_activeSublistUuid === "")
            return
        // Re-derive the index by UUID -remote deletions may have shifted indices.
        var syncIdx = -1
        for (var n = 0; n < taskModel.count; n++) {
            if (taskModel.get(n).uuid === _activeSublistUuid) { syncIdx = n; break }
        }
        if (syncIdx < 0) return
        var arr = []
        for (var i = 0; i < sublistModel.count; i++) {
            var t = sublistModel.get(i)
            arr.push({ uuid: t.uuid || taskModel.newUuid(), title: t.title, done: t.done })
        }
        taskModel.setTaskProperty(syncIdx, "sublist", arr)
    }

    function dismissUndo() {
        lastDeleted = null
        _undoVisible = false
        undoTimer.stop()
    }

    function enterSublist(taskIndex) {
        if (taskIndex < 0 || taskIndex >= taskModel.count)
            return
        dismissUndo()
        clearSelection()
        navigationStack.push({ title: currentTitle, categoryFilter: categoryFilter })
        navigationStackChanged()
        categoryFilter = ""
        var task = taskModel.get(taskIndex)
        _activeSublistUuid = task.uuid
        sublistModel.clear()
        var sub = taskModel.normalizeSublist(task.sublist)
        for (var i = 0; i < sub.length; i++)
            sublistModel.append(makeSublistRow(sub[i].uuid, sub[i].title, sub[i].done === true))
        currentTitle = task.title
        currentModel = sublistModel
    }

    function goBack() {
        if (navigationStack.length === 0)
            return
        dismissUndo()
        clearSelection()
        var entry = navigationStack.pop()
        navigationStackChanged()
        _activeSublistUuid = ""
        currentModel = taskModel
        currentTitle = entry.title
        categoryFilter = entry.categoryFilter || ""
    }

    function isSublistView() {
        return currentModel === sublistModel
    }

    function addToCurrent(title) {
        if (isSublistView()) {
            if (plasmoid.configuration.addToTop)
                sublistModel.insert(0, makeSublistRow(taskModel.newUuid(), title, false))
            else
                sublistModel.append(makeSublistRow(taskModel.newUuid(), title, false))
            _updateTrigger++
            syncSublist()
        } else {
            taskModel.addTask(title, plasmoid.configuration.defaultPriority, plasmoid.configuration.addToTop)
        }
    }

    function deleteCurrent(index) {
        if (isSublistView()) {
            var st = sublistModel.get(index)
            lastDeleted = {
                type: "single-sublist",
                index: index,
                task: { uuid: st.uuid, title: st.title, done: st.done }
            }
            sublistModel.remove(index)
            syncSublist()
        } else {
            var t = taskModel.get(index)
            var subCopy = taskModel.normalizeSublist(t.sublist)
            lastDeleted = {
                index: index,
                task: {
                    uuid: t.uuid,
                    title: t.title, done: t.done, priority: t.priority,
                    category: t.category, createdAt: t.createdAt,
                    modifiedAt: t.modifiedAt,
                    dueDate: t.dueDate, sublist: subCopy
                }
            }
            taskModel.removeTask(index)
        }
        clearSelection()
        _updateTrigger++
        updateDistinctCategories()
        undoTimer.restart()
        _undoVisible = true
    }

    function undoDelete() {
        if (lastDeleted === null)
            return
        if (lastDeleted.type === "multi-sublist") {
            var items = lastDeleted.items.slice().sort(function(a, b) { return a.index - b.index })
            for (var i = 0; i < items.length; i++) {
                var st = items[i].task
                var clamped = Math.max(0, Math.min(items[i].index, sublistModel.count))
                sublistModel.insert(clamped,
                    makeSublistRow(st.uuid || taskModel.newUuid(), st.title, st.done))
            }
            syncSublist()
        } else if (lastDeleted.type === "single-sublist") {
            sublistModel.insert(Math.min(lastDeleted.index, sublistModel.count),
                makeSublistRow(lastDeleted.task.uuid || taskModel.newUuid(), lastDeleted.task.title, lastDeleted.task.done))
            syncSublist()
        } else if (lastDeleted.type === "multi") {
            var items = lastDeleted.items.slice().sort(function(a, b) { return a.index - b.index })
            for (var i = 0; i < items.length; i++) {
                taskModel.restoreTask(items[i].index, items[i].task)
            }
            taskModel.save()
        } else if (!lastDeleted.type) {
            taskModel.insertTask(lastDeleted.index, lastDeleted.task)
        }
        lastDeleted = null
        clearSelection()
        _updateTrigger++
        updateDistinctCategories()
        _undoVisible = false
        undoTimer.stop()
    }

    function sortTasks(mode) {
        dismissUndo()
        var rows = []
        for (var i = 0; i < currentModel.count; i++) {
            var t = currentModel.get(i)
            var sub = taskModel.normalizeSublist(t.sublist)
            rows.push({
                uuid: t.uuid,
                title: t.title, done: t.done, priority: t.priority,
                category: t.category, createdAt: t.createdAt,
                modifiedAt: t.modifiedAt || "",
                dueDate: t.dueDate, sublist: sub
            })
        }
        rows.sort(function (a, b) {
            if (mode === "priority")
                return b.priority - a.priority || a.title.localeCompare(b.title)
            if (mode === "dueDate") {
                var ad = a.dueDate === "" ? "99999999" : a.dueDate
                var bd = b.dueDate === "" ? "99999999" : b.dueDate
                return ad < bd ? -1 : (ad > bd ? 1 : a.title.localeCompare(b.title))
            }
            if (mode === "title")
                return a.title.localeCompare(b.title)
            if (mode === "done")
                return (a.done === b.done) ? 0 : (a.done ? 1 : -1)
            if (mode === "createdAt") {
                var ac = a.createdAt === "" ? "00000000" : a.createdAt
                var bc = b.createdAt === "" ? "00000000" : b.createdAt
                return ac < bc ? -1 : (ac > bc ? 1 : a.title.localeCompare(b.title))
            }
            return 0
        })
        currentModel.clear()
        // One call, so that visibleCount is not recounted for every row.
        if (rows.length > 0)
            currentModel.append(rows)
        if (isSublistView())
            syncSublist()
        else
            taskModel.save()
        clearSelection()
        _updateTrigger++
        updateDistinctCategories()
    }

    function updateDistinctCategories() {
        var cats = {}
        for (var i = 0; i < taskModel.count; i++) {
            var c = taskModel.get(i).category
            if (c !== "")
                cats[c] = true
        }
        var arr = []
        for (var k in cats)
            arr.push(k)
        arr.sort()
        // Reassigning resets the category combo's model, so only do it when
        // the list really changed (this runs after every task edit).
        if (JSON.stringify(arr) !== JSON.stringify(distinctCategories))
            distinctCategories = arr
        if (categoryFilter !== "" && cats[categoryFilter] === undefined)
            categoryFilter = ""
    }

    function matchesFilter(title, done, cat) {
        if (!isSublistView() && plasmoid.configuration.hideCompleted && done)
            return false
        if (searchText.length > 0 && title.toLowerCase().indexOf(searchText.toLowerCase()) === -1)
            return false
        if (categoryFilter !== "" && cat !== categoryFilter)
            return false
        return true
    }

    function _parseManagedCategories() {
        try {
            var parsed = JSON.parse(plasmoid.configuration.managedCategories || '["Work","Personal","Education"]')
            if (!Array.isArray(parsed)) return ["Work", "Personal", "Education"]
            return parsed.filter(function(x) { return typeof x === "string" })
        } catch(e) {
            return ["Work", "Personal", "Education"]
        }
    }

    function addManagedCategory(name) {
        name = name.trim()
        if (name === "") return
        var cats = _parseManagedCategories()
        var lower = name.toLowerCase()
        for (var i = 0; i < cats.length; i++) {
            if (cats[i].toLowerCase() === lower) return
        }
        cats.push(name)
        plasmoid.configuration.managedCategories = JSON.stringify(cats)
    }

    function _onManagedCategoriesChanged() {
        var newCats = _parseManagedCategories()
        if (!_categoriesInitialized) {
            _prevManagedCategories = newCats.slice()
            _categoriesInitialized = true
            managedCategories = newCats
            return
        }
        var removed = []
        for (var i = 0; i < _prevManagedCategories.length; i++) {
            var found = false
            for (var j = 0; j < newCats.length; j++) {
                if (newCats[j].toLowerCase() === _prevManagedCategories[i].toLowerCase()) {
                    found = true; break
                }
            }
            if (!found) removed.push(_prevManagedCategories[i])
        }
        for (var k = 0; k < removed.length; k++) {
            taskModel.clearCategoryFromAll(removed[k])
        }
        if (removed.length > 0) {
            _updateTrigger++
            updateDistinctCategories()
        }
        _prevManagedCategories = newCats.slice()
        managedCategories = newCats
    }

    function _initManagedCategories() {
        var cats = _parseManagedCategories()
        cats = taskModel.migrateCategoryCase(cats)
        plasmoid.configuration.managedCategories = JSON.stringify(cats)
        managedCategories = cats
        _prevManagedCategories = cats.slice()
        _categoriesInitialized = true
    }

    // Due-date labels compare against this instead of the clock, so they
    // re-evaluate when it changes; it changes once a day, at midnight (or
    // within a minute of waking from suspend).
    property var todayDate: new Date()

    Timer {
        interval: 60000
        repeat: true
        running: true
        onTriggered: {
            var now = new Date()
            if (now.toDateString() !== root.todayDate.toDateString())
                root.todayDate = now
        }
    }

    Timer {
        id: undoTimer
        interval: 5000
        onTriggered: {
            root._undoVisible = false
            lastDeleted = null
        }
    }

    Component.onCompleted: {
        root._initManagedCategories()
    }

    fullRepresentation: Item {
        id: fullRep

        Connections {
            target: fullRep.Window.window
            function onActiveFocusItemChanged() {
                root._focusChanged(fullRep.Window.window.activeFocusItem)
            }
        }

        // taskList lives in this component, so reset its drag state from here.
        // Aborts any in-progress drag whose delegates may have been destroyed
        // by the model change, so the ListView doesn't stay frozen
        // (interactive: !currentDragActive would remain false).
        Connections {
            target: taskModel
            function onModelReloaded() {
                taskList.currentDragActive = false
                taskList.dragSourceIndex = -1
                taskList.dropTargetIndex = -1
            }
        }

        Layout.minimumWidth: Kirigami.Units.gridUnit * 16
        Layout.minimumHeight: Kirigami.Units.gridUnit * 20
        Layout.preferredWidth: Kirigami.Units.gridUnit * 20
        Layout.preferredHeight: Kirigami.Units.gridUnit * 26

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Kirigami.Units.smallSpacing
            spacing: Kirigami.Units.smallSpacing

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents.Button {
                    icon.name: "go-previous-symbolic"
                    flat: true
                    display: PlasmaComponents.AbstractButton.IconOnly
                    text: i18n("Back")
                    visible: root.navigationStack.length > 0
                    onClicked: root.goBack()
                }

                PlasmaExtras.Heading {
                    level: 3
                    text: root.currentTitle
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }

                // Only created while there are categories to pick from. Created
                // hidden or directly in the row, PlasmaComponents.ComboBox logs
                // "Binding loop detected for property implicitWidth" (Plasma's
                // own panel settings do too); loaded like this it does not.
                Loader {
                    active: root.distinctCategories.length > 0 && !root.isSublistView()
                    visible: active
                    Layout.preferredWidth: Kirigami.Units.gridUnit * 6
                    sourceComponent: PlasmaComponents.ComboBox {
                        model: [i18n("All")].concat(root.distinctCategories)
                        Binding on currentIndex {
                            value: {
                                if (root.categoryFilter === "") return 0
                                var idx = root.distinctCategories.indexOf(root.categoryFilter)
                                return idx >= 0 ? idx + 1 : 0
                            }
                        }
                        onActivated: function(index) {
                            if (index === 0)
                                root.categoryFilter = ""
                            else
                                root.categoryFilter = root.distinctCategories[index - 1]
                        }
                    }
                }

                PlasmaComponents.Button {
                    icon.name: "view-sort-symbolic"
                    flat: true
                    display: PlasmaComponents.AbstractButton.IconOnly
                    text: i18n("Sort")
                    visible: !root.isSublistView()
                    onClicked: sortMenu.popup()

                    Controls.Menu {
                        id: sortMenu

                        Controls.MenuItem {
                            text: i18n("Priority")
                            onTriggered: root.sortTasks("priority")
                        }
                        Controls.MenuItem {
                            text: i18n("Due date")
                            onTriggered: root.sortTasks("dueDate")
                        }
                        Controls.MenuItem {
                            text: i18n("Name")
                            onTriggered: root.sortTasks("title")
                        }
                        Controls.MenuItem {
                            text: i18n("Completed last")
                            onTriggered: root.sortTasks("done")
                        }
                        Controls.MenuItem {
                            text: i18n("Created")
                            onTriggered: root.sortTasks("createdAt")
                        }
                    }
                }

                PlasmaComponents.Button {
                    icon.name: "view-filter-symbolic"
                    flat: true
                    checkable: true
                    display: PlasmaComponents.AbstractButton.IconOnly
                    text: i18n("Filter")
                    Binding on checked {
                        value: root.searchActive
                    }
                    onToggled: {
                        root.searchActive = checked
                        if (!checked)
                            searchField.text = ""
                    }
                }

                PlasmaComponents.Button {
                    icon.name: "document-import-symbolic"
                    flat: true
                    display: PlasmaComponents.AbstractButton.IconOnly
                    text: i18n("Import from Markdown")
                    visible: plasmoid.configuration.markdownExport && !root.isSublistView()
                    onClicked: importDialog.open()
                }
            }

            PlasmaComponents.TextField {
                id: searchField
                Layout.fillWidth: true
                visible: root.searchActive
                placeholderText: i18n("Filter tasks...")
                onTextChanged: root.searchText = text
                Keys.onEscapePressed: {
                    text = ""
                    root.searchActive = false
                }
            }

            Controls.ScrollView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                visible: root.visibleCount > 0
                clip: true
                contentWidth: availableWidth

                ListView {
                    id: taskList
                    model: visualModel
                    spacing: 0

                    property bool currentDragActive: false
                    property int dropTargetIndex: -1
                    property int dragSourceIndex: -1
                    property bool isDropping: false

                    signal resetAllTransforms()

                    interactive: !currentDragActive

                    displaced: Transition {
                        enabled: !taskList.isDropping
                        NumberAnimation { property: "y"; duration: 150; easing.type: Easing.OutCubic }
                    }

                    // Rows the filter hides are left out of the view entirely, so
                    // no delegate is built for them (a zero-height row still is).
                    // Delegates keep the source row as their index.
                    DelegateModel {
                        id: visualModel
                        model: root.currentModel
                        groups: DelegateModelGroup {
                            name: "shown"
                            includeByDefault: true
                        }
                        filterOnGroup: "shown"
                        delegate: taskDelegate

                        function refilter() {
                            for (var i = 0; i < items.count; i++) {
                                var it = items.get(i)
                                var m = it.model
                                var show = root.matchesFilter(m.title, m.done, m.category || "")
                                if (it.inShown !== show)
                                    it.inShown = show
                            }
                        }

                        function scheduleRefilter() {
                            Qt.callLater(refilter)
                        }
                    }

                    Connections {
                        target: root.currentModel
                        function onRowsInserted() { visualModel.scheduleRefilter() }
                        function onDataChanged() { visualModel.scheduleRefilter() }
                        function onModelReset() { visualModel.scheduleRefilter() }
                    }
                    Connections {
                        target: root
                        function onSearchTextChanged() { visualModel.scheduleRefilter() }
                        function onCategoryFilterChanged() { visualModel.scheduleRefilter() }
                        function onCurrentModelChanged() { visualModel.scheduleRefilter() }
                    }
                    Connections {
                        target: plasmoid.configuration
                        function onHideCompletedChanged() { visualModel.scheduleRefilter() }
                    }

                    Component {
                        id: taskDelegate

                        TaskDelegate {
                            sourceModel: root.currentModel
                            // Still bound, so a row is hidden at once, before the
                            // coalesced refilter takes it out of the view.
                            matched: root.matchesFilter(title, done, category || "")
                            dragEnabled: !root.isFiltering && !root.isSublistView()
                            isSublistItem: root.isSublistView()
                            onTaskDeleted: root.deleteCurrent(index)
                            onDrillIntoSublist: function (taskIndex) {
                                if (!root.isSublistView())
                                    root.enterSublist(taskIndex)
                            }
                            onTaskChanged: {
                                root._updateTrigger++
                                root.updateDistinctCategories()
                                if (root.isSublistView())
                                    root.syncSublist()
                                else
                                    taskModel.save()
                            }
                            onDragStarted: function (idx) {
                                taskList.dragSourceIndex = idx
                                taskList.dropTargetIndex = idx
                                taskList.currentDragActive = true
                            }
                            onDropTargetChanged: function (idx) {
                                taskList.dropTargetIndex = idx
                            }
                            onDropping: {
                                taskList.isDropping = true
                                taskList.resetAllTransforms()
                                dropResetTimer.restart()
                            }
                        }
                    }

                    Timer {
                        id: dropResetTimer
                        interval: 50
                        onTriggered: {
                            taskList.isDropping = false
                            taskList.currentDragActive = false
                            taskList.dragSourceIndex = -1
                            taskList.dropTargetIndex = -1
                        }
                    }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                Layout.fillHeight: true
                visible: root.visibleCount === 0
                message: root.currentModel.count > 0
                    ? (root.searchText.length > 0 || root.categoryFilter !== ""
                        ? i18n("No tasks match your search")
                        : i18n("All done! Nice work."))
                    : i18n("Add your first task below")
                iconSource: root.currentModel.count > 0 && (root.searchText.length > 0 || root.categoryFilter !== "")
                    ? "view-filter-symbolic"
                    : "view-task"
            }

            Kirigami.InlineMessage {
                id: storageMessage
                Layout.fillWidth: true
                visible: taskModel.storageError !== ""
                type: Kirigami.MessageType.Error
                text: {
                    var p = taskModel._path
                    switch (taskModel.storageError) {
                    case "unreadable":
                        return i18n("The tasks file %1 could not be read, so nothing was written to it. Your tasks are kept in the widget settings.", p)
                    case "nodir":
                        return i18n("The folder for %1 does not exist, so nothing was written. Your tasks are kept in the widget settings.", p)
                    case "corrupt":
                        return i18n("The tasks file %1 is not a readable task list and was left untouched. Move or rename it, or choose another file, then press Retry. Your tasks are kept in the widget settings.", p)
                    default:
                        return i18n("Tasks could not be saved to %1. Your changes are kept in the widget settings only.", p)
                    }
                }
                actions: [
                    Kirigami.Action {
                        text: i18n("Retry")
                        onTriggered: taskModel.retryStorage()
                    }
                ]
            }

            Kirigami.InlineMessage {
                Layout.fillWidth: true
                visible: taskModel.exportError !== ""
                type: Kirigami.MessageType.Error
                text: i18n("Not overwritten, because it is not a KDoit export: %1. Move or rename it, then press Retry.", taskModel.exportError)
                actions: [
                    Kirigami.Action {
                        text: i18n("Retry")
                        onTriggered: taskModel.retryExports()
                    }
                ]
            }

            Kirigami.InlineMessage {
                id: undoMessage
                Layout.fillWidth: true
                visible: root._undoVisible
                text: root.lastDeleted && (root.lastDeleted.type === "multi" || root.lastDeleted.type === "multi-sublist")
                      ? i18np("1 task removed", "%1 tasks removed", root.lastDeleted.items.length)
                      : i18n("Task removed")
                type: Kirigami.MessageType.Information
                actions: [
                    Kirigami.Action {
                        text: i18n("Undo")
                        onTriggered: root.undoDelete()
                    }
                ]
            }

            AddTaskBar {
                Layout.fillWidth: true
                Layout.topMargin: Kirigami.Units.largeSpacing
                onAddRequested: function (title) {
                    root.addToCurrent(title)
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents.Label {
                    text: root.selectedCount() > 0
                        ? i18np("%1 selected", "%1 selected", root.selectedCount())
                        : i18np("%1 task", "%1 tasks", root.visibleCount)
                    color: Qt.alpha(Kirigami.Theme.textColor, 0.7)
                    Layout.fillWidth: true
                }

                PlasmaComponents.Button {
                    text: i18n("Delete selected")
                    icon.name: "edit-delete-symbolic"
                    flat: true
                    visible: root.selectedCount() > 0
                    onClicked: root.deleteSelected()
                }

                PlasmaComponents.Button {
                    icon.name: "edit-clear-history-symbolic"
                    flat: true
                    display: PlasmaComponents.AbstractButton.IconOnly
                    visible: !root.isSublistView() && root.selectedCount() === 0
                    onClicked: {
                        // Capture completed tasks before removal so they can be undone
                        var removed = []
                        for (var i = taskModel.count - 1; i >= 0; i--) {
                            var t = taskModel.get(i)
                            if (t.done === true) {
                                var subCopy = taskModel.normalizeSublist(t.sublist)
                                removed.push({ index: i, task: {
                                    uuid: t.uuid,
                                    title: t.title, done: t.done, priority: t.priority,
                                    category: t.category, createdAt: t.createdAt,
                                    modifiedAt: t.modifiedAt,
                                    dueDate: t.dueDate, sublist: subCopy
                                }})
                            }
                        }
                        taskModel.deleteCompleted()
                        root.clearSelection()
                        root._updateTrigger++
                        root.updateDistinctCategories()
                        if (removed.length > 0) {
                            lastDeleted = { type: "multi", items: removed }
                            undoTimer.restart()
                            _undoVisible = true
                        }
                    }
                    Controls.ToolTip {
                        text: i18n("Delete Completed")
                        delay: Kirigami.Units.toolTipDelay
                    }
                }
            }
        }

        Kirigami.Dialog {
            id: importDialog
            title: i18n("Import from Markdown")
            standardButtons: Kirigami.Dialog.Ok | Kirigami.Dialog.Cancel
            // Same path the Markdown export writes to.
            onAccepted: mdReader.run(taskModel._mdPath())
            PlasmaComponents.Label {
                text: taskModel._mdPath()
                wrapMode: Text.WrapAnywhere
            }
        }
    }
}
