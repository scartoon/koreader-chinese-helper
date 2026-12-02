-- Tone marks on the page (#94, ch_tones.lua): the tone of a reading, the mark
-- drawn for it and for the uncertainty pair under each setting, and the
-- resolver's readings turned into marks as the annotator does it (spoken
-- tones of 一 and 不, the pair, marks from the tone list only).
local Tones = require("ch_tones")
local Marks = require("ch_marks")
local Resolve = require("ch_resolve")
local H = require("sq3_shim")
local eq = H.eq

-- The five tones, ü, capitals, syllabic n and m, combining marks.
eq(Tones.of("mā"), 1); eq(Tones.of("háng"), 2); eq(Tones.of("hǎo"), 3); eq(Tones.of("shì"), 4)
eq(Tones.of("le"), 5, "neutral: no mark"); eq(Tones.of("de"), Tones.NEUTRAL)
eq(Tones.of("lǜ"), 4); eq(Tones.of("nǚ"), 3); eq(Tones.of("lǘ"), 2); eq(Tones.of("lǖ"), 1); eq(Tones.of("lü"), 5)
eq(Tones.of("Ān"), 1); eq(Tones.of("ń"), 2); eq(Tones.of("ň"), 3); eq(Tones.of("ǹg"), 4); eq(Tones.of("ḿ"), 2)
eq(Tones.of("m\204\132"), 1, "m + combining macron"); eq(Tones.of("e\204\140"), 3)
eq(Tones.of(""), nil); eq(Tones.of(nil), nil); eq(Tones.of(" "), nil)

-- The glyphs: ˉ U+02C9, ˊ U+02CA, ˇ U+02C7, ˋ U+02CB, · U+00B7.
eq(table.concat(Tones.GLYPHS, ""), "\203\137\203\138\203\135\203\139\194\183")
eq(Tones.label("mā"), "ˉ"); eq(Tones.label("háng"), "ˊ"); eq(Tones.label("hǎo"), "ˇ")
eq(Tones.label("shì"), "ˋ"); eq(Tones.label("le"), "·")
eq(Tones.label(nil), nil); eq(Tones.label(""), nil)

-- The uncertainty pair: one tone -> one mark under every setting; two
-- tones -> both (most likely first, side by side), the best one's, or none.
for _, mode in ipairs({ "both", "best", "skip" }) do
    eq(Tones.label("qín/tán", mode), "ˊ", "same tone, " .. mode)
end
eq(Tones.label("xíng/háng", "both"), "ˊ")
eq(Tones.label("de/děi", "both"), "· ˇ")
eq(Tones.label("děi/de", "both"), "ˇ ·", "most likely first")
eq(Tones.label("de/děi", "best"), "·")
eq(Tones.label("de/děi", "skip"), nil)
eq(Tones.resolveMode("skip"), "both"); eq(Tones.resolveMode("best"), "best"); eq(Tones.resolveMode("both"), "both")

