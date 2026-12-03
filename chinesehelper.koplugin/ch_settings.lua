-- Settings and their defaults (pure Lua: the settings store is passed in, so
-- it is tested offline). Everything is global (G_reader_settings); nothing is
-- stored per book.

local Settings = {}
Settings.__index = Settings

Settings.PREFIX = "chinesehelper_"

-- 0 is All (learner mode): every character, whatever its rank.
Settings.THRESHOLDS = { 0, 500, 1000, 1500, 2500, 3500, 5000, 7000 }
Settings.ALL = 0
Settings.SIZES = { 35, 40, 45, 50, 55 }            -- pinyin size, % of the book's text size
Settings.POPUP_SIZES = { 40, 50, 60, 70, 80, 90, 100, 110, 120 }  -- popup text size (10% steps since #81), % of the book's text size
Settings.CHINESE_SIZES = { 100, 115, 130, 150, 175 } -- Chinese text in the popup, % of the popup text size

Settings.UNCERTAIN_BOTH = "both"
-- "Spoken tones for 一 and 不" (#37): in learner mode (All characters),
-- always, or never.
Settings.SPOKEN_LEARNER, Settings.SPOKEN_ALWAYS, Settings.SPOKEN_NEVER = "learner", "always", "never"

function Settings:spokenTonesMode()
    local mode = self:get("spoken_tones")
    if mode ~= Settings.SPOKEN_ALWAYS and mode ~= Settings.SPOKEN_NEVER then mode = Settings.SPOKEN_LEARNER end
    return mode
end

-- Are 一 and 不 drawn with their spoken tones now?
function Settings:spokenTones()
    local mode = self:spokenTonesMode()
    if mode == Settings.SPOKEN_ALWAYS then return true end
    if mode == Settings.SPOKEN_NEVER then return false end
    return self:threshold() == Settings.ALL
end

Settings.UNCERTAIN_BEST = "best"
Settings.UNCERTAIN_SKIP = "skip"

Settings.DEFAULTS = {
    pinyin_enabled = false,   -- "Show pinyin": annotations on (pinyin or tone marks, #94)
    annotation_style = "pinyin", -- what is drawn when on: "pinyin" or "tones" (#94)
    tone_marks_mode = true,   -- "Tone marks mode" (#94): off, the plugin is as before 2.31.0
    popup_enabled = true,     -- "Tap characters for popup"
    threshold = 3500,
    size_pct = 40,
    uncertain = "both",
    spoken_tones = "learner", -- "Spoken tones for 一 and 不": "learner", "always", "never"
    special = true,
    special_style = "bold",   -- not in the menu: "bold", "underline" or "none"
    fallback_wikt = true,     -- fallback dictionaries, for words CC-CEDICT lacks
    fallback_wp = true,
    fallback_cbdb = true,     -- (CBDB, MOE, Moegirlpedia: only when the user
    fallback_moe = true,      -- has installed their files)
    fallback_moegirl = true,
    fallback_idioms = true,   -- 成語典 and Xinhua idioms: also the short line
    fallback_xinhua = true,   -- and Origin & Usage view of idioms CC-CEDICT has
    -- The dictionaries' order after CC-CEDICT, comma-separated (the menu's
    -- Order item). Sources left out keep their default place after the ones named.
    -- CBDB first since 2.29.0 (#88); a saved order gets it moved to the
    -- front once (Settings:cbdbFirstOnce).
    fallback_order = "cbdb,wikt,moe,idioms,xinhua,wp,moegirl",
    -- CBDB (#88): "off", "fallback" (only words CC-CEDICT lacks) or "always"
    -- (also under CC-CEDICT's entry for a word it has). fallback_cbdb off
    -- overrides it.
    cbdb_mode = "always",
    -- MOE 重編國語辭典, for single characters and for words: "off", "fallback"
    -- (only what CC-CEDICT lacks) or "always" (also what it has, collapsed;
    -- needs a MOE file rebuilt with covered rows). fallback_moe off overrides both.
    -- Both default to Fallback (characters were Always in 2.5.0-2.5.2, #24); a
    -- mode chosen in the menu is stored and kept.
    moe_chars = "fallback",
    moe_words = "fallback",
    collapse_lines = 2,       -- "Collapse long entries": 1, 2 or 3 lines, 0 = never
    labels = "all",           -- source labels: "all" or "none" (an old "fallback" reads as "all")
    edge_mm = 5,              -- "Edge pass-through width": 0 (off), 2.5, 5, 7.5 or 10 mm
    popup_text_pct = 60,      -- 38 px on a Boox Go 7 with 64 px book text (the old popups used 43 px)
    chinese_text_pct = 130,   -- "Chinese text size": MOE, 成語典, Xinhua and Moegirlpedia text, and the Origin & Usage view
    components = true,        -- "Show character components" in single-character popups
    words_first = true,       -- "Words first" (#71): the words' entries above the tapped character's
    char_rank = true,         -- "Show character frequency rank": 字频 N on the tapped character's entry
    lookup_buttons = false,   -- "Show dictionary lookup buttons" (#96): a button per word for KOReader's lookup
    origin_buttons = false,   -- "Show 成语 Origin & Usage buttons" (#96)
    -- "Headwords" (#80): "simp_trad" (头发 • 頭髮 for any tap, #47, #73),
    -- "written_other" (the form the text uses first), "written" (that form
    -- alone) or "simp". Unset, a saved trad_heads = false (the old "Show
    -- traditional in headwords" off) reads as "simp" (Settings:headForms).
    head_forms = "simp_trad",
    dict_text = "original",   -- "Dictionary text": "original" (as each source writes it) or "simplified" (#48)
    rank_source = "bundled",  -- "Frequency ranks": "bundled" (wordfreq) or "books" (the reader's own file, #42)
    popup_context = true,     -- "Show the text around the character in the popup"
    page_underline = true,    -- "Underline the tapped character on the page"
    match_book_font = true,   -- "Try to match the book's font": Chinese text in the popup in the book's font
    classical_mode = false,   -- "Classical mode" (#53, #56): the Classical dictionary's entry first, in full
}

-- store: G_reader_settings (readSetting, saveSetting, flush), or nil.
function Settings.new(store)
    return setmetatable({ store = store }, Settings)
end

function Settings:get(key)
    local value = self.store and self.store:readSetting(Settings.PREFIX .. key)
    if value == nil then return Settings.DEFAULTS[key] end
    return value
end

-- Settings change only from the menu, so write them straight to disk
-- (KOReader otherwise flushes only on a clean exit).
function Settings:set(key, value)
    if not self.store then return end
    self.store:saveSetting(Settings.PREFIX .. key, value)
    if self.store.flush then pcall(function() self.store:flush() end) end
end

-- Typed getters, with out-of-range values brought back to something valid.
-- Annotations on, pinyin or tone marks (the name is from before #94).
function Settings:pinyinEnabled() return self:get("pinyin_enabled") == true end

-- Annotation states (#94): Off, Pinyin, Tone marks.
Settings.STATE_OFF, Settings.STYLE_PINYIN, Settings.STYLE_TONES = "off", "pinyin", "tones"

function Settings:toneModeEnabled() return self:get("tone_marks_mode") == true end

-- The bottom-left cycle square (#94) was retired in #95 for Gesture Manager
-- actions. Its old setting is cleared once; true when it had been on, so the
-- reader is told where the square went.
function Settings:retireCornerCycle()
    local key = Settings.PREFIX .. "corner_cycle"
    if not self.store then return false end
    local was = self.store:readSetting(key)
    if was == nil then return false end
    if self.store.delSetting then
        self.store:delSetting(key)
    else
        self.store:saveSetting(key, nil)
    end
    if self.store.flush then pcall(function() self.store:flush() end) end
    return was == true
end

-- What is drawn when annotations are on: "tones" only with Tone marks mode on.
function Settings:annotationStyle()
    if self:toneModeEnabled() and self:get("annotation_style") == Settings.STYLE_TONES then
        return Settings.STYLE_TONES
    end
    return Settings.STYLE_PINYIN
end

-- "off", "pinyin" or "tones".
function Settings:annotationState()
    if not self:pinyinEnabled() then return Settings.STATE_OFF end
    return self:annotationStyle()
end

-- Are tone marks on the page now?
function Settings:tonesShown() return self:annotationState() == Settings.STYLE_TONES end

-- The states in cycle order: Off, Pinyin, then Tone marks when its mode is on.
function Settings:annotationStates()
    if self:toneModeEnabled() then
        return { Settings.STATE_OFF, Settings.STYLE_PINYIN, Settings.STYLE_TONES }
    end
    return { Settings.STATE_OFF, Settings.STYLE_PINYIN }
end

-- Off keeps the style, so Pinyin or Tone marks is still known.
function Settings:setAnnotationState(state)
    if state == Settings.STATE_OFF then
        self:set("pinyin_enabled", false)
        return
    end
    if state ~= Settings.STYLE_TONES or not self:toneModeEnabled() then state = Settings.STYLE_PINYIN end
    if self:get("annotation_style") ~= state then self:set("annotation_style", state) end
    if not self:pinyinEnabled() then self:set("pinyin_enabled", true) end
end

-- The state after the current one in the cycle (Gesture Manager's cycle action, #95; not saved).
function Settings:nextAnnotationState()
    local states, current = self:annotationStates(), self:annotationState()
    for i, state in ipairs(states) do
        if state == current then return states[i % #states + 1] end
    end
    return states[1]
end

-- Tone marks mode off with Tone marks chosen: back to Pinyin.
function Settings:setToneMode(on)
    self:set("tone_marks_mode", on and true or false)
    if not on and self:get("annotation_style") == Settings.STYLE_TONES then
        self:set("annotation_style", Settings.STYLE_PINYIN)
    end
end

function Settings:popupEnabled() return self:get("popup_enabled") == true end
function Settings:specialEnabled() return self:get("special") == true end
function Settings:componentsEnabled() return self:get("components") == true end
function Settings:wordsFirst() return self:get("words_first") == true end
function Settings:charRankEnabled() return self:get("char_rank") == true end
-- The popup's word lookup buttons (KOReader's dictionary) and 成语 Origin &
-- Usage buttons (#96): off unless turned on.
function Settings:lookupButtonsEnabled() return self:get("lookup_buttons") == true end
function Settings:originButtonsEnabled() return self:get("origin_buttons") == true end

Settings.HEAD_FORMS = { "simp_trad", "written_other", "written", "simp" }

-- "Headwords" (#80): one of HEAD_FORMS. With none saved, the old checkbox
-- (trad_heads, #47/#73) decides: off is "simp", anything else the default.
function Settings:headForms()
    local mode = self.store and self.store:readSetting(Settings.PREFIX .. "head_forms")
    for _, m in ipairs(Settings.HEAD_FORMS) do
        if mode == m then return mode end
    end
    if self.store and self.store:readSetting(Settings.PREFIX .. "trad_heads") == false then return "simp" end
    return Settings.DEFAULTS.head_forms
end
function Settings:classicalEnabled() return self:get("classical_mode") == true end

Settings.TEXT_ORIGINAL, Settings.TEXT_SIMPLIFIED = "original", "simplified"

-- "Dictionary text" (#48): "simplified" when chosen, else "original".
function Settings:dictText()
    return self:get("dict_text") == Settings.TEXT_SIMPLIFIED and Settings.TEXT_SIMPLIFIED or Settings.TEXT_ORIGINAL
end

Settings.RANKS_BUNDLED, Settings.RANKS_BOOKS = "bundled", "books"

-- "Frequency ranks" (#42): "books" when chosen, else "bundled". Whether the
-- reader's file exists is main.lua's check (ChineseHelper:userRanks).
function Settings:rankSource()
    return self:get("rank_source") == Settings.RANKS_BOOKS and Settings.RANKS_BOOKS or Settings.RANKS_BUNDLED
end
function Settings:contextEnabled() return self:get("popup_context") == true end
function Settings:underlineEnabled() return self:get("page_underline") == true end
function Settings:matchBookFont() return self:get("match_book_font") == true end

-- "wikt", "wp", "cbdb", "moe", "idioms", "xinhua" or "moegirl": is that
-- fallback dictionary switched on?
function Settings:fallbackEnabled(source)
    return self:get("fallback_" .. source) == true
end

Settings.FALLBACK_SOURCES = { "cbdb", "wikt", "moe", "idioms", "xinhua", "wp", "moegirl" }   -- the default order

-- The fallback dictionaries in priority order: those fallback_order names
-- (unknown names and repeats ignored), then the rest in the default order.
function Settings:fallbackOrder()
    local known, out, seen = {}, {}, {}
    for _, s in ipairs(Settings.FALLBACK_SOURCES) do known[s] = true end
    local value = self:get("fallback_order")
    for name in (type(value) == "string" and value or ""):gmatch("[^,%s]+") do
        if known[name] and not seen[name] then
            out[#out + 1], seen[name] = name, true
        end
    end
    for _, s in ipairs(Settings.FALLBACK_SOURCES) do
        if not seen[s] then out[#out + 1] = s end
    end
    return out
end

Settings.MOE_MODES = { "off", "fallback", "always" }
Settings.COLLAPSE_LINES = { 1, 2, 3, 0 }   -- 0: never collapse

-- MOE's mode for single characters (`kind` "chars") or words ("words"):
-- "off", "fallback" or "always"; "off" whenever MOE itself is switched off.
function Settings:moeMode(kind)
    if not self:fallbackEnabled("moe") then return "off" end
    local key = kind == "words" and "moe_words" or "moe_chars"
    local mode = self:get(key)
    for _, m in ipairs(Settings.MOE_MODES) do
        if mode == m then return mode end
    end
    return Settings.DEFAULTS[key]
end

-- CBDB's mode (#88): "off", "fallback" or "always"; "off" whenever CBDB itself
-- is switched off.
function Settings:cbdbMode()
    if not self:fallbackEnabled("cbdb") then return "off" end
    local mode = self:get("cbdb_mode")
    for _, m in ipairs(Settings.MOE_MODES) do
        if mode == m then return mode end
    end
    return Settings.DEFAULTS.cbdb_mode
end

-- 2.29.0 (#88) puts CBDB first after CC-CEDICT. A reader who saved an order
-- before gets CBDB moved to its front, once (cbdb_first_done remembers it),
-- the rest of their order kept. Returns true when it moved it.
function Settings:cbdbFirstOnce()
    if not self.store or self:get("cbdb_first_done") then return false end
    local saved = self.store:readSetting(Settings.PREFIX .. "fallback_order")
    local moved = false
    if type(saved) == "string" and saved ~= "" then
        local order = { "cbdb" }
        for _, s in ipairs(self:fallbackOrder()) do
            if s ~= "cbdb" then order[#order + 1] = s end
        end
        local text = table.concat(order, ",")
        if text ~= saved then
            self:setFallbackOrder(order)
            moved = true
        end
    end
    self:set("cbdb_first_done", true)
    return moved
end

-- How many lines an Always entry is collapsed to (0: never collapsed).
function Settings:collapseLines()
    local n = tonumber(self:get("collapse_lines"))
    for _, choice in ipairs(Settings.COLLAPSE_LINES) do
        if n == choice then return n end
    end
    return Settings.DEFAULTS.collapse_lines
end

-- Save an order (a list of source names) as fallback_order.
function Settings:setFallbackOrder(list)
    self:set("fallback_order", table.concat(list, ","))
end

Settings.LABEL_MODES = { "all", "none" }

function Settings:labelMode()
    local mode = self:get("labels")
    for _, m in ipairs(Settings.LABEL_MODES) do
        if mode == m then return mode end
    end
    return Settings.DEFAULTS.labels
end

-- One of THRESHOLDS; anything else (a hand-edited or old value) is the default.
function Settings:threshold()
    local threshold = tonumber(self:get("threshold"))
    for _, choice in ipairs(Settings.THRESHOLDS) do
        if threshold == choice then return threshold end
    end
    return Settings.DEFAULTS.threshold
end

function Settings:sizePercent()
    local pct = tonumber(self:get("size_pct")) or Settings.DEFAULTS.size_pct
    return math.max(20, math.min(80, pct))
end

-- One of POPUP_SIZES; anything else (a hand-edited value) is the default.
function Settings:popupTextPercent()
    local pct = tonumber(self:get("popup_text_pct"))
    for _, size in ipairs(Settings.POPUP_SIZES) do
        if pct == size then return pct end
    end
    return Settings.DEFAULTS.popup_text_pct
end

-- MOE's, the 成語典's and Xinhua's text in the popup, % of the popup text size.
function Settings:chineseTextPercent()
    local pct = tonumber(self:get("chinese_text_pct"))
    for _, size in ipairs(Settings.CHINESE_SIZES) do
        if pct == size then return pct end
    end
    return Settings.DEFAULTS.chinese_text_pct
end

-- Edge pass-through width in millimetres: one of Edge.CHOICES (0 = off).
function Settings:edgeMm()
    local mm = tonumber(self:get("edge_mm"))
    for _, choice in ipairs(require("ch_edge").CHOICES) do
        if mm == choice then return mm end
    end
    return Settings.DEFAULTS.edge_mm
end

function Settings:uncertainMode()
    local mode = self:get("uncertain")
    if mode ~= Settings.UNCERTAIN_BEST and mode ~= Settings.UNCERTAIN_SKIP then
        mode = Settings.UNCERTAIN_BOTH
    end
    return mode
end

function Settings:specialStyle()
    local style = self:get("special_style")
    if style ~= "underline" and style ~= "none" then style = "bold" end
    return style
end

return Settings
