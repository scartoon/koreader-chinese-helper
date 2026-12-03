-- The one tap handler: a single tap inside the text opens the popup for the
-- nearest Chinese character (ch_area.lua), a tap on the pinyin drawn above
-- one opens its character's; every other tap is KOReader's.
--
-- One full-screen "tap" zone, like ReaderHighlight's readerhighlight_tap:
-- it overrides the page-turn, menu, footer and corner zones so it is asked
-- first, and returns false (the tap falls through to them, and the page
-- turns) only for a tap outside the text: margins, blank space after the
-- text, the rest of a short line, a line with no Han characters. A tap in
-- the text with no Han character within reach (in a run of Latin text) does
-- nothing. Links and highlights come earlier (registered before plugins) and
-- are also checked in the handler. A single tap in one of KOReader's tap
-- corners that has a Gesture Manager action bound is KOReader's (#95): that
-- is checked first. Then a tap in the edge band ("Edge pass-through width")
-- is always KOReader's, also before any hit testing. Nothing is registered
-- for hold, swipe or any other gesture, and nothing at all while "Tap characters for popup" is off or the
-- document is not reflowable (PDF, DjVu, CBZ: every tap is KOReader's).

local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template

local Area = require("ch_area")
local Components = require("ch_components")
local Context = require("ch_context")
local Edge = require("ch_edge")
local Model = require("ch_popup_model")
local Marks = require("ch_marks")
local Page = require("ch_page")
local Resolve = require("ch_resolve")
local Snippet = require("ch_snippet")
local Text = require("ch_text")

local Tap = {}
Tap.__index = Tap

local function Translate() return require("ch_translate") end

Tap.ZONE_ID = "chinesehelper_tap"
Tap.BUTTONS_PER_ROW = 4
-- Popups opened from popups (a character tapped in a popup's text, an Origin & Usage
-- view): at most this many shown at once, the first included.
Tap.MAX_DEPTH = 5

-- TextBoxWidget's bold markers (ch_popup.lua loads KOReader's widgets, so
-- only when a popup is shown).
local function bold()
    local Popup = require("ch_popup")
    return Popup.BOLD_START, Popup.BOLD_END
end

function Tap.new(plugin)
    return setmetatable({ plugin = plugin }, Tap)
end

function Tap:ui() return self.plugin.ui end

-- The book's font for the popup's Chinese text ({name=, path=, index=},
-- ch_bookfont.lua), or nil: the setting off, or not a crengine book. Looked
-- up for each popup, so a font changed in the menu applies to the next one.
function Tap:bookFont()
    if not self.plugin.settings:matchBookFont() then return nil end
    return require("ch_bookfont").resolve(self:ui(), function()
        return require("document/credocument"):engineInit()
    end)
end

function Tap:zone()
    return {
        id = Tap.ZONE_ID,
        ges = "tap",
        screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
        overrides = {
            "tap_top_left_corner",
            "tap_top_right_corner",
            "tap_left_bottom_corner",
            "tap_right_bottom_corner",
            "readerfooter_tap",
            "readerconfigmenu_ext_tap",
            "readerconfigmenu_tap",
            "readermenu_ext_tap",
            "readermenu_tap",
            "tap_forward",
            "tap_backward",
        },
        handler = function(ges) return self:onTap(ges) end,
    }
end

