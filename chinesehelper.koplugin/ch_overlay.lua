-- Paint layer: draws pinyin above characters, after the page itself is drawn.
--
-- Based on wordgloss_overlay.lua from WordGloss (GPL-3.0, GangYe293), which in
-- turn follows omer-faruq/inlinehints.koplugin. Underlines and the "below"
-- mode are removed; placement above the glyph is unchanged.
--
-- KOReader's ReaderView paints every registered view module onto the same
-- buffer after the page (that is how highlights work), so we get the page's
-- screen coordinates and can draw in the gap between lines without touching
-- the book. ch_annotator.lua injects a line-height so that gap exists.

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local Widget = require("ui/widget/widget")
local logger = require("logger")

local Hit = require("ch_hit")
local Layout = require("ch_layout")

local Overlay = Widget:extend{
    glosses = nil,      -- { {text=, box={x=,y=,w=,h=}, rank=}, ... }
    font_size = 12,     -- pixels
    font_face = nil,    -- nil/"auto" = KOReader's UI font, which has tone marks
    text_height = nil,  -- body font size in pixels, to find the glyph band in the line box
    gap = 1,            -- pixels between pinyin and the character below it
    dim = nil,
    -- How an unusual reading of a common character (gloss.special) is set
    -- apart from ordinary pinyin: "bold", "underline" or "none".
    special_style = "bold",
}

function Overlay:init()
    self.glosses = self.glosses or {}
    self.placed = nil
end

function Overlay:resolveFaceName()
    if self.font_face and self.font_face ~= "" and self.font_face ~= "auto" then
        return self.font_face
    end
    return "cfont"
end

