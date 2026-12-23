local core = require "core"
local style = require "core.style"
local DocView = require "core.docview"
local command = require "core.command"
local common = require "core.common"


local function switch_tab(offset)
  local node = core.root_view:get_active_node()
  local idx = node:get_view_idx(core.active_view)
  node:set_active_view(node.nodes[(idx - 1 + offset) % #node.nodes + 1])
end


local function move_tab(offset)
  local node = core.root_view:get_active_node()
  local idx = node:get_view_idx(core.active_view)
  if not node.nodes[idx + offset] then return end
  node:del_child(idx)
  node:add_child(core.active_view, idx + offset)
  node:scroll_tab_into_view(core.active_view)
end


local function resize(amount)
  local node = core.root_view:get_active_node()
  local parent = node:get_parent(core.root_view.root_node)
  if parent.nodes[node.RIGHT] == node then amount = -amount end
  parent.divider = common.clamp(parent.divider + amount, 0.1, 0.9)
end


local t = {
  ["root:close"] = function()
    local node = core.root_view:get_active_node()
    node:close_active_view(core.root_view.root_node)
  end,

  ["root:switch-to-previous-tab"] = function() switch_tab(-1) end,
  ["root:switch-to-next-tab"] = function() switch_tab(1) end,
  ["root:move-tab-left"] = function() move_tab(-1) end,
  ["root:move-tab-right"] = function() move_tab(1) end,
  ["root:shrink"] = function() resize(-0.1) end,
  ["root:grow"] = function() resize(0.1) end,
}


for i = 1, 9 do
  t["root:switch-to-tab-" .. i] = function()
    local node = core.root_view:get_active_node()
    local view = node.nodes[i]
    if view then
      node:set_active_view(view)
    end
  end
end


for _, dir in ipairs { "left", "right", "up", "down" } do
  t["root:split-" .. dir] = function()
    local node = core.root_view:get_active_node()
    local av = node.active_view
    node:split(dir)
    if av:is(DocView) then
      core.root_view:open_doc(av.doc, getmetatable(av))
    end
  end

  t["root:switch-to-" .. dir] = function()
    local node = core.root_view:get_active_node()
    local x, y
    if dir == "left" or dir == "right" then
      y = node.position.y + node.size.y / 2
      x = node.position.x + (dir == "left" and -1 or node.size.x + style.divider_size)
    else
      x = node.position.x + node.size.x / 2
      y = node.position.y + (dir == "up"   and -1 or node.size.y + style.divider_size)
    end
    local node = core.root_view.root_node:get_child_overlapping_point(x, y)
    if not node:get_locked_size() then
      core.set_active_view(node.active_view)
    end
  end
end

command.add(function()
  local node = core.root_view:get_active_node()
  return not node:get_locked_size()
end, t)
