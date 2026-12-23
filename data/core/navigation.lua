local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"


-- Jumps between locations and remembers where they started.
local navigation = {}

local MAX_HISTORY = 100
local back, forward = {}, {}


local function current_location()
  local view = core.get_doc_view()
  local filename = view and view.doc:get_filename()
  if not filename then return end
  local line, col = view.doc:get_selection()
  return { filename = filename, line = line, col = col }
end


local function push(history, location)
  if not location then return end
  table.insert(history, location)
  if #history > MAX_HISTORY then table.remove(history, 1) end
end


local function show(target, locate)
  local view = target
  if type(target) == "string" then
    view = core.open_file(target)
  else
    core.root_view.root_node:get_node_for_view(view):set_active_view(view)
  end
  if not view.doc then return end
  -- a new view has no size yet, which is needed to scroll
  core.root_view.root_node:update_layout()
  local line, col = locate(view.doc)
  view.doc:set_selection(line, col)
  view:scroll_to_line(line, true)
end


-- `target` is a filename or an open view. `locate` receives the doc and returns
-- a line and column.
function navigation.go_to(target, locate)
  local origin = current_location()
  show(target, locate)
  push(back, origin)
  forward = {}
end


local function travel(from, to)
  local location = table.remove(from)
  if not location then return end
  push(to, current_location())
  show(location.filename, function() return location.line, location.col end)
end


command.add(nil, {
  ["navigation:back"] = function() travel(back, forward) end,
  ["navigation:forward"] = function() travel(forward, back) end,
})

keymap.add {
  ["alt+left"] = "navigation:back",
  ["alt+right"] = "navigation:forward",
}

return navigation
