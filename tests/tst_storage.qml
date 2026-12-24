// Storage safety tests for TaskModel.
// Run: QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmltestrunner -input tests
import QtQuick
import QtTest
import org.kde.plasma.plasma5support as P5
import "../contents/ui"

TestCase {
    id: tc
    name: "Storage"

    property string tmp: ""
    property int _seq: 0

    // ---- shell helper ---------------------------------------------------

    P5.DataSource {
        id: sh
        engine: "executable"
        connectedSources: []
        property var results: ({})
        onNewData: function(source, data) {
            disconnectSource(source)
            var r = Object.assign({}, results)
            r[source] = { code: data["exit code"], out: data.stdout || "", err: data.stderr || "" }
            results = r
        }
    }

    function run(cmd) {
        _seq++
        var c = ": t" + _seq + "; " + cmd
        sh.connectSource(c)
        tryVerify(function() { return sh.results[c] !== undefined }, 15000, "shell: " + cmd)
        return sh.results[c]
    }

    function q(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

    function writeFile(path, text) {
        var r = run("printf '%s' " + q(text) + " > " + q(path))
        compare(r.code, 0, "writeFile " + path + ": " + r.err)
    }

    function readFile(path) { return run("cat -- " + q(path)).out }
    function md5(path) { return run("md5sum < " + q(path)).out.trim() }
    function sh0(cmd) { return run(cmd).code === 0 }

    function mkdir(name) {
        var d = tmp + "/" + name
        compare(run("mkdir -p -- " + q(d)).code, 0)
        return d
    }

    function task(uuid, title, modifiedAt, sub) {
        return {
            uuid: uuid, title: title, done: false, priority: 1, category: "",
            createdAt: "2020-01-01T00:00:00.000Z", modifiedAt: modifiedAt,
            dueDate: "", sublist: sub || []
        }
    }

    function doc(tasks, deleted) {
        return JSON.stringify({ version: 1, tasks: tasks, deleted: deleted || [] }, null, 2)
    }

    function titles(m) {
        var out = []
        for (var i = 0; i < m.count; i++) out.push(m.get(i).title)
        return out.sort()
    }

    function fileTitles(path) {
        var d = JSON.parse(readFile(path))
        return d.tasks.map(function(t) { return t.title }).sort()
    }

    // ---- harness --------------------------------------------------------

    Component {
        id: cfgComp
        QtObject {
            property string tasksJson: "[]"
            property string tombstonesJson: "[]"
            property string storagePath: ""
            property bool migratedToFile: false
            property bool syncEnabled: false
            property bool markdownExport: false
            property string markdownPath: ""
            property bool enableIcsExport: false
            property bool addToTop: false
        }
    }

    Component {
        id: harnessComp
        Item {
            id: h
            property var cfg
            property alias model: tm
            property string writerSource: ""
            property int shellCmds: 0
            property var migratedFlips: []

            P5.DataSource {
                id: writer
                engine: "executable"
                connectedSources: []
                onNewData: function(source, data) {
                    disconnectSource(source)
                    if (source === h.writerSource) { wd.stop(); h.writerSource = "" }
                    tm.shellResult(source, data["exit code"], data.stdout || "", data.stderr || "")
                }
                function run(cmd) { h.shellCmds++; h.writerSource = cmd; wd.restart(); connectSource(cmd) }
            }
            Timer {
                id: wd
                interval: 15000
                onTriggered: { writer.disconnectSource(h.writerSource); h.writerSource = ""; tm.shellTimeout() }
            }
            P5.DataSource {
                id: reader
                engine: "executable"
                connectedSources: []
                onNewData: function(source, data) {
                    disconnectSource(source)
                    tm.loadFromShell(data["exit code"], data.stdout || "", source)
                }
                function run(path) { connectSource(tm._readCmd(path)) }
            }
            Connections {
                target: h.cfg
                function onStoragePathChanged() { tm.storagePathChanged() }
                function onMigratedToFileChanged() {
                    // Record the write state at the moment the flag flips.
                    h.migratedFlips = h.migratedFlips.concat([{ value: h.cfg.migratedToFile, fileSig: tm._fileSig }])
                }
            }
            TaskModel {
                id: tm
                cfg: h.cfg
                onRunShellCmd: function(cmd) { writer.run(cmd) }
                onRequestFileLoad: function(path) { reader.run(path) }
            }
        }
    }

    function harness(cfgProps) {
        var c = createTemporaryObject(cfgComp, tc, cfgProps)
        verify(c)
        var h = createTemporaryObject(harnessComp, tc, { cfg: c })
        verify(h)
        return h
    }

    function settle(h) {
        var m = h.model
        tryVerify(function() {
            return m._loaded && !m._writeBusy && !m._readInFlight && !m._readWanted &&
                   !m._exportsPending && (!m._writeDirty || m._writeBlocked)
        }, 20000, "model did not settle")
        wait(50)
        verify(!m._writeBusy && !m._readInFlight, "model became busy again")
    }

    function noTmpLeftovers(dir) {
        var r = run("ls -A -- " + q(dir) + " | grep '\\.tmp\\.' || true")
        compare(r.out, "", "leftover temp files in " + dir)
    }

    // ---- lifecycle ------------------------------------------------------

    function initTestCase() {
        var r = run("mktemp -d")
        compare(r.code, 0)
        tmp = r.out.trim()
        verify(tmp.length > 0)
    }

    function cleanupTestCase() {
        if (tmp !== "") run("chmod -R u+rwx -- " + q(tmp) + "; rm -rf -- " + q(tmp))
    }

    // ---- cases ----------------------------------------------------------

    function test_01_missing_file_fresh_config_gets_samples() {
        var d = mkdir("t01")
        var p = d + "/tasks.json"
        var h = harness({ storagePath: p })
        compare(h.cfg.migratedToFile, false)
        settle(h)
        compare(h.model.count, 5)
        compare(h.model.storageError, "")
        compare(h.cfg.migratedToFile, true)
        // It flipped exactly once, after the write reported OK (signature known).
        compare(h.migratedFlips.length, 1)
        verify(h.migratedFlips[0].fileSig !== "" && h.migratedFlips[0].fileSig !== "MISSING",
               "migratedToFile flipped before a successful write")
        compare(JSON.parse(readFile(p)).tasks.length, 5)
        noTmpLeftovers(d)
    }

    function test_01b_failed_write_keeps_migrated_false() {
        var d = mkdir("t01b")
        var p = d + "/tasks.json"
        run("chmod 555 -- " + q(d))
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.cfg.migratedToFile, false)
        compare(h.model.storageError, "write")
        verify(!sh0("test -e " + q(p)))
        run("chmod 755 -- " + q(d))
    }

    function test_02_unreadable_file_fresh_config() {
        var d = mkdir("t02")
        var p = d + "/tasks.json"
        writeFile(p, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z")]))
        var before = md5(p)
        run("chmod 000 -- " + q(p))
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.model.count, 0)
        compare(h.model.storageError, "unreadable")
        compare(h.cfg.migratedToFile, false)
        compare(h.shellCmds, 0, "no write commands may run")
        // A later save must not write blind either.
        h.model.addTask("new", 1, false)
        settle(h)
        compare(h.model.storageError, "unreadable")
        run("chmod 644 -- " + q(p))
        compare(md5(p), before)
        noTmpLeftovers(d)
    }

    function test_02b_path_is_directory() {
        var d = mkdir("t02b")
        var p = d + "/tasks.json"
        run("mkdir -- " + q(p))
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.model.count, 0)
        compare(h.model.storageError, "unreadable")
        compare(h.shellCmds, 0)
        verify(sh0("test -d " + q(p)))
        compare(h.cfg.migratedToFile, false)
    }

    function test_02c_missing_parent_dir_non_default_path() {
        var d = mkdir("t02c")
        var p = d + "/nope/tasks.json"
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.model.count, 0)
        compare(h.model.storageError, "nodir")
        compare(h.shellCmds, 0)
        verify(!sh0("test -e " + q(d + "/nope")))
    }

    function test_03_empty_file_recovers_from_bak() {
        var d = mkdir("t03")
        var p = d + "/tasks.json"
        writeFile(p, "")
        writeFile(p + ".bak", doc([task("u-a", "A", "2025-01-01T00:00:00.000Z"),
                                   task("u-b", "B", "2025-01-02T00:00:00.000Z")]))
        var h = harness({ storagePath: p })
        settle(h)
        compare(titles(h.model), ["A", "B"])
        compare(fileTitles(p), ["A", "B"])
        compare(h.model.storageError, "")
        compare(h.cfg.migratedToFile, true)
    }

    function test_04_defaults_refused_on_nonempty_file() {
        var d = mkdir("t04")
        var p = d + "/tasks.json"
        writeFile(p, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z"),
                          task("u-b", "B", "2025-01-02T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(titles(h.model), ["A", "B"])
        var before = md5(p)
        // Force the sample write path against the (matching) signature.
        h.model._injectSamples()
        h.model.save("defaults")
        settle(h)
        compare(md5(p), before, "file changed despite defaults intent")
        compare(titles(h.model), ["A", "B"])
        verify(h.model._samplesRefused)
        noTmpLeftovers(d)
    }

    function test_05_large_round_trip() {
        var d = mkdir("t05")
        var p = d + "/tasks.json"
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(h.model.count, 0)
        var m = h.model
        for (var i = 0; i < 300; i++) {
            var sub = []
            for (var j = 0; j < 5; j++)
                sub.push({ uuid: "s-" + i + "-" + j, title: "Sub " + j + " üñï 🚀 'q' \"dq\" \\ $HOME `x`", done: j % 2 === 0 })
            m.append(m.normalizeTask({
                uuid: "t-" + i, title: "Task " + i + " ✓ éè 📅 'single' \"double\" %s \\n",
                done: i % 3 === 0, priority: i % 3, category: i % 2 ? "Work" : "",
                createdAt: "2025-01-01T00:00:00.000Z", modifiedAt: "2025-02-01T00:00:00.000Z",
                dueDate: i % 5 ? "" : "2025-03-01", sublist: sub
            }))
        }
        m.save()
        settle(h)
        compare(m.storageError, "")
        var size = parseInt(run("wc -c < " + q(p)).out.trim())
        verify(size > 131072, "payload should exceed the old argv limit, got " + size)
        var fileDoc = JSON.parse(readFile(p))
        compare(JSON.stringify(fileDoc.tasks), JSON.stringify(m._tasksArray()))

        // A second instance loading the file sees exactly the same data.
        var h2 = harness({ storagePath: p, migratedToFile: true })
        settle(h2)
        compare(JSON.stringify(h2.model._tasksArray()), JSON.stringify(m._tasksArray()))
        noTmpLeftovers(d)
    }

    function test_06_external_change_conflict_union() {
        var d = mkdir("t06")
        var p = d + "/tasks.json"
        writeFile(p, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(titles(h.model), ["A"])
        var external = doc([task("u-a", "A", "2025-01-01T00:00:00.000Z"),
                            task("u-b", "B", "2025-01-03T00:00:00.000Z")])
        writeFile(p, external)
        var conflictsBefore = h.model._conflictCount
        h.model.addTask("C", 1, false)
        settle(h)
        verify(h.model._conflictCount > conflictsBefore, "expected a CONFLICT")
        compare(titles(h.model), ["A", "B", "C"])
        compare(fileTitles(p), ["A", "B", "C"])
        compare(readFile(p + ".bak"), external)
        noTmpLeftovers(d)
    }

    function test_07_ten_saves() {
        var d = mkdir("t07")
        var p = d + "/tasks.json"
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        for (var i = 0; i < 10; i++)
            h.model.addTask("T" + i, 1, false)
        settle(h)
        compare(JSON.stringify(JSON.parse(readFile(p)).tasks), JSON.stringify(h.model._tasksArray()))
        compare(h.model.count, 10)
        noTmpLeftovers(d)
    }

    function test_08_stale_file_sync_off_deletes_nothing() {
        var d = mkdir("t08")
        var p = d + "/tasks.json"
        // The file is newer than every local task and even carries a tombstone
        // for C; with sync off and on the initial load nothing may be deleted.
        writeFile(p, doc([task("u-a", "A-remote", "2025-06-01T00:00:00.000Z")],
                         [{ uuid: "u-c", deletedAt: new Date().toISOString() }]))
        var local = [task("u-a", "A", "2020-01-01T00:00:00.000Z"),
                     task("u-b", "B", "2020-01-01T00:00:00.000Z"),
                     task("u-c", "C", "2020-01-01T00:00:00.000Z")]
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: false,
                          tasksJson: JSON.stringify(local) })
        settle(h)
        compare(titles(h.model), ["A-remote", "B", "C"])
        compare(fileTitles(p), ["A-remote", "B", "C"])
    }

    function test_08b_tombstone_deletes_on_live_sync_read() {
        var d = mkdir("t08b")
        var p = d + "/tasks.json"
        var a = task("u-a", "A", "2025-01-01T00:00:00.000Z")
        var b = task("u-b", "B", "2025-01-01T00:00:00.000Z")
        var c = task("u-c", "C", "2025-01-01T00:00:00.000Z")
        writeFile(p, doc([a, b, c]))
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: true })
        settle(h)
        compare(titles(h.model), ["A", "B", "C"])
        // Another machine deleted B (tombstone) and simply lacks C (no tombstone).
        writeFile(p, doc([a], [{ uuid: "u-b", deletedAt: new Date().toISOString() }]))
        h.model.requestRead()
        settle(h)
        compare(titles(h.model), ["A", "C"])
        compare(fileTitles(p), ["A", "C"])
        var fd = JSON.parse(readFile(p))
        compare(fd.deleted.length, 1)
        compare(fd.deleted[0].uuid, "u-b")
        verify(sh0("ls -- " + q(p) + ".bak-* >/dev/null 2>&1"), "expected a timestamped snapshot")
    }

    function test_09_empty_file_keeps_model_on_initial_load() {
        var d = mkdir("t09")
        var p = d + "/tasks.json"
        writeFile(p, doc([]))
        var local = [task("u-a", "A", "2025-01-01T00:00:00.000Z"),
                     task("u-b", "B", "2025-01-01T00:00:00.000Z")]
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: true,
                          tasksJson: JSON.stringify(local) })
        settle(h)
        compare(titles(h.model), ["A", "B"])
        compare(fileTitles(p), ["A", "B"])
    }

    function test_10_path_switch_to_existing_file_unions() {
        var d = mkdir("t10")
        var p1 = d + "/one.json"
        var p2 = d + "/two.json"
        writeFile(p1, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z")]))
        writeFile(p2, doc([task("u-b", "B", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p1, migratedToFile: true, syncEnabled: true })
        settle(h)
        compare(titles(h.model), ["A"])
        h.cfg.storagePath = p2
        settle(h)
        compare(h.model._path, p2)
        compare(titles(h.model), ["A", "B"])
        compare(fileTitles(p2), ["A", "B"])
        compare(fileTitles(p1), ["A"])
    }

    function test_11_symlink_survives() {
        var d = mkdir("t11")
        var real = d + "/real/tasks.json"
        var link = d + "/link.json"
        run("mkdir -p -- " + q(d + "/real"))
        writeFile(real, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z")]))
        compare(run("ln -s -- " + q(real) + " " + q(link)).code, 0)
        var h = harness({ storagePath: link, migratedToFile: true })
        settle(h)
        h.model.addTask("B", 1, false)
        settle(h)
        verify(sh0("test -L " + q(link)), "symlink was replaced")
        compare(fileTitles(real), ["A", "B"])
        noTmpLeftovers(d)
        noTmpLeftovers(d + "/real")
    }

    function test_12_corrupt_file_not_overwritten_when_model_empty() {
        var d = mkdir("t12")
        var p = d + "/tasks.json"
        writeFile(p, "{ this is not json")
        var before = md5(p)
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.model.count, 0)
        compare(h.model.storageError, "corrupt")
        compare(h.shellCmds, 0)
        compare(md5(p), before)
    }

    function test_13_exports_written() {
        var d = mkdir("t13")
        var p = d + "/tasks.json"
        var t = task("u-a", "A", "2025-01-01T00:00:00.000Z")
        t.dueDate = "2025-03-01"
        writeFile(p, doc([t]))
        var h = harness({ storagePath: p, migratedToFile: true, markdownExport: true, enableIcsExport: true })
        settle(h)
        h.model.addTask("B", 1, false)
        settle(h)
        verify(readFile(d + "/tasks.md").indexOf("kdoit-id:u-a") !== -1)
        verify(readFile(d + "/tasks.ics").indexOf("UID:u-a") !== -1)
        compare(run("tail -c 2 -- " + q(d + "/tasks.ics") + " | od -An -tx1").out.trim(), "0d 0a",
                "ics must end with CRLF")
        noTmpLeftovers(d)
    }

    function test_15_native_base64_matches_js_encoder() {
        // Qt.btoa(string) is deprecated in Qt 6.12 and warns on every use.
        failOnWarning(/Qt\.btoa/)
        var h = harness({ storagePath: tmp + "/t15-unused.json", migratedToFile: true })
        var m = h.model
        verify(m._base64Mode !== "js", "no native base64 on this Qt; writes use the slow JS encoder")
        var s = "plain ✓ éè 日本語 🚀 'q' \"dq\" \\ $HOME `x` \u0000 \r\n end \ud83d"
        for (var n = 0; n < 5; n++) {
            var t = s.substring(n, s.length - n)
            var js = m._base64Bytes(m._toUtf8Bytes(t))
            if (m._base64Mode === "buffer" || t.indexOf("\ud83d end") === -1)
                compare(m._base64(t), js, JSON.stringify(t))
            compare(m._base64Length(js), m._toUtf8Bytes(t).length)
        }
        compare(m._base64(""), "")
        settle(h)
    }

    function test_16_markdown_path() {
        var d = mkdir("t16")
        var h = harness({ storagePath: d + "/Tasks.JSON", migratedToFile: true })
        settle(h)
        compare(h.model._mdPath(), d + "/Tasks.md")
        h.cfg.markdownPath = "file://" + d + "/my%20notes.md"
        compare(h.model._mdPath(), d + "/my notes.md")
    }

    function test_17_unchanged_content_is_not_rewritten() {
        var d = mkdir("t17")
        var p = d + "/tasks.json"
        // A second widget on the same file starts with an older settings copy:
        // the file wins the merge and nothing is left to write.
        var fresh = [task("u-a", "A2", "2025-06-01T00:00:00.000Z"),
                     task("u-b", "B", "2025-01-01T00:00:00.000Z")]
        var h0 = harness({ storagePath: p, migratedToFile: true, tasksJson: JSON.stringify(fresh) })
        h0.model.save()
        settle(h0)
        var sig = run("stat -c '%y %s' -- " + q(p)).out
        var stale = [task("u-a", "A", "2025-01-01T00:00:00.000Z")]
        var h = harness({ storagePath: p, migratedToFile: true, tasksJson: JSON.stringify(stale) })
        settle(h)
        compare(titles(h.model), ["A2", "B"])
        compare(h.shellCmds, 0, "rewrote an unchanged file")
        compare(run("stat -c '%y %s' -- " + q(p)).out, sig)
        compare(JSON.stringify(JSON.parse(h.cfg.tasksJson)), JSON.stringify(h.model._tasksArray()),
                "settings copy must still be refreshed")
        // A real change is still written.
        h.model.addTask("C", 1, false)
        settle(h)
        compare(fileTitles(p), ["A2", "B", "C"])
    }

    function test_18_markdown_hash_in_title_round_trip() {
        var h = harness({ storagePath: mkdir("t18") + "/tasks.json", migratedToFile: true })
        settle(h)
        var m = h.model
        m.append(m.normalizeTask({ uuid: "a-1", title: "Fix issue #5", priority: 2, dueDate: "2025-03-01" }))
        m.append(m.normalizeTask({ uuid: "a-2", title: "Fix issue #6", priority: 0, category: "My Cat" }))
        m.append(m.normalizeTask({ uuid: "a-3", title: "Plain", priority: 1 }))
        var back = m._parseMarkdown(m._serializeMarkdown())
        compare(back.map(function(t) { return [t.title, t.priority, t.dueDate, t.category].join("|") }),
                ["Fix issue #5|2|2025-03-01|", "Fix issue #6|0||My Cat", "Plain|1||"])
    }

    function test_19_imported_deleted_task_survives_sync() {
        var d = mkdir("t19")
        var p = d + "/tasks.json"
        writeFile(p, doc([task("a-1", "A", "2025-01-01T00:00:00.000Z"),
                          task("b-2", "B", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: true })
        settle(h)
        var md = h.model._serializeMarkdown()
        h.model.removeTask(1)
        settle(h)
        compare(fileTitles(p), ["A"])
        compare(h.model.importFromMarkdown(md).imported, 1)
        settle(h)
        compare(fileTitles(p), ["A", "B"])
        // Another machine that still holds the tombstone writes the file.
        writeFile(p, doc([task("a-1", "A", "2025-01-01T00:00:00.000Z")],
                         [{ uuid: "b-2", deletedAt: "2026-01-01T00:00:00.000Z" }]))
        h.model.requestRead()
        settle(h)
        compare(titles(h.model), ["A", "B"])
        compare(fileTitles(p), ["A", "B"])
    }

    function test_20_ics_drops_last_dated_task() {
        var d = mkdir("t20")
        var p = d + "/tasks.json"
        var t = task("u-a", "Dated", "2025-01-01T00:00:00.000Z")
        t.dueDate = "2025-03-01"
        writeFile(p, doc([t, task("u-b", "B", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true, enableIcsExport: true })
        settle(h)
        h.model.addTask("C", 1, false)
        settle(h)
        verify(readFile(d + "/tasks.ics").indexOf("SUMMARY:Dated") !== -1)
        h.model.removeTask(0)
        settle(h)
        var ics = readFile(d + "/tasks.ics")
        compare(ics.indexOf("VTODO"), -1, "deleted task still in the calendar")
        verify(ics.indexOf("END:VCALENDAR") !== -1)
    }

    function test_21_file_mode_is_kept() {
        var d = mkdir("t21")
        var p = d + "/tasks.json"
        writeFile(p, doc([task("u-a", "A", "2025-01-01T00:00:00.000Z")]))
        run("chmod 600 -- " + q(p))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        h.model.addTask("B", 1, false)
        settle(h)
        compare(fileTitles(p), ["A", "B"])
        compare(run("stat -c %a -- " + q(p)).out.trim(), "600")
    }

    function test_22_exports_refuse_foreign_files() {
        var d = mkdir("t22")
        var p = d + "/tasks.json", md = d + "/journal.md", ics = d + "/tasks.ics"
        var dated = task("aa", "A", "2025-01-01T00:00:00.000Z")
        dated.dueDate = "2025-03-01"
        var journal = "# My journal\nprecious\n", cal = "BEGIN:VCALENDAR\r\nPRODID:-//Other//EN\r\nEND:VCALENDAR\r\n"
        writeFile(p, doc([dated]))
        writeFile(md, journal)
        writeFile(ics, cal)
        var h = harness({ storagePath: p, migratedToFile: true, markdownExport: true,
                          markdownPath: md, enableIcsExport: true })
        settle(h)
        h.model.addTask("B", 1, false)
        settle(h)
        compare(readFile(md), journal)
        compare(readFile(ics), cal)
        compare(h.model.exportError, md + ", " + ics)
        compare(h.model.storageError, "")
        compare(fileTitles(p), ["A", "B"])
        noTmpLeftovers(d)
        // Moving them away and retrying writes both exports.
        run("mv " + q(md) + " " + q(md + ".mine") + "; mv " + q(ics) + " " + q(ics + ".mine"))
        h.model.retryExports()
        settle(h)
        compare(h.model.exportError, "")
        verify(readFile(md).indexOf("kdoit-id:aa") !== -1)
        verify(readFile(ics).indexOf("UID:aa") !== -1)
    }

    function test_23_markdown_check_data() {
        var line = "- [ ] A <!-- kdoit-id:aa modifiedAt:2025 -->"
        return [
            { tag: "new", text: null, ours: true },
            { tag: "empty", text: "", ours: true },
            { tag: "blank", text: "\n\n", ours: true },
            { tag: "no tasks", text: "# Tasks\n\n", ours: true },
            { tag: "1.2.0 export", text: "# Tasks\n\n" + line + "\n  - [x] s <!-- kdoit-id:bb -->\n", ours: true },
            { tag: "edited, CRLF, front matter", text: "\ufeff---\r\na: 1\r\n---\r\n# Tasks\r\n\r\n" + line + "\r\n- [ ] new\r\n", ours: true },
            { tag: "own tasks list", text: "# Tasks\n\n- [ ] milk\n", ours: false },
            { tag: "notes quoting an id", text: "# Notes\n" + line + "\n", ours: false },
            { tag: "front matter only", text: "---\na: 1\n---\n", ours: false }
        ]
    }

    function test_23_markdown_check(row) {
        var d = mkdir("t23-" + _seq)
        var p = d + "/tasks.json", md = d + "/tasks.md"
        writeFile(p, doc([task("aa", "A", "2025-01-01T00:00:00.000Z")]))
        if (row.text !== null)
            writeFile(md, row.text)
        var h = harness({ storagePath: p, migratedToFile: true, markdownExport: true })
        settle(h)
        h.model.addTask("B", 1, false)
        settle(h)
        compare(h.model.exportError, row.ours ? "" : md)
        if (row.ours)
            verify(readFile(md).indexOf("] B") !== -1)
        else
            compare(readFile(md), row.text)
    }

    function test_24_switch_to_foreign_file_writes_nothing_data() {
        return [
            { tag: "text", text: "my precious notes\n" },
            { tag: "string list", text: "[\"a\", \"b\"]" },
            { tag: "editor tasks.json", text: "{\"version\": \"2.0.0\", \"tasks\": [{\"label\": \"build\"}]}" },
            { tag: "other list", text: "[{\"name\": \"x\"}]" },
            { tag: "other object", text: "{\"name\": \"x\"}" }
        ]
    }

    function test_24_switch_to_foreign_file_writes_nothing(row) {
        var d = mkdir("t24-" + _seq)
        var p = d + "/tasks.json", n = d + "/other.json"
        writeFile(p, doc([task("aa", "A", "2025-01-01T00:00:00.000Z")]))
        writeFile(n, row.text)
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: true,
                          markdownExport: true, enableIcsExport: true })
        settle(h)
        h.cfg.storagePath = n
        settle(h)
        compare(h.model.storageError, "corrupt")
        h.model.addTask("B", 1, false)
        settle(h)
        h.model.retryStorage()
        settle(h)
        compare(readFile(n), row.text)
        compare(h.model.storageError, "corrupt")
        compare(run("ls -A -- " + q(d) + " | grep -c '^other' ").out.trim(), "1", "no backups or exports")
        // A restart with the setting still pointing there leaves it alone too.
        var h2 = harness({ storagePath: n, migratedToFile: true, tasksJson: h.cfg.tasksJson })
        settle(h2)
        compare(readFile(n), row.text)
        compare(h2.model.storageError, "corrupt")
        // Switching back saves the change made meanwhile.
        h.cfg.storagePath = p
        settle(h)
        compare(h.model.storageError, "")
        compare(fileTitles(p), ["A", "B"])
    }

    function test_25_existing_task_files_still_load_data() {
        var t = task("aa", "A", "2025-01-01T00:00:00.000Z")
        return [
            { tag: "empty file", text: "", titles: ["L"] },
            { tag: "bare array", text: JSON.stringify([t]), titles: ["A", "L"] },
            { tag: "no version", text: JSON.stringify({ tasks: [t, null] }), titles: ["A", "L"] },
            { tag: "BOM", text: "\ufeff" + doc([t]), titles: ["A", "L"] },
            { tag: "1.2.0", text: doc([t]), titles: ["A", "L"] }
        ]
    }

    function test_25_existing_task_files_still_load(row) {
        var d = mkdir("t25-" + _seq)
        var p = d + "/tasks.json"
        writeFile(p, row.text)
        var h = harness({ storagePath: p, migratedToFile: true,
                          tasksJson: JSON.stringify([task("ll", "L", "2025-01-01T00:00:00.000Z")]) })
        settle(h)
        compare(h.model.storageError, "")
        h.model.save()
        settle(h)
        compare(fileTitles(p), row.titles)
    }

    function test_26_clock_skew_data() {
        var ahead = new Date(Date.now() + 3600000).toISOString()
        return [
            { tag: "milliseconds", ahead: ahead },
            { tag: "no milliseconds", ahead: ahead.substring(0, 19) + "Z" }
        ]
    }

    function test_26_clock_skew(row) {
        var d = mkdir("t26-" + _seq)
        var p = d + "/tasks.json"
        var theirs = task("aa", "fast clock", row.ahead)
        var other = task("bb", "B", row.ahead)
        writeFile(p, doc([theirs, other]))
        var cfg = { storagePath: p, migratedToFile: true, syncEnabled: true }
        var h = harness(cfg)
        settle(h)
        h.model.setTaskProperty(0, "title", "my edit")
        settle(h)
        verify(h.model.get(0).modifiedAt > row.ahead, h.model.get(0).modifiedAt)
        // The other machine still holds the old copies.
        var o = harness(Object.assign({ tasksJson: JSON.stringify([theirs, other]) }, cfg))
        settle(o)
        compare(titles(o.model), ["B", "my edit"])
        h.model.removeTask(1)
        settle(h)
        verify(h.model._tombs["bb"] > row.ahead)
        o.model.requestRead()
        settle(o)
        compare(titles(o.model), ["my edit"])
        compare(fileTitles(p), ["my edit"])
        // Undo beats the tombstone that was stamped ahead of this clock.
        var tomb = h.model._tombs["bb"]
        h.model.insertTask(1, other)
        settle(h)
        verify(h.model.get(1).modifiedAt > tomb)
        o.model.requestRead()
        settle(o)
        compare(titles(o.model), ["B", "my edit"])
        // So do the other ways of deleting.
        h.model.setTaskProperty(0, "done", true)
        var last = h.model.get(0).modifiedAt
        h.model.deleteCompleted()
        verify(h.model._tombs["aa"] > last)
        last = h.model.get(0).modifiedAt
        h.model.removeTasks([0])
        verify(h.model._tombs["bb"] > last)
        settle(h)
    }

    function test_27_deleted_task_stays_deleted_at_startup_data() {
        var gone = new Date().toISOString()
        return [
            { tag: "sync on", sync: true, deletedAt: gone, expected: ["A"] },
            { tag: "sync off", sync: false, deletedAt: gone, expected: ["A", "B"] },
            { tag: "older tombstone", sync: true, deletedAt: "2024-01-01T00:00:00.000Z", expected: ["A", "B"] },
            { tag: "empty file", sync: true, deletedAt: gone, expected: [], emptyFile: true }
        ]
    }

    function test_27_deleted_task_stays_deleted_at_startup(row) {
        var d = mkdir("t27-" + _seq)
        var p = d + "/tasks.json"
        var a = task("aa", "A", "2025-01-01T00:00:00.000Z")
        var b = task("bb", "B", "2025-01-01T00:00:00.000Z")
        var tombs = [{ uuid: "bb", deletedAt: row.deletedAt }]
        if (row.emptyFile)
            tombs.push({ uuid: "aa", deletedAt: row.deletedAt })
        writeFile(p, doc(row.emptyFile ? [] : [a], tombs))
        var h = harness({ storagePath: p, migratedToFile: true, syncEnabled: row.sync,
                          tasksJson: JSON.stringify([a, b]) })
        settle(h)
        compare(titles(h.model), row.expected)
        compare(fileTitles(p), row.expected)
    }

    // The five samples as 1.2.0 created them: random ids, modifiedAt = createdAt.
    function legacySamples(m, tag) {
        m._addDefaultTasks()
        var list = m._tasksArray().slice(-5)
        m.remove(m.count - 5, 5)
        list.forEach(function(t, i) {
            t.uuid = tag + "-" + i
            t.modifiedAt = t.createdAt
            t.sublist.forEach(function(s, j) { s.uuid = tag + "-" + i + "-" + j })
        })
        return list
    }

    function test_28_second_machine_cannot_touch_the_first_ones_samples_data() {
        return [
            { tag: "deletes its samples", tick: false },
            { tag: "ticks a sample", tick: true }
        ]
    }

    function test_28_second_machine_cannot_touch_the_first_ones_samples(row) {
        var d = mkdir("t28-" + _seq)
        var shared = d + "/a.json"
        var a = harness({ storagePath: shared, syncEnabled: true })
        settle(a)
        a.model.setTaskProperty(1, "title", "Pay the rent")
        settle(a)
        var b = harness({ storagePath: d + "/b.json", syncEnabled: true })
        settle(b)
        verify(b.model.get(1).uuid !== a.model.get(1).uuid)
        compare(b.model.get(1).modifiedAt, b.model.get(1).createdAt)
        if (row.tick)
            b.model.setTaskProperty(1, "done", true)
        else
            b.model.removeTasks([0, 1, 2, 3, 4])
        settle(b)
        b.cfg.storagePath = shared
        settle(b)
        a.model.requestRead()
        settle(a)
        compare(a.model.count, row.tick ? 6 : 5)
        compare(a.model.get(1).title, "Pay the rent")
        compare(a.model.get(1).done, false)
        compare(fileTitles(shared), titles(a.model))
    }

    function test_29_untouched_samples_give_way_to_a_file_with_tasks_data() {
        return [
            { tag: "current ids", legacy: false },
            { tag: "random ids from 1.2.0", legacy: true }
        ]
    }

    function test_29_untouched_samples_give_way_to_a_file_with_tasks(row) {
        var d = mkdir("t29-" + _seq)
        var mine = d + "/mine.json", shared = d + "/shared.json"
        var h0 = harness({ storagePath: d + "/scratch.json", migratedToFile: true })
        settle(h0)
        if (!row.legacy)
            h0.model._addDefaultTasks()
        var samples = row.legacy ? legacySamples(h0.model, "old") : h0.model._tasksArray()
        samples[1].title = "my renamed sample"
        samples[2].done = true
        samples[2].modifiedAt = new Date().toISOString()
        samples[4].sublist[2].done = true          // changed without a new stamp
        writeFile(mine, doc(samples))
        writeFile(shared, doc([task("aa", "A", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: mine, migratedToFile: true, tasksJson: JSON.stringify(samples) })
        settle(h)
        compare(h.model.count, 5, "samples in the file itself stay")
        h.cfg.storagePath = shared
        settle(h)
        var kept = ["A", "Exit vim", "Fix the bug that only appears on Fridays", "my renamed sample"]
        compare(titles(h.model), kept)
        compare(fileTitles(shared), kept)
        compare(JSON.parse(h.cfg.tasksJson).length, 4)
        compare(JSON.parse(readFile(shared)).deleted.length, 0)
    }

    function test_30_edited_sample_survives_failed_first_write() {
        var d = mkdir("t30")
        var p = d + "/tasks.json"
        run("chmod 555 -- " + q(d))
        var h = harness({ storagePath: p })
        settle(h)
        compare(h.model.storageError, "write")
        h.model.setTaskProperty(0, "title", "edited")
        settle(h)
        run("chmod 755 -- " + q(d))
        writeFile(p, doc([task("aa", "A", "2025-01-01T00:00:00.000Z")]))
        h.model.retryStorage()
        settle(h)
        compare(titles(h.model), ["A", "edited"])
        compare(fileTitles(p), ["A", "edited"])
    }

    function test_31_large_lists_are_appended_in_one_step() {
        var d = mkdir("t31")
        var p = d + "/tasks.json"
        var list = []
        for (var i = 0; i < 1000; i++)
            list.push(task("t-" + i, "Task " + i, "2025-01-01T00:00:00.000Z",
                           [{ uuid: "s-" + i, title: "sub " + i, done: false }]))
        // In pieces: one argument cannot hold the whole list.
        var text = doc(list)
        writeFile(p + ".in", "")
        for (var k = 0; k < text.length; k += 60000)
            compare(run("printf '%s' " + q(text.substring(k, k + 60000)) + " >> " + q(p + ".in")).code, 0)
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        var spy = createTemporaryQmlObject('import QtTest; SignalSpy { signalName: "countChanged" }', tc)
        spy.target = h.model
        run("cp " + q(p + ".in") + " " + q(p))
        h.model.requestRead()
        settle(h)
        compare(spy.count, 1, "first read of the file")
        compare(h.model.count, 1000)
        compare(h.model.get(999).title, "Task 999")
        compare(h.model.get(999).sublist.get(0).title, "sub 999")
        var cfg = h.cfg.tasksJson
        spy.clear()
        h.model.load()
        // clear() and one append
        compare(spy.count, 2, "load from the widget settings")
        compare(JSON.stringify(h.model._tasksArray()), cfg)
        settle(h)
    }

    function test_32_duplicate_uuid_in_file_newer_wins() {
        var d = mkdir("t32")
        var p = d + "/tasks.json"
        var newer = task("aa", "newer", "2025-02-01T00:00:00.000Z")
        writeFile(p, doc([task("aa", "old", "2025-01-01T00:00:00.000Z"), task("bb", "B", "2025-01-01T00:00:00.000Z"),
                          newer, task("aa", "oldest", "2024-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(h.model._tasksArray().map(function(t) { return t.title }), ["newer", "B"])
        compare(fileTitles(p), ["B", "newer"])
    }

    function test_33_foreign_list_with_titles_keeps_a_copy() {
        var d = mkdir("t33")
        var p = d + "/tasks.json", f = d + "/movies.json"
        var movies = '[{"title":"Alien","year":1979},{"title":"Heat","year":1995}]'
        writeFile(p, doc([task("aa", "A", "2025-01-01T00:00:00.000Z")]))
        writeFile(f, movies)
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        h.model.addTask("one", 1, false)     // uses up this session's snapshot
        settle(h)
        h.cfg.storagePath = f
        settle(h)
        h.model.addTask("two", 1, false)     // rewrites the .bak
        settle(h)
        compare(run("cat -- " + q(f) + ".bak-*").out, movies)
    }

    function test_34_edit_beats_a_deletion_record() {
        var d = mkdir("t34")
        var p = d + "/tasks.json"
        var ahead = new Date(Date.now() + 3600000).toISOString()
        writeFile(p, doc([], [{ uuid: "aa", deletedAt: ahead }]))
        var cfg = { storagePath: p, migratedToFile: true,
                    tasksJson: JSON.stringify([task("aa", "A", "2025-01-01T00:00:00.000Z")]) }
        var h = harness(cfg)
        settle(h)
        h.model.setTaskProperty(0, "title", "edited after")
        settle(h)
        verify(h.model.get(0).modifiedAt > ahead)
        var h2 = harness({ storagePath: p, migratedToFile: true, syncEnabled: true,
                           tasksJson: h.cfg.tasksJson, tombstonesJson: h.cfg.tombstonesJson })
        settle(h2)
        compare(titles(h2.model), ["edited after"])
    }

    function test_35_failed_first_read_after_switch_keeps_delete_guard_data() {
        return [
            { tag: "corrupt", broken: "printf '{broken' > ", error: "corrupt" },
            { tag: "unreadable", broken: "mkdir -- ", error: "unreadable" }
        ]
    }

    function test_35_failed_first_read_after_switch_keeps_delete_guard(row) {
        var d = mkdir("t35-" + _seq)
        var a = d + "/a.json", b = d + "/b.json"
        var ta = task("aa", "A", "2025-01-01T00:00:00.000Z")
        var tb = task("bb", "B", "2025-01-01T00:00:00.000Z")
        writeFile(a, doc([ta, tb]))
        run(row.broken + q(b))
        var h = harness({ storagePath: a, migratedToFile: true, syncEnabled: true })
        settle(h)
        h.cfg.storagePath = b
        settle(h)
        compare(h.model.storageError, row.error)
        run("rm -rf -- " + q(b))
        writeFile(b, doc([tb], [{ uuid: "aa", deletedAt: new Date().toISOString() }]))
        h.model.retryStorage()
        settle(h)
        compare(h.model.storageError, "")
        compare(titles(h.model), ["A", "B"])
    }

    function test_36_recovery_from_bak_keeps_the_damaged_file() {
        var d = mkdir("t36")
        var p = d + "/tasks.json"
        var newer = '{"version": 2, "tasks": [{"title":"from a newer version","uuid":"n1"}]}'
        writeFile(p, newer)
        writeFile(p + ".bak", doc([task("aa", "OldBak", "2025-01-01T00:00:00.000Z")]))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(titles(h.model), ["OldBak"])
        compare(run("cat -- " + q(p) + ".bak-*").out, newer)
    }

    function test_14_malformed_fields_keep_every_task() {
        var d = mkdir("t14")
        var p = d + "/tasks.json"
        // Hand-edited or foreign data: wrong field types and junk sublist
        // entries. Every task must survive a load and the next save.
        var a = task("u-a", "A", "2025-01-01T00:00:00.000Z")
        a.title = 42
        a.priority = "2"
        var b = task(7, "B", "2025-01-01T00:00:00.000Z",
                     [null, { uuid: "s-1", title: 5, done: true }, "junk"])
        b.dueDate = null
        var c = task("u-c", "C", "2025-01-01T00:00:00.000Z")
        writeFile(p, doc([a, b, c]))
        var h = harness({ storagePath: p, migratedToFile: true })
        settle(h)
        compare(titles(h.model), ["42", "B", "C"])
        h.model.addTask("D", 1, false)
        settle(h)
        compare(h.model.storageError, "")
        compare(fileTitles(p), ["42", "B", "C", "D"])
        var byUuid = {}
        JSON.parse(readFile(p)).tasks.forEach(function(t) { byUuid[t.uuid] = t })
        compare(byUuid["u-a"].priority, 2)
        compare(byUuid["7"].dueDate, "")
        compare(byUuid["7"].sublist.length, 1)
        compare(byUuid["7"].sublist[0].title, "5")
        compare(byUuid["7"].sublist[0].done, true)
    }
}
