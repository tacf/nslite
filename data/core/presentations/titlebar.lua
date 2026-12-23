local core = require "core"
local common = require "core.common"
local style = require "core.style"
local View = require "core.view"


local TitleBarView = View:extend()

local BUTTON_SIZE = 30
local ICON_PADDING = 8
local ICON_SIZE = 30

local buttons = {
  { icon = "-", perform = function() system.minimize_window() end },
  { icon = "^", perform = function(self) self:toggle_maximize() end },
  { icon = "x", perform = function() core.quit() end },
}


local function get_height()
  return style.font:get_height() + style.padding.y * 2
end


-- Switch the window between the native titlebar and the one drawn here.
function TitleBarView.set_window_chrome(native)
  if native then
    system.configure_titlebar(0, 0)
  else
    system.configure_titlebar(get_height(), BUTTON_SIZE * #buttons + style.padding.x)
  end
end


function TitleBarView:new()
  TitleBarView.super.new(self)
  self.title = ""
  self.maximized = false
  self.hovered_button = nil
  self.pressed_button = nil
end

function TitleBarView:set_title(title)
  self.title = title
end

function TitleBarView:get_button_rect(index)
  local x = self.position.x + self.size.x - BUTTON_SIZE * (#buttons + 1 - index)
  local y = self.position.y
  return x, y, BUTTON_SIZE, self.size.y
end

function TitleBarView:get_button_at(x, y)
  for i = 1, #buttons do
    local bx, by, bw, bh = self:get_button_rect(i)
    if x >= bx and x < bx + bw and y >= by and y < by + bh then
      return i
    end
  end
  return nil
end

function TitleBarView:on_mouse_pressed(button, x, y, clicks)
  if button ~= "left" then return end
  local btn = self:get_button_at(x, y)
  if btn then
    self.pressed_button = btn
    return true
  end
  return false
end

function TitleBarView:on_mouse_released(button, x, y)
  if button ~= "left" then return end
  if self.pressed_button then
    local btn = self:get_button_at(x, y)
    if btn == self.pressed_button then
      buttons[btn].perform(self)
    end
    self.pressed_button = nil
    return true
  end
  return false
end

function TitleBarView:on_mouse_moved(x, y, dx, dy)
  local btn = self:get_button_at(x, y)
  if btn ~= self.hovered_button then
    self.hovered_button = btn
    core.redraw = true
  end
  return false
end

function TitleBarView:toggle_maximize()
  self.maximized = not self.maximized
  system.set_window_mode(self.maximized and "maximized" or "normal")
end

function TitleBarView:update()
  self.size.y = get_height()
  self.cursor = self.hovered_button and "hand" or "arrow"
  TitleBarView.super.update(self)
end

function TitleBarView:draw()
  local h = self.size.y
  local x = self.position.x
  local y = self.position.y
  local w = self.size.x

  self:draw_background(style.background2)

  -- divider at bottom
  local ds = style.divider_size
  renderer.draw_rect(x, y + h - ds, w, ds, style.divider)

  -- icon
  local icon_y = y + math.floor((h - ICON_SIZE) / 2)
  renderer.draw_image(WINDOW_ICON, x + style.padding.x, icon_y, ICON_SIZE, ICON_SIZE)

  -- title text
  local title_x = x + style.padding.x * 2 + ICON_SIZE + ICON_PADDING
  local buttons_area = BUTTON_SIZE * #buttons
  local title_w = math.max(0, w - (title_x - x) - buttons_area - style.padding.x)
  local label, cropped = common.crop_text(style.font, self.title, title_w, "...")
  common.draw_text(style.font, style.text, label,
    cropped and "left" or "center", title_x, y, title_w, h)

  -- window control buttons
  for i, button in ipairs(buttons) do
    local bx, by, bw, bh = self:get_button_rect(i)
    local color = self.pressed_button == i and style.text
        or self.hovered_button == i and style.accent or style.dim
    common.draw_text(style.icon_font, color, button.icon, "center", bx, by, bw, bh)
  end
end

return TitleBarView