-- Font:getFace scales its size argument by the screen DPI (scaleBySize), but
-- font_size here is already in screen pixels (from the book's font size), so
-- undo that scaling. Without this the pinyin came out about 2x too big on a
-- 300 dpi screen.
local function unscaled(px)
    local ok, scaled = pcall(function() return Device.screen:scaleBySize(1000) end)
    if not ok or not tonumber(scaled) or scaled <= 0 then return px end
    return px * 1000 / scaled
end

-- Tone marks (#94) are drawn this much larger than pinyin: at pinyin's size
-- their ink is only about a third of it. They still fit the room pinyin has.
Overlay.TONE_SCALE = 1.5

-- The face for tone marks, cached like face().
function Overlay:toneFace()
    local name = self:resolveFaceName()
    local px = math.floor(self.font_size * Overlay.TONE_SCALE + 0.5)
    local key = tostring(name) .. "|" .. tostring(px)
    if self._tone_face and self._tone_face_key == key then return self._tone_face end
    local ok, face = pcall(Font.getFace, Font, name, unscaled(px))
    if not ok or not face then ok, face = pcall(Font.getFace, Font, "cfont", unscaled(px)) end
    if not ok or not face then return self:face() end
    self._tone_face_key, self._tone_face = key, face
    return face
end

-- Font objects are cached per (face, size): changing either takes effect at once.
function Overlay:face()
    local name = self:resolveFaceName()
    local key = tostring(name) .. "|" .. tostring(self.font_size)
    if self._face and self._face_key == key then return self._face end
    local size = unscaled(self.font_size)
    local ok, face = pcall(Font.getFace, Font, name, size)
    if not ok or not face then
        ok, face = pcall(Font.getFace, Font, "cfont", size)
    end
    if not ok or not face then return nil end
    self._face_key, self._face = key, face
    -- Fixed vertical metrics for the face, measured once, so every syllable on a
    -- line shares one baseline whether or not it has a descender or a tone mark.
    -- Measured on lowercase only: pinyin has no capitals, and an accented
    -- capital is much taller than anything that will be drawn.
    local ok_d, d = pcall(RenderText.sizeUtf8Text, RenderText, 0, 10000, face, "gjpqyǚ", true, false)
    local ok_a, a = pcall(RenderText.sizeUtf8Text, RenderText, 0, 10000, face, "ǘǚǜǖhlbdkt", true, false)
    self._descent = (ok_d and d and d.y_bottom) or math.floor(self.font_size * 0.25)
    self._ascent = (ok_a and a and a.y_top) or self.font_size
    return face
end

-- The code points of a UTF-8 string.
local function codepoints(s)
    local out = {}
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        local c, n = ch:byte(1), #ch
        local cp = n == 1 and c or (c % (2 ^ (7 - n))) -- lead byte bits
        for k = 2, n do cp = cp * 64 + ch:byte(k) % 64 end
        out[#out + 1] = math.floor(cp)
    end
    return out
end
Overlay.codepoints = codepoints

-- How far the ink of tone mark `text` reaches above the baseline and below it
-- (negative: it ends above the baseline), or nil. Cached per face.
function Overlay:inkBounds(text, bold)
    local face = self:toneFace()
    if not face then return nil end
    self._ink = self._ink_key == self._tone_face_key and self._ink or {}
    self._ink_key = self._tone_face_key
    local key = text .. (bold and "|b" or "")
    local cached = self._ink[key]
    if cached ~= nil then
        if not cached then return nil end
        return cached[1], cached[2]
    end
    local top, bottom
    for _, cp in ipairs(codepoints(text)) do
        if cp ~= 32 then
            local ok, glyph = pcall(RenderText.getGlyph, RenderText, face, cp, bold)
            if ok and glyph and glyph.bb and glyph.t then
                local h = glyph.bb:getHeight()
                if h > 0 then
                    top = math.max(top or -math.huge, glyph.t)
                    bottom = math.max(bottom or -math.huge, h - glyph.t)
                end
            end
        end
    end
    self._ink[key] = top and { top, bottom } or false
    return top, bottom
end

function Overlay:setGlosses(list, text_height)
    self.glosses = list or {}
    if text_height then self.text_height = text_height end
    self.placed = nil
end

function Overlay:clear()
    self.glosses = {}
    self.placed = nil
end

-- Horizontal placement of the current glosses (cached until they change).
-- The paint and the tap hit-test share it, so a tap is tested against
-- exactly what is drawn.
function Overlay:plan(max_x)
    if self.placed then return self.placed end
    local face = self:face()
    if not face then return nil end
    local measured = {}
    for _, item in ipairs(self.glosses or {}) do
        -- draw: what is drawn when it is not the reading (a tone mark, #94).
        local text = item.draw or item.text
        if item.box and text and text ~= "" then
            local bold = item.special and self.special_style == "bold" or false
            local ok, size = pcall(RenderText.sizeUtf8Text, RenderText, 0, max_x,
                item.tone and self:toneFace() or face, text, true, bold)
            if ok and size then
                measured[#measured + 1] = {
                    text = text, box = item.box, rank = item.rank, tie = item.tie,
                    w = size.x, gloss = item,
                }
            end
        end
    end
    self.placed = Layout.plan(measured, max_x, Size.span.horizontal_small)
    logger.dbg(string.format("chinesehelper: placed %d of %d annotations", #self.placed, #measured))
    return self.placed
end

-- The tapped character's underline (ch_tap.lua): { box=, text_height=,
-- line_ratio= }, or nil. Drawn with the page, under any popup.
function Overlay:setMark(mark) self.mark = mark end

-- The underline's rectangle in screen coordinates, or nil.
function Overlay:markRect()
    local mark = self.mark
    if not mark or not mark.box then return nil end
    local text_height = Layout.lineTextHeight(mark.box, mark.text_height, mark.line_ratio)
    return Layout.underlineRect(mark.box, text_height)
end

function Overlay:paintTo(bb, x, y)
    local rect = self:markRect()
    if rect then
        pcall(bb.paintRect, bb, x + rect.x, y + rect.y, rect.w, rect.h, self.color or Blitbuffer.COLOR_BLACK)
    end
    if self.dim or not self.glosses or #self.glosses == 0 then return end
    local face = self:face()
    if not face then return end

    local max_x = bb:getWidth()
    self._max_x = max_x
    self:plan(max_x)

    self._paint_x, self._paint_y = x, y
    local color = self.color or Blitbuffer.COLOR_BLACK
    for _, entry in ipairs(self.placed) do
        local item = entry.item
        local descent, ascent = self._descent or 0, self._ascent or self.font_size
        if item.gloss.tone then
            -- A tone mark's ink ends where pinyin letters sit (the pinyin
            -- baseline), whatever its height above its own baseline.
            local top, bottom = self:inkBounds(item.text, item.gloss.special and self.special_style == "bold")
            if top then ascent, descent = top, descent + bottom end
        end
        local text_height = Layout.lineTextHeight(item.box, self.text_height, self.line_ratio)
        local baseline = Layout.pinyinBaseline(item.box, text_height, ascent, descent, self.gap)
        local px, py = x + math.floor(entry.x), y + math.floor(baseline)
        local bold = item.gloss.special and self.special_style == "bold" or false
        pcall(RenderText.renderUtf8Text, RenderText, bb, px, py, item.gloss.tone and self:toneFace() or face,
            item.text, true, bold, color)
        if item.gloss.special and self.special_style == "underline" then
            -- A thin rule just under the baseline (through descenders), clear
            -- of the character below.
            local thick = math.max(1, math.floor(self.font_size / 14))
            pcall(bb.paintRect, bb, px, py + 1, math.floor(item.w or 0), thick, color)
        end
    end
end

-- The gloss drawn under screen point (x, y), or nil (see pinyin_hit.lua).
-- Uses the same placement as the paint, so dropped pinyin is not tappable.
function Overlay:hitTest(x, y)
    if self.dim or not self.glosses or #self.glosses == 0 then return nil end
    local max_x = self._max_x
    if not max_x then
        local ok, w = pcall(function() return Device.screen:getWidth() end)
        max_x = ok and w or 10000
    end
    local placed = self:plan(max_x)
    if not placed or #placed == 0 then return nil end
    local entry = Hit.find(placed, {
        text_height = self.text_height, line_ratio = self.line_ratio, ascent = self._ascent or self.font_size,
        descent = self._descent or 0, gap = self.gap,
        ox = self._paint_x or 0, oy = self._paint_y or 0,
    }, x, y)
    return entry and entry.item.gloss
end

return Overlay
