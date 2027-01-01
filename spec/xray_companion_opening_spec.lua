require("spec/spec_helper")

describe("the website when a book is opened again", function()
    local Companion = require("xray_companion")
    local plugin, restored, signature
    before_each(function()
        restored, signature = 0, nil
        plugin = setmetatable({}, { __index = Companion })
        plugin.companionLacksNamed = function() return false end
        plugin.companionPeopleMet = function() return 2 end
        plugin.companionLegacyDataSignature = nil
        plugin.companionDataSignature = function(self)
            return "books;c:" .. #((self.book_data and self.book_data.characters) or self.characters or {})
        end
        plugin.getSeriesGraphContext = function() return { slug = "s", book_index = 4, chapter_index = 16, page = 197 } end
        plugin.path = os.tmpname()
        plugin.companionPublishPath = function(self) return self.path end
        plugin.characters = { {}, {}, {} }
        plugin:rememberCompanionPublish({ slug = "s", book_index = 4, chapter_index = 16, page = 197, met = 2, named = 2 }, plugin:companionDataSignature(), "v")
        plugin.characters = nil
    end)
    after_each(function() os.remove(plugin.path) end)
    local here = { slug = "s", book_index = 4, chapter_index = 16, page = 197 }

    it("asks for nothing when it holds everything already, even if asked before the book is read", function()
        assert.is_true(plugin:companionNeedsSnapshot(here)) -- nothing is loaded yet
        plugin.characters = { {}, {}, {} }
        assert.is_false(plugin:companionNeedsSnapshot(here))
    end)

    it("gets everything when something changed or in another chapter", function()
        plugin.characters = { {}, {}, {}, {} }
        assert.is_true(plugin:companionNeedsSnapshot(here))
        plugin.characters, plugin._companion_restore_tried = { {}, {}, {} }, nil
        plugin.getSeriesGraphContext = function() return { slug = "s", book_index = 4, chapter_index = 17 } end
        assert.is_true(plugin:companionNeedsSnapshot({ slug = "s", book_index = 4, chapter_index = 17 }))
    end)
end)