--[[--
Corner taps bound in Gesture Manager (#95). KOReader's four tap-corner
gestures, and the defaults their zones are built from (the Gestures plugin
builds them the same way: ratios of the screen in its current orientation).
A single tap in a corner zone with any action bound is KOReader's, whatever
is under it.
]]
Tap.CORNERS = {
    { ges = "tap_top_left_corner",     zone = "DTAP_ZONE_TOP_LEFT" },
    { ges = "tap_top_right_corner",    zone = "DTAP_ZONE_TOP_RIGHT" },
    { ges = "tap_left_bottom_corner",  zone = "DTAP_ZONE_BOTTOM_LEFT" },
    { ges = "tap_right_bottom_corner", zone = "DTAP_ZONE_BOTTOM_RIGHT" },
}

-- Is a Gesture Manager entry (a list of actions, as in gestures.lua) bound?
-- "settings" is the entry's options, not an action.
function Tap.isBound(actions)
    if type(actions) ~= "table" then return false end
    for k in pairs(actions) do
        if k ~= "settings" then return true end
    end
    return false
end

-- Is (x, y) inside zone `z` ({x=, y=, w=, h=}, ratios of a w x h screen)?
-- Edges included, as KOReader's Geom:contains has them.
function Tap.inZone(x, y, z, w, h)
    if type(z) ~= "table" or not x or not y then return false end
    local zx, zy, zw, zh = tonumber(z.x), tonumber(z.y), tonumber(z.w), tonumber(z.h)
    if not (zx and zy and zw and zh) then return false end
    local left, top = w * zx, h * zy
    return x >= left and x <= left + w * zw and y >= top and y <= top + h * zh
end

-- Gesture Manager's reader bindings (gesture name -> actions), read from the
-- Gestures plugin's loaded table on each tap so a change applies at once.
-- nil when the plugin is disabled or missing or the table isn't the shape
-- expected: then no corner is treated as bound (logged once).
function Tap:gestureBindings()
    local ui = self:ui()
    local gestures = ui and ui.gestures
    local bindings = type(gestures) == "table" and gestures.gestures
    if type(bindings) == "table" then return bindings end
    if not self.no_bindings_logged then
        self.no_bindings_logged = true
        logger.dbg("chinesehelper: no Gesture Manager bindings found; corner taps are not passed through")
    end
    return nil
end

-- The bound corner gesture whose zone has (x, y), or nil.
function Tap:boundCorner(pos)
    local bindings = self:gestureBindings()
    if not bindings then return nil end
    local defaults = rawget(_G, "G_defaults")
    if type(defaults) ~= "table" or not defaults.readSetting then return nil end
    local screen = Device.screen
    local w, h = screen:getWidth(), screen:getHeight()
    for _, corner in ipairs(Tap.CORNERS) do
        if Tap.isBound(bindings[corner.ges]) then
            local ok, zone = pcall(defaults.readSetting, defaults, corner.zone)
            if ok and Tap.inZone(pos.x, pos.y, zone, w, h) then return corner.ges end
        end
    end
    return nil
end

-- Register or unregister the zones to match the settings and the document.
function Tap:update()
    local ui = self:ui()
    if not ui or not ui.registerTouchZones or not Device:isTouchDevice() then return end
    local want = self.plugin.settings:popupEnabled() and self.plugin:isCompatibleDocument()
    if want and not self.registered then
        ui:registerTouchZones({ self:zone() })
        self.registered = true
    elseif not want and self.registered then
        ui:unRegisterTouchZones({ self:zone() })
        self.registered = false
    end
end

function Tap:tapIsOnLink(pos)
    local document = self:ui().document
    if not document or not document.getLinkFromPosition then return false end
    local ok, link = pcall(document.getLinkFromPosition, document, pos)
    return ok and link ~= nil and link ~= ""
end

-- Same test as ReaderHighlight:onTap.
function Tap:tapIsOnHighlight(pos)
    local view = self:ui().view
    local boxes = view and view.highlight and view.highlight.visible_boxes
    if not boxes or #boxes == 0 then return false end
    local page_pos = view:screenToPageTransform({ x = pos.x, y = pos.y })
    if not page_pos then return false end
    for _, box in ipairs(boxes) do
        local r = box.rect
        if r and r.x <= page_pos.x and r.y <= page_pos.y
                and r.x + r.w >= page_pos.x and r.y + r.h >= page_pos.y then
            return true
        end
    end
    return false
end

-- The edge band's width in pixels (0 when off), from the setting and the
-- DPI the screen reports. Read on every tap, so a change applies at once.
function Tap:edgeBand()
    local mm = self.plugin.settings:edgeMm()
    if mm <= 0 then return 0 end
    return Edge.px(mm, Device.screen:getDPI())
end

-- Is the tap within the edge band? Measured from the screen's edges in its
-- current orientation (getWidth/getHeight follow rotation, as do tap positions).
function Tap:inEdgeBand(pos)
    local band = self:edgeBand()
    if band <= 0 then return false end
    local screen = Device.screen
    return Edge.inBand(pos.x, pos.y, screen:getWidth(), screen:getHeight(), band)
end

function Tap:textHeight()
    local ok, size = pcall(function() return self:ui().document:getFontSize() end)
    return ok and tonumber(size) or nil
end

-- How far past a line's first and last character a tap still counts as in
-- the text (Area.PAD_MM), in pixels.
function Tap:pad()
    return Edge.px(Area.PAD_MM, Device.screen:getDPI())
end

--[[--
What a tap does (ch_area.lua): { outcome = "popup" | "swallow" | "pass",
hit= (for a popup: { char=, pos0=, pos1=, box= }), dist=, why=, chars= }.
Drawn pinyin counts as its character.
]]
function Tap:target(pos)
    local gloss = self.plugin.annotator:hitTest(pos.x, pos.y)
    if gloss and gloss.ws and gloss.we then
        return { outcome = "popup", dist = 0, why = "pinyin", chars = 0,
                 hit = { char = gloss.char, pos0 = gloss.ws, pos1 = gloss.we, box = gloss.box } }
    end
    local th = self:textHeight()
    return Context.tapTarget(self:ui().document, pos, {
        text_height = th, pad = self:pad(), em = th, screen_h = Device.screen:getHeight(),
    })
end

-- Log the tap's decision (and keep it for the Status screen): the point, the
-- outcome, the character chosen with its box and its distance from the tap,
-- why, how many characters were looked at, and the time taken.
function Tap:note(pos, r, ms)
    local hit = r.hit
    local box = hit and hit.box
    local text = string.format("(%d,%d) %s%s, %s, %d chars, %.1f ms", pos.x, pos.y, r.outcome,
        hit and string.format(" %s at %s, %.0f px from its glyph", tostring(hit.char),
            box and string.format("%d,%d", box.x, box.y) or "?", r.dist or 0) or "",
        r.why or "", r.chars or 0, ms)
    self.last_tap = text
    logger.dbg("chinesehelper: tap " .. text)
end

function Tap:onTap(ges)
    if not self.plugin.settings:popupEnabled() or not ges or not ges.pos then return false end
    -- A corner bound in Gesture Manager (#95): KOReader's, before anything else.
    local corner = self:boundCorner(ges.pos)
    if corner then
        self.last_tap = string.format("(%d,%d) pass, %s is bound in Gesture Manager", ges.pos.x, ges.pos.y, corner)
        return false
    end
    -- Then the edge band: those taps are KOReader's, at no extra cost.
    if self:inEdgeBand(ges.pos) then return false end
    local highlight = self:ui().highlight
    -- A tap while selecting text, or in highlight select mode, is ReaderHighlight's.
    if highlight and (highlight.hold_pos or highlight.select_mode) then return false end
    local t0 = time.monotonic()
    local pos = { x = ges.pos.x, y = ges.pos.y }
    local ok, r = pcall(self.target, self, pos)
    if not ok then
        logger.warn("chinesehelper: tap failed:", tostring(r))
        self:unmark()   -- no popup: no underline either
        return false
    end
    if r.outcome ~= "pass" and (self:tapIsOnLink(ges.pos) or self:tapIsOnHighlight(pos)) then
        r = { outcome = "pass", why = "link or highlight", chars = r.chars }
    end
    self:note(pos, r, time.to_ms(time.monotonic() - t0))
    if r.outcome == "pass" then return false end
    if r.outcome == "popup" then
        local shown, err = pcall(self.showPopup, self, r.hit)
        if not shown then
            logger.warn("chinesehelper: popup failed:", tostring(err))
            self:unmark()
        end
    end
    -- A popup, or a tap in the text with no Han character near enough
    -- ("swallow"): never a page turn.
    return true
end

--[[--
The resolver's view of the tapped character, computed on the page items the
annotation layer uses (so the popup cannot disagree with the pinyin drawn):
chosen reading (or nil), the deciding word (Model.matches' `decided`),
whether this occurrence has pinyin drawn above it, whether the reading
is only the uncertainty pair (Resolve.forPopup's `unsure`), and what
decided it (Resolve.forPopup's `source`), then the rank and whether the
reading is unusual, and the spoken tone drawn instead of the dictionary
reading (一 and 不, #37), or nil. The popup marks the dictionary reading.
]]
function Tap:resolve(hit, left, right)
    local data = self.plugin:readings()
    if not data then return nil end
    local settings = self.plugin.settings
    local special = self.plugin:special()
    local document = self:ui().document
    local items, i
    local ok, page_items = pcall(function() return self.plugin.annotator:pageItems() end)
    if ok and page_items then
        items = page_items
        i = Page.find(document, items, hit.pos0)
    end
    if not i then
        -- Not found among the page's items: resolve on the Han run around it.
        return self:resolveRun(left, hit.char, right)
    end
    local drawn = items[i].ws and self.plugin.annotator:drawnAt(i)
    local reading, decided, unsure, source, rank, unusual, path = Resolve.forPopup(data, items, i,
        settings:uncertainMode(), special, drawn and (drawn.dict or drawn.text))
    return reading, decided, drawn ~= nil, unsure, source, rank, unusual, drawn and drawn.dict and drawn.text, path
end

-- Tap:resolve on the Han run left .. char .. right alone (a character not on
-- the page's items, or in a popup's text): nothing is drawn above it.
function Tap:resolveRun(left, char, right)
    local data = self.plugin:readings()
    if not data then return nil end
    local items = {}
    for _, c in ipairs(left) do items[#items + 1] = { text = c, joined = #items > 0 } end
    items[#items + 1] = { text = char, joined = #items > 0 }
    local i = #items
    for _, c in ipairs(right) do items[#items + 1] = { text = c, joined = true } end
    local reading, decided, unsure, source, rank, unusual, path = Resolve.forPopup(data, items, i,
        self.plugin.settings:uncertainMode(), self.plugin:special(), nil)
    return reading, decided, false, unsure, source, rank, unusual, nil, path
end

-- Rows from the fallback dictionaries for the candidate words CC-CEDICT has
-- no row for: each source in priority order, one source per word. Second
-- value: MOE's rows for the candidates it shows Always (main.lua
-- alwaysTexts), from the same query to its file.
function Tap:fallbackRows(texts, rows)
    local always = self.plugin.alwaysTexts and self.plugin:alwaysTexts(texts) or nil
    local out, always_rows = self.plugin:fallbackLookup(Model.uncovered(texts, rows), nil, always)
    return out, always_rows or {}
end

--[[--
Look `text` up in KOReader's dictionaries.
  opts.context   the page text around the tap (Tap:context), shown at the top
                 of the dictionary popup with opts.word marked (Snippet.select)
  opts.on_close  called when that dictionary popup closes
]]
function Tap:lookupInKOReader(text, box, opts)
    local dictionary = self:ui().dictionary
    if not dictionary then return end
    opts = opts or {}
    local boxes = box and { box } or nil
    Tap.installDictHook()
    -- The hook recognises the popup of this lookup by its boxes table, which
    -- ReaderDictionary hands on unchanged: lookups from inside a dictionary
    -- popup (or anywhere else) never get the line.
    Tap.pending_dict = (opts.context and boxes) and { boxes = boxes, context = opts.context, word = opts.word,
                                                         chinese_pct = self.plugin.settings:chineseTextPercent() } or nil
    dictionary:onLookupWord(text, false, boxes, nil, nil, opts.on_close)
end

-- Wrap DictQuickLookup:init once, so the popup of a lookup made from our
-- popup (Tap.pending_dict) gets the context line under its title.
function Tap.installDictHook()
    local ok, DictQuickLookup = pcall(require, "ui/widget/dictquicklookup")
    if not ok or not DictQuickLookup or DictQuickLookup._chinesehelper_init then return end
    local init = DictQuickLookup.init
    DictQuickLookup._chinesehelper_init = init
    DictQuickLookup.init = function(dql, ...)
        init(dql, ...)
        local pending = Tap.pending_dict
        if pending and dql.word_boxes ~= nil and dql.word_boxes == pending.boxes then
            Tap.pending_dict = nil
            local ok2, err = pcall(require("ch_popup").addContextToDict, dql, pending.context, pending.word,
                pending.chinese_pct)
            if not ok2 then logger.warn("chinesehelper: context line in dictionary failed:", tostring(err)) end
        end
    end
end

-- The page text around the tap for the context line: { chars=, index= }, or
-- nil (setting off, or the page cannot be read).
function Tap:context(hit)
    if not self.plugin.settings:contextEnabled() then return nil end
    local t0 = time.monotonic()
    local ok, chars, index = pcall(function()
        local document = self:ui().document
        local view = self:ui().view
        local bounds = Snippet.pageBounds(document, view ~= nil and view.view_mode == "scroll")
        return Snippet.pageText(document, hit, bounds)
    end)
    if not ok then
        logger.warn("chinesehelper: context failed:", tostring(chars))
        return nil
    end
    logger.dbg(string.format("chinesehelper: context %s in %.1f ms", chars and (#chars .. " chars") or "none",
        time.to_ms(time.monotonic() - t0)))
    return chars and { chars = chars, index = index } or nil
end

-- The underline under the tapped character on the page. Each mark has an
-- id, so a late close (of a popup already replaced) leaves a newer one alone.
function Tap:mark(hit)
    if not self.plugin.settings:underlineEnabled() or not hit.box then
        self:unmark()
        return nil
    end
    self.mark_id = (self.mark_id or 0) + 1
    self.plugin.annotator:setMark(hit.box)
    return self.mark_id
end

function Tap:unmark(id)
    if id and id ~= self.mark_id then return end
    self.plugin.annotator:setMark(nil)
end

-- The sentence button's row (ch_translate.lua), or nil while Wi-Fi is not
-- connected. The sentence is only looked for when the button is pressed.
function Tap:sentenceRow(hit, close)
    local Sentence = require("ch_sentence")
    local document = self:ui().document
    return self:translateRow(function()
        local t0 = time.monotonic()
        local ok2, s = pcall(Sentence.find, document, hit)
        if not ok2 then logger.warn("chinesehelper: sentence failed:", tostring(s)) end
        s = ok2 and s or { text = hit.char }
        logger.dbg(string.format("chinesehelper: sentence of %d bytes%s%s in %.1f ms", #s.text,
            s.pos0 and "" or " (no positions)", s.capped and " (capped)" or "",
            time.to_ms(time.monotonic() - t0)))
        return s
    end, close)
end

-- The Translate button's row for a sentence (function returning it, called
-- on press), or nil.
function Tap:translateRow(sentence, close)
    local t0 = time.monotonic()
    local ok, row, mode = pcall(function()
        return Translate().row{
            ui = self:ui(),
            network = require("ui/network/manager"),
            close = close,
            logger = logger,
            sentence = sentence,
        }
    end)
    if not ok then
        logger.warn("chinesehelper: sentence button failed:", tostring(row))
        return nil
    end
    logger.dbg(string.format("chinesehelper: sentence button %s in %.2f ms", tostring(mode or "hidden"),
        time.to_ms(time.monotonic() - t0)))
    return row
end

-- CBDB's rows for a tap's candidate words when its mode is Always (#88):
-- every row for them, covered ones (words CC-CEDICT has) included; {}
-- otherwise. One query to CBDB's file.
function Tap:cbdbAlways(texts)
    local settings = self.plugin.settings
    if not (settings.cbdbMode and settings:cbdbMode() == "always") then return {} end
    local db = self.plugin:sourceDb("cbdb")
    if not (db and db.fallbackAll) then return {} end
    local words = {}
    for _, t in ipairs(texts) do
        if #Text.chars(t) > 1 then words[#words + 1] = t end
    end
    local rows = db:fallbackAll(words)
    for _, row in ipairs(rows) do row.source = "cbdb" end
    return rows
end

-- Keep only the rows of `list` that are not CBDB's or whose word `fits`.
local function keepFitting(list, fits)
    local keep = {}
    for _, row in ipairs(list) do
        if row.source ~= "cbdb" or fits[row.simp] or fits[row.trad] then keep[#keep + 1] = row end
    end
    for k = 1, math.max(#list, #keep) do list[k] = keep[k] end
end

-- CBDB's rows (#87) after the other fallback rows of a tap, and its Always
-- rows (#88, Tap:cbdbAlways): its people and office titles only where the
-- word does not cut through a word of the segmentation's path (Resolve.fits:
-- 卫将军 in 骁卫将军 is not shown), and its book titles only when the tapped
-- run is exactly a title in 《》 (Text.bookTitle; edges as Context.around
-- gives them), added to `always` in Always mode, to `rows` otherwise. Both
-- lists are changed in place.
function Tap:cbdbRows(rows, cands, left, char, right, edges, always)
    local settings = self.plugin.settings
    if not (settings.cbdbMode and settings:cbdbMode() ~= "off") then return end
    always = always or {}
    local has = false
    for _, list in ipairs({ rows, always }) do
        for _, row in ipairs(list) do if row.source == "cbdb" then has = true end end
    end
    if has then
        local fits = {}
        local data = self.plugin:readings()
        local items = {}
        for _, c in ipairs(left) do items[#items + 1] = { text = c, joined = #items > 0 } end
        items[#items + 1] = { text = char, joined = #items > 0 }
        local i = #items
        for _, c in ipairs(right) do items[#items + 1] = { text = c, joined = true } end
        for _, c in ipairs(cands) do
            local a = i + c.start
            fits[c.text] = c.len == 1 or not data or Resolve.fits(data, items, a, a + c.len - 1)
        end
        keepFitting(rows, fits)
        keepFitting(always, fits)
    end
    local title = edges and Text.bookTitle(left, char, right, edges.before, edges.after)
    local cbdb = title and self.plugin:sourceDb("cbdb")
    if cbdb and cbdb.cbdbBooks then
        local into = settings:cbdbMode() == "always" and always or rows
        for _, row in ipairs(cbdb:cbdbBooks(title)) do into[#into + 1] = row end
    end
end

-- The lookup for `char` with the Han run around it: { cands=, rows=,
-- matches=, chosen= }. resolve() -> chosen, decided, annotated, unsure, source.
-- edges: the characters just outside the run ({ before=, after= },
-- Context.around), or nil.
function Tap:lookup(db, char, left, right, resolve, edges)
    local cands, texts = Text.candidates(left, char, right)
    local rows = db:lookup(texts)
    local fallback, always = self:fallbackRows(texts, rows)
    for _, row in ipairs(fallback) do rows[#rows + 1] = row end
    local cbdb = self:cbdbAlways(texts)
    self:cbdbRows(rows, cands, left, char, right, edges, cbdb)
    -- Each dictionary's own text, or the simplified text (#48).
    local simplified = self.plugin.settings:dictText() == "simplified"
    Model.chooseText(rows, simplified)
    Model.chooseText(always, simplified)
    Model.chooseText(cbdb, simplified)
    local chosen, decided, annotated, unsure, source, rank, unusual, spoken, path = resolve()
    local data = self.plugin:readings()
    if data then data:prefetch(texts) end
    local matches = Model.matches{
        cands = cands, rows = rows, chosen = chosen, annotated = annotated, decided = decided,
        unsure = unsure, source = source, order = self.plugin.settings:fallbackOrder(), always = always, path = path,
        cbdb = cbdb,
        default = data and select(2, data:char(char)) or nil,
        wordReading = data and function(word) return Resolve.wordReading(data, word) end,
    }
    return { cands = cands, rows = rows, matches = matches, chosen = chosen, annotated = annotated,
             rank = rank, unusual = unusual, spoken = spoken }
end

function Tap:showPopup(hit)
    local t0 = time.monotonic()
    local db = self:openDb()
    if not db then return end
    -- A tap on the page starts afresh: any popups still shown go.
    self:closeAll()
    local document = self:ui().document
    local left, right, edges = Context.around(document, hit)
    local found = self:lookup(db, hit.char, left, right, function() return self:resolve(hit, left, right) end,
        edges)
    self:present{
        db = db, char = hit.char, box = hit.box, cands = found.cands, rows = found.rows, matches = found.matches,
        annotated = found.annotated, context = self:context(hit), mark = self:mark(hit),
        sentence = function(close) return self:sentenceRow(hit, close) end,
        reading = { chosen = found.chosen, rank = found.rank, unusual = found.unusual },
        spoken = found.spoken,
    }
    logger.dbg(string.format("chinesehelper: %s [%s|%s] reading %s, %d matches in %.1f ms",
        hit.char, table.concat(left, ""), table.concat(right, ""), tostring(found.chosen), #found.matches,
        time.to_ms(time.monotonic() - t0)))
end

--[[--
A Han character tapped in a popup's text (`layer`, a Popup; hit: Popup:charAt):
its own popup in place of `layer` (#82: `layer` is hidden until the new one
closes), looked up like a tap in the book (the character and every word
around it that contains it, in that text), with that text's sentence
(Sentence.inText) as its context line, and no Translate button (only the
popup from the page has one). The character is underlined in `layer` while
the new popup is open, so a KOReader dictionary popup opened from the new
one's word buttons shows `layer` again with the line (Tap:present).
A tap on a CC-CEDICT cross-reference (hit.span, #62: "variant of 賢慧|贤慧
xiánhuì") looks up the word it names instead, its entry first, with the
reading the reference gives first.
]]
function Tap:openNested(layer, hit)
    if #self:stack() >= Tap.MAX_DEPTH then
        UIManager:show(InfoMessage:new{
            text = T(_("At most %1 popups at once: go back first."), Tap.MAX_DEPTH), timeout = 2 })
        return
    end
    local db = self:openDb()
    if not db then return end
    local t0 = time.monotonic()
    local Sentence = require("ch_sentence")
    local chars, i = hit.chars, hit.index
    local char = hit.char
    local left = Text.hanSuffix(table.concat(chars, "", 1, i - 1))
    local right = Text.hanPrefix(table.concat(chars, "", i + 1))
    local edges = { before = Text.edgeBefore(table.concat(chars, "", 1, i - 1), left),
                    after = Text.edgeAfter(table.concat(chars, "", i + 1), right) }
    local span = hit.span
    if span then
        -- A cross-reference (#62): the word it names, whichever of its forms
        -- or its pinyin was tapped; only that word and the words inside it.
        local word = Text.chars(span.word)
        local at = Model.spanOffset(span, i)
        char = word[at]
        left, right, edges = {}, {}, nil
        for k = 1, at - 1 do left[#left + 1] = word[k] end
        for k = at + 1, #word do right[#right + 1] = word[k] end
    end
    local sentence = Sentence.inText(chars, i) or { text = char, from = i, to = i }
    local context
    if self.plugin.settings:contextEnabled() then
        context = { chars = Snippet.chars(sentence.text, "\n"), index = i - sentence.from + 1 }
    end
    local found = self:lookup(db, char, left, right, function() return self:resolveRun(left, char, right) end,
        edges)
    if span then Model.spanFirst(found.matches, span) end
    -- (Also kept while KOReader's dictionary popup is shown instead: its
    -- close takes it away, Tap:present.)
    layer:setMark(hit)
    self:present{
        db = db, char = char, box = hit.rect, cands = found.cands, rows = found.rows, matches = found.matches,
        annotated = false, context = context, parent = layer,
        -- The word's popup: titled with it, and nothing of the character's
        -- own (components, rank, Classical entries) above its entry.
        word = span and #left + #right > 0 and span.word or nil,
    }
    logger.dbg(string.format("chinesehelper: nested %s [%s|%s] depth %d, sentence %q, %d matches in %.1f ms",
        char, table.concat(left, ""), table.concat(right, ""), #self:stack(), sentence.text,
        #found.matches, time.to_ms(time.monotonic() - t0)))
end

function Tap:openDb()
    local db, err = self.plugin:db()
    if not db then
        UIManager:show(InfoMessage:new{
            text = T(_("Chinese helper: dictionary not available (%1)."), tostring(err)), timeout = 4 })
    end
    return db
end

-- The components to show for `char` (ch_components.lua), or nil.
function Tap:components(db, char, cands, rows)
    if not self.plugin.settings:componentsEnabled() then return nil end
    local ok, c, via, changes = pcall(Components.resolve, char,
        function(list) return db:components(list) end, cands, rows)
    if not ok then
        logger.warn("chinesehelper: components failed:", tostring(c))
        return nil
    end
    if not c then return nil end
    return { c = c, via = via, changes = changes }
end

-- The idiom information for the matches of two or more characters
-- (main.lua idiomLookup), attached to them (Model.attachIdioms).
function Tap:attachIdioms(matches)
    local words = {}
    for _, m in ipairs(matches) do
        if m.len and m.len > 1 then words[#words + 1] = m.word end
    end
    if #words == 0 or not self.plugin.idiomLookup then return end
    local ok, idioms = pcall(self.plugin.idiomLookup, self.plugin, words)
    if not ok then
        logger.warn("chinesehelper: idioms failed:", tostring(idioms))
        return
    end
    Model.attachIdioms(matches, idioms)
end

Tap.CHUCHU_SOURCES = { idioms = "教育部《成语典》", xinhua = "新华成语" }

--[[--
The stack of popups (first: the one opened from the page). Each is a
Popup; one opened from another's text or Origin & Usage button takes its
place on the screen (#82): only the top one is drawn, the ones below are
hidden (Popup:setHidden), not closed. Closing the top one (its Close, or
the Back key) shows the one below again as it was; a tap outside or a
Translate closes them all.
]]
function Tap:stack()
    self.layers = self.layers or {}
    return self.layers
end

-- A popup's frame on the screen, or nil.
local function regionOf(p)
    if p.region then return p:region() end
    return p.frame and p.frame.dimen
end

-- One refresh over both popups' frames (the one going and the one coming),
-- flashing when either is tall, so no ghost is left on e-ink (#82).
local function refreshSwap(a, b)
    local ra, rb = regionOf(a), regionOf(b)
    local region = ra and rb and ra:combine(rb) or ra or rb
    if not region then return end
    local mode = (a.tall or b.tall) and "flashpartial" or "ui"
    UIManager:setDirty("all", function() return mode, region end)
end

-- Put `popup` on the stack and on the screen, in place of the popup below
-- it (#82), which is hidden, not closed.
function Tap:push(popup)
    local stack = self:stack()
    local below = stack[#stack]
    stack[#stack + 1] = popup
    if below then
        below:setHidden(true)
        refreshSwap(below, popup)
    end
    UIManager:show(popup)
end

-- The headwords of the popups on the stack, first popup first: a nested
-- popup's breadcrumb (#82).
function Tap:crumbs()
    local out = {}
    for _, p in ipairs(self:stack()) do out[#out + 1] = p.headword or p.title end
    return out
end

-- `popup` has closed (however it closed): out of the stack.
function Tap:forget(popup)
    local stack = self:stack()
    for k = #stack, 1, -1 do
        if stack[k] == popup then table.remove(stack, k) end
    end
end

-- Close the top popup and show the one below again, its character no
-- longer underlined. keep_mark: leave the line (a dictionary popup opened
-- from the closed one sits on it now; see Tap:present).
function Tap:back(popup, keep_mark)
    local stack = self:stack()
    if stack[#stack] ~= popup then
        popup:onClose()
        return
    end
    local below = stack[#stack - 1]
    if not below then
        popup:onClose()
        return
    end
    -- The one below comes back as it was (#82), in one refresh over both.
    below:setHidden(false)
    if not keep_mark then below:setMark(nil) end
    local ra, rb = regionOf(popup), regionOf(below)
    popup:onClose(ra and rb and ra:combine(rb) or ra or rb, popup.tall or below.tall)   -- (forgets it)
end

-- Close every popup in the stack, with one refresh over all of them.
function Tap:closeAll()
    local stack = self:stack()
    if #stack == 0 then return end
    local region, tall
    for _, p in ipairs(stack) do
        local r = regionOf(p)
        if r then region = region and region:combine(r) or r:copy() end
        tall = tall or p.tall
    end
    for k = #stack, 2, -1 do UIManager:close(stack[k]) end
    stack[1]:onClose(region, tall)
    self.layers = {}
end

-- An idiom's Origin & Usage view: a full-height popup on the stack, its text in the
-- larger Chinese size; a character tapped in it opens its own popup.
function Tap:showChuchu(word, source, text, parent)
    if #self:stack() >= Tap.MAX_DEPTH then
        UIManager:show(InfoMessage:new{
            text = T(_("At most %1 popups at once: go back first."), Tap.MAX_DEPTH), timeout = 2 })
        return
    end
    local Popup = require("ch_popup")
    local view
    view = Popup:new{
        title = T("%1 · %2 · %3", word, Model.ORIGIN, Tap.CHUCHU_SOURCES[source] or source),
        headword = word,
        crumbs = self:crumbs(),
        blocks = { { source = source, lines = { text }, large = true, nolabel = true } },
        labels = Model.SOURCE_LABELS, label_mode = "none",
        full = true,
        buttons = { { { text = _("Close"), callback = function() self:back(view) end } } },
        text_px = parent and parent.text_px,
        chinese_pct = self.plugin.settings:chineseTextPercent(),
        book_font = self:bookFont(),
        on_char_tap = function(p, hit) self:openNested(p, hit) end,
        on_outside = function() self:closeAll() end,
        on_back = function() self:back(view) end,
        on_close = function() self:forget(view) end,
    }
    self:push(view)
end

--[[--
Show the popup. Returns it, or nil (straight to KOReader's dictionaries).
  args.db, args.char, args.box      the database, the character, its screen box (or nil)
  args.cands, args.rows             Text.candidates and the rows looked up for them
  args.matches                      Model.matches
  args.annotated                    pinyin drawn above this occurrence
  args.context                      the text around the tap (Tap:context), or nil
  args.mark                         the page underline's id (Tap:mark), or nil
  args.sentence                     function(close) -> the sentence button's row (or nil);
                                    ignored for a nested popup (only the first has one)
  args.parent                       the popup whose text was tapped, or nil (the page)
  args.reading                      { chosen=, rank=, unusual= } at the tapped position, for
                                    the reading-mark buttons (page taps only), or nil
  args.word                         a cross-reference's word (#62): the popup's title, and no
                                    components, rank or Classical entries for args.char
  args.spoken                       the spoken tone drawn above 一 or 不 when it is not the
                                    dictionary's (#37), or nil
]]
function Tap:present(args)
    local comp = not args.word and self:components(args.db, args.char, args.cands, args.rows) or nil
    local parent = args.parent
    local popup
    -- KOReader's dictionary popup, opened from this tap: keeps the underline
    -- on the tapped character (on the page, or in the popup below) until it
    -- closes.
    local function unmark()
        if parent then
            parent:setMark(nil)
        elseif args.mark then
            self:unmark(args.mark)
        end
    end
    local function lookup(text, word)
        self:lookupInKOReader(text, args.box, { context = args.context, word = word, on_close = unmark })
    end
    if #args.matches == 0 and not comp then
        -- No dictionary (CC-CEDICT or a fallback dictionary) has the
        -- character or any word around it: straight to KOReader's dictionaries.
        lookup(args.word or args.char)
        return nil
    end
    local Popup = require("ch_popup")
    local b0, b1 = bold()
    local keep_mark = false
    local close_all = function() self:closeAll() end
    self:attachIdioms(args.matches)
    local settings = self.plugin.settings
    -- The tapped character's frequency rank, on its own entry (#17).
    local rank_text
    if settings:charRankEnabled() and not args.word then
        local data = self.plugin:readings()
        if data then rank_text = Model.rankText(data:rankInfo(args.char)) end
    end
    local block = comp and Components.block(comp.c, b0, b1, comp.via, comp.changes)
    local has_classical = args.db and args.db.hasClassical and args.db:hasClassical()
    -- The popup's blocks, built again when Classical mode is switched (#53).
    local function makeBlocks()
        local trad = settings:headForms()   -- "Headwords" (#80)
        local blocks = Model.blocks(args.matches, args.char, args.annotated, b0, b1, trad)
        local rank_placed = Model.markRank(blocks, args.matches, rank_text)
        Model.markSpoken(blocks, args.matches, args.spoken)
        local first = args.matches[1]
        local own = (first and first.len == 1) and 2 or 1
        local own_block = own == 2 and blocks[1] or nil
        -- The character's group: its own entry and its MOE Always entry ...
        local at = own
        if at == 2 then
            while blocks[at] and blocks[at].always do at = at + 1 end
        end
        if block then
            -- ... then the components block, below them.
            table.insert(blocks, at, block)
            at = at + 1
        end
        -- Words first (#71): the group goes below the words' entries.
        if settings:wordsFirst() then Model.wordsFirst(blocks, at - 1) end
        if has_classical and settings:classicalEnabled() and not args.word then
            -- Classical mode (#53, #56): the Classical entries first, in full,
            -- above everything else; the rank moves up onto the first of them.
            local cl = Model.classicalBlocks(args.db:classical(args.char), args.char,
                Model.tradPick(args.cands, args.rows), b0, b1, trad)
            if #cl > 0 then
                if rank_placed then own_block.rank = nil end
                rank_placed = false
            end
            -- #67: then the Classical entries of the words around it.
            local mw = {}
            for _, m in ipairs(args.matches) do mw[#mw + 1] = m.word end
            for _, b in ipairs(Model.classicalWordBlocks(args.db:classicalWords(mw), args.matches, b0, b1, trad)) do
                cl[#cl + 1] = b
            end
            for k, b in ipairs(cl) do table.insert(blocks, k, b) end
        end
        Model.chineseLast(blocks)
        -- No entry of its own, or Classical entries first: the rank goes
        -- above the first block.
        if rank_text and not rank_placed and blocks[1] then blocks[1].rank = rank_text end
        return blocks
    end
    local blocks = makeBlocks()
    local words = {}
    -- The word lookup buttons and the Origin & Usage buttons are opt-in
    -- (#96), off when first installed.
    for _, m in ipairs(settings:lookupButtonsEnabled() and args.matches or {}) do
        local word = m.word
        words[#words + 1] = {
            text = word,
            callback = function()
                -- This popup goes (the ones below stay); the dictionary's
                -- popup takes its place.
                keep_mark = true
                if parent then self:back(popup, true) else self:closeAll() end
                lookup(word, { text = word, start = m.start })
            end,
        }
    end
    for _, c in ipairs(settings:originButtonsEnabled() and Model.chuchu(args.matches) or {}) do
        words[#words + 1] = { text = c.text, callback = function() self:showChuchu(c.word, c.source, c.view, popup) end }
    end
    -- Buttons: the character, the words around it and Origin & Usage in rows
    -- (none when both are off: no row at all, Text.rows of nothing), then the
    -- sentence row (Translate), then Close on a row of its own, always the
    -- last. The components block has none of its own.
    local button_rows = Text.rows(words, Tap.BUTTONS_PER_ROW)
    local sentence_row = not parent and args.sentence and args.sentence(close_all)
    if sentence_row then button_rows[#button_rows + 1] = sentence_row end
    -- Close: a popup opened from another closes alone (as the Back key);
    -- the first closes and takes the page underline with it.
    local close = function() if parent then self:back(popup) else self:closeAll() end end
    button_rows[#button_rows + 1] = { { text = _("Close"), callback = close } }
    -- The title bar's buttons (first popup only): 文言 Mode (Classical mode, #53),
    -- then the reading-mark buttons (#26).
    local function titleButtons()
        if parent then return nil end
        local list = {}
        if has_classical then
            list[1] = {
                text = settings:classicalEnabled() and (Tap.CLASSICAL_BUTTON .. " " .. Marks.CHECK) or Tap.CLASSICAL_BUTTON,
                callback = function()
                    settings:set("classical_mode", not settings:classicalEnabled())
                    popup.blocks = makeBlocks()
                    popup:setMarkButtons(titleButtons())
                end,
            }
        end
        local marks = args.reading and self:markButtons(args.char, args.reading, function() return popup end,
            titleButtons)
        for _, m in ipairs(marks or {}) do list[#list + 1] = m end
        return #list > 0 and list or nil
    end
    local font_size = self:textHeight()
    -- A nested popup takes its parent's place (#82), placed like the first:
    -- away from the character tapped on the page.
    local anchor = args.box
    if parent then anchor = (self:stack()[1] or {}).anchor end
    popup = Popup:new{
        title = args.word or args.char,
        headword = args.word or args.char,
        -- Nested (#82): titled with the path to it, "崇 › 莞".
        crumbs = parent and self:crumbs() or nil,
        blocks = blocks,
        labels = Model.SOURCE_LABELS, label_mode = self.plugin.settings:labelMode(),
        context = args.context,
        -- However it closes (tap outside, Close, Back key, Translate): out of the
        -- stack, and the underline below it goes, unless a word button
        -- opened a dictionary popup.
        on_close = function()
            self:forget(popup)
            if not keep_mark and not parent and args.mark then self:unmark(args.mark) end
        end,
        on_char_tap = function(p, hit) self:openNested(p, hit) end,
        on_outside = close_all,
        on_back = close,
        buttons = button_rows,
        anchor = anchor,
        text_px = font_size and math.floor(font_size * self.plugin.settings:popupTextPercent() / 100 + 0.5),
        chinese_pct = self.plugin.settings:chineseTextPercent(),
        collapse_lines = self.plugin.settings:collapseLines(),
        book_font = self:bookFont(),
        mark_buttons = titleButtons(),
    }
    self:push(popup)
    return popup
end

--[[--
The reading-mark buttons (#26) for `char` at the tapped position: one per
reading of reading.chosen (two for the uncertainty pair), or nil. A tap
saves the mark, rebuilds the page's pinyin at once and gives the popup its
new labels; the page and the popup repaint together, the popup on top.
get_popup: returns the popup (built after the buttons); refresh (optional):
returns the title bar's whole button list after a mark changes.
]]
Tap.CLASSICAL_BUTTON = "文言 Mode"

function Tap:markButtons(char, reading, get_popup, refresh)
    if not reading.chosen or reading.chosen == "" then return nil end
    -- With tone marks on the page (#94), the buttons are about the tone.
    local list = self.plugin.settings:tonesShown() and self.plugin.toneMarks or self.plugin.marks
    if not list then return nil end
    local ok, marks = pcall(list, self.plugin)
    if not ok or not marks then return nil end
    local threshold = self.plugin.settings:threshold()
    local rank = reading.rank
    local by_rule = reading.unusual and true or (rank == 0 or (rank ~= nil and rank > threshold))
    local out = {}
    for r in reading.chosen:gmatch("[^/]+") do
        local spec = marks:button(char, r, by_rule)
        out[#out + 1] = {
            text = spec.text,
            callback = function()
                local changed, err = marks:set(char, r, spec.next)
                if changed == nil then
                    UIManager:show(InfoMessage:new{ text = T(_("Could not save the mark: %1"), tostring(err)) })
                    return
                end
                self.plugin.annotator:refreshPage()
                local popup = get_popup()
                if popup then
                    popup:setMarkButtons(refresh and refresh() or self:markButtons(char, reading, get_popup))
                end
            end,
        }
    end
    return out
end

return Tap
