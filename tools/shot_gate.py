#!/usr/bin/env python3
"""The screenshot gate: what the plugin's own Lua code draws on a page of
text, and what its popup shows for a tap, with every fallback dictionary
installed (the plugin database plus the files in --files, as on the device).

    .venv/bin/python tools/shot_gate.py --threshold 3500 --text "...页面文字..." --tap 涓
    .venv/bin/python tools/shot_gate.py --threshold 3500 --text-file page.txt --tap 茴:2

--text is the page's text exactly as it is on screen. "|" toggles between
the page and context off the page (as tests/sq3_shim.lua's H.items): text
before the first "|" is the end of the previous page, so "前页|本页|后页".
--tap X:N taps the N-th X on the page (default the first).

It prints the drawn pinyin ("char=reading" in page order) and each popup as
labelled blocks, markers included. tools/make_screenshots.py calls gate()
and compares the result with what each shot expects before saving it.

The code path is ch_tap.lua's showPopup/present, rebuilt from the same
modules (ch_resolve, ch_popup_model, ch_components, ch_db, ch_text) as
tests/test_integration.lua does, with main.lua's fallback lookup: every
source in Settings' default order, one source per word, readings decided by
the sources in main.lua's READING_SOURCES only.
"""
import argparse
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tests"))
sys.path.insert(0, os.path.join(ROOT, "tools"))
from run import DB_PATH, PLUGIN, LuaRuntime, SQLiteBridge  # noqa: E402

