local core = require "core"
local command = require "core.command"
local common = require "core.common"
local config = require "core.config"
local keymap = require "core.keymap"
local navigation = require "core.navigation"
local style = require "core.style"
local symbols = require "core.symbols"
local SidebarView = require "core.sidebar"

config.symbols_size = config.symbols_size or 220 * SCALE

local category_colors = {
  Macros = "keyword2", Types = "keyword", Functions = "function",
  Variables = "symbol", Other = "symbol",
}


local function go_to_symbol(view, symbol)
  navigation.go_to(view, function() return symbol.line, symbol.col end)
end


local SymbolsView = SidebarView:extend()

function SymbolsView:new()
  SymbolsView.super.new(self, "secondary", "symbols_size")
  -- rows whose expanded state differs from the default
  self.toggled = {}
  self.items = {}
end

function SymbolsView:get_name()
  return "Symbols"
end

local function add_row(self, row, expanded_by_default)
  row.expandable = #row.children > 0
  row.expanded = expanded_by_default ~= (self.toggled[row.key] or false)
  table.insert(self.items, row)
  return row.expandable and row.expanded
end

local function add_symbols(self, list, depth, parent_key)
  for _, symbol in ipairs(list) do
    local key = parent_key .. "/" .. symbol.name
    local expanded = add_row(self, {
      key = key, depth = depth, symbol = symbol, children = symbol.children,
    }, false)
    if expanded then add_symbols(self, symbol.children, depth + 1, key) end
  end
end

local function rebuild_items(self, entry)
  self.items = {}
  local by_category = {}
  for _, symbol in ipairs(entry and entry.items or {}) do
    local list = by_category[symbol.category] or {}
    by_category[symbol.category] = list
    table.insert(list, symbol)
  end
  for _, category in ipairs(symbols.categories) do
    local list = by_category[category]
    if list and add_row(self, {
      key = category, depth = 0, category = category, children = list,
    }, true) then
      add_symbols(self, list, 1, category)
    end
  end
end

function SymbolsView:get_visible_items()
  return self.items
end

function SymbolsView:update()
  if self:is_visible() then
    local view = core.get_doc_view()
    local entry, err
    if view then entry, err = symbols.get(view.doc) end
    local version = entry and entry.version
    if view ~= self.view or entry ~= self.entry or version ~= self.version
        or err ~= self.error then
      if view ~= self.view then self.scroll.to.y = 0 end
      self.view, self.entry, self.version, self.error = view, entry, version, err
      rebuild_items(self, entry)
      core.redraw = true
    end
  end
  SymbolsView.super.update(self)
end

function SymbolsView:get_status()
  if not self.view then return "No file open" end
  if not self.entry then return self.error or "No symbols for this file type" end
  if self.entry.error then return self.entry.error end
  return self.entry.loaded and "No symbols" or "Loading symbols..."
end

local function get_chevron_x(self, item, x)
  return x + style.padding.x * (item.depth + 1)
end

function SymbolsView:on_item_pressed(item, x)
  local on_chevron = x < get_chevron_x(self, item, self.position.x) + style.padding.x
  if item.expandable and (item.category or on_chevron) then
    self.toggled[item.key] = not self.toggled[item.key]
    rebuild_items(self, self.entry)
    core.redraw = true
  elseif item.symbol then
    go_to_symbol(self.view, item.symbol)
  end
end

-- Innermost row that contains the caret.
local function get_active_item(self)
  local line = self.view and self.view.doc:get_selection()
  local active
  for _, item in ipairs(self.items) do
    local symbol = item.symbol
    if symbol and symbol.line <= line and line <= symbol.last_line
        and (not active or symbol.line >= active.symbol.line) then
      active = item
    end
  end
  return active
end

function SymbolsView:draw()
  self:draw_background(style.background2)

  local active = get_active_item(self)
  for item, x, y, w, h in self:each_item_on_screen() do
    local hovered = item == self.hovered_item
    if hovered then renderer.draw_rect(x, y, w, h, style.line_highlight) end

    local right = x + w - style.padding.x
    x = get_chevron_x(self, item, x)
    if item.expandable then
      common.draw_text(style.icon_font, hovered and style.accent or style.text,
        item.expanded and "-" or "+", nil, x, y, 0, h)
    end
    x = x + style.padding.x

    local symbol = item.symbol
    local color = style.text
    if hovered or item == active then
      color = style.accent
    elseif symbol then
      color = style.syntax[category_colors[symbol.category]]
    end
    local text = symbol and symbol.name or item.category
    local detail = symbol and symbol.detail or tostring(#item.children)
    x = common.draw_text(style.font, color, text, nil, x, y, 0, h)
    x = x + style.padding.x
    if x < right then
      detail = common.crop_text(style.font, detail, right - x, "...")
      common.draw_text(style.font, style.dim, detail, nil, x, y, 0, h)
    end
  end

  if #self.items == 0 then
    local width = self.size.x - style.padding.x * 2
    local text = common.crop_text(style.font, self:get_status(), width, "...")
    renderer.draw_text(style.font, text, self.position.x + style.padding.x,
      self.position.y + style.padding.y, style.dim)
  end
  self:draw_scrollbar()
end


local function get_suggestions(list, res)
  for _, symbol in ipairs(list) do
    table.insert(res, setmetatable({
      text = symbol.name,
      info = symbol.container and symbol.container .. "  " .. symbol.detail
        or symbol.detail ~= "" and symbol.detail or symbol.category,
      symbol = symbol,
    }, { __tostring = function(item) return item.text end }))
    get_suggestions(symbol.children, res)
  end
  return res
end

local function find_symbol()
  local view = core.get_doc_view()
  local palette = core.command_view
  local version, items
  local open = true

  -- symbols may still be loading when the palette opens
  core.add_thread(function()
    while open do
      local entry = symbols.get(view.doc)
      if entry and entry.version ~= version and version then
        palette:update_suggestions()
      end
      coroutine.yield(0.05)
    end
  end)

  palette:enter("Go To Symbol", function(_, item)
    open = false
    if item then go_to_symbol(view, item.symbol) end
  end, function(text)
    local entry = symbols.get(view.doc)
    if not entry then return {} end
    if entry.version ~= version then
      version = entry.version
      items = get_suggestions(entry.items, {})
    end
    return text == "" and items or common.fuzzy_match(items, text)
  end, function()
    open = false
  end)
end


command.add(function()
  local view = core.get_doc_view()
  return view and symbols.get(view.doc) ~= nil
end, {
  ["symbols:find"] = find_symbol,
})

keymap.add { ["mod+shift+o"] = "symbols:find" }

SymbolsView():attach()

return SymbolsView
