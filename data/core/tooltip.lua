local common = require "core.common"
local config = require "core.config"
local core = require "core"
local style = require "core.style"


-- Boxes of text shown next to a position in the editor.
local tooltip = {}

config.tooltip_width = config.tooltip_width or 560 * SCALE
config.tooltip_max_lines = config.tooltip_max_lines or 16


local function wrap_line(line, width, res)
  local current = line:match("^%s*")
  local empty = true
  for word in line:gmatch("%S+") do
    local extended = empty and current .. word or current .. " " .. word
    if not empty and style.font:get_width(extended) > width then
      table.insert(res, current)
      extended = word
    end
    current, empty = extended, false
  end
  table.insert(res, current)
end

function tooltip.wrap(text)
  local res = {}
  -- the font has no arrows
  text = text:gsub("%s+$", ""):gsub("→", "->")
  for line in (text .. "\n"):gmatch("(.-)\n") do
    wrap_line(line, config.tooltip_width, res)
  end
  if #res > config.tooltip_max_lines then
    res[config.tooltip_max_lines] = "..."
    for i = #res, config.tooltip_max_lines + 1, -1 do res[i] = nil end
  end
  return res
end


-- Draws lines above `y` when they fit there, otherwise below `y + h`. A line is
-- a string or a list of alternating colors and strings.
function tooltip.draw(lines, x, y, h)
  local lh = style.font:get_height()
  local width = 0
  for _, line in ipairs(lines) do
    local text = line
    if type(line) == "table" then
      text = ""
      for i = 2, #line, 2 do text = text .. line[i] end
    end
    width = math.max(width, style.font:get_width(text))
  end
  local px, py = style.padding.x / 2, style.padding.y / 2
  local w, box_h = width + px * 2, #lines * lh + py * 2
  local root = core.root_view.size
  x = common.clamp(x, 0, math.max(0, root.x - w))
  y = y - box_h >= 0 and y - box_h or y + h

  local ds = style.divider_size
  renderer.draw_rect(x - ds, y - ds, w + ds * 2, box_h + ds * 2, style.dim)
  renderer.draw_rect(x, y, w, box_h, style.background3)
  for i, line in ipairs(lines) do
    if type(line) == "string" then line = { style.text, line } end
    local tx = x + px
    for j = 1, #line, 2 do
      tx = renderer.draw_text(
        style.font, line[j + 1], tx, y + py + (i - 1) * lh, line[j])
    end
  end
end


return tooltip