LUA = r'''
local SQ3 = require("sq3_shim").SQ3
local DB = require("ch_db")
local Resolve = require("ch_resolve")
local Model = require("ch_popup_model")
local Text = require("ch_text")
local Components = require("ch_components")
local Settings = require("ch_settings")

local G = {}

-- main.lua's READING_SOURCES, read from the file so the gate cannot drift.
local function reading_sources()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua"))
    local src = f:read("*a")
    f:close()
    local body = assert(src:match("ChineseHelper%.READING_SOURCES = (%b{})"))
    local out = {}
    for name in body:gmatch("([%w_]+)%s*=%s*true") do out[name] = true end
    return out
end

function G.open(files)
    local main = assert(DB.open(DB_PATH, SQ3))
    local settings = Settings.new(nil)    -- the defaults: every source on
    local sources = {}
    for _, source in ipairs(settings:fallbackOrder()) do
        if settings:fallbackEnabled(source) then
            local db
            if source == "wikt" or source == "wp" then
                db = main
            elseif source == "moe" or source == "idioms" then
                -- Bundled (#86): the plugin's data/moe/.
                db = assert(require("ch_moe").open(PLUGIN_DIR .. "/data/moe/moe.sqlite",
                    source == "moe" and "revised" or "idioms", SQ3))
            elseif source == "cbdb" then
                -- Bundled (#91): the plugin's data/cbdb/.
                db = assert(DB.open(PLUGIN_DIR .. "/data/cbdb/chinesehelper-cbdb.sqlite", SQ3))
            elseif files[source] then
                db = assert(DB.open(files[source], SQ3))
            end
            if db then sources[#sources + 1] = { source = source, db = db } end
        end
    end
    -- main.lua's moeHasCovered and alwaysTexts: with a rebuilt MOE file,
    -- the texts MOE shows Always (the defaults: single characters).
    local moe_db
    for _, src in ipairs(sources) do if src.source == "moe" then moe_db = src.db end end
    local covered = moe_db ~= nil and moe_db:hasCovered()
    local function always_texts(texts)
        local chars, words = settings:moeMode("chars"), settings:moeMode("words")
        if (chars ~= "always" and words ~= "always") or not covered then return {} end
        local out = {}
        for _, t in ipairs(texts) do
            local single = select(2, t:gsub("[^\128-\191]", "")) == 1
            if (single and chars == "always") or (not single and words == "always") then out[#out + 1] = t end
        end
        return out
    end
    -- main.lua's fallbackLookup: with `always`, MOE's file is asked once for
    -- those and `words` together (covered rows included); second value:
    -- every MOE row for the `always` texts.
    local function lookup(words, only, always)
        local remaining, out, fetched, always_rows = words, {}, {}, {}
        for _, src in ipairs(sources) do
            local want_always = always ~= nil and #always > 0 and src.source == "moe"
            if #remaining == 0 and not want_always then break end
            if not only or only[src.source] then
                local rows = fetched[src.db]
                if not rows and want_always then
                    local list, seen, wanted = {}, {}, {}
                    for _, l in ipairs({ words, always }) do
                        for _, w in ipairs(l) do
                            if not seen[w] then list[#list + 1], seen[w] = w, true end
                        end
                    end
                    for _, w in ipairs(always) do wanted[w] = true end
                    rows = {}
                    for _, row in ipairs(src.db:fallbackAll(list)) do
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
                for _, row in ipairs(rows) do
                    if (row.source or src.source) == src.source then
                        row.source = src.source
                        got[#got + 1] = row
                    end
                end
                local kept
                kept, remaining = Model.takeFallback(remaining, got)
                for _, row in ipairs(kept) do out[#out + 1] = row end
            end
        end
        return out, always_rows
    end
    local only = reading_sources()
    local names = {}
    for _, src in ipairs(sources) do if only[src.source] then names[#names + 1] = src.source end end
    local data = main:readings()
    data:setFallback(function(list) return lookup(list, only) end, table.concat(names, ","))
    local idiom_sources = { idioms = true, xinhua = true }
    local function idioms(words)
        local rows = {}
        for _, src in ipairs(sources) do
            if idiom_sources[src.source] then
                for _, row in ipairs(src.db:idioms(words)) do
                    row.source = src.source
                    rows[#rows + 1] = row
                end
            end
        end
        Model.chooseText(rows, settings:dictText() == "simplified")
        return Model.pickIdioms(rows, settings:fallbackOrder())
    end
    local names_all = {}
    for _, src in ipairs(sources) do names_all[#names_all + 1] = src.source end
    return { main = main, data = data, special = main:special(), lookup = lookup, idioms = idioms,
             always_texts = always_texts, covered = covered,
             settings = settings, sources = table.concat(names_all, ",") }
end

-- Engine-like items: tests/sq3_shim.lua's H.items, with each item's
-- character position in the text.
local function items_of(text)
    local items, joined, on_page, pos = {}, false, true, 0
    if text:find("|", 1, true) then on_page = false end
    for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if ch == "|" then
            on_page = not on_page
        elseif Resolve.single_char(ch) and not ch:match("^\227\128") and not ch:match("^\239\188") then
            items[#items + 1] = { text = ch, joined = joined, on_page = on_page, pos = pos }
            joined = true
        else
            joined = false
        end
        pos = pos + 1
    end
    return items
end

-- known: { {char, reading}, ... } marked known (ch_marks.lua), as the
-- device's marks file holds them for a shot.
local function marks_of(known)
    if not known or #known == 0 then return nil end
    local content = { version = 1, marks = {} }
    for _, k in ipairs(known) do
        content.marks[k[1]] = content.marks[k[1]] or {}
        content.marks[k[1]][k[2]] = "known"
    end
    return require("ch_marks").new{ store = { read = function() return content, true end } }:load()
end

function G.annotate(g, text, threshold, mode, known)
    local items = items_of(text)
    local out = {}
    -- Spoken tones of 一 and 不 (#37): the setting's default, on in learner mode.
    for _, a in ipairs(Resolve.annotate(g.data, items, threshold, mode, g.special, marks_of(known), threshold == 0)) do
        out[#out + 1] = { index = a.index, char = items[a.index].text, reading = a.reading,
                          special = a.special and true or false }
    end
    return out, items
end

-- The popup as Tap:present builds it: { blocks = { {label, head, lines, note} }, buttons = {...} }.
local function present(g, char, cands, rows, matches, annotated)
    local bodies_ok, comp = pcall(function()
        local c, via, changes = Components.resolve(char,
            function(list) return g.main:components(list) end, cands, rows)
        return c and { c = c, via = via, changes = changes }
    end)
    assert(bodies_ok, comp)
    -- Tap:attachIdioms
    local words = {}
    for _, m in ipairs(matches) do if m.len and m.len > 1 then words[#words + 1] = m.word end end
    if #words > 0 then Model.attachIdioms(matches, g.idioms(words)) end
    local blocks = Model.blocks(matches, char, annotated, "**", "**", g.settings:headForms())
    local buttons = {}
    for _, m in ipairs(matches) do buttons[#buttons + 1] = m.word end
    for _, c in ipairs(Model.chuchu(matches)) do buttons[#buttons + 1] = c.text .. "(" .. c.word .. ")" end
    local first = matches[1]
    local own = (first and first.len == 1) and 2 or 1
    local block = comp and Components.block(comp.c, "**", "**", comp.via, comp.changes)
    if block then   -- below the character's own entry and its MOE Always entry
        local at = own
        if at == 2 then
            while blocks[at] and blocks[at].always do at = at + 1 end
        end
        table.insert(blocks, at, block)
    end
    if g.settings:wordsFirst() then   -- Words first (#71): the character's group below the words
        local n = own == 2 and 1 or 0
        while n > 0 and blocks[n + 1] and blocks[n + 1].always do n = n + 1 end
        if block then n = n + 1 end
        Model.wordsFirst(blocks, n)
    end
    if g.classical then   -- Classical mode (#53, #56): first, above everything
        local cl = Model.classicalBlocks(g.main:classical(char), char, Model.tradPick(cands, rows), "**", "**",
            g.settings:headForms())
        local mw = {}
        for _, m in ipairs(matches) do mw[#mw + 1] = m.word end
        for _, b in ipairs(Model.classicalWordBlocks(g.main:classicalWords(mw), matches, "**", "**",
                g.settings:headForms())) do
            cl[#cl + 1] = b
        end
        for k, b in ipairs(cl) do table.insert(blocks, k, b) end
    end
    Model.chineseLast(blocks)
    local label_mode = g.settings:labelMode()
    local function label(source)
        if label_mode == "none" then return false end
        return Model.SOURCE_LABELS[source] or source
    end
    local out = {}
    for _, b in ipairs(blocks) do
        local head = b.head or false
        out[#out + 1] = { label = label(b.source), head = head, lines = b.lines,
                          always = b.always and true or false,
                          note = b.note and { label = label(b.note.source), text = b.note.text } or false }
    end
    return { blocks = out, buttons = buttons, chuchu = Model.chuchu(matches) }
end

function G.popup(g, text, threshold, mode, char, nth)
    local items = items_of(text)
    local i, seen = nil, 0
    for k, item in ipairs(items) do
        if item.text == char and item.on_page ~= false then
            seen = seen + 1
            if seen == nth then i = k break end
        end
    end
    assert(i, char .. " #" .. nth .. " not on the page")
    local left, right = {}, {}
    local k = i
    while #left < 7 and items[k].joined and items[k - 1] do
        k = k - 1
        table.insert(left, 1, items[k].text)
    end
    k = i
    while #right < 7 and items[k + 1] and items[k + 1].joined do
        k = k + 1
        right[#right + 1] = items[k].text
    end
    local drawn
    for _, a in ipairs(Resolve.annotate(g.data, items, threshold, mode, g.special, nil, threshold == 0)) do
        if a.index == i then drawn = a.dict or a.reading end
    end
    local chosen, decided, unsure, source, _, _, path = Resolve.forPopup(g.data, items, i, mode, g.special, drawn)
    local cands, texts = Text.candidates(left, char, right)
    local rows = g.main:lookup(texts)
    local fallback, always = g.lookup(Model.uncovered(texts, rows), nil, g.always_texts(texts))
    for _, r in ipairs(fallback) do rows[#rows + 1] = r end
    -- Dictionary text (#48), as Tap:lookup picks it (the shots pin the default).
    Model.chooseText(rows, g.settings:dictText() == "simplified")
    Model.chooseText(always, g.settings:dictText() == "simplified")
    g.data:prefetch(texts)
    local matches = Model.matches{
        cands = cands, rows = rows, chosen = chosen, annotated = drawn ~= nil, decided = decided,
        unsure = unsure, order = g.settings:fallbackOrder(), always = always,
        default = select(2, g.data:char(char)), path = path,
        wordReading = function(w) return Resolve.wordReading(g.data, w) end,
    }
    local p = present(g, char, cands, rows, matches, drawn ~= nil)
    p.header = table.concat(left) .. "**" .. char .. "**" .. table.concat(right)
    p.drawn = drawn or false
    p.chosen = chosen or false
    p.pos = items[i].pos
    return p
end

return G
'''

