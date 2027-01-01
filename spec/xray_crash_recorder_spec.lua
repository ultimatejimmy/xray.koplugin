require("spec/spec_helper")
local Recorder = require("xray_crash_recorder")

describe("xray_crash_recorder_spec", function()
    local path = os.tmpname()
    local real_path = Recorder.path

    local function loop(action)
        local ui = {}
        function ui:_checkTasks() action() end
        function ui:handleInput(value) self:_checkTasks() return value end
        return ui
    end
    -- An error raised from a given file, as the plugin's own files would
    local function failing(name, text)
        return (loadstring("local x = nil\n" .. (text or "return x.field"), "@/sdcard/koreader/plugins//" .. name))
    end

    before_each(function()
        Recorder.path = function() return path end
        os.remove(path); os.remove(path .. ".new")
        Recorder._state.survived, Recorder._state.log_lines = {}, {}
    end)
    after_each(function()
        os.remove(path); os.remove(path .. ".new")
        Recorder.path = real_path
    end)

    it("changes nothing while all goes well", function()
        local ui = loop(function() end)
        assert.is_true(Recorder.install(ui))
        assert.are.equal(7, ui:handleInput(7))
        assert.are.equal(0, #Recorder.reports())
    end)

    it("names the file and line, and keeps KOReader open when X-Ray fails", function()
        local shown
        local ui = loop(failing("xray.koplugin/xray_fetch.lua"))
        Recorder.install(ui, { version = "1", on_survived = function(report) shown = report end })
        Recorder.noteLog("just before")
        assert.is_true((pcall(ui.handleInput, ui)))
        assert.is_not_nil(shown:find("Where: xray_fetch.lua line 2 (plugin xray)", 1, true))
        assert.is_not_nil(shown:find("attempt to index", 1, true))
        assert.is_not_nil(shown:find("During: a scheduled task", 1, true))
        assert.is_not_nil(shown:find("_checkTasks", 1, true))
        assert.is_not_nil(shown:find("just before", 1, true))
        assert.is_nil(Recorder.takeUnseen())
    end)

    it("stops as KOReader would when the error keeps coming back", function()
        local ui = loop(failing("xray.koplugin/xray_ui.lua"))
        Recorder.install(ui)
        for _ = 1, 3 do assert.is_true((pcall(ui.handleInput, ui))) end
        assert.is_false((pcall(ui.handleInput, ui)))
        assert.is_not_nil(Recorder.takeUnseen():find("Result: KOReader closed", 1, true))
        assert.is_nil(Recorder.takeUnseen())
    end)

    it("records the errors of other plugins without hiding them", function()
        local ui = loop(failing("audiobook.koplugin/audiobookplayer.lua"))
        Recorder.install(ui)
        local ok, err = pcall(ui.handleInput, ui)
        assert.is_false(ok)
        assert.is_not_nil(tostring(err):find("audiobookplayer.lua:2", 1, true))
        assert.is_not_nil(Recorder.reports()[1]:find("(plugin audiobook)", 1, true))
    end)

    it("wraps the main loop only once", function()
        local ui = loop(function() end)
        Recorder.install(ui)
        local wrapped = ui.handleInput
        Recorder.install(ui)
        assert.are.equal(wrapped, ui.handleInput)
    end)

    it("keeps ten reports and no key", function()
        local ui = loop(failing("audiobook.koplugin/a.lua", "error('x?api_key=abc123 Bearer tok sk-or-v1-zzz')"))
        Recorder.install(ui)
        for _ = 1, 12 do ui._xray_crash_recorder = nil; ui.handleInput = function(self) self:_checkTasks() end; Recorder.install(ui); pcall(ui.handleInput, ui) end
        local list = Recorder.reports()
        assert.are.equal(10, #list)
        assert.is_nil(list[1]:find("abc123", 1, true))
        assert.is_nil(list[1]:find("tok ", 1, true))
        assert.is_nil(list[1]:find("zzz", 1, true))
    end)
end)
