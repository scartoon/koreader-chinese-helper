-- Popups opened from popups (ch_tap.lua): a character tapped in a popup's
-- text opens its popup in place of it (#82), underlined below while it is open; its
-- Close (no Back button) or the Back key returns to the one below; a tap
-- outside or Translate closes them all; at most Tap.MAX_DEPTH at once. The nested popup's context line
-- is the popup text's sentence, not the book's; only the first popup has a Translate button. Built
-- against stub KOReader modules and the real database, with a fake Popup.
local H = require("sq3_shim")
local eq = H.eq
local Glyphs = require("ch_glyphs")

local function stub(name, value) package.loaded[name] = value end
local Extendable = {}
function Extendable:extend(o)
    o = o or {}
    setmetatable(o, self)
    self.__index = self
    return o
end
Extendable.new = Extendable.extend

local shown, closed, infos, dirty = {}, {}, {}, {}
stub("gettext", function(s) return s end)
stub("logger", { err = function() end, warn = function() end, info = function() end, dbg = function() end })
stub("ffi/util", { template = function(s, ...)
    local args = { ... }
    return (s:gsub("%%(%d)", function(n) return tostring(args[tonumber(n)]) end))
end })
stub("ui/uimanager", {
    nextTick = function(_, f) f() end,
    setDirty = function(_, w, f) dirty[#dirty + 1] = { w = w, f = f } end,
    show = function(_, w) shown[#shown + 1] = w end,
    close = function(_, w, refresh, region)
        closed[#closed + 1] = { w = w, refresh = refresh, region = region }
        if w.on_close then local f = w.on_close; w.on_close = nil; f() end
    end,
})
stub("ui/event", { new = function(_, ...) return { ... } end })
stub("ui/time", { monotonic = function() return 0 end, to_ms = function() return 0 end })
stub("ui/widget/container/widgetcontainer", Extendable)
stub("ui/widget/infomessage", { new = function(_, args) infos[#infos + 1] = args; return args end })
stub("ui/widget/widget", Extendable)
stub("ffi/blitbuffer", { COLOR_BLACK = 0 })
stub("ui/font", {})
stub("ui/rendertext", {})
stub("ui/size", { span = { horizontal_small = 2 } })
stub("device", { screen = { scaleBySize = function(_, v) return v end, getWidth = function() return 1680 end,
                            getHeight = function() return 1264 end, getDPI = function() return 300 end },
                 isTouchDevice = function() return true end })
stub("lua-ljsqlite3/init", H.SQ3)
stub("datastorage", { getDataDir = function() return TEST_KOREADER_DIR end, getSettingsDir = function() return TEST_KOREADER_DIR .. "/settings" end })
stub("libs/libkoreader-lfs", { attributes = function() return nil end })
stub("ui/network/manager", { isWifiOn = function() return true end, isConnected = function() return true end,
                             runWhenConnected = function(_, f) f() end })
-- Words first (#71) is on by default; these tests check the character-first
-- order (as before 2.23.0) unless they switch it on.
-- The popup's word and Origin & Usage buttons on (off by default since #96;
-- the on/off combinations are tested in test_menu.lua).
local settings = { chinesehelper_words_first = false, chinesehelper_lookup_buttons = true,
                   chinesehelper_origin_buttons = true }
G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    flush = function() end,
}

-- A screen rectangle with Geom's combine and copy.
function Rect(x, y, w, h)
    return { x = x, y = y, w = w, h = h,
             combine = function(a, b)
                 local x0, y0 = math.min(a.x, b.x), math.min(a.y, b.y)
                 return Rect(x0, y0, math.max(a.x + a.w, b.x + b.w) - x0, math.max(a.y + a.h, b.y + b.h) - y0)
             end,
             copy = function(a) return Rect(a.x, a.y, a.w, a.h) end }
end

-- The fake popup: the arguments Tap gives it, the underline set on it, and
-- closing as Popup:onClose does (UIManager:close, then on_close).
local Popup = { BOLD_START = "", BOLD_END = "" }
function Popup:new(args)
    args.marks = {}
    args.setMark = function(p, hit) p.marked = hit; p.marks[#p.marks + 1] = hit or false end
    args.setHidden = function(p, hidden) p.hidden = hidden and true or false end
    -- Its frame on the screen: the lower half, or all of it when tall.
    args.region = function(p) return p.tall and Rect(0, 0, 1680, 1264) or Rect(0, 632, 1680, 632) end
    args.onClose = function(p, region, tall)
        require("ui/uimanager"):close(p, tall and "flashpartial" or "partial", region)
    end
    return args
end
stub("ch_popup", Popup)

local Plugin = dofile(PLUGIN_DIR .. "/main.lua")
local plugin = Plugin:new{ path = PLUGIN_DIR, moe_path = TEST_MOE_PATH, cbdb_path = TEST_CBDB_PATH }
plugin:init()
plugin.ui = { highlight = { onTranslateText = function() end } }
local tap = plugin.tap
tap.textHeight = function() return 64 end

local Text = require("ch_text")
local Model = require("ch_popup_model")

-- The page character the first popup was opened from.
ROOT_BOX = { x = 500, y = 300, w = 64, h = 64 }

-- The popup for a tap on the page (as Tap:showPopup, without the page).
local function root(left, char, right, sentence)
    local cands, words = Text.candidates(Text.chars(left), char, Text.chars(right))
    local rows = plugin:db():lookup(words)
    for _, r in ipairs(tap:fallbackRows(words, rows)) do rows[#rows + 1] = r end
    local m = Model.matches{ cands = cands, rows = rows, order = plugin.settings:fallbackOrder() }
    return tap:present{ db = plugin:db(), char = char, cands = cands, rows = rows, matches = m, annotated = false,
                        mark = 7, sentence = sentence, box = ROOT_BOX }
end

-- A tap on the n-th `char` of `text` in popup p's body (as Popup:charAt).
local function hitIn(text, char, n)
    local chars = Glyphs.chars(text)
    n = n or 1
    for k, c in ipairs(chars) do
        if c == char then
            n = n - 1
            if n == 0 then
                return { box = 1, index = k, char = c, chars = chars, rect = { x = 100, y = 200, w = 50, h = 65 } }
            end
        end
    end
    error("no " .. char)
end

local function buttons(p)
    local out = {}
    for _, r in ipairs(p.buttons) do for _, b in ipairs(r) do out[#out + 1] = b end end
    return out
end
local function button(p, text)
    for _, b in ipairs(buttons(p)) do if b.text == text then return b end end
end
local function texts(p)
    local out = {}
    for _, b in ipairs(buttons(p)) do out[#out + 1] = b.text end
    return table.concat(out, ",")
end
-- The bottom row's button texts ("Close").
local function lastRow(p)
    local out = {}
    for _, b in ipairs(p.buttons[#p.buttons]) do out[#out + 1] = b.text end
    return table.concat(out, ",")
end

local unmarked = {}
tap.unmark = function(_, id) unmarked[#unmarked + 1] = id end

-- The first popup: no Back, on the stack.
local p1 = root("首", "鼠", "两端")
eq(#tap:stack(), 1, "one popup")
assert(not button(p1, "Back"), texts(p1))
eq(lastRow(p1), "Close", "Close alone on the bottom row")

-- A character of its text: its own popup on top, the character underlined
-- in the first, looked up with the words around it in that text.
local DEF = "首鼠：鼠性多疑，出洞时一进一退，不能自决；两端：拿不定主意。"
local hit = hitIn(DEF, "疑")
p1.on_char_tap(p1, hit)
eq(#tap:stack(), 2, "two popups")
local p2 = tap:stack()[2]
eq(p2.title, "疑", "the tapped character's popup")
eq(p1.marked, hit, "underlined in the popup below")
assert(texts(p2):find("多疑", 1, true), "a word around it in the popup text: " .. texts(p2))
assert(not button(p2, "Back"), "no Back button: " .. texts(p2))
eq(lastRow(p2), "Close", "Close alone on the bottom row")
eq(p2.anchor, ROOT_BOX, "placed like the first, away from the character tapped on the page (#82)")
eq(p1.hidden, true, "the first is hidden, not closed (#82)")
eq(p2.hidden, nil, "only the new one is drawn")
eq(table.concat(p2.crumbs, ","), "鼠", "its breadcrumb: the first popup's headword")
-- Its context line: the popup text's sentence (cut at ；), the character marked.
eq(table.concat(p2.context.chars, ""), "首鼠：鼠性多疑，出洞时一进一退，不能自决；", "context: the popup sentence")
eq(p2.context.chars[p2.context.index], "疑", "the tapped character marked")

-- The Back key: the second goes, the first is shown with no underline.
p2.on_back()
eq(#tap:stack(), 1, "back to one")
eq(p1.marked, nil, "underline gone")
eq(p1.hidden, false, "the first shown again")
eq(closed[#closed].w, p2, "the second closed")
eq(#unmarked, 0, "the page underline stays")
-- Its Close does the same.
p1.on_char_tap(p1, hitIn(DEF, "端"))
button(tap:stack()[2], "Close").callback()
eq(#tap:stack(), 1); eq(p1.marked, nil); eq(#unmarked, 0)

-- The 秃 of the 史记 citation in an idiom's Origin & Usage view: the nested
-- popup's context is the citation, not the book's sentence; it has no
-- Translate button, only Close.
local VIEW = "典源　《史记．卷一〇七．魏其武安侯列传》\n武安已罢朝，出止车门，召韩御史大夫载，怒曰：「与长孺共一老秃翁，何为首鼠两端？」"
tap:showChuchu("首鼠两端", "xinhua", VIEW, p1)
eq(#tap:stack(), 2, "the Origin & Usage view on the stack")
local view = tap:stack()[2]
eq(view.full, true)
view.on_char_tap(view, hitIn(VIEW, "秃"))
eq(#tap:stack(), 3, "a popup on the view")
local p3 = tap:stack()[3]
eq(p3.title, "秃")
local CITE = "「与长孺共一老秃翁，何为首鼠两端？」"
eq(table.concat(p3.context.chars, ""), CITE, "context line: the citation")
eq(p3.context.chars[p3.context.index], "秃")
eq(button(p3, "Translate"), nil, "no Translate in a nested popup: " .. texts(p3))
eq(lastRow(p3), "Close", "Close at the bottom")
eq(texts(view), "Close", "the Origin & Usage view: only Close")
-- A tap outside closes them all.
local before = #closed
p1.on_outside()
eq(#tap:stack(), 0, "a tap outside closes them all")
eq(#closed - before, 3, "each closed once")
eq(closed[#closed].w, p1, "the first closed last, with the refresh")
eq(unmarked[#unmarked], 7, "the page underline goes")

-- Plain definition prose: the definition's sentence.
p1 = root("首", "鼠", "两端")
p1.on_char_tap(p1, hitIn("形容犹豫不决的样子。语出《史记》。", "豫"))
eq(table.concat(tap:stack()[2].context.chars, ""), "形容犹豫不决的样子。", "a definition sentence")

-- The depth cap: five at most; a sixth tap says so and opens nothing.
for k = 3, 5 do
    local top = tap:stack()[#tap:stack()]
    top.on_char_tap(top, hitIn(DEF, "疑"))
    eq(#tap:stack(), k)
end
local top = tap:stack()[5]
local n_infos = #infos
top.on_char_tap(top, hitIn(DEF, "疑"))
eq(#tap:stack(), 5, "capped at 5")
eq(#infos, n_infos + 1, "a message instead")
assert(infos[#infos].text:find("5", 1, true))
eq(top.marked, nil, "nothing underlined")
-- A Origin & Usage view counts too.
tap:showChuchu("首鼠两端", "xinhua", VIEW, top)
eq(#tap:stack(), 5, "no view past the cap")

-- A tap outside closes them all, top first, one refresh at the end.
before = #closed
local first = tap:stack()[1]
first.on_outside()
eq(#tap:stack(), 0, "all closed")
eq(#closed - before, 5)
for k = before + 1, #closed - 1 do eq(closed[k].refresh, nil, "no refresh before the last") end
eq(closed[#closed].refresh ~= nil, true, "one refresh, with the first")
eq(closed[#closed].w, first, "the first last")

-- Close, one popup at a time: with three open (page -> nested -> Origin & Usage view),
-- the view's Close leaves two, the nested one's leaves the first (its
-- underline cleared), and the first's closes it and the page underline.
p1 = root("首", "鼠", "两端")
p1.on_char_tap(p1, hitIn(DEF, "疑"))
p2 = tap:stack()[2]
p2.on_char_tap(p2, hitIn(DEF, "端"))
eq(#tap:stack(), 3)
p3 = tap:stack()[3]
before = #closed
button(p3, "Close").callback()
eq(#tap:stack(), 2, "Close closes only the top")
eq(closed[#closed].w, p3); eq(#closed - before, 1)
eq(tap:stack()[2], p2, "the one below still shown")
eq(p2.marked, nil, "its underline cleared")
eq(p1.marked ~= nil, true, "the first keeps its underline")
tap:showChuchu("首鼠两端", "xinhua", VIEW, p2)
view = tap:stack()[3]
button(view, "Close").callback()
eq(#tap:stack(), 2, "the Origin & Usage view's Close returns to the popup below")
button(p2, "Close").callback()
eq(#tap:stack(), 1); eq(p1.marked, nil)
local n_unmarked = #unmarked
button(p1, "Close").callback()
eq(#tap:stack(), 0, "the last Close closes the first")
eq(#unmarked, n_unmarked + 1, "and the page underline")
eq(unmarked[#unmarked], 7)
-- The first popup's Back key closes it.
p1 = root("首", "鼠", "两端")
p1.on_back()
eq(#tap:stack(), 0, "Back key on the first popup closes it")

-- A word button in a nested popup: that popup goes (the one below stays,
-- still underlined) and KOReader's dictionary opens with the popup text as
-- context; its close takes the underline away.
local looked
tap.lookupInKOReader = function(_, text, box, opts) looked = { text = text, box = box, opts = opts } end
p1 = root("首", "鼠", "两端")
hit = hitIn(DEF, "疑")
p1.on_char_tap(p1, hit)
button(tap:stack()[2], "多疑").callback()
eq(#tap:stack(), 1, "the nested popup went")
eq(p1.marked, hit, "still underlined below")
eq(looked.text, "多疑")
eq(table.concat(looked.opts.context.chars, ""), "首鼠：鼠性多疑，出洞时一进一退，不能自决；")
looked.opts.on_close()
eq(p1.marked, nil, "the dictionary's close takes the underline")
p1.on_outside()

-- One popup on screen at a time (#82): each nested popup hides the one
-- below; Close and the Back key step back one level, showing the one below
-- again as it was (the same object: its scroll position, title-bar buttons
-- and Translate row untouched); a tap outside closes them all.
do
    local function visible()
        local out = {}
        for k, p in ipairs(tap:stack()) do if not p.hidden then out[#out + 1] = k end end
        return table.concat(out, ",")
    end
    p1 = root("首", "鼠", "两端", function(close) return { { text = "Translate", callback = close } } end)
    p1.scroll_offset = 240   -- (stands for the ScrollableContainer's state)
    local p1_buttons, p1_marks = p1.buttons, p1.mark_buttons
    local n_dirty = #dirty
    p1.on_char_tap(p1, hitIn(DEF, "疑"))
    p2 = tap:stack()[2]
    eq(visible(), "2", "depth 2: only the top drawn")
    -- The swap: one refresh over both frames.
    eq(#dirty, n_dirty + 1); eq(dirty[#dirty].w, "all")
    local mode, region = dirty[#dirty].f()
    eq(mode, "ui"); eq(region.y, 632); eq(region.h, 632)
    p2.on_char_tap(p2, hitIn(DEF, "端"))
    p3 = tap:stack()[3]
    eq(visible(), "3", "depth 3: only the top drawn")
    eq(table.concat(p3.crumbs, ","), "鼠,疑", "the path below it")
    eq(p3.title, "端"); eq(p3.anchor, ROOT_BOX, "every level placed like the first")
    -- Close: back one level.
    button(p3, "Close").callback()
    eq(#tap:stack(), 2); eq(visible(), "2", "the second shown again")
    eq(p2.marked, nil, "its underline gone"); eq(p1.marked ~= nil, true, "the first's stays")
    eq(closed[#closed].region.y, 632, "one refresh over both")
    -- The Back key: the same.
    p2.on_back()
    eq(#tap:stack(), 1); eq(visible(), "1")
    eq(tap:stack()[1], p1, "the first popup itself, not a rebuilt one")
    eq(p1.scroll_offset, 240, "scrolled where it was")
    eq(p1.buttons, p1_buttons, "its buttons and Translate row"); eq(p1.mark_buttons, p1_marks)
    eq(lastRow(p1), "Close")
    assert(button(p1, "Translate"), texts(p1))
    -- A tap outside at depth 3 closes all three.
    p1.on_char_tap(p1, hitIn(DEF, "疑"))
    tap:stack()[2].on_char_tap(tap:stack()[2], hitIn(DEF, "端"))
    local before = #closed
    tap:stack()[3].on_outside()
    eq(#tap:stack(), 0, "all closed"); eq(#closed - before, 3)
    eq(closed[#closed].w, p1, "the first last, with the refresh")
    eq(closed[#closed].region.h, 632, "over all their frames")

    -- Origin & Usage in the middle: page -> view -> nested.
    p1 = root("首", "鼠", "两端")
    tap:showChuchu("首鼠两端", "xinhua", VIEW, p1)
    view = tap:stack()[2]
    eq(visible(), "2", "the view in place of the first")
    eq(table.concat(view.crumbs, ","), "鼠"); eq(view.headword, "首鼠两端")
    view.on_char_tap(view, hitIn(VIEW, "秃"))
    p3 = tap:stack()[3]
    eq(visible(), "3")
    eq(table.concat(p3.crumbs, ","), "鼠,首鼠两端", "the view's headword in the path")
    button(p3, "Close").callback()
    eq(visible(), "2", "the view back"); eq(view.marked, nil)
    button(view, "Close").callback()
    eq(visible(), "1", "then the first")
    p1.on_outside()

    -- A tall popup: the swap flashes, both ways.
    p1 = root("首", "鼠", "两端")
    p1.tall = true
    p1.on_char_tap(p1, hitIn(DEF, "疑"))
    mode, region = dirty[#dirty].f()
    eq(mode, "flashpartial"); eq(region.h, 1264)
    button(tap:stack()[2], "Close").callback()
    eq(closed[#closed].refresh, "flashpartial")
    eq(p1.hidden, false)
    p1.on_outside()

    -- A word button in a nested popup: the popup below comes back, still
    -- underlined, under KOReader's dictionary popup.
    local looked2
    local real_lookup = tap.lookupInKOReader
    tap.lookupInKOReader = function(_, text, box, opts) looked2 = { text = text, opts = opts } end
    p1 = root("首", "鼠", "两端")
    local h = hitIn(DEF, "疑")
    p1.on_char_tap(p1, h)
    button(tap:stack()[2], "多疑").callback()
    eq(#tap:stack(), 1); eq(p1.hidden, false, "shown again"); eq(p1.marked, h, "with its underline")
    looked2.opts.on_close()
    eq(p1.marked, nil)
    p1.on_outside()
    tap.lookupInKOReader = real_lookup
end
print("one popup at a time: ok")

-- A popup from the page with a Translate row (Wi-Fi on) and enough words to
-- wrap: entries in rows, Translate, then Close alone on the bottom row.
p1 = root("首", "鼠", "两端", function(close) return { { text = "Translate", callback = close } } end)
assert(#p1.buttons >= 3, "entries, Translate, Close: " .. texts(p1))
eq(p1.buttons[#p1.buttons - 1][1].text, "Translate", "Translate above Close")
eq(lastRow(p1), "Close", "Close alone at the bottom")
for k = 1, #p1.buttons - 2 do
    for _, b in ipairs(p1.buttons[k]) do assert(b.text ~= "Close" and b.text ~= "Back", texts(p1)) end
end
-- A popup opened from its text has no Translate row, only Close below its words.
p1.on_char_tap(p1, hitIn(DEF, "疑"))
local nested = tap:stack()[2]
eq(button(nested, "Translate"), nil, "no Translate in a nested popup: " .. texts(nested))
eq(lastRow(nested), "Close")
p1.on_outside()

-- The book's font goes to every popup (the setting on, a crengine book), and
-- to none with the setting off or for another kind of document.
package.loaded["document/credocument"] = { engineInit = function()
    return { getFontFaceFilenameAndFaceIndex = function(name) return "/fonts/" .. name .. ".ttf", 0 end }
end }
plugin.ui.document = { provider = "crengine", getFontFace = function() return "Kai" end }
p1 = root("首", "鼠", "两端")
eq(p1.book_font.path, "/fonts/Kai.ttf", "the book's font")
p1.on_char_tap(p1, hitIn(DEF, "疑"))
eq(tap:stack()[2].book_font.path, "/fonts/Kai.ttf", "nested popups too")
tap:showChuchu("首鼠两端", "xinhua", VIEW, tap:stack()[2])
eq(tap:stack()[3].book_font.path, "/fonts/Kai.ttf", "and the Origin & Usage view")
p1.on_outside()
plugin.settings:set("match_book_font", false)
p1 = root("首", "鼠", "两端")
eq(p1.book_font, nil, "setting off: the UI font")
p1.on_outside()
plugin.settings:set("match_book_font", true)
plugin.ui.document.provider = "mupdf"
p1 = root("首", "鼠", "两端")
eq(p1.book_font, nil, "a PDF: the UI font")
p1.on_outside()

-- The tapped character's frequency rank (#17): on its own entry only, in the
-- first popup and in nested ones; the setting off removes it.
local function ranks(p)
    local out = {}
    for k, b in ipairs(p.blocks) do if b.rank then out[#out + 1] = k .. "=" .. b.rank end end
    return table.concat(out, ",")
end
assert(plugin.settings:charRankEnabled(), "on by default")
p1 = root("", "涓", "")
eq(ranks(p1), "1=字频 4,270", "涓")
p1.on_outside()
-- Inside a chengyu: only the character's own entry, not 九牛一毛 or other words.
p1 = root("九牛一", "毛", "")
eq(ranks(p1), "1=字频 809", "毛 in 九牛一毛")
assert(#p1.blocks > 1, "the chengyu and its words are listed too")
p1.on_outside()
p1 = root("", "㶉", "")
eq(ranks(p1), "1=字频 7,000+", "past 7,000")
p1.on_outside()
-- A nested popup gets its own character's rank.
p1 = root("首", "鼠", "两端")
p1.on_char_tap(p1, hitIn(DEF, "疑"))
local nested_rank = ranks(tap:stack()[2])
assert(nested_rank:match("^1=字频 [%d,]+$"), "nested: " .. nested_rank)
p1.on_outside()
plugin.settings:set("char_rank", false)
p1 = root("", "涓", "")
eq(ranks(p1), "", "setting off: no rank")
p1.on_outside()
plugin.settings:set("char_rank", true)

-- Reading-mark buttons (#26): a page tap's popup gets one per reading at
-- the tapped position, a nested one none; a tap saves the mark, rebuilds the
-- page's pinyin and gives the popup its new labels.
do
    local Marks = require("ch_marks")
    local writes = 0
    local fake = Marks.new{ store = { read = function() return {}, false end,
                                      write = function() writes = writes + 1; return true end,
                                      setAside = function() end } }
    plugin.marks = function() return fake end
    local refreshed = 0
    local real_refresh = plugin.annotator.refreshPage
    plugin.annotator.refreshPage = function() refreshed = refreshed + 1 end
    local function page_popup(char, reading)
        local cands, words = Text.candidates({}, char, {})
        local rows = plugin:db():lookup(words)
        local m = Model.matches{ cands = cands, rows = rows, order = plugin.settings:fallbackOrder() }
        local p = tap:present{ db = plugin:db(), char = char, cands = cands, rows = rows, matches = m,
                               annotated = false, mark = 7, reading = reading }
        p.setMarkButtons = function(self, list) self.mark_buttons = list end
        return p
    end
    local function labels(p)
        local out = {}
        for _, b in ipairs(p.mark_buttons or {}) do out[#out + 1] = b.text end
        return table.concat(out, " | ")
    end
    local CHECK = "\226\156\147"
    plugin.settings:set("threshold", 3500)
    -- Rare (drawn by the rules): I know; tap -> Known ✓; tap -> cleared.
    local p = page_popup("饕", { chosen = "tāo", rank = 6000 })
    eq(labels(p), "文言 Mode | I know tāo")
    p.mark_buttons[2].callback()
    eq(fake:get("饕", "tāo"), "known"); eq(refreshed, 1, "page rebuilt at once"); eq(writes, 1)
    eq(labels(p), "文言 Mode | Known tāo " .. CHECK)
    p.mark_buttons[2].callback()
    eq(fake:get("饕", "tāo"), nil); eq(labels(p), "文言 Mode | I know tāo"); eq(refreshed, 2)
    p.on_outside()
    -- Common (not drawn): Remind me; tap -> Reminding ✓.
    p = page_popup("是", { chosen = "shì", rank = 10 })
    eq(labels(p), "文言 Mode | Remind me: shì")
    p.mark_buttons[2].callback()
    eq(fake:get("是", "shì"), "remind"); eq(labels(p), "文言 Mode | Reminding shì " .. CHECK)
    p.mark_buttons[2].callback(); p.on_outside()
    -- Common but unusual here (a special word): drawn, so I know.
    p = page_popup("单", { chosen = "chán", rank = 300, unusual = true })
    eq(labels(p), "文言 Mode | I know chán"); p.on_outside()
    -- Undecided position: one button per reading of the pair.
    p = page_popup("覃", { chosen = "qín/tán", rank = 5000 })
    eq(labels(p), "文言 Mode | I know qín | I know tán")
    p.mark_buttons[3].callback()
    eq(fake:get("覃", "tán"), "known"); eq(fake:get("覃", "qín"), nil)
    eq(labels(p), "文言 Mode | I know qín | Known tán " .. CHECK)
    p.on_outside()
    -- No reading: no mark buttons, only 文言. A nested popup: none.
    p = page_popup("饕", { chosen = nil, rank = 6000 })
    eq(labels(p), "文言 Mode"); p.on_outside()
    -- 文言 (#53): Classical mode on and off from the popup, rebuilt in place;
    -- the Classical block first (#56).
    p = page_popup("是", { chosen = "shì", rank = 10 })
    p.blocks_set = 0
    local function sources(q)
        local out = {}
        for _, b in ipairs(q.blocks) do out[#out + 1] = b.source end
        return table.concat(out, ",")
    end
    assert(not sources(p):find("classical"), sources(p))
    p.mark_buttons[1].callback()
    assert(plugin.settings:classicalEnabled(), "on")
    eq(labels(p), "文言 Mode " .. CHECK .. " | Remind me: shì")
    eq(p.blocks[1].source, "classical", sources(p)); assert(p.blocks[1].head:find("是", 1, true))
    p.on_outside()
    p = page_popup("是", { chosen = "shì", rank = 10 })
    eq(labels(p), "文言 Mode " .. CHECK .. " | Remind me: shì", "kept for the next popup")
    eq(p.blocks[1].source, "classical")
    p.mark_buttons[2].callback()
    eq(labels(p), "文言 Mode " .. CHECK .. " | Reminding shì " .. CHECK, "a mark tap keeps 文言")
    p.mark_buttons[2].callback()
    p.mark_buttons[1].callback()
    assert(not plugin.settings:classicalEnabled(), "off")
    eq(labels(p), "文言 Mode | Remind me: shì"); assert(not sources(p):find("classical"), sources(p))
    p.on_outside()
    local p0 = page_popup("饕", { chosen = "tāo", rank = 6000 })
    local cands, words = Text.candidates({}, "餮", {})
    local rows = plugin:db():lookup(words)
    local nested = tap:present{ db = plugin:db(), char = "餮", cands = cands, rows = rows,
        matches = Model.matches{ cands = cands, rows = rows, order = plugin.settings:fallbackOrder() },
        annotated = false, parent = p0, reading = { chosen = "tiè", rank = 6000 } }
    eq(nested.mark_buttons, nil, "nested: no mark buttons")
    p0.on_outside()
    -- Tone marks on the page (#94): the buttons read and set the tone list,
    -- worded for the tone; the pinyin list is left alone. Pinyin again: the
    -- pinyin list's buttons.
    local tone_fake = Marks.new{ tone = true, store = { read = function() return {}, false end,
                                                         write = function() return true end,
                                                         setAside = function() end } }
    plugin.toneMarks = function() return tone_fake end
    plugin.settings:setAnnotationState("tones")
    p = page_popup("饕", { chosen = "tāo", rank = 6000 })
    eq(labels(p), "文言 Mode | I know the tone of tāo")
    p.mark_buttons[2].callback()
    eq(tone_fake:get("饕", "tāo"), "known"); eq(fake:get("饕", "tāo"), nil, "the pinyin list untouched")
    eq(labels(p), "文言 Mode | Known tone of tāo " .. CHECK)
    p.on_outside()
    plugin.settings:setAnnotationState("off")
    p = page_popup("饕", { chosen = "tāo", rank = 6000 })
    eq(labels(p), "文言 Mode | I know tāo", "annotations off: the pinyin list")
    p.on_outside()
    plugin.settings:set("annotation_style", nil)
    plugin.settings:set("pinyin_enabled", nil)
    plugin.toneMarks = nil
    plugin.annotator.refreshPage = real_refresh
    plugin.marks = nil
    plugin.settings:set("threshold", nil)
end
print("mark buttons: ok")

-- Classical mode (#56): the Classical entries first and in full, 字频 above
-- them, everything else below in its usual order; no entry: no change.
do
    local function shape(p)
        local out = {}
        for k, b in ipairs(p.blocks) do
            out[#out + 1] = k .. ":" .. tostring(b.source) .. (b.rank and "+rank" or "")
                .. (b.collapse and "+collapse" or "") .. (b.components and "+comp" or "")
        end
        return table.concat(out, " ")
    end
    local function without(p, kind)
        local out = {}
        for _, b in ipairs(p.blocks) do
            if not b[kind] then out[#out + 1] = tostring(b.source) .. ":" .. tostring(b.head) end
        end
        return table.concat(out, " ")
    end
    -- 之 in 窦武、陈蕃谋诛之: off, then on.
    plugin.settings:set("classical_mode", false)
    local off = root("窦武、陈蕃谋诛", "之", "")
    assert(not shape(off):find("classical"), shape(off))
    assert(off.blocks[1].rank, "off: 字频 on the CC-CEDICT entry " .. shape(off))
    local off_order = without(off, "classical")
    off.on_outside()
    plugin.settings:set("classical_mode", true)
    local on = root("窦武、陈蕃谋诛", "之", "")
    eq(on.blocks[1].source, "classical", shape(on))
    assert(on.blocks[1].rank and not on.blocks[1].collapse, "rank on top, expanded: " .. shape(on))
    for k = 2, #on.blocks do assert(not on.blocks[k].rank, "one rank only: " .. shape(on)) end
    eq(on.blocks[2].head, off.blocks[1].head, "CC-CEDICT's 之 next")
    eq(without(on, "classical"), off_order, "everything else below, in the same order")
    -- A nested popup: the same order (and no title-bar buttons).
    local cands, words = Text.candidates({}, "其", {})
    local rows = plugin:db():lookup(words)
    local nested = tap:present{ db = plugin:db(), char = "其", cands = cands, rows = rows,
        matches = Model.matches{ cands = cands, rows = rows, order = plugin.settings:fallbackOrder() },
        annotated = false, parent = on }
    eq(nested.blocks[1].source, "classical", "nested: " .. shape(nested))
    assert(nested.blocks[1].rank and not nested.blocks[1].collapse, "nested: " .. shape(nested))
    eq(nested.mark_buttons, nil, "nested: no buttons")
    on.on_outside()
    -- 发 with no word around it: both forms, both on top, both in full.
    local fa = root("", "发", "")
    eq(fa.blocks[1].source, "classical", shape(fa)); eq(fa.blocks[2].source, "classical", shape(fa))
    assert(not fa.blocks[1].collapse and not fa.blocks[2].collapse, shape(fa))
    assert(fa.blocks[1].rank and not fa.blocks[2].rank and not fa.blocks[3].rank, shape(fa))
    assert(fa.blocks[3].source ~= "classical", shape(fa))
    fa.on_outside()
    -- #67: the words' Classical entries follow the character's, all above the rest.
    local jian = root("相如素", "贱", "人")
    eq(jian.blocks[1].source, "classical", shape(jian))
    local at
    for k, b in ipairs(jian.blocks) do
        if b.classical and tostring(b.head):find("贱人", 1, true) then at = k break end
    end
    assert(at and at > 1, "贱人's Classical entry after 贱's: " .. shape(jian))
    for k = 1, at do eq(jian.blocks[k].source, "classical", "all Classical blocks first: " .. shape(jian)) end
    assert(table.concat(jian.blocks[at].lines, " "):find("lowly", 1, true), table.concat(jian.blocks[at].lines, " | "))
    jian.on_outside()
    -- 吗 has no Classical entry: the same popup on and off.
    local ma_on = root("好", "吗", "")
    local s_on, w_on = shape(ma_on), without(ma_on, "none")
    ma_on.on_outside()
    plugin.settings:set("classical_mode", false)
    local ma_off = root("好", "吗", "")
    eq(shape(ma_off), s_on, "吗: no entry, no change"); eq(without(ma_off, "none"), w_on)
    ma_off.on_outside()
end
print("classical first: ok")

-- Words first (#71) with Classical mode on: the Classical entries stay first
-- (the character's, then its words'), with the rank; below them the words'
-- entries, then the character's CC-CEDICT entry and its components.
do
    plugin.settings:set("words_first", true)
    plugin.settings:set("classical_mode", true)
    local p = root("相如素", "贱", "人")
    local tags = {}
    for k, b in ipairs(p.blocks) do
        tags[k] = tostring(b.source) .. (b.components and "+comp" or "") .. (b.rank and "+rank" or "")
            .. ":" .. tostring(b.head)
    end
    local s = table.concat(tags, " | ")
    eq(p.blocks[1].source, "classical", s); assert(p.blocks[1].rank, s)
    local last_cl, own, word
    for k, b in ipairs(p.blocks) do
        if b.source == "classical" then last_cl = k end
        if b.source == "cedict" and tostring(b.head):find("^贱 ") then own = own or k end
        if b.source == "cedict" and tostring(b.head):find("^贱人") then word = word or k end
    end
    assert(last_cl and word and own and last_cl < word and word < own, s)
    for k = 1, last_cl do eq(p.blocks[k].source, "classical", s) end
    eq(p.blocks[own].rank, nil, "the rank on the Classical entry only: " .. s)
    if p.blocks[own + 1] then assert(p.blocks[own + 1].components, "components below 贱: " .. s) end
    p.on_outside()
    -- 发 in 头发, 文言 Mode off: 头发 first, then 发 with its rank and components.
    plugin.settings:set("classical_mode", false)
    p = root("头", "发", "")
    eq(tostring(p.blocks[1].head):find("^头发") ~= nil, true, tostring(p.blocks[1].head))
    local fa
    for k, b in ipairs(p.blocks) do if tostring(b.head):find("^发 ") then fa = k break end end
    assert(fa and fa > 1 and p.blocks[fa].rank, "发 below 头发, with its rank")
    p.on_outside()
    -- A nested popup follows the setting too.
    local cands, words = Text.candidates({ "头" }, "发", {})
    local rows = plugin:db():lookup(words)
    local tou = root("", "头", "")
    local nested = tap:present{ db = plugin:db(), char = "发", cands = cands, rows = rows,
        matches = Model.matches{ cands = cands, rows = rows, order = plugin.settings:fallbackOrder() },
        annotated = false, parent = tou }
    eq(tostring(nested.blocks[1].head):find("^头发") ~= nil, true, "nested: " .. tostring(nested.blocks[1].head))
    tou.on_outside()
    plugin.settings:set("words_first", false)
end
print("words first with Classical mode: ok")

-- The grey lines above each block (#59): 字频 first, the source label on a
-- row of its own below it; CC-CEDICT labelled CEDICT in both modes.
do
    local function grey(p, upto)
        local out = {}
        for k = 1, upto do
            local b = p.blocks[k]
            local labelled = not b.nolabel and p.label_mode ~= "none"   -- as Popup:labelled
            out[#out + 1] = table.concat(Model.labelLines(b, labelled, p.labels), " / ")
                .. " | " .. tostring(b.source)
        end
        -- (The number depends on the rank source: 15 bundled, 16 on the Boox.)
        return (table.concat(out, " ; "):gsub("字频 %d+", "字频 N"))
    end
    plugin.settings:set("classical_mode", true)
    local on = root("这件", "大", "事")
    eq(grey(on, 2), "字频 N / 文言 | classical ; CEDICT | cedict")
    on.on_outside()
    plugin.settings:set("classical_mode", false)
    local off = root("这件", "大", "事")
    eq(grey(off, 1), "字频 N / CEDICT | cedict")
    off.on_outside()
    plugin.settings:set("labels", "none")
    off = root("这件", "大", "事")
    eq(grey(off, 1), "字频 N | cedict", "None: the rank stays")
    for k = 2, #off.blocks do eq(grey(off, k):match("[^;]*$"), "  | " .. tostring(off.blocks[k].source), "no labels") end
    off.on_outside()
    plugin.settings:set("labels", nil)
end
print("label rows: ok")

-- A lookup from a word button hands the Chinese text size on to the context
-- line in KOReader's dictionary popup (#32).
do
    local Tap = require("ch_tap")   -- the real lookup (tap's is stubbed above)
    local real_ui = plugin.ui
    local looked
    plugin.ui = { dictionary = { onLookupWord = function(_, text) looked = text end } }
    plugin.settings:set("chinese_text_pct", 150)
    Tap.lookupInKOReader(tap, "饕餮", { x = 1, y = 1, w = 2, h = 2 }, { context = { text = "饕餮" }, word = "饕餮" })
    local pending = Tap.pending_dict
    eq(looked, "饕餮", "looked up")
    eq(pending.chinese_pct, 150, "Chinese text size passed to the dictionary popup's line")
    plugin.settings:set("chinese_text_pct", nil)
    Tap.pending_dict = nil
    plugin.ui = real_ui
end
print("dictionary context size: ok")

-- A traditional character in a popup's MOE text (#50): the nested popup's
-- head lines lead with the simplified form, the tapped form beside it.
do
    plugin.settings:set("trad_heads", true)
    local p0 = root("", "鬢", "")
    local MOE = "耳旁的頭髮。如：「兩鬢斑白」。"
    p0.on_char_tap(p0, hitIn(MOE, "頭"))
    local nested = tap:stack()[2]
    eq(nested.title, "頭")
    eq(nested.blocks[1].word, "头"); eq(nested.blocks[1].trad, "頭")
    local found
    for _, b in ipairs(nested.blocks) do
        if b.trad == "頭髮" then found = b end
    end
    assert(found, "the word block 頭髮")
    eq(found.word, "头发")
    assert(found.head:find("头发 • 頭髮", 1, true), found.head)
    p0.on_outside()
    plugin.settings:set("trad_heads", nil)
    -- Headwords: as written • other form (#80): the tapped form leads.
    plugin.settings:set("head_forms", "written_other")
    p0 = root("", "鬢", "")
    p0.on_char_tap(p0, hitIn(MOE, "頭"))
    nested = tap:stack()[2]
    eq(nested.blocks[1].word, "頭"); eq(nested.blocks[1].trad, "头")
    found = nil
    for _, b in ipairs(nested.blocks) do
        if b.word == "頭髮" then found = b end
    end
    assert(found and found.head:find("頭髮 • 头发", 1, true), "the word block 頭髮 • 头发")
    p0.on_outside()
    plugin.settings:set("head_forms", "written")
    p0 = root("", "鬢", "")
    p0.on_char_tap(p0, hitIn(MOE, "頭"))
    nested = tap:stack()[2]
    eq(nested.blocks[1].word, "頭"); eq(nested.blocks[1].trad, nil)
    p0.on_outside()
    plugin.settings:set("head_forms", nil)
end
print("traditional taps in nested popups: ok")
