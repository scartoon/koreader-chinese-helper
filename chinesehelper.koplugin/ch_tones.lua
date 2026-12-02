--[[--
Tone marks on the page (#94), drawn instead of pinyin: ˉ ˊ ˇ ˋ for the four
tones and · for the neutral tone, as Du Chinese does. Pure Lua, tested
offline (tests/test_tones.lua).

The tone is read from the toned reading the resolver gives, after the spoken
tones of 一 and 不, so it always agrees with the pinyin the same settings
would draw.
]]

local Tones = {}

Tones.NEUTRAL = 5
-- U+02C9, U+02CA, U+02C7, U+02CB, and U+00B7 for the neutral tone.
Tones.GLYPHS = { "ˉ", "ˊ", "ˇ", "ˋ", "·" }

-- Toned letters (and combining tone marks) -> tone.
local TONE = {}
for tone, letters in ipairs({
    { "ā", "ē", "ī", "ō", "ū", "ǖ", "Ā", "Ē", "Ī", "Ō", "Ū", "Ǖ", "\204\132" },             -- + U+0304
    { "á", "é", "í", "ó", "ú", "ǘ", "Á", "É", "Í", "Ó", "Ú", "Ǘ", "ń", "ḿ", "\204\129" },   -- + U+0301
    { "ǎ", "ě", "ǐ", "ǒ", "ǔ", "ǚ", "Ǎ", "Ě", "Ǐ", "Ǒ", "Ǔ", "Ǚ", "ň", "\204\140" },        -- + U+030C
    { "à", "è", "ì", "ò", "ù", "ǜ", "À", "È", "Ì", "Ò", "Ù", "Ǜ", "ǹ", "\204\128" },        -- + U+0300
}) do
    for _, letter in ipairs(letters) do TONE[letter] = tone end
end

-- The tone of one toned syllable ("háng" 2, "le" 5), or nil for nothing.
function Tones.of(syllable)
    if type(syllable) ~= "string" or not syllable:find("%S") then return nil end
    for ch in syllable:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local tone = TONE[ch]
        if tone then return tone end
    end
    return Tones.NEUTRAL
end

--[[--
What to draw for a reading as the resolver gives it: one mark, or for the
uncertainty pair ("xíng/háng"): one mark when both readings have the same
tone, otherwise as `uncertain` says ("both": the two marks side by side,
most likely first; "best": the first one's; "skip": nothing). nil: nothing
to draw.
]]
function Tones.label(reading, uncertain)
    if type(reading) ~= "string" then return nil end
    local tones, seen = {}, {}
    for r in reading:gmatch("[^/]+") do
        local tone = Tones.of(r)
        if tone and not seen[tone] then
            seen[tone] = true
            tones[#tones + 1] = tone
        end
    end
    if #tones == 0 then return nil end
    if #tones == 1 or uncertain == "best" then return Tones.GLYPHS[tones[1]] end
    if uncertain == "skip" then return nil end
    local out = {}
    for i, tone in ipairs(tones) do out[i] = Tones.GLYPHS[tone] end
    return table.concat(out, " ")
end

-- The uncertainty setting to resolve with in tone style: "skip" resolves the
-- pair as "both", so a pair whose readings share a tone still gets its mark.
function Tones.resolveMode(uncertain)
    if uncertain == "skip" then return "both" end
    return uncertain
end

--[[--
Page.build's glosses turned into tone marks: each kept gloss gets draw= (the
mark) and tone=true, its text (the reading) unchanged for the popup; a
gloss with nothing to draw is left out. Returns the new list.
]]
function Tones.apply(glosses, uncertain)
    local out = {}
    for _, g in ipairs(glosses or {}) do
        local mark = Tones.label(g.text, uncertain)
        if mark then
            g.draw, g.tone = mark, true
            out[#out + 1] = g
        end
    end
    return out
end

return Tones