FILES_DIR = os.path.join(ROOT, "build")
LOCAL_SOURCES = ("xinhua", "moegirl")


def to_py(v):
    """Lua tables -> lists/dicts."""
    if hasattr(v, "items") and not isinstance(v, (str, bytes, dict)):
        d = dict(v.items())
        if d and all(isinstance(k, int) for k in d) and sorted(d) == list(range(1, len(d) + 1)):
            return [to_py(d[k]) for k in sorted(d)]
        return {k: to_py(x) for k, x in d.items()} if d else []
    return v


class Gate:
    def __init__(self, files_dir=FILES_DIR):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        g = self.lua.globals()
        g.PLUGIN_DIR = PLUGIN
        g.DB_PATH = DB_PATH
        g.PY_SQLITE = SQLiteBridge(self.lua)
        self.lua.execute(f'package.path = "{PLUGIN}/?.lua;{ROOT}/tests/?.lua;" .. package.path')
        self.G = self.lua.execute(LUA)
        files = {}
        for s in LOCAL_SOURCES:
            path = os.path.join(files_dir, f"chinesehelper-{s}.sqlite")
            if os.path.exists(path):
                files[s] = path
        missing = [s for s in LOCAL_SOURCES if s not in files]
        if missing:
            sys.exit(f"gate: missing optional dictionaries in {files_dir}: {', '.join(missing)}")
        self.g = self.G.open(self.lua.table_from(files))
        self.sources = self.g.sources
        if not self.g.covered:
            sys.exit("gate: no MOE data: build chinesehelper.koplugin/data/moe/ (tools/build_moe.py)")

    def annotate(self, text, threshold, mode="both", known=()):
        """[(char, reading, special)] in page order; known: (char, reading)
        pairs marked known."""
        lua_known = self.lua.table_from([self.lua.table_from(k) for k in known])
        anns, _ = self.G.annotate(self.g, text, threshold, mode, lua_known)
        rows = sorted((to_py(a) for a in anns.values()), key=lambda a: a["index"])
        return [(a["char"], a["reading"], a["special"]) for a in rows]

    def popup(self, text, threshold, char, nth=1, mode="both", classical=False):
        self.g.classical = classical
        try:
            return to_py(self.G.popup(self.g, text, threshold, mode, char, nth))
        finally:
            self.g.classical = False


