local core = require "core"
local command = require "core.command"
local common = require "core.common"
local keymap = require "core.keymap"
local languageserver = require "core.languageserver"
local navigation = require "core.navigation"
local style = require "core.style"
local tooltip = require "core.tooltip"
local translate = require "core.doc.translate"
local DocView = require "core.docview"
local RootView = require "core.rootview"


-- Seconds the mouse has to rest on a word to show its details
local HOVER_DELAY = 0.5

local severity_colors = { "error", "warning", "info", "info" }

local function get_color(diagnostic)
  return style[severity_colors[diagnostic.severity or 1]]
end


local function get_active_docview()
  local view = core.active_view
  return getmetatable(view) == DocView and view or nil
end


----------------------------------------------------------------- diagnostics

-- diagnostics of a list by the line they start at, most severe last
local lines_cache = setmetatable({}, { __mode = "k" })
local no_items = {}

local function get_line_diagnostics(doc, line)
  local list = languageserver.get_diagnostics(doc)
  if #list == 0 then return no_items end
  local by_line = lines_cache[list]
  if not by_line then
    by_line = {}
    for _, item in ipairs(list) do
      local start = item.range.start.line + 1
      by_line[start] = by_line[start] or {}
      table.insert(by_line[start], item)
    end
    for _, items in pairs(by_line) do
      table.sort(items, function(a, b)
        return (a.severity or 1) > (b.severity or 1)
      end)
    end
    lines_cache[list] = by_line
  end
  return by_line[line] or no_items
end


-- The part of a line a diagnostic covers, at least one character wide.
local function get_columns(doc, line, item)
  local _, col1, line2, col2 = languageserver.from_range(doc, item.range)
  if line2 > line then col2 = #doc:get_line(line) end
  return col1, math.max(col2, col1 + 1)
end


local function draw_wave(x1, x2, y, color)
  local size = math.max(1, common.round(SCALE))
  local down = false
  for x = x1, x2 - 1, size * 2 do
    renderer.draw_rect(x, down and y or y - size, size * 2, size, color)
    down = not down
  end
end


local docview_draw_line_body = DocView.draw_line_body
function DocView:draw_line_body(idx, x, y)
  docview_draw_line_body(self, idx, x, y)
  local items = get_line_diagnostics(self.doc, idx)
  if #items == 0 then return end
  local bottom = y + self:get_line_height() - math.max(1, common.round(SCALE))
  for _, item in ipairs(items) do
    local col1, col2 = get_columns(self.doc, idx, item)
    draw_wave(x + self:get_col_x_offset(idx, col1),
      x + self:get_col_x_offset(idx, col2), bottom, get_color(item))
  end
end


