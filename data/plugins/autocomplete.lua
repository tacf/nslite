local core = require "core"
local common = require "core.common"
local config = require "core.config"
local command = require "core.command"
local style = require "core.style"
local keymap = require "core.keymap"
local languageserver = require "core.languageserver"
local translate = require "core.doc.translate"
local RootView = require "core.rootview"
local DocView = require "core.docview"

-- rows shown at once
config.autocomplete_max_suggestions = 6
config.autocomplete_info_width = 360 * SCALE

local autocomplete = {}
autocomplete.map = {}


local mt = { __tostring = function(t) return t.text end }

function autocomplete.add(t)
  local items = {}
  for text, info in pairs(t.items) do
    info = (type(info) == "string") and info
    table.insert(items, setmetatable({ text = text, info = info }, mt))
  end
  autocomplete.map[t.name] =  { files = t.files or ".*", items = items }
end


core.add_thread(function()
  local cache = setmetatable({}, { __mode = "k" })

  local function get_symbols(doc)
    local i = 1
    local s = {}
    while i <= doc:line_count() do
      for sym in doc:get_line(i):gmatch(config.symbol_pattern) do
        s[sym] = true
      end
      i = i + 1
      if i % 100 == 0 then coroutine.yield() end
    end
    return s
  end

  local function cache_is_valid(doc)
    local c = cache[doc]
    return c and c.last_change_id == doc:get_change_id()
  end

  while true do
    local symbols = {}

    -- lift all symbols from all docs
    for _, doc in ipairs(core.docs) do
      -- update the cache if the doc has changed since the last iteration
      if not cache_is_valid(doc) then
        cache[doc] = {
          last_change_id = doc:get_change_id(),
          symbols = get_symbols(doc)
        }
      end
      -- update symbol set with doc's symbol set
      for sym in pairs(cache[doc].symbols) do
        symbols[sym] = true
      end
      coroutine.yield()
    end

    -- update symbols list
    autocomplete.add { name = "open-docs", items = symbols }

    -- wait for next scan
    local valid = true
    while valid do
      coroutine.yield(1)
      for _, doc in ipairs(core.docs) do
        if not cache_is_valid(doc) then
          valid = false
        end
      end
    end

  end
end)


local partial = ""
local suggestions_idx = 1
local suggestions = {}
local last_line, last_col

local scroll_to_suggestions

-- Items of the language server for the word that starts at a line and column
local completion


local function reset_suggestions()
  suggestions_idx = 1
  suggestions = {}
end


local function set_suggestions(items)
  reset_suggestions()
  local seen = {}
  for _, item in ipairs(items) do
    local first = seen[item.text]
    if first then
      first.info = first.info or item.info
    else
      seen[item.text] = item
      table.insert(suggestions, item)
    end
  end
end


-- Words of the open docs and items added by plugins.
local function get_word_items(doc)
  local filename = doc:get_filename() or ""
  local items = {}
  for _, v in pairs(autocomplete.map) do
    if common.match_pattern(filename, v.files) then
      for _, item in pairs(v.items) do
        table.insert(items, item)
      end
    end
  end
  return common.fuzzy_match(items, partial)
end


