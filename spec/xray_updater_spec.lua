-- xray_updater_spec.lua
require("spec/spec_helper")

describe("xray_updater", function()
    local updater
    local Device
    local UIManager

    setup(function()
        Device = require("device")
        UIManager = require("ui/uimanager")
        updater = require("xray_updater")
    end)

    before_each(function()
        _G.ui_tracker.shown = {}
        _G.ui_tracker.last_shown = nil
        _G.ui_tracker.closed = {}
        Device.screen.getHeight = function() return 800 end
        Device.screen.getWidth = function() return 600 end
    end)

    describe("_cleanReleaseNotes", function()
        it("should strip markdown links to plain text", function()
            local raw = "Fixed bug in ([115](https://github.com/ultimatejimmy/xray.koplugin/issues/115))."
            local cleaned = updater._cleanReleaseNotes(raw)
            assert.are.equal("Fixed bug in (115).", cleaned)
        end)

        it("should strip headers, bold, italics, and backticks", function()
            local raw = "## What's New\n**Feature:** `fast_mode` enabled *now*."
            local cleaned = updater._cleanReleaseNotes(raw)
            assert.are.equal("What's New\nFeature: fast_mode enabled now.", cleaned)
        end)

        it("should collapse multiple consecutive newlines", function()
            local raw = "Line 1\n\n\n\n\nLine 2"
            local cleaned = updater._cleanReleaseNotes(raw)
            assert.are.equal("Line 1\n\nLine 2", cleaned)
        end)
    end)

    describe("_formatInlineNotes", function()
        it("should return nil and false when notes are nil or empty", function()
            local preview, has_more = updater._formatInlineNotes(nil, 800)
            assert.is_nil(preview)
            assert.is_false(has_more)

            local preview2, has_more2 = updater._formatInlineNotes("", 800)
            assert.is_nil(preview2)
            assert.is_false(has_more2)
        end)

        it("should strip redundant What's New title line", function()
            local raw = "What's New:\n- Feature 1\n- Feature 2"
            local preview, has_more = updater._formatInlineNotes(raw, 800)
            assert.is_false(has_more)
            assert.are.equal("- Feature 1\n- Feature 2", preview)
        end)

        it("should truncate long multi-line notes on 600px screen height", function()
            local raw = "- Point 1: Added a long description here\n" ..
                        "- Point 2: Another detailed change description\n" ..
                        "- Point 3: A third feature was added\n" ..
                        "- Point 4: Fourth change\n" ..
                        "- Point 5: Fifth change"
            local preview, has_more = updater._formatInlineNotes(raw, 600)
            assert.is_true(has_more)
            -- On 600px screen, max_lines is 3 and max_chars is 140
            local line_count = 0
            for _ in preview:gmatch("([^\n]+)") do
                line_count = line_count + 1
            end
            assert.is_true(line_count <= 4)
            assert.is_true(preview:find("%.%.%.$") ~= nil)
        end)

        it("should keep short notes intact without truncation", function()
            local raw = "- Fix dictionary crash"
            local preview, has_more = updater._formatInlineNotes(raw, 800)
            assert.is_false(has_more)
            assert.are.equal("- Fix dictionary crash", preview)
        end)
    end)

    describe("_showUpdateDialog", function()
        it("should show up to date toast and not show update dialog if version is up to date", function()
            updater._showUpdateDialog({ version = "1.0.0" }, "1.0.0")
            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.are.equal("InfoMessage", last.type)
        end)

        it("should display a ButtonDialog with 1 button row when notes are short", function()
            local release = {
                version = "2.0.0",
                download_url = "https://example.com/download.zip",
                notes = "- Bug fix",
            }
            updater._showUpdateDialog(release, "1.0.0")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("ButtonDialog", dlg.type)
            -- 1 row of buttons: Cancel, Download
            assert.are.equal(1, #dlg.buttons)
            assert.are.equal(2, #dlg.buttons[1])
            assert.are.equal("updater_btn_cancel", dlg.buttons[1][1].text)
            assert.are.equal("updater_btn_download", dlg.buttons[1][2].text)
            assert.is_true(dlg.buttons[1][2].is_enter_default)
        end)

        it("should display a ButtonDialog with 2 button rows when notes are long", function()
            local long_notes = ""
            for i = 1, 10 do
                long_notes = long_notes .. "- Long bullet item number " .. i .. " describing an update\n"
            end
            local release = {
                version = "2.0.0",
                download_url = "https://example.com/download.zip",
                notes = long_notes,
            }
            updater._showUpdateDialog(release, "1.0.0")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("ButtonDialog", dlg.type)
            -- Row 1: View full release notes
            -- Row 2: Cancel, Download
            assert.are.equal(2, #dlg.buttons)
            assert.are.equal(1, #dlg.buttons[1])
            assert.are.equal("View full release notes", dlg.buttons[1][1].text)
            assert.are.equal(2, #dlg.buttons[2])
            assert.are.equal("updater_btn_cancel", dlg.buttons[2][1].text)
            assert.are.equal("updater_btn_download", dlg.buttons[2][2].text)

            -- Clicking 'View full release notes' should open a TextViewer
            dlg.buttons[1][1].callback()
            local viewer = _G.ui_tracker.last_shown
            assert.are.equal("TextViewer", viewer.type)
            assert.are.equal(long_notes, viewer.args.text)
            -- TextViewer has Back and Download buttons
            assert.are.equal(1, #viewer.args.buttons_table)
            assert.are.equal(2, #viewer.args.buttons_table[1])
            assert.are.equal("Back", viewer.args.buttons_table[1][1].text)
            assert.are.equal("updater_btn_download", viewer.args.buttons_table[1][2].text)
        end)

        it("should configure no_asset_dlg with view notes and open browser when download_url is missing", function()
            local long_notes = ""
            for i = 1, 10 do
                long_notes = long_notes .. "- Long bullet item number " .. i .. "\n"
            end
            local release = {
                version = "2.0.0",
                download_url = nil,
                notes = long_notes,
                html_url = "https://github.com/ultimatejimmy/xray.koplugin/releases/tag/2.0.0",
            }
            updater._showUpdateDialog(release, "1.0.0")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("ButtonDialog", dlg.type)
            assert.are.equal(2, #dlg.buttons)
            assert.are.equal("View full release notes", dlg.buttons[1][1].text)
            assert.are.equal("updater_btn_cancel", dlg.buttons[2][1].text)
            assert.are.equal("updater_btn_open_browser", dlg.buttons[2][2].text)
        end)

        it("should set compact info_face on small/landscape screen height (< 700)", function()
            Device.screen.getHeight = function() return 600 end
            local release = {
                version = "2.0.0",
                download_url = "https://example.com/download.zip",
                notes = "- Bug fix",
            }
            updater._showUpdateDialog(release, "1.0.0")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("ButtonDialog", dlg.type)
            assert.is_not_nil(dlg.info_face)
        end)
    end)

    describe("_extractZip", function()
        local orig_archiver, orig_preload, orig_make_path, orig_remove, orig_execute
        local made_dirs, removed, extracted, commands, closed

        -- Fake ffi/archiver whose reader walks the given entries
        local function mockArchiver(entries, opts)
            opts = opts or {}
            package.loaded["ffi/archiver"] = {
                Reader = {
                    new = function()
                        return {
                            open = function(self)
                                if opts.open_error then
                                    self.err = opts.open_error
                                    return
                                end
                                return true
                            end,
                            iterate = function(self)
                                local i = 0
                                return function()
                                    i = i + 1
                                    if not entries[i] then self.err = opts.read_error end
                                    return entries[i]
                                end
                            end,
                            extractToPath = function(self, path, dest)
                                if path == opts.fail_path then
                                    self.err = "disk full"
                                    return false
                                end
                                table.insert(extracted, dest)
                                return true
                            end,
                            close = function(self)
                                self.err = nil
                                closed = true
                            end,
                        }
                    end,
                },
            }
        end

        local function file(path)
            return { path = path, mode = "file" }
        end

        before_each(function()
            made_dirs, removed, extracted, commands, closed = {}, {}, {}, {}, false
            orig_archiver = package.loaded["ffi/archiver"]
            orig_preload = package.preload["ffi/archiver"]
            orig_make_path = require("util").makePath
            orig_remove, orig_execute = os.remove, os.execute
            require("util").makePath = function(dir) table.insert(made_dirs, dir) end
            os.remove = function(path) table.insert(removed, path) end
            os.execute = function(cmd) table.insert(commands, cmd); return 0 end
        end)

        after_each(function()
            os.remove, os.execute = orig_remove, orig_execute
            require("util").makePath = orig_make_path
            package.loaded["ffi/archiver"] = orig_archiver
            package.preload["ffi/archiver"] = orig_preload
        end)

        it("replaces each file in place without calling unzip", function()
            mockArchiver({
                { path = "xray.koplugin/", mode = "directory" },
                file("xray.koplugin/main.lua"),
                file("xray.koplugin/languages/en.po"),
            })

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_true(ok)
            assert.is_nil(err)
            local expected = { "/plugins/xray.koplugin/main.lua", "/plugins/xray.koplugin/languages/en.po" }
            assert.are.same(expected, extracted)
            assert.are.same(expected, removed)
            assert.are.same({ "/plugins/xray.koplugin", "/plugins/xray.koplugin/languages" }, made_dirs)
            assert.are.equal(0, #commands)
            assert.is_true(closed)
        end)

        it("stops at the first failed file and reports its name and reason", function()
            mockArchiver({
                file("xray.koplugin/a.lua"),
                file("xray.koplugin/b.lua"),
                file("xray.koplugin/c.lua"),
            }, { fail_path = "xray.koplugin/b.lua" })

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_nil(ok)
            assert.are.equal("xray.koplugin/b.lua: disk full", err)
            assert.are.same({ "/plugins/xray.koplugin/a.lua" }, extracted)
            assert.are.equal(2, #removed)
            assert.is_true(closed)
        end)

        it("rejects files outside the plugin folder or containing '..'", function()
            for _, path in ipairs({
                "other.koplugin/main.lua",
                "/etc/passwd",
                "xray.koplugin/../other.lua",
                "xray.koplugin/..",
            }) do
                mockArchiver({ file(path) })

                local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

                assert.is_nil(ok)
                assert.are.equal("unexpected file in archive: " .. path, err)
            end
            assert.are.equal(0, #extracted)
            assert.are.equal(0, #removed)
        end)

        it("reports an archive that cannot be opened", function()
            mockArchiver({}, { open_error = "bad zip" })

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_nil(ok)
            assert.are.equal("could not open archive: bad zip", err)
        end)

        it("reports an archive that is damaged partway through", function()
            mockArchiver({ file("xray.koplugin/a.lua") }, { read_error = "truncated input" })

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_nil(ok)
            assert.are.equal("truncated input", err)
        end)

        it("reports an archive with no files", function()
            mockArchiver({})

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_nil(ok)
            assert.are.equal("no plugin files in archive", err)
        end)

        it("falls back to unzip when ffi/archiver is unavailable", function()
            Device.isAndroid = function() return false end
            package.loaded["ffi/archiver"] = nil
            package.preload["ffi/archiver"] = function() error("not available") end

            assert.is_true(updater._extractZip("/tmp/u.zip", "/plugins"))
            assert.are.equal(1, #commands)
            assert.is_truthy(commands[1]:find("^unzip %-o %-q"))

            os.execute = function() return 256 end
            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")
            assert.is_nil(ok)
            assert.are.equal("unzip failed (exit 256)", err)
        end)

        it("refuses shell unzip on Android when ffi/archiver is unavailable", function()
            Device.isAndroid = function() return true end
            package.loaded["ffi/archiver"] = nil
            package.preload["ffi/archiver"] = function() error("not available") end

            local ok, err = updater._extractZip("/tmp/u.zip", "/plugins")

            assert.is_nil(ok)
            assert.are.equal("archive API unavailable on Android", err)
            assert.are.equal(0, #commands)
        end)
    end)

    describe("install success restart", function()
        local orig_restart, orig_quit, orig_execute, orig_android, orig_ffi
        local restarted, quit_called, commands

        before_each(function()
            restarted, quit_called, commands = false, false, {}
            orig_restart = UIManager.restartKOReader
            orig_quit = UIManager.quit
            orig_execute = os.execute
            orig_android = package.loaded["android"]
            orig_ffi = package.loaded["ffi"]
            UIManager.restartKOReader = function() restarted = true end
            UIManager.quit = function() quit_called = true end
            os.execute = function(cmd) table.insert(commands, cmd); return 0 end
        end)

        after_each(function()
            UIManager.restartKOReader = orig_restart
            UIManager.quit = orig_quit
            os.execute = orig_execute
            package.loaded["android"] = orig_android
            package.loaded["ffi"] = orig_ffi
            Device.isAndroid = function() return false end
        end)

        it("shows a non-dismissable success dialog so an outside tap cannot skip restart", function()
            Device.isAndroid = function() return false end
            updater._showInstallSuccessDialog("26.12.21-beta2")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("ButtonDialog", dlg.type)
            assert.is_false(dlg.dismissable)
            assert.are.equal("updater_btn_restart", dlg.buttons[1][2].text)
        end)

        it("labels the Android success action as Quit KOReader instead of Restart", function()
            Device.isAndroid = function() return true end
            updater._showInstallSuccessDialog("26.12.21-beta2")
            local dlg = _G.ui_tracker.last_shown
            assert.are.equal("Quit KOReader", dlg.buttons[1][2].text)
            assert.is_truthy(dlg.title:find("Quit KOReader", 1, true))
        end)

        it("uses UIManager:restartKOReader on non-Android platforms", function()
            Device.isAndroid = function() return false end
            updater._restartAfterUpdate()
            assert.is_true(restarted)
            assert.is_false(quit_called)
            assert.are.equal(0, #commands)
        end)

        it("relaunches the Android activity through JNI instead of calling restartKOReader", function()
            Device.isAndroid = function() return true end
            local started = false
            package.loaded["ffi"] = {
                new = function(_, value) return value end,
            }
            package.loaded["android"] = {
                app = { activity = { vm = {}, clazz = {} } },
                jni = {
                    context = function(_, _, fn)
                        fn({
                            env = { [0] = {
                                ExceptionOccurred = function() return nil end,
                                ExceptionClear = function() end,
                            } },
                            callObjectMethod = function(_, _, method)
                                if method == "getPackageName" then
                                    return "org.koreader.launcher.fdroid"
                                end
                                return {}
                            end,
                            callVoidMethod = function(_, _, method)
                                if method == "startActivity" then
                                    started = true
                                end
                            end,
                        })
                    end,
                },
            }
            updater._restartAfterUpdate()
            assert.is_false(restarted)
            assert.is_true(quit_called)
            assert.is_true(started)
            assert.are.equal(0, #commands)
        end)
    end)

    it("asks nobody while this version has no releases of its own", function()
        assert.is_false(updater.OWN_RELEASES)
        local before, asked = updater._doCheckForUpdates, 0
        updater._doCheckForUpdates = function() asked = asked + 1 end
        local status
        updater.checkForUpdates(nil, false)
        updater.checkSilentForUpdates(nil, false, { on_done = function(s) status = s end })
        updater._doCheckForUpdates = before
        assert.are.equal(0, asked)
        assert.are.equal("up_to_date", status)
        local saved, plugin = 0, { ai_helper = { settings = {}, saveSettings = function() saved = saved + 1 end }, log = function() error("nothing to check") end }
        require("xray_fetch").checkWeeklyUpdate(plugin)
        assert.are.equal(0, saved)
    end)

    describe("checkSilentForUpdates", function()
        before_each(function() updater.OWN_RELEASES = true end)
        after_each(function() updater.OWN_RELEASES = false end)
        local orig_ffiutil, orig_datastorage
        local scheduled = {}
        local orig_schedule

        before_each(function()
            scheduled = {}
            orig_schedule = UIManager.scheduleIn
            UIManager.scheduleIn = function(_, delay, cb)
                table.insert(scheduled, { delay = delay, cb = cb })
            end
        end)

        after_each(function()
            UIManager.scheduleIn = orig_schedule
            package.loaded["ffi/util"] = orig_ffiutil
        end)

        it("forks subprocess when ffiutil.runInSubProcess is available and shows dialog on update", function()
            local pid_started = 12345
            local pipe_read_fd = 99
            local sub_done = false
            local terminated = false

            package.loaded["ffi/util"] = {
                runInSubProcess = function(child_fn, with_pipe)
                    assert.is_true(with_pipe)
                    return pid_started, pipe_read_fd
                end,
                isSubProcessDone = function(pid)
                    return sub_done
                end,
                getNonBlockingReadSize = function(fd)
                    return sub_done and 50 or 0
                end,
                readAllFromFD = function(fd)
                    return '{"version": "99.0.0", "download_url": "https://example.com/dl.zip", "notes": "New version"}'
                end,
                terminateSubProcess = function(pid)
                    terminated = true
                end
            }

            local status_reported = nil
            updater.checkSilentForUpdates(nil, false, {
                on_done = function(status)
                    status_reported = status
                end
            })

            -- Poller scheduled
            assert.are.equal(1, #scheduled)
            assert.is_nil(status_reported)

            -- Simulate subprocess completing
            sub_done = true
            scheduled[1].cb()

            assert.are.equal("shown", status_reported)
            local last = _G.ui_tracker.last_shown
            assert.is_not_nil(last)
            assert.are.equal("ButtonDialog", last.type)
        end)

        it("suppresses dialog when should_show returns false", function()
            package.loaded["ffi/util"] = {
                runInSubProcess = function(child_fn, with_pipe)
                    return 12345, 99
                end,
                isSubProcessDone = function(pid) return true end,
                getNonBlockingReadSize = function(fd) return 50 end,
                readAllFromFD = function(fd)
                    return '{"version": "99.0.0", "download_url": "https://example.com/dl.zip"}'
                end,
                terminateSubProcess = function() end
            }

            local status_reported = nil
            updater.checkSilentForUpdates(nil, false, {
                should_show = function() return false end,
                on_done = function(status) status_reported = status end
            })

            assert.are.equal(1, #scheduled)
            scheduled[1].cb()

            assert.are.equal("suppressed_update", status_reported)
            assert.is_nil(_G.ui_tracker.last_shown)
        end)

        it("reports error and terminates subprocess on timeout", function()
            local terminated = false
            package.loaded["ffi/util"] = {
                runInSubProcess = function(child_fn, with_pipe)
                    return 12345, 99
                end,
                isSubProcessDone = function(pid) return false end,
                getNonBlockingReadSize = function(fd) return 0 end,
                readAllFromFD = function() end,
                terminateSubProcess = function() terminated = true end
            }

            local status_reported = nil
            updater.checkSilentForUpdates(nil, false, {
                on_done = function(status) status_reported = status end
            })

            -- Step through 90 poll loops
            for i = 1, 90 do
                local next_item = table.remove(scheduled, 1)
                assert.is_not_nil(next_item)
                next_item.cb()
            end

            assert.is_true(terminated)
            assert.are.equal("error", status_reported)
        end)
    end)
end)