-- Tones.apply: the mark in draw=, tone=true, the reading kept in text= (the
-- popup's), and nothing-to-draw left out.
local g = Tones.apply({ { text = "háng", index = 1 }, { text = "de/děi", index = 2 }, { text = "le", index = 3 } }, "skip")
eq(#g, 2); eq(g[1].draw, "ˊ"); eq(g[1].text, "háng"); eq(g[1].tone, true); eq(g[2].draw, "·"); eq(g[2].index, 3)

-- Through the resolver, against the real database, as ch_annotator.lua does
-- in tone style.
local data = H.readings()
local function items_of(text)
    local items, joined = {}, false
    for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if Resolve.single_char(ch) and not ch:match("^\227\128") and not ch:match("^\239\188") then
            items[#items + 1] = { text = ch, joined = joined }
            joined = true
        else
            joined = false
        end
    end
    return items
end
local function tones(text, opts)
    opts = opts or {}
    local items = items_of(text)
    local uncertain = opts.uncertain or "both"
    local glosses = {}
    for _, a in ipairs(Resolve.annotate(data, items, opts.threshold or 0, Tones.resolveMode(uncertain), nil,
            opts.marks, opts.spoken)) do
        glosses[#glosses + 1] = { text = a.reading, index = a.index }
    end
    local out = {}
    for _, gl in ipairs(Tones.apply(glosses, uncertain)) do
        out[#out + 1] = items[gl.index].text .. gl.draw
    end
    return table.concat(out, " ")
end
-- Learner mode: every character.
eq(tones("我们好"), "我ˇ 们· 好ˇ")
-- Spoken tones: 一个 yí gè, 不是 bú shì; off, the dictionary's yī, bù.
eq(tones("一个", { spoken = true }), "一ˊ 个·", "个 is ge in 一个")
eq(tones("不是", { spoken = true }), "不ˊ 是ˋ")
eq(tones("一个"), "一ˉ 个·"); eq(tones("不是"), "不ˋ 是ˋ")
-- The pair: 覃 qín/tán (one tone) gets ˊ under every setting, skip included;
-- 得 alone (de/děi) gets both, the best one's, or nothing.
for _, mode in ipairs({ "both", "best", "skip" }) do
    eq(tones("姓覃", { threshold = 3500, uncertain = mode }), "覃ˊ", "覃, " .. mode)
end
local function store()
    return { read = function() return {}, false end, write = function() return true end, setAside = function() end }
end
local reminded = Marks.new{ store = store(), tone = true }
reminded:set("得", "de", "remind")
eq(tones("写得好", { threshold = 3500, marks = reminded, uncertain = "both" }), "得· ˇ")
eq(tones("写得好", { threshold = 3500, marks = reminded, uncertain = "skip" }), "")
-- A known tone: bare.
local known = Marks.new{ store = store(), tone = true }
known:set("我", "wǒ", "known")
eq(tones("我们好", { marks = known }), "们· 好ˇ")

-- Separate lists (#94): each its own file; a mark in one leaves the other
-- alone, and each loads and saves on its own.
local function file_store(content)
    local st = { content = content, writes = 0 }
    st.read = function() if st.content == nil then return {}, false end return st.content, true end
    st.write = function(d) st.writes = st.writes + 1; st.content = d; return true end
    st.setAside = function() end
    return st
end
local pst = file_store({ version = 1, marks = { ["行"] = { ["háng"] = "known" } } })
local tst = file_store(nil)
local pinyin_marks, tone_marks = Marks.new{ store = pst }, Marks.new{ store = tst, tone = true }
eq(pinyin_marks:get("行", "háng"), "known"); eq(tone_marks:get("行", "háng"), nil)
tone_marks:set("行", "háng", "remind")
eq(tone_marks:get("行", "háng"), "remind"); eq(pinyin_marks:get("行", "háng"), "known")
eq(pst.writes, 0, "the pinyin file untouched"); eq(tst.writes, 1)
eq(tst.content.marks["行"]["háng"], "remind")
pinyin_marks:clear("行", "háng")
eq(tone_marks:get("行", "háng"), "remind"); eq(tst.writes, 1, "the tone file untouched")
-- Reloaded from its file: the tone mark is back.
eq(Marks.new{ store = tst, tone = true }:get("行", "háng"), "remind")
-- The popup's wording.
local CHECK = Marks.CHECK
eq(tone_marks:button("行", "háng", true).text, "Reminding tone of háng " .. CHECK)
tone_marks:clear("行", "háng")
eq(tone_marks:button("行", "háng", true).text, "I know the tone of háng")
eq(tone_marks:button("行", "háng", false).text, "Remind me: tone of háng")
tone_marks:set("行", "háng", "known")
eq(tone_marks:button("行", "háng", true).text, "Known tone of háng " .. CHECK)
eq(pinyin_marks:button("行", "háng", true).text, "I know háng", "the pinyin list's wording unchanged")

print("tone marks: ok")
