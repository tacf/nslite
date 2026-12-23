local Doc = require "core.doc"

-- Text field model used by input views such as the palette and the find bar.
local SingleLineDoc = Doc:extend()

local function strip_newlines(text)
  return (text:gsub("\n", ""))
end

function SingleLineDoc:insert(line, col, text)
  SingleLineDoc.super.insert(self, line, col, strip_newlines(text))
end

-- The caret moves by the length of the text, so strip it here as well.
function SingleLineDoc:text_input(text)
  SingleLineDoc.super.text_input(self, strip_newlines(text))
end

function SingleLineDoc:get_content()
  return self:get_text(1, 1, 1, math.huge)
end

function SingleLineDoc:set_content(text, select)
  self:remove(1, 1, math.huge, math.huge)
  self:text_input(text)
  if select then
    self:set_selection(math.huge, math.huge, 1, 1)
  end
end

return SingleLineDoc
