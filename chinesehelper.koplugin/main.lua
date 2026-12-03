--[[--
Chinese helper: pinyin above rare Chinese characters, and a tap on any
Chinese character for its definition and every dictionary word around it that
contains it. The book file is never modified.

The pinyin layer is forked from WordGloss
(https://github.com/GangYe293/wordgloss.koplugin, GPL-3.0, by GangYe293).

  ch_settings.lua      settings, defaults
  ch_annotator.lua     pinyin layer: line spacing, page refresh (from WordGloss)
  ch_page.lua          walks the page through the engine
  ch_resolve.lua       the reading resolver (annotations and popup)
  ch_readings.lua      the resolver's tables
  ch_db.lua            data/chinesehelper.sqlite: CC-CEDICT and the tables
  ch_overlay.lua       draws the pinyin (from WordGloss)
  ch_layout.lua        keeps neighbouring pinyin apart (from WordGloss)
  ch_hit.lua           which drawn pinyin a tap is on
  ch_tap.lua           the one tap handler
  ch_context.lua       tap -> character and the Han characters around it
  ch_text.lua          UTF-8, Han detection, candidate words
  ch_pinyin.lua        pinyin comparisons
  ch_popup_model.lua   what the popup shows
  ch_popup.lua         the popup widget
  ch_sentence.lua      the sentence around the tapped character
  ch_snippet.lua       the popup's context line: page text, what fits on one line
  ch_translate.lua     the popup's Translate button (KOAssistant or KOReader)
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local T = require("ffi/util").template

local Annotator = require("ch_annotator")
local Settings = require("ch_settings")
local Tap = require("ch_tap")

local ChineseHelper = WidgetContainer:extend{
    name = "chinesehelper",
    is_doc_only = true,
}

ChineseHelper.VERSION = "2.31.0"

-- Opened once per KOReader session and shared by every book: the database
-- handle, the resolver's tables and the special words.
local session = {}

------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------

function ChineseHelper:init()
    self.settings = Settings.new(G_reader_settings)
    self.settings:cbdbFirstOnce()
    self.annotator = Annotator.new(self)
    self.tap = Tap.new(self)
    pcall(self.onDispatcherRegisterActions, self)
    -- Register the menu first: if anything later fails, the entry still shows.
    if self.ui and self.ui.menu then
        pcall(function() self.ui.menu:registerToMainMenu(self) end)
    end
end

-- Reflowable (CreDocument) documents only: they have xpointers and style
-- sheets. PDF, DjVu and CBZ get nothing: no pinyin, no tap zone.
function ChineseHelper:isCompatibleDocument()
    local ui = self.ui
    local document = ui and ui.document
    return document ~= nil and ui.rolling ~= nil and document.getTextFromXPointers ~= nil
        and document.setStyleSheet ~= nil
end

function ChineseHelper:onReaderReady()
    self:retireCornerOnce()
    if not self:isCompatibleDocument() then return end
    self.annotator:onReaderReady()
    self.tap:update()
end

function ChineseHelper:onReadSettings()
    if self:isCompatibleDocument() then self.annotator:onReadSettings() end
end

-- Compute right away (not on the next tick) so the pinyin is drawn in the same
-- screen refresh as the page turn, avoiding a second e-ink refresh.
-- A page turn also takes the tapped character's underline away (the page
-- is redrawn in full, so no refresh of its own).
function ChineseHelper:onPageUpdate()
    self.annotator:setMark(nil, true)
    self.annotator:refreshPage()
end
function ChineseHelper:onPosUpdate()
    self.annotator:setMark(nil, true)
    self.annotator:refreshPage()
end

function ChineseHelper:onDocumentRerendered() self.annotator:onDocumentRerendered() end
ChineseHelper.onDocumentPartiallyRerendered = ChineseHelper.onDocumentRerendered

function ChineseHelper:onCloseDocument()
    self.annotator:close()
end

------------------------------------------------------------------------
-- Data (shared for the session)
------------------------------------------------------------------------

function ChineseHelper:dbPath()
    return self.path .. "/data/chinesehelper.sqlite"
end

function ChineseHelper:db()
    if session.db then return session.db end
    if session.db_error then return nil, session.db_error end
    local DB = require("ch_db")
    local db, err = DB.open(self:dbPath())
    if not db then
        logger.warn("chinesehelper:", err)
        session.db_error = err
        return nil, err
    end
    session.db = db
    return db
end

-- The resolver's tables (chars, rules and uncertain read into memory; words
-- looked up in the database as needed). Loaded when the first page is drawn
-- or the first character tapped. Wiktionary's words, while that dictionary
-- is switched on, are (re)attached on every call, so switching it off takes
-- effect at once. They only pick one of an uncertain character's two likely
-- readings (ch_resolve.lua); MOE's words are not used for readings: its
-- Taiwan readings broke more than they fixed (tools/eval_readings.py).
ChineseHelper.READING_SOURCES = { wikt = true }

function ChineseHelper:readings()
    local data = self:loadReadings()
    if data then
        -- The reader's own frequency ranks (#42), while chosen and present.
        local own = self:activeUserRanks()
        data:setUserRanks(own and own.ranks, own and own.info.exact)
        local names = {}
        for _i, src in ipairs(self:fallbackSources()) do
            if ChineseHelper.READING_SOURCES[src.source] then names[#names + 1] = src.source end
        end
        data:setFallback(#names > 0 and function(list)
            return self:fallbackLookup(list, ChineseHelper.READING_SOURCES)
        end or nil, table.concat(names, ","))
    end
    return data
end

function ChineseHelper:loadReadings()
    if session.readings then return session.readings end
    local db = self:db()
    if not db then return nil end
    local t0 = time.monotonic()
    local ok, data = pcall(db.readings, db)
    if not ok then
        logger.warn("chinesehelper: cannot load readings:", tostring(data))
        session.db_error = tostring(data)
        return nil
    end
    session.readings = data
    session.readings_ms = time.to_ms(time.monotonic() - t0)
    logger.info(string.format("chinesehelper: reading tables loaded in %.1f ms", session.readings_ms))
    return data
end

------------------------------------------------------------------------
-- Fallback dictionaries
------------------------------------------------------------------------

ChineseHelper.SOURCE_NAMES = { wikt = "Wiktionary", wp = "Wikipedia titles", cbdb = "CBDB",
                                moe = "MOE 重編國語辭典", idioms = "MOE 成語典", xinhua = "Xinhua idioms",
                                moegirl = "Moegirlpedia slang" }
ChineseHelper.MOE_MODE_NAMES = { off = _("off"), fallback = _("fallback"), always = _("always") }
-- Part of the plugin: Wiktionary and the Wikipedia titles in the plugin
-- database's fallback table, MOE's two dictionaries in data/moe/ (#86,
-- tools/build_moe.py, ch_moe.lua), CBDB in data/cbdb/ (#91,
-- tools/build_cbdb.py).
ChineseHelper.BUNDLED_SOURCES = { wikt = true, wp = true, moe = true, idioms = true, cbdb = true }
ChineseHelper.MOE_SOURCES = { moe = "revised", idioms = "idioms" }
-- Files the user builds and installs (licences that forbid distributing
-- them): tools/build_xinhua.py, build_moegirl.py.
ChineseHelper.LOCAL_FILES = { xinhua = "chinesehelper-xinhua.sqlite", moegirl = "chinesehelper-moegirl.sqlite" }
-- Files users built themselves before the dictionary became part of the
-- plugin (MOE in 2.28.0, CBDB in 2.30.0): ignored now; Status says they can
-- be deleted. { file name, the dictionary's name }
ChineseHelper.OLD_FILES = { { "chinesehelper-moe.sqlite", "MOE" }, { "chinesehelper-idioms.sqlite", "MOE" },
                            { "chinesehelper-cbdb.sqlite", "CBDB" } }
-- Fallback dictionaries whose files also hold idioms' short lines and Origin & Usage
-- views (an idioms table) for words CC-CEDICT has.
ChineseHelper.IDIOM_SOURCES = { idioms = true, xinhua = true }

-- Where the user's own files go: KOReader's data folder, which plugin
-- updates leave alone (Android: /sdcard/koreader/data/chinesehelper/).
function ChineseHelper:localPath(source)
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or not DataStorage or not ChineseHelper.LOCAL_FILES[source] then return nil end
    return DataStorage:getDataDir() .. "/data/chinesehelper/" .. ChineseHelper.LOCAL_FILES[source]
end

-- A user file's database, opened on first use, or nil when not installed.
function ChineseHelper:localDb(source)
    session.local_dbs = session.local_dbs or {}
    local cached = session.local_dbs[source]
    if cached ~= nil then return cached or nil end
    local path = self:localPath(source)
    local db = path and require("ch_db").open(path)
    session.local_dbs[source] = db or false
    return db or nil
end

-- A database's meta table (cached for the session), or {}.
local function metaOf(db)
    if not db then return {} end
    session.metas = session.metas or {}
    local meta = session.metas[db]
    if not meta then
        local ok, m = pcall(db.meta, db)
        meta = ok and m or {}
        session.metas[db] = meta
    end
    return meta
end

-- Is `source` in a database's meta fallback_sources ("wikt,wp")?
local function listed(db, source)
    for name in (metaOf(db).fallback_sources or ""):gmatch("[^,%s]+") do
        if name == source then return true end
    end
    return false
end

-- The bundled MOE data (data/moe/moe.sqlite).
function ChineseHelper:moePath()
    return self.moe_path or (self.path .. "/data/moe/moe.sqlite")
end

-- MOE's 重編國語辭典 ("moe") or 成語典 ("idioms"), opened on first use, or nil
-- when the plugin's data/moe/ is missing.
function ChineseHelper:moeDb(source)
    session.moe_dbs = session.moe_dbs or {}
    local cached = session.moe_dbs[source]
    if cached ~= nil then return cached or nil end
    local db, err = require("ch_moe").open(self:moePath(), ChineseHelper.MOE_SOURCES[source])
    if not db then logger.warn("chinesehelper:", err) end
    session.moe_dbs[source] = db or false
    return db or nil
end

-- The bundled CBDB data (data/cbdb/chinesehelper-cbdb.sqlite, #91).
function ChineseHelper:cbdbPath()
    return self.cbdb_path or (self.path .. "/data/cbdb/chinesehelper-cbdb.sqlite")
end

-- CBDB's database, opened on first use, or nil when the plugin's data/cbdb/
-- is missing.
function ChineseHelper:cbdbDb()
    if session.cbdb_db == nil then
        local db, err = require("ch_db").open(self:cbdbPath())
        if not db then logger.warn("chinesehelper:", err) end
        session.cbdb_db = db or false
    end
    return session.cbdb_db or nil
end

-- The files users built themselves before MOE (2.28.0) or CBDB (2.30.0)
-- became part of the plugin that are still in KOReader's data folder:
-- { {path, name}, ... }.
function ChineseHelper:oldFiles()
    local ok, DataStorage = pcall(require, "datastorage")
    if not ok or not DataStorage then return {} end
    local out = {}
    for _i, old in ipairs(ChineseHelper.OLD_FILES) do
        local path = DataStorage:getDataDir() .. "/data/chinesehelper/" .. old[1]
        local f = io.open(path, "rb")
        if f then f:close(); out[#out + 1] = { path, old[2] } end
    end
    return out
end

-- The database holding a fallback dictionary, or nil when it is not there
-- (not in this plugin database, or the user's file not installed).
function ChineseHelper:sourceDb(source)
    if ChineseHelper.MOE_SOURCES[source] then return self:moeDb(source) end
    if source == "cbdb" then return self:cbdbDb() end
    if ChineseHelper.BUNDLED_SOURCES[source] then
        local db = self:db()
        return db and listed(db, source) and db or nil
    end
    return self:localDb(source)
end

-- The fallback dictionaries to consult, in priority order
-- (Settings:fallbackOrder()): { {source="wikt", db=}, {source="cbdb", db=},
-- ... }, each only when switched on and present.
function ChineseHelper:fallbackSources()
    local out = {}
    local settings = self.settings
    for _i, source in ipairs(settings:fallbackOrder()) do
        if settings:fallbackEnabled(source) and not (source == "cbdb" and settings:cbdbMode() == "off") then
            local db = self:sourceDb(source)
            if db then out[#out + 1] = { source = source, db = db } end
        end
    end
    return out
end

-- The number of characters in a word.
local function length(word)
    return select(2, word:gsub("[^\128-\191]", ""))
end

-- Of `texts` (a tap's candidate words), those MOE is to show Always: the
-- single character when its Characters mode is Always, the longer words when
-- its Words mode is. None without the MOE data.
function ChineseHelper:alwaysTexts(texts)
    local chars, words = self.settings:moeMode("chars"), self.settings:moeMode("words")
    if (chars ~= "always" and words ~= "always") or not self:sourceDb("moe") then return {} end
    local out = {}
    for _i, t in ipairs(texts) do
        if (length(t) == 1 and chars == "always") or (length(t) > 1 and words == "always") then
            out[#out + 1] = t
        end
    end
    return out
end

-- Rows { {simp=, trad=, pinyin=, syllables=, defs=, source=}, ... } from the
-- fallback dictionaries for `words` (none of them CC-CEDICT's): each source in
-- priority order, and a word one source has is not taken from the next. One
-- query per database: Wiktionary and the Wikipedia titles share the plugin's,
-- which is asked once for every word and its rows then shared out by source.
-- only: { [source] = true } to use only those (the reading path: Wiktionary).
-- MOE gives a fallback entry only for the lengths its modes allow (Off for
-- characters: none for a single character).
-- always: texts MOE is to show Always (ChineseHelper:alwaysTexts), or nil.
-- Then MOE's file is asked once for those and `words` together, covered
-- rows included, and the second value is every MOE row for those texts.
function ChineseHelper:fallbackLookup(words, only, always)
    local Model = require("ch_popup_model")
    local remaining, out, fetched, always_rows = words, {}, {}, {}
    local settings = self.settings
    for _i, src in ipairs(self:fallbackSources()) do
        local want_always = always ~= nil and #always > 0 and src.source == "moe"
        if (#remaining > 0 or want_always) and (not only or only[src.source]) then
            local rows = fetched[src.db]
            if not rows and want_always then
                local list, seen = {}, {}
                for _j, list_ in ipairs({ words, always }) do
                    for _k, w in ipairs(list_) do
                        if not seen[w] then list[#list + 1], seen[w] = w, true end
                    end
                end
                local wanted = {}
                for _j, w in ipairs(always) do wanted[w] = true end
                rows = {}
                for _j, row in ipairs(src.db:fallbackAll(list)) do
                    if wanted[row.simp] or wanted[row.trad] then
                        row.source = src.source
                        always_rows[#always_rows + 1] = row
                    end
                    if not row.covered then rows[#rows + 1] = row end
                end
                fetched[src.db] = rows
            elseif not rows then
                rows = src.db:fallback(words)
                fetched[src.db] = rows
            end
            local got = {}
            for _j, row in ipairs(rows) do
                if (row.source or src.source) == src.source then
                    row.source = src.source
                    got[#got + 1] = row
                end
            end
            -- MOE: only the lengths its modes allow; the rest stay for the
            -- next source.
            local ask, skipped = remaining, nil
            if src.source == "moe" then
                local chars_ok = settings:moeMode("chars") ~= "off"
                local words_ok = settings:moeMode("words") ~= "off"
                if not (chars_ok and words_ok) then
                    ask, skipped = {}, {}
                    for _j, w in ipairs(remaining) do
                        local single = length(w) == 1
                        if (single and chars_ok) or (not single and words_ok) then
                            ask[#ask + 1] = w
                        else
                            skipped[#skipped + 1] = w
                        end
                    end
                end
            end
            local kept
            kept, remaining = Model.takeFallback(ask, got)
            for _j, row in ipairs(kept) do out[#out + 1] = row end
            if skipped then
                local keep = {}
                for _j, w in ipairs(remaining) do keep[w] = true end
                for _j, w in ipairs(skipped) do keep[w] = true end
                remaining = {}
                for _j, w in ipairs(words) do if keep[w] then remaining[#remaining + 1] = w end end
            end
        end
    end
    return out, always_rows
end

-- { [form] = {short=, short_source=, view=, source=} } for the idioms among
-- `words`, from the 成語典 and Xinhua files that are switched on and
-- installed, in the fallback order (Model.pickIdioms).
function ChineseHelper:idiomLookup(words)
    local Model = require("ch_popup_model")
    local rows = {}
    if #words == 0 then return {} end
    for _i, src in ipairs(self:fallbackSources()) do
        if ChineseHelper.IDIOM_SOURCES[src.source] then
            for _j, row in ipairs(src.db:idioms(words)) do
                row.source = src.source
                rows[#rows + 1] = row
            end
        end
    end
    Model.chooseText(rows, self.settings:dictText() == "simplified")
    return Model.pickIdioms(rows, self.settings:fallbackOrder())
end

-- One Status line per fallback dictionary, in priority order: version,
-- size, on or off.
function ChineseHelper:fallbackStatus()
    local lines = {}
    local state = function(source) return self.settings:fallbackEnabled(source) and _("on") or _("off") end
    local describe = {
        wikt = function(m) return T(_("Wiktionary: %1 (dump %2, %3 entries)"), state("wikt"),
            m.wikt_dump or "?", m.wikt_rows or "?") end,
        wp = function(m) return T(_("Wikipedia titles: %1 (dump %2, %3 entries)"), state("wp"),
            m.wp_dump or "?", m.wp_rows or "?") end,
        -- People, office titles and book titles (#87), bundled since 2.30.0
        -- (#91) under CC BY-NC-SA 4.0, whose credit and changes are in
        -- data/cbdb/LICENSE.txt.
        cbdb = function(m)
            local line = T(_("CBDB: %1 (CBDB %2: %3 people, %4 office titles, %5 book titles)"), state("cbdb"),
                (m.cbdb_date or "?"):sub(1, 10), m.cbdb_people or "?", m.cbdb_offices or "?", m.cbdb_books or "?")
            if self.settings:fallbackEnabled("cbdb") then
                line = line .. "\n  " .. T(_("shown: %1"), ChineseHelper.MOE_MODE_NAMES[self.settings:cbdbMode()])
            end
            return line
        end,
        -- MOE's two dictionaries (#86): version (the download's date), records,
        -- and MOE's attribution, which every copy must carry.
        moe = function(m)
            local line = T(_("MOE 重編國語辭典: %1 (%2, %3 entries, as published)"), state("moe"),
                m.revised_version or "?", m.revised_records or "?")
            if self.settings:fallbackEnabled("moe") then
                line = line .. "\n  " .. T(_("characters: %1, words: %2"),
                    ChineseHelper.MOE_MODE_NAMES[self.settings:moeMode("chars")],
                    ChineseHelper.MOE_MODE_NAMES[self.settings:moeMode("words")])
            end
            return line .. "\n  " .. (m.revised_attribution or "")
        end,
        idioms = function(m)
            return T(_("MOE 成語典: %1 (%2, %3 idioms, as published)"), state("idioms"),
                m.idioms_version or "?", m.idioms_records or "?") .. "\n  " .. (m.idioms_attribution or "")
        end,
        xinhua = function(m) return T(_("Xinhua idioms: %1 (chinese-xinhua %2, %3 idioms, %4 not in CC-CEDICT)"),
            state("xinhua"), (m.xinhua_commit_date or "?"):sub(1, 10), m.xinhua_rows or "?",
            m.xinhua_fallback_rows or "?") end,
        moegirl = function(m) return T(_("Moegirlpedia slang: %1 (snapshot %2, %3 entries)"), state("moegirl"),
            (m.moegirl_snapshot or "?"):sub(1, 10), m.moegirl_rows or "?") end,
    }
    for _i, source in ipairs(self.settings:fallbackOrder()) do
        local db = self:sourceDb(source)
        if db then
            lines[#lines + 1] = describe[source](metaOf(db))
        elseif ChineseHelper.BUNDLED_SOURCES[source] then
            lines[#lines + 1] = T(_("%1: not in this database"), ChineseHelper.SOURCE_NAMES[source])
        else
            lines[#lines + 1] = T(_("%1: not installed"), ChineseHelper.SOURCE_NAMES[source])
        end
    end
    if self:sourceDb("moe") then
        lines[#lines + 1] = T(_("MOE's dictionaries: CC BY-ND 3.0 TW (%1), unmodified, with MOE's usage notes, in %2"),
            metaOf(self:sourceDb("moe")).license_uri or "?", self.path .. "/data/moe/")
    end
    if self:sourceDb("cbdb") then
        local m = metaOf(self:sourceDb("cbdb"))
        lines[#lines + 1] = T(_("CBDB: %1, built from CBDB's standalone release %2 with changes (LICENSE.txt in %3)"),
            m.cbdb_licence or "?", m.cbdb_release or "?", self.path .. "/data/cbdb/")
    end
    for _i, old in ipairs(self:oldFiles()) do
        lines[#lines + 1] = T(_("%1 is no longer used (%2 is part of the plugin now): you can delete it."),
            old[1], old[2])
    end
    return lines
end

-- The special words, or nil while that setting is off (nothing is loaded then).
function ChineseHelper:special()
    if not self.settings:specialEnabled() then return nil end
    if session.special then return session.special end
    local db = self:db()
    if not db then return nil end
    -- The collector is paused while loading so the memory figure in Status
    -- is what the list takes, not that minus whatever was collected meanwhile.
    collectgarbage("stop")
    local t0, kb0 = time.monotonic(), collectgarbage("count")
    local ok, special = pcall(db.special, db)
    local kb = collectgarbage("count") - kb0
    collectgarbage("restart")
    if not ok then
        logger.warn("chinesehelper: no special readings:", tostring(special))
        return nil
    end
    special.load_ms = time.to_ms(time.monotonic() - t0)
    special.kb = kb
    session.special = special
    return special
end

------------------------------------------------------------------------
-- Reading marks (#26): known / remind me, for every book
------------------------------------------------------------------------

-- In KOReader's settings folder, never in the plugin's own: an update or
-- tools/deploy.sh replaces the plugin folder whole.
ChineseHelper.MARKS_FILE = "chinesehelper_marks.lua"
ChineseHelper.TONE_MARKS_FILE = "chinesehelper_tone_marks.lua"   -- tone marks' own list (#94)

function ChineseHelper.marksPath()
    return require("datastorage"):getSettingsDir() .. "/" .. ChineseHelper.MARKS_FILE
end

function ChineseHelper.toneMarksPath()
    return require("datastorage"):getSettingsDir() .. "/" .. ChineseHelper.TONE_MARKS_FILE
end

--[[--
The marks file through KOReader's LuaSettings: read with LuaSettings:open
(which falls back to <file>.old when the file does not parse), written
atomically. LuaSettings:flush truncates and rewrites the file in place
(keeping a .old only when the file is over 60 s old), so a write cut short
could leave a broken file; here the new content goes to <file>.tmp, is
synced, and is renamed over the file.
]]
function ChineseHelper.marksStore(path)
    local LuaSettings = require("luasettings")
    local lfs = require("libs/libkoreader-lfs")
    local util = require("util")
    local dump = require("dump")
    return {
        path = path,
        read = function()
            local existed = lfs.attributes(path, "mode") == "file"
            return LuaSettings:open(path).data, existed
        end,
        write = function(data)
            LuaSettings:backup(path)   -- <file>.old, as LuaSettings:flush does
            local tmp = path .. ".tmp"
            local ok, err = util.writeToFile("-- " .. path .. "\nreturn " .. dump(data, nil, true) .. "\n", tmp, true)
            if not ok then return nil, err end
            local renamed, rerr = os.rename(tmp, path)
            if not renamed then return nil, rerr end
            pcall(function() require("ffi/util").fsyncDirectory(path) end)
            return true
        end,
        setAside = function()
            local to = path .. ".unreadable-" .. os.date("%Y%m%d-%H%M%S")
            os.rename(path, to)
            logger.warn("chinesehelper: the marks file could not be read; set aside as", to)
        end,
    }
end

------------------------------------------------------------------------
-- The reader's own frequency ranks (#42): tools/build_user_ranks.py
------------------------------------------------------------------------

-- Next to the marks file, for the same reason: updates keep it.
ChineseHelper.RANKS_FILE = "chinesehelper_ranks.tsv"

function ChineseHelper.ranksPath()
    return require("datastorage"):getSettingsDir() .. "/" .. ChineseHelper.RANKS_FILE
end

-- The parsed file (ch_ranks.lua: { ranks=, info= }), or nil when there is
-- none. Read again only when the file's modification time changes (a new
-- file pushed while KOReader runs).
function ChineseHelper:userRanks()
    local path = ChineseHelper.ranksPath()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    local mtime = ok and lfs.attributes(path, "modification") or nil
    if not mtime then
        session.user_ranks, session.user_ranks_mtime = nil, nil
        return nil
    end
    if session.user_ranks_mtime ~= mtime then
        local parsed, err = require("ch_ranks").load(path)
        if not parsed then logger.warn("chinesehelper: cannot use", path, tostring(err)) end
        session.user_ranks, session.user_ranks_mtime = parsed or false, mtime
    end
    return session.user_ranks or nil
end

-- The reader's ranks when Frequency ranks is From my books and the file is
-- there; nil otherwise (the bundled ranks alone).
function ChineseHelper:activeUserRanks()
    if self.settings:rankSource() ~= Settings.RANKS_BOOKS then return nil end
    return self:userRanks()
end

function ChineseHelper:ranksItem(refresh)
    local plugin, settings = self, self.settings
    local function choose(source)
        return function()
            settings:set("rank_source", source)
            refresh()
        end
    end
    return {
        text_func = function()
            local mine = plugin:activeUserRanks()
            return T(_("Frequency ranks: %1"), mine and _("from my books") or _("bundled"))
        end,
        help_text_func = function()
            local own = plugin:userRanks()
            local about = own
                and T(_("Your file: %1, counted from %2 works on %3 (exact ranks up to %4)."),
                    ChineseHelper.ranksPath(), own.info.works or "?", own.info.date or "?",
                    own.info.exact or "?")
                or T(_("No file yet: build it on a computer with tools/build_user_ranks.py from your books and copy it to %1 (build_user_ranks.py --push does that over USB)."),
                    ChineseHelper.ranksPath())
            return _("Which characters count as common. Bundled: wordfreq's ranks for Chinese, mixed from web pages, Google Books, news, film and TV subtitles, Wikipedia, Twitter and Jieba's wordlist. From my books: ranks counted from your own books, by how many of them a character appears in, then how often. Characters not in your books keep their bundled rank. This decides which characters get pinyin, the popup's 字频 line and which pinyin goes first on a crowded line.") .. "\n\n" .. about
        end,
        sub_item_table = {
            {
                text = _("Bundled: web, books, news, subtitles"),
                checked_func = function() return plugin:activeUserRanks() == nil end,
                radio = true,
                keep_menu_open = true,
                callback = choose(Settings.RANKS_BUNDLED),
            },
            {
                text = _("From my books"),
                enabled_func = function() return plugin:userRanks() ~= nil end,
                checked_func = function() return plugin:activeUserRanks() ~= nil end,
                radio = true,
                keep_menu_open = true,
                callback = choose(Settings.RANKS_BOOKS),
            },
        },
    }
end

-- The reader's reading marks, shared by every book for the session.
function ChineseHelper:marks()
    if not session.marks then session.marks = self:newMarks(ChineseHelper.marksPath()) end
    return session.marks
end

-- The tone marks' own known/remind list (#94), kept apart from the pinyin's.
function ChineseHelper:toneMarks()
    if not session.tone_marks then session.tone_marks = self:newMarks(ChineseHelper.toneMarksPath(), true) end
    return session.tone_marks
end

-- The marks list in the file at `path` (tone: the tone marks list).
function ChineseHelper:newMarks(path, tone)
    local Marks = require("ch_marks")
    local plugin = self
    return Marks.new{
        tone = tone,
        store = ChineseHelper.marksStore(path),
        simplify = function(ch, reading)
            local db = plugin:db()
            return db and db:simplifiedOf(ch, reading) or ch
        end,
        variants = function(s)
            local db = plugin:db()
            return db and db:formsOf(s) or { s }
        end,
    }
end

------------------------------------------------------------------------
-- Menu
------------------------------------------------------------------------

function ChineseHelper:addToMainMenu(menu_items)
    local plugin = self
    local settings = self.settings
    -- current: the validated value (the label shows the same), so a saved
    -- value that is no longer a choice still checks the one in use.
    local function radio(values, key, label, after, current)
        local items = {}
        for _i, value in ipairs(values) do
            items[#items + 1] = {
                text = type(label) == "function" and label(value) or T(label, value),
                checked_func = function() return (current and current() or settings:get(key)) == value end,
                radio = true,
                keep_menu_open = true,
                callback = function(touchmenu)
                    settings:set(key, value)
                    after(touchmenu)
                end,
            }
        end
        return items
    end
    local refresh = function() plugin.annotator:refreshPage() end
    local apply = function(touchmenu) plugin.annotator:apply(touchmenu) end

    -- "Headwords" (#80): Settings.HEAD_FORMS.
    local heads_long = {
        simp_trad = _("Simplified • traditional"),
        written_other = _("As written • other form"),
        written = _("As written only"),
        simp = _("Simplified only"),
    }
    local heads_short = {
        simp_trad = _("simplified • traditional"),
        written_other = _("as written • other"),
        written = _("as written"),
        simp = _("simplified"),
    }

    local uncertain_items = {}
    local uncertain_labels = {
        { Settings.UNCERTAIN_BOTH, _("Show both readings (chéng/shèng)") },
        { Settings.UNCERTAIN_BEST, _("Show the most likely reading") },
        { Settings.UNCERTAIN_SKIP, _("Don't annotate") },
    }
    local uncertain_short = {
        [Settings.UNCERTAIN_BOTH] = _("show both"),
        [Settings.UNCERTAIN_BEST] = _("best guess"),
        [Settings.UNCERTAIN_SKIP] = _("don't annotate"),
    }
    for _i, entry in ipairs(uncertain_labels) do
        local mode, label = entry[1], entry[2]
        uncertain_items[#uncertain_items + 1] = {
            text = label,
            checked_func = function() return settings:uncertainMode() == mode end,
            radio = true,
            keep_menu_open = true,
            callback = function()
                settings:set("uncertain", mode)
                refresh()
            end,
        }
    end

    local spoken_labels = {
        { Settings.SPOKEN_LEARNER, _("In learner mode") },
        { Settings.SPOKEN_ALWAYS, _("Always") },
        { Settings.SPOKEN_NEVER, _("Never") },
    }
    local spoken_short = {}
    local spoken_items = {}
    for _i, entry in ipairs(spoken_labels) do
        local mode, label = entry[1], entry[2]
        spoken_short[mode] = label:lower()
        spoken_items[#spoken_items + 1] = {
            text = label,
            checked_func = function() return settings:spokenTonesMode() == mode end,
            radio = true,
            keep_menu_open = true,
            callback = function()
                settings:set("spoken_tones", mode)
                refresh()
            end,
        }
    end

    local edge_items = {}
    for _i, mm in ipairs(require("ch_edge").CHOICES) do
        edge_items[#edge_items + 1] = {
            text = plugin:edgeLabel(mm),
            checked_func = function() return settings:edgeMm() == mm end,
            radio = true,
            keep_menu_open = true,
            callback = function() settings:set("edge_mm", mm) end,
        }
    end

    -- Show pinyin, or with Tone marks mode on, Off / Pinyin / Tone marks (#94).
    -- KOReader marks an item with a submenu "▸", so the submenu is there only
    -- while the mode is on (syncAnnotations, also when the mode changes):
    -- off, it is the plain checkbox it was before.
    local function stateItems()
        local items = {}
        for _i, state in ipairs(settings:annotationStates()) do
            items[#items + 1] = {
                text = plugin:stateLabel(state),
                checked_func = function() return settings:annotationState() == state end,
                radio = true,
                keep_menu_open = true,
                callback = function(touchmenu)
                    settings:setAnnotationState(state)
                    apply(touchmenu)
                end,
            }
        end
        return items
    end
    local annotations_item = {
        text_func = function()
            if not settings:toneModeEnabled() then return _("Show pinyin") end
            return T(_("Annotations: %1"), plugin:stateLabel(settings:annotationState()):lower())
        end,
        help_text_func = function()
            if not settings:toneModeEnabled() then return nil end
            return _("What is drawn above the characters chosen under Which characters: pinyin, or only its tone mark (ˉ ˊ ˇ ˋ, and · for the neutral tone). Spoken tones and the uncertainty setting apply to both. Tone marks have their own known and remind-me list.")
        end,
        checked_func = function() return settings:pinyinEnabled() end,
        callback = function(touchmenu)
            settings:set("pinyin_enabled", not settings:pinyinEnabled())
            apply(touchmenu)
        end,
    }
    local function syncAnnotations()
        annotations_item.sub_item_table_func = settings:toneModeEnabled() and stateItems or nil
    end
    syncAnnotations()

    menu_items.chinesehelper = {
        text = _("Chinese helper"),
        sorting_hint = "tools",
        sub_item_table = {
            annotations_item,
            {
                text = _("Tap characters for popup"),
                help_text = _("A single tap in the text shows the nearest Chinese character's CC-CEDICT entry and every dictionary word around it that contains it (with a button per word for KOReader's dictionary lookup when Show dictionary lookup buttons is on). A tap between lines, between characters or on punctuation takes the nearest character; a tap on the pinyin above one takes that character. Taps outside the text (margins, blank space, the rest of a short line, lines with no Chinese) turn the page as usual; long-press is unchanged A tap in one of KOReader's corners that has an action bound in Gesture Manager always goes to KOReader."),
                checked_func = function() return settings:popupEnabled() end,
                callback = function()
                    settings:set("popup_enabled", not settings:popupEnabled())
                    plugin.tap:update()
                end,
            },
            {
                text = _("Tone marks mode"),
                help_text = _("Lets the page show tone marks above the characters instead of pinyin (Annotations: tone marks), with their own known and remind-me list. Off turns tone marks off entirely: Show pinyin is a plain on/off item again, the popup's mark buttons are about pinyin, and the Gesture Manager action \"Chinese helper: cycle annotations\" switches between off and pinyin only. Your tone marks list is kept for when you turn this on again."),
                checked_func = function() return settings:toneModeEnabled() end,
                callback = function()
                    local shown = settings:tonesShown()
                    settings:setToneMode(not settings:toneModeEnabled())
                    syncAnnotations()
                    -- Tone marks on the page go back to pinyin.
                    if shown then refresh() end
                end,
                separator = true,
            },
            {
                text_func = function()
                    if settings:threshold() == Settings.ALL then return _("Which characters: all") end
                    return T(_("Which characters: outside the %1 most common"), settings:threshold())
                end,
                help_text = _("Characters rarer than the cutoff get pinyin; the common ones stay bare. All characters (learner mode) puts pinyin above every Chinese character on the page; mark a reading known in the popup and it goes bare everywhere."),
                sub_item_table = radio(Settings.THRESHOLDS, "threshold", function(value)
                    if value == Settings.ALL then return _("All characters (learner mode)") end
                    return T(_("Outside the %1 most common"), value)
                end, refresh),
            },
            plugin:ranksItem(refresh),
            {
                text_func = function()
                    return T(_("Pinyin size: %1% of text"), settings:sizePercent())
                end,
                sub_item_table = radio(Settings.SIZES, "size_pct", _("%1% of text size"), apply),
            },
            {
                text_func = function()
                    return T(_("When the reading is uncertain: %1"), uncertain_short[settings:uncertainMode()])
                end,
                help_text = _("Some characters have more than one common reading and nothing nearby tells which one is meant. The plugin can show the two most likely readings (most likely first), only the most likely one, or nothing. The popup marks the same reading(s)."),
                sub_item_table = uncertain_items,
            },
            {
                text_func = function()
                    return T(_("Spoken tones for 一 and 不: %1"), spoken_short[settings:spokenTonesMode()])
                end,
                help_text = _("Dictionaries give 一 as yī and 不 as bù, but in speech their tone changes with the next syllable, as in beginners' textbooks: 一个 yí gè, 一天 yì tiān, 不是 bú shì, 看不见 kàn bu jiàn. 一 stays yī as a number or ordinal (第一, 十一, 一九九八, 一月, 统一). With this on, the pinyin shows the spoken tones; the popup's entries keep the dictionary's, with a note. In learner mode means when Which characters is All characters."),
                sub_item_table = spoken_items,
            },
            {
                text = _("Mark unusual readings of common characters (names, historical terms)"),
                help_text = _("Common characters are not annotated, but some take a rare reading in particular names and terms: 单于 chán yú, 冒顿 mò dú, 可汗 kè hán, 会稽 kuài jī. With this on, those characters get pinyin (in bold) when they appear in such a word."),
                checked_func = function() return settings:specialEnabled() end,
                callback = function()
                    settings:set("special", not settings:specialEnabled())
                    refresh()
                end,
            },
            plugin:marksItem(),
            {
                text_func = function()
                    return T(_("Edge pass-through width: %1"), plugin:edgeLabel(settings:edgeMm()))
                end,
                help_text = _("A tap this close to any edge of the screen always goes to KOReader (page turn, menus, corner actions), even on a Chinese character or its pinyin. 0 mm turns this off: then only taps outside the text go to KOReader."),
                sub_item_table = edge_items,
            },
            {
                text_func = function()
                    return T(_("Popup text size: %1% of text"), settings:popupTextPercent())
                end,
                sub_item_table = radio(Settings.POPUP_SIZES, "popup_text_pct", _("%1% of text size"), function() end,
                    function() return settings:popupTextPercent() end),
            },
            {
                text_func = function()
                    return T(_("Chinese text size: %1% of popup text"), settings:chineseTextPercent())
                end,
                help_text = _("Text from the Chinese dictionaries (MOE, the 成語典, Xinhua, Moegirlpedia: definitions, 出处, stories, examples) is drawn this much larger than the rest of the popup, and so is the line of text from the page at the top of the popup (and of KOReader's dictionary popup opened from a word button). Tap a character in a dictionary's text to look that character up. English glosses, headlines, components, source labels and buttons keep the popup text size."),
                sub_item_table = radio(Settings.CHINESE_SIZES, "chinese_text_pct", _("%1% of popup text size"), function() end,
                    function() return settings:chineseTextPercent() end),
            },
            {
                text = _("Show character components"),
                help_text = _("Below the tapped character's entry, one line per part: its form, reading, a short gloss, and whether it gives the meaning or the sound (same sound, same ending, or loose). A simplified character whose simplification hid a part shows its traditional form's parts. Sources: English Wiktionary, then Make Me a Hanzi, then yi-bai/ids (structure only)."),
                checked_func = function() return settings:componentsEnabled() end,
                callback = function() settings:set("components", not settings:componentsEnabled()) end,
            },
            {
                text = _("Words first"),
                help_text = _("Show the entries of the words around the tapped character above the character's own entry (with its MOE entry and components). Off: the character first. The buttons keep their order either way."),
                checked_func = function() return settings:wordsFirst() end,
                callback = function() settings:set("words_first", not settings:wordsFirst()) end,
            },
            {
                text = _("Show character frequency rank"),
                help_text = _("A small grey 字频 line on the tapped character's own entry: its rank among characters in modern written Chinese, from wordfreq (1 is the most common; the default pinyin threshold is 3,500). Past 7,000 it shows 7,000+, since the data is too thin there for an exact rank; unranked means the character is not in the list. With Frequency ranks from your books, it shows your rank, with N+ past your file's exact ranks, or the bundled rank marked (bundled) for a character not in your books."),
                checked_func = function() return settings:charRankEnabled() end,
                callback = function() settings:set("char_rank", not settings:charRankEnabled()) end,
            },
            {
                text = _("Show dictionary lookup buttons"),
                help_text = _("At the bottom of the popup, one button per word (the character and each word around it) that looks it up in KOReader's own dictionaries. Off when first installed. A tap on a character no dictionary has still goes straight to KOReader's dictionaries either way."),
                checked_func = function() return settings:lookupButtonsEnabled() end,
                callback = function() settings:set("lookup_buttons", not settings:lookupButtonsEnabled()) end,
            },
            {
                text = _("Show 成语 Origin & Usage buttons"),
                help_text = _("At the bottom of the popup, a button for each chengyu in it that opens the chengyu's classical source, story and example sentences (from MOE's 成語典, or the Xinhua idiom dictionary). Off when first installed."),
                checked_func = function() return settings:originButtonsEnabled() end,
                callback = function() settings:set("origin_buttons", not settings:originButtonsEnabled()) end,
            },
            {
                text_func = function()
                    return T(_("Headwords: %1"), heads_short[settings:headForms()])
                end,
                help_text = _("Which forms each entry's headword shows. Simplified • traditional: the simplified form first, in bold, then its traditional form at the same size: 门 • 門, 学习 • 學習, also for a word tapped in traditional characters (头发 • 頭髮). As written • other form: the form the text uses first, so a traditional book shows 頭髮 • 头发 and a simplified one 头发 • 頭髮. As written only: the form the text uses alone (頭髮 in a traditional book). Simplified only: 头发 whatever the text uses. A word shows the one other form it is written with; a single simplified character with several traditional forms shows them all, the one the word around it uses first (发 • 髮/發 in 头发). Nothing is added when the two forms are the same (人, 大人). A word tapped in MOE's text counts as written in traditional characters. The entries' own text is set by Dictionaries → Dictionary text."),
                sub_item_table = radio(Settings.HEAD_FORMS, "head_forms", function(value) return heads_long[value] end,
                    function() end, function() return settings:headForms() end),
            },
            {
                text = _("Show the text around the character in the popup"),
                help_text = _("A line at the top of the popup with the text around the tapped character, as much of its sentence as fits on one line, the character in bold and underlined. It is drawn at the Chinese text size. It shows the text as it is on the page and never goes past the end of the sentence, the paragraph or the page. Popups opened from the word buttons mark the whole word."),
                checked_func = function() return settings:contextEnabled() end,
                callback = function() settings:set("popup_context", not settings:contextEnabled()) end,
            },
            {
                text = _("Underline the tapped character on the page"),
                help_text = _("While the popup is open, a line under the tapped character on the page, so you can see which character the tap hit and find your place again."),
                checked_func = function() return settings:underlineEnabled() end,
                callback = function() settings:set("page_underline", not settings:underlineEnabled()) end,
            },
            {
                text = _("Try to match the book's font"),
                help_text = _("Chinese text in the popup (the character, the line of text around it, entries, the Chinese dictionaries' text, components and the Origin & Usage view) is drawn in the font chosen in KOReader's font menu; English and pinyin keep the UI font. It follows the font menu, not fonts a book embeds or sets in its CSS. When the book's font cannot be used (a PDF, a font file that will not load), the popup uses the UI font."),
                checked_func = function() return settings:matchBookFont() end,
                callback = function() settings:set("match_book_font", not settings:matchBookFont()) end,
            },
            {
                text = _("Dictionaries"),
                help_text = _("CC-CEDICT always comes first. For a word it does not have, the popup shows the entry of the first other dictionary that has it, in the order set here (Order). MOE 重編國語辭典 can also be set to Always (its MOE for single characters and MOE for words items): under CC-CEDICT's entry for a character (or word) it has too, collapsed to a few lines ending in [Tap to show more]. CBDB is Always by default (its CBDB item): its entry for a well-known person, an office title or a book title in 《》 comes right after CC-CEDICT's. Every entry carries a small grey label naming its dictionary (CC-CEDICT's as CEDICT), unless Source labels is set to None. Wiktionary, the Wikipedia titles, MOE's two dictionaries (重編國語辭典 and 成語典) and CBDB are part of the plugin; Xinhua idioms and Moegirlpedia are files you build and install yourself (see the README)."),
                sub_item_table = plugin:fallbackItems(apply, {
                    {
                        text_func = function()
                            local names = { all = _("all entries"), none = _("none") }
                            return T(_("Source labels: %1"), names[settings:labelMode()])
                        end,
                        help_text = _("A small grey line above each entry naming its dictionary: CEDICT (CC-CEDICT), 文言 (the Classical dictionary), Wikt (Wiktionary), CBDB, 國語辭典 (MOE), 成语典, 新华, WP (Wikipedia titles) or Moegirl (Moegirlpedia). It sits on a row of its own, below the 字频 line of the tapped character's entry. None hides them all."),
                        sub_item_table = {
                            { text = _("All entries"), radio = true, keep_menu_open = true,
                              checked_func = function() return settings:labelMode() == "all" end,
                              callback = function() settings:set("labels", "all") end },
                            { text = _("None"), radio = true, keep_menu_open = true,
                              checked_func = function() return settings:labelMode() == "none" end,
                              callback = function() settings:set("labels", "none") end },
                        },
                    },
                    plugin:dictTextItem(),
                    plugin:classicalItem(),
                }),
                separator = true,
            },
            {
                text = _("Status"),
                keep_menu_open = true,
                callback = function() plugin:showStatus() end,
            },
        },
    }
end

-- The Dictionaries menu: `items` (the source labels setting), then Order,
-- Collapse long entries, and one on/off item per dictionary in priority
-- order, MOE's followed by its modes (MOE for single characters, MOE for
-- words). The user's own files show whether they are installed and cannot be
-- switched on without one. Order rebuilds the per-dictionary items in the new
-- order.
function ChineseHelper:fallbackItems(apply, items)
    local plugin, settings = self, self.settings
    local fixed
    local function fill()
        for k = #items, fixed + 1, -1 do items[k] = nil end
        for _i, source in ipairs(settings:fallbackOrder()) do
            local name = ChineseHelper.SOURCE_NAMES[source]
            local bundled = ChineseHelper.BUNDLED_SOURCES[source]
            items[#items + 1] = {
                text_func = function()
                    if plugin:sourceDb(source) then
                        return bundled and name or T(_("%1 (your own file)"), name)
                    end
                    return bundled and T(_("%1 (not in this database)"), name) or T(_("%1 (not installed)"), name)
                end,
                enabled_func = function() return plugin:sourceDb(source) ~= nil end,
                checked_func = function() return settings:fallbackEnabled(source) and plugin:sourceDb(source) ~= nil end,
                callback = function(touchmenu)
                    settings:set("fallback_" .. source, not settings:fallbackEnabled(source))
                    apply(touchmenu)   -- Wiktionary's words can decide the pinyin drawn
                end,
            }
            if source == "moe" then
                for _j, kind in ipairs({ "chars", "words" }) do
                    items[#items + 1] = plugin:moeModeItem(kind)
                end
            elseif source == "cbdb" then
                items[#items + 1] = plugin:cbdbModeItem()
            end
        end
    end
    items[#items + 1] = {
        text = _("Order"),
        help_text = _("The order of the dictionaries after CC-CEDICT, which is always first: for a word CC-CEDICT lacks, the first one that has it gives its entry."),
        keep_menu_open = true,
        callback = function(touchmenu) plugin:showOrder(function()
            fill()
            if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
        end) end,
    }
    local collapse = {}
    for _i, n in ipairs(Settings.COLLAPSE_LINES) do
        collapse[#collapse + 1] = {
            text = ChineseHelper.collapseLabel(n), radio = true, keep_menu_open = true,
            checked_func = function() return settings:collapseLines() == n end,
            callback = function() settings:set("collapse_lines", n) end,
        }
    end
    items[#items + 1] = {
        text_func = function()
            return T(_("Collapse long entries: %1"), ChineseHelper.collapseLabel(settings:collapseLines()))
        end,
        help_text = _("An entry shown Always (MOE under CC-CEDICT's) is cut to this many lines, ending in a small grey [Tap to show more]: tap it to see the rest, and [Tap to show less] at the end to cut it again. CC-CEDICT's entries and an entry that is a word's only one are always shown in full."),
        sub_item_table = collapse,
        separator = true,
    }
    fixed = #items
    fill()
    return items
end

-- "Classical mode" (#53, #56): the Classical dictionary's entry first in the
-- popup, in full, above the tapped character's CC-CEDICT entry. The same
-- setting as the popup's 文言 Mode button. Needs a database with the
-- classical table.
function ChineseHelper:classicalItem()
    local plugin, settings = self, self.settings
    return {
        text = _("Classical mode"),
        help_text = _("For reading classical Chinese (文言). Every popup shows the Classical dictionary's entries first, in full: the tapped character's, then those of the words around it. Each lists every classical sense of the character or word, commonest first, numbered, and no modern-only senses. Everything else follows below, in the same order as without the mode. A character or word with no classical senses adds nothing. The 文言 Mode button at the top of each popup turns this on (文言 Mode ✓) and off. The Classical dictionary is condensed from Chinese Notes, English Wiktionary, Unihan and CC-CEDICT."),
        enabled_func = function()
            local db = plugin:db()
            return db ~= nil and db:hasClassical()
        end,
        checked_func = function() return settings:classicalEnabled() end,
        callback = function() settings:set("classical_mode", not settings:classicalEnabled()) end,
    }
end

-- "Dictionary text" (#48): each dictionary's text as its source writes it,
-- or in simplified characters. Applies from the next popup.
function ChineseHelper:dictTextItem()
    local settings = self.settings
    local names = { original = _("original"), simplified = _("simplified") }
    local function choice(value, label)
        return { text = label, radio = true, keep_menu_open = true,
                 checked_func = function() return settings:dictText() == value end,
                 callback = function() settings:set("dict_text", value) end }
    end
    return {
        text_func = function() return T(_("Dictionary text: %1"), names[settings:dictText()]) end,
        help_text = _("Original: each dictionary's text as its source writes it: Wiktionary's glosses quote Chinese the way Wiktionary does (廩／廪), and CC-CEDICT names both forms in its cross-references (variant of 夠|够 gòu). Simplified: the same text in simplified characters (variant of 够 gòu). The head lines (头发 頭髮) are not changed, and nor is the text of dictionaries that are simplified already (Xinhua, Moegirlpedia). MOE's 重編國語辭典 and 成語典 are always shown as MOE writes them, in traditional characters: their licence does not allow changing them."),
        sub_item_table = {
            choice("original", _("Original: as each dictionary writes it (default)")),
            choice("simplified", _("Simplified characters")),
        },
        separator = true,
    }
end

-- "1 line", "2 lines", "3 lines", "never".
function ChineseHelper.collapseLabel(n)
    if n == 0 then return _("never") end
    return n == 1 and _("1 line") or T(_("%1 lines"), n)
end

-- "Off", "Pinyin" or "Tone marks" for an annotation state (#94).
function ChineseHelper:stateLabel(state)
    if state == Settings.STYLE_TONES then return _("Tone marks") end
    if state == Settings.STYLE_PINYIN then return _("Pinyin") end
    return _("Off")
end

------------------------------------------------------------------------
-- Gesture Manager actions (#95)
------------------------------------------------------------------------

-- Reader-only actions any gesture can be bound to in Gesture Manager
-- (Taps and gestures > Gesture manager). Called from init and again whenever
-- KOReader's Dispatcher asks (its DispatcherRegisterActions event).
-- Dispatcher reads a string action's choices once and keeps them, so "set
-- annotations" always lists all three; with Tone marks mode off, Tone marks
-- turns the mode on (a gesture bound to tone marks is an explicit ask for them).
ChineseHelper.ACTIONS = {
    { "chinesehelper_cycle_annotations", { category = "none", event = "ChineseHelperCycleAnnotations",
        title = _("Chinese helper: cycle annotations"), reader = true } },
    { "chinesehelper_set_annotations", { category = "string", event = "ChineseHelperSetAnnotations",
        title = _("Chinese helper: set annotations"), reader = true,
        args = { Settings.STATE_OFF, Settings.STYLE_PINYIN, Settings.STYLE_TONES },
        toggle = { _("off"), _("pinyin"), _("tone marks") } } },
    { "chinesehelper_toggle_popups", { category = "none", event = "ChineseHelperTogglePopups",
        title = _("Chinese helper: toggle tap popups"), reader = true, separator = true } },
}

function ChineseHelper:onDispatcherRegisterActions()
    local ok, Dispatcher = pcall(require, "dispatcher")
    if not ok or type(Dispatcher) ~= "table" or not Dispatcher.registerAction then return end
    for _, action in ipairs(ChineseHelper.ACTIONS) do
        Dispatcher:registerAction(action[1], action[2])
    end
end

-- A short notification, KOReader's own as for any gesture action (none
-- when the reader has turned gesture notifications off).
function ChineseHelper:notify(text)
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification and Notification.notify then
        pcall(Notification.notify, Notification, text, Notification.SOURCE_DISPATCHER)
    end
end

-- Annotations set to `state` ("off", "pinyin" or "tones"), saved, the page
-- redrawn and a notification. Returns the state actually set.
function ChineseHelper:showAnnotations(state)
    self.settings:setAnnotationState(state)
    state = self.settings:annotationState()
    self.annotator:apply()
    self:notify(state == Settings.STATE_OFF and _("Annotations off") or self:stateLabel(state))
    return state
end

-- "Chinese helper: cycle annotations": Off → Pinyin → Tone marks → Off, or
-- Off ↔ Pinyin with Tone marks mode off.
function ChineseHelper:cycleAnnotations()
    return self:showAnnotations(self.settings:nextAnnotationState())
end

function ChineseHelper:onChineseHelperCycleAnnotations()
    self:cycleAnnotations()
    return true
end

function ChineseHelper:onChineseHelperSetAnnotations(state)
    if state ~= Settings.STATE_OFF and state ~= Settings.STYLE_PINYIN and state ~= Settings.STYLE_TONES then
        return true
    end
    if state == Settings.STYLE_TONES and not self.settings:toneModeEnabled() then
        self.settings:setToneMode(true)
        self.settings:setAnnotationState(state)
        self.annotator:apply()
        self:notify(_("Tone marks (Tone marks mode turned on)"))
        return true
    end
    self:showAnnotations(state)
    return true
end

-- "Chinese helper: toggle tap popups" (the menu's Tap characters for popup).
function ChineseHelper:onChineseHelperTogglePopups()
    local on = not self.settings:popupEnabled()
    self.settings:set("popup_enabled", on)
    self.tap:update()
    self:notify(on and _("Tap popups on") or _("Tap popups off"))
    return true
end

-- The bottom-left square (#94) is gone (#95). A reader who had it on is told
-- once how to get it back as a Gesture Manager binding; the old setting is
-- cleared either way. Gesture Manager's own settings are never written.
function ChineseHelper:retireCornerOnce()
    if not self.settings:retireCornerCycle() then return false end
    UIManager:show(InfoMessage:new{
        text = _("Chinese helper: the 2 cm bottom-left square that cycled annotations has been removed.\n\nTo get it back, bind \"Chinese helper: cycle annotations\" to the bottom-left corner tap (or any gesture) in Gesture Manager: Settings ▸ Taps and gestures ▸ Gesture manager ▸ Tap corner ▸ Bottom left."),
    })
    return true
end

-- "Known & remind-me readings" (#26): the counts, the list (a tap clears
-- one mark), and Clear all (confirmed). With Tone marks mode on (#94), the
-- tone marks list too, labelled apart.
function ChineseHelper:marksItem()
    local plugin, settings = self, self.settings
    local function counts(tone)
        local ok, marks = pcall(tone and plugin.toneMarks or plugin.marks, plugin)
        if not ok then return 0, 0 end
        return marks:count()
    end
    local function listItems(tone)
        local get = function() return tone and plugin:toneMarks() or plugin:marks() end
        return {
            {
                text = tone and _("Show tone marks (tap one to clear it)") or _("Show marks (tap one to clear it)"),
                enabled_func = function() local k, r = counts(tone); return k + r > 0 end,
                callback = function(touchmenu) plugin:showMarks(touchmenu, tone) end,
            },
            {
                text = tone and _("Clear all tone marks") or _("Clear all marks"),
                enabled_func = function() local k, r = counts(tone); return k + r > 0 end,
                keep_menu_open = true,
                callback = function(touchmenu)
                    local ConfirmBox = require("ui/widget/confirmbox")
                    local known, remind = counts(tone)
                    UIManager:show(ConfirmBox:new{
                        text = T(tone and _("Clear all tone marks (%1 known, %2 remind)?")
                            or _("Clear all marks (%1 known, %2 remind)?"), known, remind),
                        ok_text = _("Clear all"),
                        ok_callback = function()
                            get():clearAll()
                            plugin.annotator:refreshPage()
                            if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
                        end,
                    })
                end,
            },
        }
    end
    return {
        text_func = function()
            local known, remind = counts()
            if settings:toneModeEnabled() then
                local tk, tr = counts(true)
                return T(_("Known & remind-me: readings %1 + %2, tones %3 + %4"), known, remind, tk, tr)
            end
            return T(_("Known & remind-me readings: %1 known, %2 remind"), known, remind)
        end,
        help_text_func = function()
            local text = T(_("In a popup opened from the page, the button at the right of the title bar marks the tapped character in the reading it has there. I know: that reading never gets pinyin, at any threshold, in every book; its other readings are unchanged. Remind me: it always gets pinyin, at every occurrence, even when common. Tap the button again to clear the mark. The page changes at once. The marks are kept in %1, outside the plugin's folder, so updates and reinstalls keep them: back that file up to keep them, or copy it to another device."), ChineseHelper.marksPath())
            if settings:toneModeEnabled() then
                text = text .. "\n\n" .. T(_("With tone marks on the page, the button marks the tone instead (I know the tone of háng, Remind me: tone of háng), in a list of its own: a tone mark never changes a pinyin mark, or the reverse. Counts are known + remind. The tone marks are kept in %1."), ChineseHelper.toneMarksPath())
            end
            return text
        end,
        keep_menu_open = true,
        separator = true,
        sub_item_table_func = function()
            local items = listItems(false)
            if settings:toneModeEnabled() then
                for _i, item in ipairs(listItems(true)) do items[#items + 1] = item end
            end
            return items
        end,
    }
end

-- The list of marks, one line per character and reading; a tap clears that
-- mark and shows the list again. tone: the tone marks list (#94).
function ChineseHelper:showMarks(touchmenu, tone)
    local KeyValuePage = require("ui/widget/keyvaluepage")
    local marks = tone and self:toneMarks() or self:marks()
    local plugin = self
    local page
    local kv = {}
    for _i, m in ipairs(marks:list()) do
        kv[#kv + 1] = {
            m.char .. "  " .. m.reading,
            m.state == "known" and _("known") or _("remind me"),
            callback = function()
                marks:clearEntry(m)
                plugin.annotator:refreshPage()
                if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
                UIManager:close(page)
                if #marks:list() > 0 then plugin:showMarks(touchmenu, tone) end
            end,
        }
    end
    page = KeyValuePage:new{ title = tone and _("Known & remind-me tones") or _("Known & remind-me readings"), kv_pairs = kv }
    UIManager:show(page)
end

-- MOE's Characters ("chars") or Words mode item: Off / Fallback / Always.
function ChineseHelper:moeModeItem(kind)
    local plugin, settings = self, self.settings
    local key = kind == "words" and "moe_words" or "moe_chars"
    local labels = {
        off = _("Off"),
        fallback = _("Fallback: only when CC-CEDICT lacks it (default)"),
        always = _("Always: also under CC-CEDICT's entry"),
    }
    local sub = {}
    for _i, mode in ipairs(Settings.MOE_MODES) do
        sub[#sub + 1] = {
            text = labels[mode], radio = true, keep_menu_open = true,
            checked_func = function() return settings:moeMode(kind) == mode end,
            callback = function() settings:set(key, mode) end,
        }
    end
    return {
        text_func = function()
            local what = kind == "words" and _("MOE for words: %1") or _("MOE for single characters: %1")
            return "    " .. T(what, ChineseHelper.MOE_MODE_NAMES[settings:moeMode(kind)])
        end,
        help_text = _("Always: MOE's entry is shown under CC-CEDICT's too, collapsed (for a single character: between CC-CEDICT's entry and the components), with its classical senses and the readings CC-CEDICT does not list (marked \"not in CC-CEDICT\"). Fallback (the default): only when CC-CEDICT does not have it. MOE never decides the pinyin drawn."),
        enabled_func = function() return settings:fallbackEnabled("moe") and plugin:sourceDb("moe") ~= nil end,
        sub_item_table = sub,
    }
end

-- CBDB's mode item (#88): Off / Fallback / Always (the default).
function ChineseHelper:cbdbModeItem()
    local plugin, settings = self, self.settings
    local labels = {
        off = _("Off"),
        fallback = _("Fallback: only when CC-CEDICT lacks it"),
        always = _("Always: also under CC-CEDICT's entry (default)"),
    }
    local sub = {}
    for _i, mode in ipairs(Settings.MOE_MODES) do
        sub[#sub + 1] = {
            text = labels[mode], radio = true, keep_menu_open = true,
            checked_func = function() return settings:cbdbMode() == mode end,
            callback = function() settings:set("cbdb_mode", mode) end,
        }
    end
    return {
        text_func = function()
            return "    " .. T(_("CBDB: %1"), ChineseHelper.MOE_MODE_NAMES[settings:cbdbMode()])
        end,
        help_text = _("Always (the default): CBDB's entry for a well-known person, an office title or a book title in 《》 is shown right after CC-CEDICT's entry for the word, collapsed, even when CC-CEDICT has the word too: 王安石's dates, 字, 號 and home town under CC-CEDICT's one line. Fallback: only for words CC-CEDICT lacks. Off: CBDB is not used. CBDB never decides the pinyin drawn."),
        enabled_func = function() return settings:fallbackEnabled("cbdb") and plugin:sourceDb("cbdb") ~= nil end,
        sub_item_table = sub,
    }
end

-- KOReader's SortWidget over the dictionaries after CC-CEDICT; on_done()
-- after the new order is saved.
function ChineseHelper:showOrder(on_done)
    local SortWidget = require("ui/widget/sortwidget")
    local item_table = {}
    for _i, source in ipairs(self.settings:fallbackOrder()) do
        item_table[#item_table + 1] = { text = ChineseHelper.SOURCE_NAMES[source], source = source }
    end
    UIManager:show(SortWidget:new{
        title = _("Dictionaries after CC-CEDICT"),
        item_table = item_table,
        callback = function()
            local order = {}
            for _i, item in ipairs(item_table) do order[#order + 1] = item.source end
            self.settings:setFallbackOrder(order)
            if on_done then on_done() end
        end,
    })
end

-- "0 mm (off)", "2.5 mm", "5 mm", "7.5 mm", "10 mm".
function ChineseHelper:edgeLabel(mm)
    local text = (mm == math.floor(mm)) and string.format("%d mm", mm) or string.format("%.1f mm", mm)
    return mm == 0 and T(_("%1 (off)"), text) or text
end

function ChineseHelper:showStatus()
    local lines = { T(_("Chinese helper %1"), ChineseHelper.VERSION) }
    local db, err = self:db()
    if not db then
        lines[#lines + 1] = T(_("Data not loaded: %1"), tostring(err))
    else
        local ok, meta = pcall(db.meta, db)
        if ok then
            lines[#lines + 1] = T(_("CC-CEDICT %1 (%2 entries)"), (meta.cedict_date or "?"):sub(1, 10),
                meta.cedict_entries or "?")
        end
        for _i, line in ipairs(self:fallbackStatus()) do lines[#lines + 1] = line end
        if ok and meta.components then
            lines[#lines + 1] = T(_("Character components: %1 (%2 characters)"),
                self.settings:componentsEnabled() and _("on") or _("off"), meta.components)
        end
        if session.readings_ms then
            lines[#lines + 1] = T(_("Reading tables loaded in %1 ms"), string.format("%.0f", session.readings_ms))
        end
    end
    local stats = self.annotator.last_stats
    if stats and self.settings:pinyinEnabled() then
        lines[#lines + 1] = T(_("This page: %1 characters read, %2 annotated (%3 unusual readings) in %4 ms"),
            stats.items, stats.annotated, stats.special or 0, string.format("%.0f", stats.ms or 0))
    end
    local special = session.special
    if self.settings:specialEnabled() and special then
        lines[#lines + 1] = T(_("Unusual readings: %1 words, %2 overlap guards; loaded in %3 ms, %4 KB"),
            special.count, special.guard_count or 0, string.format("%.0f", special.load_ms or 0),
            string.format("%.0f", special.kb or 0))
    end
    local Device = require("device")
    local dpi = Device.screen and Device.screen.getDPI and Device.screen:getDPI()
    lines[#lines + 1] = T(_("Edge pass-through: %1 = %2 px (screen %3 dpi)"), self:edgeLabel(self.settings:edgeMm()),
        self.tap:edgeBand(), tostring(dpi))
    if self.tap.last_tap then
        lines[#lines + 1] = T(_("Last tap: %1"), self.tap.last_tap)
    end
    UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
end

return ChineseHelper
