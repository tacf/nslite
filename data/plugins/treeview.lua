local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local contextmenu = require "core.contextmenu"
local fileops = require "core.fileops"
local keymap = require "core.keymap"
local style = require "core.style"
local SidebarView = require "core.sidebar"
local tables = require "core.utils.tables"

config.treeview_size = 200 * SCALE

local function get_depth(filename)
  local n = 0
  for sep in filename:gmatch("[\\/]") do
    n = n + 1
  end
  return n
end


local TreeView = SidebarView:extend()

function TreeView:new()
  TreeView.super.new(self, "primary", "treeview_size")
  self.cache = {}
end

function TreeView:get_cached(item)
  local t = self.cache[item.filename]
  if not t then
    t = {}
    t.filename = item.filename
    -- resolve against the project, not the cwd; they differ whenever nsl is
    -- launched from another directory
    t.abs_filename = system.absolute_path(core.project_path(item.filename))
    t.name = t.filename:match("[^\\/]+$")
    t.depth = get_depth(t.filename)
    self.cache[t.filename] = t
  end
  t.type = item.type
  return t
end

function TreeView:get_name()
  return "Project"
end

function TreeView:set_expanded(item, expanded)
  item.expanded = expanded
  self.visible_items = nil
  core.redraw = true
end

-- Items whose parents are all expanded, rebuilt after a scan or a toggle.
function TreeView:get_visible_items()
  if self.visible_items and self.last_project_files == core.project_files then
    return self.visible_items
  end
  self.last_project_files = core.project_files
  self.visible_items = {}
  local collapsed_depth = math.huge
  for _, item in ipairs(core.project_files) do
    local depth = get_depth(item.filename)
    if depth <= collapsed_depth then
      local cached = self:get_cached(item)
      table.insert(self.visible_items, cached)
      collapsed_depth = cached.expanded and math.huge or depth
    end
  end
  return self.visible_items
end

function TreeView:on_item_pressed(item)
  if item.type == "dir" then
    self:set_expanded(item, not item.expanded)
  else
    core.open_file(item.filename)
  end
end

function TreeView:get_item_icon(item, active, hovered)
  local icon = "f"
  if item.type == "dir" then
    icon = item.expanded and "D" or "d"
  end
  local color = (active or hovered) and style.accent or style.text
  return icon, style.icon_font, color
end

function TreeView:draw_item_chevron(item, active, hovered, x, y, w, h)
  if item.type == "dir" then
    local icon = item.expanded and "-" or "+"
    local color = (active or hovered) and style.accent or style.text
    common.draw_text(style.icon_font, color, icon, nil, x, y, 0, h)
  end
  return style.padding.x
end

function TreeView:draw_item_icon(item, active, hovered, x, y, w, h)
  local icon, font, color = self:get_item_icon(item, active, hovered)
  common.draw_text(font, color, icon, nil, x, y, 0, h)
  return font:get_width(icon)
end

function TreeView:draw()
  self:draw_background(style.background2)

  local spacing = style.font:get_width(" ") * 2

  local doc = core.active_view.doc
  local filename = doc and doc:get_filename()
  local active_filename = filename and system.absolute_path(filename)

  for item, x, y, w, h in self:each_item_on_screen() do
    -- both sides can be nil for an unresolvable path, and nil == nil would mark
    -- every such item active
    local active = active_filename ~= nil
        and item.abs_filename == active_filename
    local hovered = item == self.hovered_item
    local color = (active or hovered) and style.accent or style.text

    -- hovered item background
    if hovered then
      renderer.draw_rect(x, y, w, h, style.line_highlight)
    end

    -- icons
    x = x + item.depth * style.padding.x + style.padding.x
    x = x + self:draw_item_chevron(item, active, hovered, x, y, w, h)
    x = x + self:draw_item_icon(item, active, hovered, x, y, w, h)

    -- text
    common.draw_text(style.font, color, item.name, nil, x + spacing, y, 0, h)
  end

  self:draw_scrollbar()
end

-- init
local view = TreeView()
view:attach()

-- register commands and keymap
command.add(nil, {
  ["treeview:toggle"] = function()
    view:toggle()
  end,
})

keymap.add { ["mod+\\"] = "treeview:toggle" }


-- CommandView also takes focus. Restore the editor fallback before running a
-- file action, rather than leaving last_active_view pointing at the palette.
local function prompt(title, initial, submit, suggest)
  local previous, last = core.active_view, core.last_active_view
  local palette = core.command_view
  local function restore_focus()
    if core.active_view == previous or core.active_view == palette then
      core.set_active_view(previous)
      core.last_active_view = last
    elseif core.last_active_view == palette then
      core.last_active_view = previous
    end
  end
  palette:enter(title, function(text, item)
    restore_focus()
    core.try(submit, text, item)
  end, suggest, restore_focus)
  palette:set_text(initial, true)
end


contextmenu.add(TreeView, function(view, x, y)
  local item = view:get_item_at(x, y)
  local items = {}
  local directory = item and (item.type == "dir" and item.filename
    or item.filename:match("^(.*)[/\\][^/\\]+$")) or ""
  if item and item.type == "dir" then
    table.insert(items, {
      text = item.expanded and "Collapse" or "Expand",
      action = function()
        view:set_expanded(item, not item.expanded)
      end,
    })
  elseif item then
    table.insert(items, {
      text = "Open",
      action = function()
        core.open_file(item.filename)
      end,
    })
  end
  if item then table.insert(items, "-") end
  table.insert(items, {
    text = "New File...",
    action = function()
      prompt("New File", "", function(name)
        local filename = fileops.create(directory, name)
        if item and item.type == "dir" then view:set_expanded(item, true) end
        core.open_file(filename)
      end)
    end,
  })
  if item and item.type == "file" then
    tables.insert_multiple(items, {
      text = "Rename File...",
      action = function()
        prompt("Rename File", item.filename:match("[^/\\]+$"), function(name)
          fileops.rename(item.filename, name)
        end)
      end,
    }, {
      text = "Delete File...",
      action = function()
        prompt("Delete " .. item.filename .. "? Open buffers will be kept", "Cancel",
          function(text, choice)
            if (choice and choice.text == "Delete") or text:lower() == "delete" then
              fileops.delete(item.filename)
            end
          end, function(text)
            local choices = {}
            for _, label in ipairs({ "Cancel", "Delete" }) do
              if label:lower():find(text:lower(), 1, true) then
                table.insert(choices, label)
              end
            end
            return choices
          end)
      end,
    })
  end
  if not item then return items end
  table.insert(items, "-")
  table.insert(items, {
    text = "Copy Path",
    action = function()
      system.set_clipboard(item.filename)
    end,
  })
  return items
end)


return TreeView
