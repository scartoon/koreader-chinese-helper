-- The bottom-left cycle square (#94; pure Lua, tested offline): with "Bottom-
-- left corner cycles annotations" on, a tap in a 2 cm square at the screen's
-- bottom-left corner cycles Off, Pinyin, Tone marks, whatever is under it.
-- Measured in millimetres through the screen's DPI (as the edge band is),
-- from the screen's edges in its current orientation.

local Edge = require("ch_edge")

local Corner = {}

Corner.SIZE_MM = 20

-- The square's side in pixels at `dpi`.
function Corner.px(dpi)
    return Edge.px(Corner.SIZE_MM, dpi)
end

-- Is (x, y) inside the size x size square at the bottom-left of a w x h screen?
function Corner.contains(x, y, w, h, size)
    if not size or size <= 0 or not x or not y or not h then return false end
    return x >= 0 and x < size and y >= h - size and y < h
end

return Corner