local docview_draw_line_gutter = DocView.draw_line_gutter
function DocView:draw_line_gutter(idx, x, y)
  docview_draw_line_gutter(self, idx, x, y)
  local items = get_line_diagnostics(self.doc, idx)
  if #items > 0 then
    renderer.draw_rect(x, y, style.caret_width * 2, self:get_line_height(),
      get_color(items[#items]))
  end
end


local function go_to_problem(direction)
  local view = get_active_docview()
  local doc = view.doc
  local line, col = doc:get_selection()
  local positions = {}
  for _, item in ipairs(languageserver.get_diagnostics(doc)) do
    local l, c = languageserver.from_position(doc, item.range.start)
    table.insert(positions, { line = l, col = c, message = item.message })
  end
  if #positions == 0 then return core.log("No problems in this file") end
  table.sort(positions, function(a, b)
    if a.line ~= b.line then return a.line < b.line end
    return a.col < b.col
  end)
  -- wrap around at the ends
  local target = positions[direction > 0 and 1 or #positions]
  local first, last = 1, #positions
  if direction < 0 then first, last = last, first end
  for i = first, last, direction do
    local p = positions[i]
    local offset = p.line ~= line and p.line - line or p.col - col
    if offset * direction > 0 then
      target = p
      break
    end
  end
  navigation.go_to(view, function() return target.line, target.col end)
  core.log("%s", target.message:match("[^\n]*"))
end


command.add(get_active_docview, {
  ["lsp:next-problem"] = function() go_to_problem(1) end,
  ["lsp:previous-problem"] = function() go_to_problem(-1) end,
})


----------------------------------------------------------------------- hover

-- The word details are shown for. `lines` is nil until there is something.
local hover


local function clear_hover()
  if hover and hover.lines then core.redraw = true end
  hover = nil
end


local function get_hover_text(contents)
  if type(contents) == "string" then return contents end
  if contents.value then return contents.value end
  local res = {}
  for _, item in ipairs(contents) do table.insert(res, get_hover_text(item)) end
  return table.concat(res, "\n\n")
end


local function show_hover(view, line, col)
  local doc = view.doc
  local col1, col2 = translate.word_bounds(doc, line, col)
  local target = {
    view = view, line = line, col1 = col1, col2 = col2,
    revision = doc:get_revision(), scroll = view.scroll.to.y,
  }
  hover = target

  local texts = {}
  local function update_text()
    if #texts > 0 then
      target.lines = tooltip.wrap(table.concat(texts, "\n\n"))
      core.redraw = true
    end
  end
  for _, item in ipairs(get_line_diagnostics(doc, line)) do
    local first, last = get_columns(doc, line, item)
    if col >= first and col <= last then table.insert(texts, item.message) end
  end
  update_text()

  local server = languageserver.get(doc)
  if col1 < col2 and server and server:supports("hoverProvider") then
    server:request_doc("textDocument/hover", doc, line, col, nil, function(result)
      local text = result and result.contents and get_hover_text(result.contents)
      if hover == target and text and text ~= "" then
        table.insert(texts, text)
        update_text()
      end
    end)
  end
end


local rest = { time = 0 }

local function update_hover(view)
  local mouse = core.root_view.mouse
  local now = system.get_time()
  if mouse.x ~= rest.x or mouse.y ~= rest.y then
    rest.x, rest.y, rest.time, rest.done = mouse.x, mouse.y, now, false
  end
  local inside = view:contains_text_point(mouse.x, mouse.y)
    and not view.mouse_selecting and not core.root_view:get_active_floating_view()
  local line, col
  if inside then line, col = view:resolve_screen_position(mouse.x, mouse.y) end

  if hover and hover.view == view then
    local moved = hover.by_mouse and not (line == hover.line
      and col >= hover.col1 and col <= hover.col2)
    if moved or hover.revision ~= view.doc:get_revision()
    or hover.scroll ~= view.scroll.to.y
    or not hover.by_mouse and hover.caret ~= view.doc:get_selection() then
      clear_hover()
    end
  end
  if inside and not hover and not rest.done and now - rest.time > HOVER_DELAY then
    rest.done = true
    show_hover(view, line, col)
    hover.by_mouse = true
  end
end


command.add(function()
  local view = get_active_docview()
  return view and languageserver.get(view.doc)
end, {
  ["lsp:show-details"] = function()
    local view = core.active_view
    local line, col = view.doc:get_selection()
    show_hover(view, line, col)
    hover.caret = line
  end,
})


------------------------------------------------------------------ signatures

-- The call being typed: the signature with its active parameter
local signature


local function get_parameter_range(info, index)
  local parameter = info.parameters and info.parameters[index + 1]
  if not parameter then return end
  if type(parameter.label) == "string" then
    return info.label:find(parameter.label, 1, true)
  end
  local first = utf8.offset(info.label, parameter.label[1] + 1)
  local last = utf8.offset(info.label, parameter.label[2] + 1)
  if first and last then return first, last - 1 end
end


local function request_signature(view)
  local server = languageserver.get(view.doc)
  if not server or not server:supports("signatureHelpProvider") then return end
  local line, col = view.doc:get_selection()
  signature = signature or {}
  signature.view, signature.line, signature.col = view, line, col
  server:request_doc("textDocument/signatureHelp", view.doc, line, col, nil,
    function(result)
      if not signature then return end
      local list = result and result.signatures
      local info = list and list[(result.activeSignature or 0) + 1]
      core.redraw = true
      if not info then
        signature = nil
        return
      end
      local first, last = get_parameter_range(
        info, info.activeParameter or result.activeParameter or 0)
      signature.label = { style.text, info.label }
      if first then
        signature.label = {
          style.text, info.label:sub(1, first - 1),
          style.accent, info.label:sub(first, last),
          style.text, info.label:sub(last + 1),
        }
      end
    end)
end


local docview_on_text_input = DocView.on_text_input
function DocView:on_text_input(text)
  docview_on_text_input(self, text)
  if text == "(" or text == "," then
    if self == get_active_docview() then request_signature(self) end
  end
end


local function update_signature()
  if not signature then return end
  local view = get_active_docview()
  local line, col
  if view == signature.view then line, col = view.doc:get_selection() end
  if line ~= signature.line then
    signature = nil
    core.redraw = true
  elseif col ~= signature.col then
    request_signature(view)
  end
end


command.add(get_active_docview, {
  ["lsp:show-signature"] = function() request_signature(core.active_view) end,
})

command.add(function() return signature and signature.label or hover and hover.lines end, {
  ["lsp:hide-details"] = function()
    signature = nil
    clear_hover()
    core.redraw = true
  end,
})


--------------------------------------------------------------------- drawing

local docview_update = DocView.update
function DocView:update(...)
  docview_update(self, ...)
  if getmetatable(self) == DocView then update_hover(self) end
end


local rootview_update = RootView.update
function RootView:update(...)
  rootview_update(self, ...)
  update_signature()
  if hover and not self.root_node:get_node_for_view(hover.view) then clear_hover() end
end


local function draw_at(view, lines, line, col)
  local x, y = view:get_line_screen_position(line)
  x = x + view:get_col_x_offset(line, col)
  if view:contains_text_point(x, y) then
    tooltip.draw(lines, x, y, view:get_line_height())
  end
end


local rootview_draw = RootView.draw
function RootView:draw(...)
  if hover and hover.lines then
    self:defer_draw(draw_at, hover.view, hover.lines, hover.line, hover.col1)
  elseif signature and signature.label then
    self:defer_draw(draw_at, signature.view, { signature.label },
      signature.line, signature.col)
  end
  rootview_draw(self, ...)
end


keymap.add {
  ["f8"] = "lsp:next-problem",
  ["shift+f8"] = "lsp:previous-problem",
  ["alt+h"] = "lsp:show-details",
  ["mod+shift+space"] = "lsp:show-signature",
  ["escape"] = "lsp:hide-details",
}