-- Items that match what was typed since the request, or nil if they do not
-- apply to the caret position.
local function get_completion_items(doc, line, col)
  if not completion or completion.doc ~= doc or completion.line ~= line
  or col < completion.col then
    return
  end
  local typed = doc:get_text(line, completion.col, line, col)
  if typed:find("%s") then return end
  -- keep the order of the server, but put names that start as typed first
  local items, others = {}, {}
  for _, item in ipairs(completion.items) do
    if item.filter:find(typed, 1, true) == 1 then
      table.insert(items, item)
    elseif system.fuzzy_match(item.filter, typed) then
      table.insert(others, item)
    end
  end
  return table.move(others, 1, #others, #items + 1, items), typed
end


local function get_partial_symbol(doc)
  local line2, col2 = doc:get_selection()
  local line1, col1 = doc:position_offset(line2, col2, translate.start_of_word)
  return doc:get_text(line1, col1, line2, col2)
end


local function update_suggestions(doc, min_length)
  local line, col = doc:get_selection()
  last_line, last_col = line, col
  local items, typed = get_completion_items(doc, line, col)
  if items and #items > 0 then
    partial = typed
    set_suggestions(items)
    return
  end
  partial = get_partial_symbol(doc)
  if #partial >= min_length then
    set_suggestions(get_word_items(doc))
  else
    reset_suggestions()
  end
end


local function convert_completion(doc, line, col, result)
  local res = { doc = doc, line = line, col = col - #partial, items = {} }
  for _, item in ipairs(result.items or result) do
    local label = item.label:match("^%W*(.*)$")
    local edit = item.textEdit
    local text = edit and edit.newText or item.insertText or label
    local filter = item.filterText or label
    local range = edit and (edit.range or edit.insert)
    local start
    if range then
      start = select(2, languageserver.from_position(doc, range.start))
      -- the range can hold more than a word, as in header names, or a dot to
      -- replace, which does not take part in matching
      if system.fuzzy_match(filter, doc:get_text(line, start, line, col)) then
        res.col = start
      end
    end
    -- the label repeats the name in front of the parameters
    local signature = label:find(text, 1, true) == 1 and label:sub(#text + 1) or ""
    local info = common.crop_text(style.font,
      signature .. "  " .. (item.detail or ""), config.autocomplete_info_width)
    table.insert(res.items, {
      text = text, info = info, filter = filter, start = start,
      sort = item.sortText or label, edits = item.additionalTextEdits,
    })
  end
  table.sort(res.items, function(a, b) return a.sort < b.sort end)
  return res
end


local function request_completion(doc, text)
  local server = languageserver.get(doc)
  if not server or not server:supports("completionProvider")
  or not server.capabilities then
    return false
  end
  local triggers = server.capabilities.completionProvider.triggerCharacters
  local context = { triggerKind = 1 }
  for _, char in ipairs(triggers or {}) do
    if char == text then context = { triggerKind = 2, triggerCharacter = char } end
  end
  if context.triggerKind == 1 and text and partial == "" then return false end

  local line, col = doc:get_selection()
  server:request_doc("textDocument/completion", doc, line, col,
    { context = context }, function(result)
      local line2, col2 = doc:get_selection()
      if line2 ~= line or col2 ~= col or core.active_view.doc ~= doc then return end
      completion = convert_completion(doc, line, col, result or {})
      update_suggestions(doc, text and 3 or 1)
      scroll_to_suggestions(core.active_view)
      core.redraw = true
    end)
  return true
end


local function get_active_view()
  if getmetatable(core.active_view) == DocView then
    return core.active_view
  end
end


-- First and last row on screen, keeping the selected one visible.
local function get_visible_range()
  local rows = config.autocomplete_max_suggestions
  local first = common.clamp(
    suggestions_idx - rows + 1, 1, math.max(1, #suggestions - rows + 1))
  return first, math.min(#suggestions, first + rows - 1)
end


local function get_suggestions_rect(av)
  if #suggestions == 0 then
    return 0, 0, 0, 0
  end

  local line, col = av.doc:get_selection()
  local x, y = av:get_line_screen_position(line)
  x = x + av:get_col_x_offset(line, col - #partial)
  y = y + av:get_line_height() + style.padding.y
  local font = av:get_font()
  local th = font:get_height()

  local max_width = 0
  local first, last = get_visible_range()
  for i = first, last do
    local s = suggestions[i]
    local w = font:get_width(s.text)
    if s.info then
      w = w + style.font:get_width(s.info) + style.padding.x
    end
    max_width = math.max(max_width, w)
  end

  return
    x - style.padding.x,
    y - style.padding.y,
    max_width + style.padding.x * 2,
    (last - first + 1) * (th + style.padding.y) + style.padding.y
end


local function draw_suggestions_box(av)
  -- draw background rect
  local rx, ry, rw, rh = get_suggestions_rect(av)
  renderer.draw_rect(rx, ry, rw, rh, style.background3)

  -- draw text
  local font = av:get_font()
  local lh = font:get_height() + style.padding.y
  local y = ry + style.padding.y / 2
  local first, last = get_visible_range()
  for i = first, last do
    local s = suggestions[i]
    local color = (i == suggestions_idx) and style.accent or style.text
    common.draw_text(font, color, s.text, "left", rx + style.padding.x, y, rw, lh)
    if s.info then
      color = (i == suggestions_idx) and style.text or style.dim
      common.draw_text(style.font, color, s.info, "right", rx, y, rw - style.padding.x, lh)
    end
    y = y + lh
  end
end


function scroll_to_suggestions(av)
  local _, y, _, h = get_suggestions_rect(av)
  local limit = av.position.y + av.size.y
  if y + h > limit then
    av.scroll.to.y = av.scroll.y + y + h - limit
  end
end


-- patch event logic into RootView
local on_text_input = RootView.on_text_input
local update = RootView.update
local draw = RootView.draw


RootView.on_text_input = function(self, ...)
  on_text_input(self, ...)

  local av = get_active_view()
  if av then
    partial = get_partial_symbol(av.doc)
    local requested = request_completion(av.doc, ...)
    -- while waiting for the server only show items it already sent
    update_suggestions(av.doc, requested and math.huge or 3)
    scroll_to_suggestions(av)
  end
end


RootView.update = function(...)
  update(...)

  local av = get_active_view()
  if av then
    -- reset suggestions if caret was moved
    local line, col = av.doc:get_selection()
    if line ~= last_line or col ~= last_col then
      reset_suggestions()
    end
  end
end


RootView.draw = function(...)
  local av = get_active_view()
  if av and #suggestions > 0 then
    -- drawn after the node tree, within the same frame
    core.root_view:defer_draw(draw_suggestions_box, av)
  end

  draw(...)
end


local function predicate()
  return get_active_view() and #suggestions > 0
end


command.add(predicate, {
  ["autocomplete:complete"] = function()
    local doc = core.active_view.doc
    local line, col = doc:get_selection()
    local item = suggestions[suggestions_idx]
    local text = item.text
    local start = item.start or col - #partial
    doc:insert(line, col, text)
    doc:remove(line, start, line, col)
    doc:set_selection(line, start + #text)
    if item.edits then languageserver.apply_edits(doc, item.edits) end
    completion = nil
    reset_suggestions()
  end,

  ["autocomplete:previous"] = function()
    suggestions_idx = math.max(suggestions_idx - 1, 1)
  end,

  ["autocomplete:next"] = function()
    suggestions_idx = math.min(suggestions_idx + 1, #suggestions)
  end,

  ["autocomplete:cancel"] = function()
    reset_suggestions()
  end,
})


command.add(get_active_view, {
  ["autocomplete:trigger"] = function()
    local doc = core.active_view.doc
    partial = get_partial_symbol(doc)
    if not request_completion(doc) then update_suggestions(doc, 1) end
  end,
})


keymap.add {
  ["mod+space"] = "autocomplete:trigger",
  ["tab"]    = "autocomplete:complete",
  ["up"]     = "autocomplete:previous",
  ["down"]   = "autocomplete:next",
  ["escape"] = "autocomplete:cancel",
}


return autocomplete
