local core = require "core"
local common = require "core.common"
local command = require "core.command"
local config = require "core.config"
local style = require "core.style"
local DocView = require "core.docview"
local LogView = require "core.presentations.log"
local ImageView = require "core.presentations.image"
local View = require "core.view"


local StatusView      = View:extend()

StatusView.separator  = "      "
StatusView.separator2 = "   |   "


function StatusView:new()
  StatusView.super.new(self)
  self.message_timeout = 0
  self.message = {}
end

function StatusView:on_mouse_pressed()
  if core.last_active_view then
    core.set_active_view(core.last_active_view)
  end
  if system.get_time() < self.message_timeout
      and not core.active_view:is(LogView) then
    command.perform "core:open-log"
  end
end

function StatusView:show_message(icon, icon_color, text)
  self.message = {
    icon_color, style.icon_font, icon,
    style.dim, style.font, StatusView.separator2, style.text, text
  }
  self.message_timeout = system.get_time() + config.message_timeout
end

function StatusView:update()
  self.size.y = style.font:get_height() + style.padding.y * 2

  if system.get_time() < self.message_timeout then
    self.scroll.to.y = self.size.y
  else
    self.scroll.to.y = 0
  end

  StatusView.super.update(self)
end

local function draw_items(self, items, x, y, draw_fn)
  local font = style.font
  local color = style.text

  for _, item in ipairs(items) do
    if type(item) == "userdata" then
      font = item
    elseif type(item) == "table" then
      color = item
    else
      x = draw_fn(font, color, item, nil, x, y, 0, self.size.y)
    end
  end

  return x
end


local function text_width(font, _, text, _, x)
  return x + font:get_width(text)
end


function StatusView:draw_items(items, right_align, yoffset)
  local x, y = self:get_content_offset()
  y = y + (yoffset or 0)
  if right_align then
    local w = draw_items(self, items, 0, 0, text_width) + style.padding.x
    x = x + self.size.x - w
    draw_items(self, items, x, y, common.draw_text)
    return w
  else
    x = x + style.padding.x
    draw_items(self, items, x, y, common.draw_text)
  end
end

local function get_active_docview()
  local view = core.active_view
  -- We present status view only for subclasses of DocView
  if view and view:is(DocView) and view.doc then return view end
end


local function format_file_size(bytes)
  local units = { "B", "KiB", "MiB", "GiB" }
  local unit = 1
  while bytes >= 1024 and unit < #units do
    bytes = bytes / 1024
    unit = unit + 1
  end
  if unit == 1 then return string.format("%d %s", bytes, units[unit]) end
  return string.format(bytes < 10 and "%.1f %s" or "%.0f %s",
    bytes, units[unit])
end


function StatusView:get_items()
  local dv = get_active_docview()
  if dv then
    local line, col = dv.doc:get_selection()
    local dirty = dv.doc:is_dirty()
    local indent = dv.doc:get_indent_settings()

    return {
      dirty and style.accent or style.text, style.icon_font, "f",
      style.dim, style.font, self.separator2, style.text,
      dv.doc:get_filename() and style.text or style.dim, dv.doc:get_name(),
      style.text,
      self.separator,
      "line: ", line,
      self.separator,
      col > config.line_limit and style.accent or style.text, "col: ", col,
      style.text,
      self.separator,
      indent.tab_type == "hard" and "Tabs: " or "Spaces: ", indent.indent_size,
      self.separator,
      string.format("%d%%", math.floor(line / dv.doc:line_count() * 100)),
    }, {
      style.icon_font, "g",
      style.font, style.dim, self.separator2, style.text,
      dv.doc:line_count(), " lines",
      self.separator,
      dv.doc:is_crlf() and "CRLF" or "LF"
    }
  end

  local view = core.active_view
  if view and view:is(ImageView) then
    return {
      style.icon_font, "f",
      style.dim, style.font, self.separator2,
      style.text, view:get_name(),
      style.dim, self.separator, view.image_type,
    }, {
      style.text,
      string.format("%d × %d px", view.image_width, view.image_height),
      style.dim, self.separator,
      format_file_size(view.file_size),
    }
  end

  return {}, {
    style.icon_font, "g",
    style.font, style.dim, self.separator2,
    #core.docs, style.text, " / ",
    #core.project_files, " files"
  }
end

function StatusView:draw()
  self:draw_background(style.background2)

  if self.message then
    self:draw_items(self.message, false, self.size.y)
  end

  local left, right = self:get_items()
  local right_width = self:draw_items(right, true)
  core.push_clip_rect(self.position.x, self.position.y,
    self.size.x - right_width, self.size.y)
  self:draw_items(left)
  core.pop_clip_rect()
end

return StatusView