def format_popup(p):
    out = []
    if p.get("header"):
        out.append(f"header: {p['header']}")
    for b in p["blocks"]:
        if b.get("label"):
            out.append(f"  [{b['label']}]" + (" Always" if b.get("always") else ""))
        if b.get("head"):
            out.append("  " + b["head"])
        out.extend("  " + line for line in b["lines"])
        if b.get("note"):
            n = b["note"]
            out.append(f"  [{n['label']}] {n['text']}" if n.get("label") else "  " + n["text"])
        out.append("")
    out.append("buttons: " + " | ".join(p["buttons"]))
    return "\n".join(out)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--threshold", type=int, default=3500)
    ap.add_argument("--mode", default="both")
    ap.add_argument("--text")
    ap.add_argument("--text-file")
    ap.add_argument("--tap", action="append", default=[])
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()
    text = args.text if args.text is not None else (open(args.text_file, encoding="utf-8").read()
                                                     if args.text_file else "")
    gate = Gate()
    print(f"sources: {gate.sources}")
    if text:
        anns = gate.annotate(text, args.threshold, args.mode)
        print(f"drawn at {args.threshold}: " + (" ".join(f"{c}={r}{'*' if s else ''}" for c, r, s in anns) or "none"))
    for t in args.tap:
        char, _, nth = t.partition(":")
        p = gate.popup(text, args.threshold, char, int(nth or 1), args.mode)
        print(f"\n== tap {char} #{nth or 1}: drawn {p['drawn'] or '-'}, chosen {p['chosen'] or '-'}")
        print(json.dumps(p, ensure_ascii=False, indent=1) if args.json else format_popup(p))


if __name__ == "__main__":
    main()
