require("spec/spec_helper")
local utils = require("xray_utils")

describe("small letters in every script", function()
    it("knows the capitals of Latin, Greek, Cyrillic and Armenian", function()
        for capital, small in pairs({ ["ŒDIPE"] = "œdipe", ["ÉLODIE"] = "élodie", ["ĞÜL ŞEN"] = "ğül şen", ["NGUYỄN"] = "nguyễn", ["ŁÓDŹ"] = "łódź",
            ["ИВАН Ў Ґ"] = "иван ў ґ", ["ҚАЗАҚ"] = "қазақ", ["ΆΡΗΣ"] = "άρησ", ["ՀԱՅԿ"] = "հայկ", ["İZMİR"] = "izmir", ["ĀRYA"] = "ārya" }) do
            assert.equals(small, utils:utf8Lower(capital))
            assert.equals(small, utils:utf8Lower(small))
        end
    end)
    it("leaves scripts without capitals alone", function()
        for _, text in ipairs({ "山田 やまだ", "محمد", "דוד", "राम", "ßtraße" }) do assert.equals(text, utils:utf8Lower(text)) end
    end)
end)
