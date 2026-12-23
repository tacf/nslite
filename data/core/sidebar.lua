local core = require "core"
local command = require "core.command"
local common = require "core.common"
local config = require "core.config"
local keymap = require "core.keymap"
local style = require "core.style"
local View = require "core.view"


-- Base of the views at the sides of the editor, which show a list of rows. The
-- "primary" one is on the side set by the config, the "secondary" one opposite.
local SidebarView = View:extend()

local sidebars = {}


-- `size_key` names the config field holding the minimum width.
function SidebarView:new(slot, size_key)
  SidebarView.super.new(self)
  self.scrollable = true
  self.slot = slot
  self.size_key = size_key
end

function SidebarView:attach()
  sidebars[self.slot] = self
  core.root_view:get_active_node():split("left", self, true)
end

function SidebarView:is_visible()
  return config[self.slot .. "_sidebar_visible"] ~= false
end

function SidebarView:toggle()
  config[self.slot .. "_sidebar_visible"] = not self:is_visible()
  if core.active_view == self and core.last_active_view then
    core.set_active_view(core.last_active_view)
  end
  core.redraw = true
end


-- Rows currently shown, overridden by each sidebar.
function SidebarView:get_visible_items()
  return {}
end

-- Called when a row is clicked with the left button.
function SidebarView:on_item_pressed(item, x, y)
end

function SidebarView:get_item_height()
  return style.font:get_height() + style.padding.y
end

-- Index of the row at a vertical position, which may be out of range.
function SidebarView:get_row_at(py)
  local _, oy = self:get_content_offset()
  return math.floor((py - oy - style.padding.y) / self:get_item_height()) + 1
end

-- Iterates visible items with their rect, optionally only rows first to last.
function SidebarView:each_item(first, last)
  local items = self:get_visible_items()
  local ox, oy = self:get_content_offset()
  local h = self:get_item_height()
  local i = math.max(1, first or 1) - 1
  last = math.min(#items, last or #items)
  return function()
    i = i + 1
    if i <= last then
      return items[i], ox, oy + style.padding.y + (i - 1) * h, self.size.x, h
    end
  end
end

-- Iterates the items that are not scrolled out of view.
function SidebarView:each_item_on_screen()
  return self:each_item(self:get_row_at(self.position.y),
    self:get_row_at(self.position.y + self.size.y))
end

function SidebarView:get_scrollable_size()
  return style.padding.y + #self:get_visible_items() * self:get_item_height()
end

function SidebarView:get_item_at(px, py)
  local x = self:get_content_offset()
  if px <= x or px > x + self.size.x then return end
  return self:get_visible_items()[self:get_row_at(py)]
end

function SidebarView:on_mouse_moved(px, py, ...)
  SidebarView.super.on_mouse_moved(self, px, py, ...)
  self.hovered_item = self:get_item_at(px, py)
end

function SidebarView:on_mouse_pressed(button, x, y, clicks)
  if SidebarView.super.on_mouse_pressed(self, button, x, y, clicks) then
    return true -- started dragging the scrollbar
  end
  -- resolve from the click position rather than the cached hover, which goes
  -- stale as soon as the view scrolls without the mouse moving
  self.hovered_item = self:get_item_at(x, y)
  if self.hovered_item and button == "left" then
    core.try(self.on_item_pressed, self, self.hovered_item, x, y)
  end
end

function SidebarView:update()
  local size = config[self.size_key]
  self.size.x = self:is_visible() and common.clamp(self.size.x, size, size * 2) or 0

  SidebarView.super.update(self)

  -- Floating views capture hover as well as mouse events.
  if core.root_view:get_active_floating_view() then
    self.hovered_item = nil
  else
    -- Refresh hover after scrolling without mouse movement.
    local mouse = core.root_view.mouse
    self.hovered_item = self:get_item_at(mouse.x, mouse.y)
  end
end


-- Moves the sidebars to the sides set in the config.
function SidebarView.apply_layout()
  local root = core.root_view.root_node
  local primary_index = config.primary_sidebar_position == "right" and 2 or 1
  for slot, view in pairs(sidebars) do
    local node = root:get_node_for_view(view)
    local index = slot == "primary" and primary_index or 3 - primary_index
    local parent = node:get_parent(root)
    if parent.nodes[index] ~= node then
      parent.nodes[1], parent.nodes[2] = parent.nodes[2], parent.nodes[1]
    end
  end
  root:update_layout()
  core.redraw = true
end


local function toggle(slot)
  if sidebars[slot] then sidebars[slot]:toggle() end
end

command.add(nil, {
  ["sidebar:toggle-primary"] = function() toggle("primary") end,
  ["sidebar:toggle-secondary"] = function() toggle("secondary") end,
  ["sidebar:swap-sides"] = function()
    local right = config.primary_sidebar_position == "right"
    config.primary_sidebar_position = right and "left" or "right"
    SidebarView.apply_layout()
  end,
})

keymap.add {
  ["mod+b"] = "sidebar:toggle-primary",
  ["mod+alt+b"] = "sidebar:toggle-secondary",
}

return SidebarView
