local core = require "core"
local config = require "core.config"
local Doc = require "core.doc"


-- file info of each doc when it was last loaded, saved or checked
local known = setmetatable({}, { __mode = "k" })


local function is_unchanged(old, new)
  if not (old and new) then return old == new end
  return old.modified == new.modified and old.size == new.size
end


local function confirm_reload(doc)
  local message = string.format("\"%s\" changed on disk. Reload it", doc:get_name())
  if doc:is_dirty() then message = message .. " and discard your unsaved changes" end
  return system.show_confirm_dialog("File Changed on Disk", message .. "?")
end


local function reload_doc(doc)
  local sel = { doc:get_selection() }
  doc:load(doc:get_filename())
  doc:set_selection(table.unpack(sel))
  core.redraw = true
  core.log("Reloaded \"%s\" after changes on disk", doc:get_name())
end


local function check_doc(doc)
  local filename = doc:get_filename()
  if not filename then return end
  local info = system.get_file_info(filename)
  if is_unchanged(known[doc], info) then return end

  -- ask only once the user is back in the editor
  local auto = config.file_change_mode == "auto"
  if info and not auto and not system.window_has_focus() then return end

  known[doc] = info
  local reload = info and (auto or confirm_reload(doc))
  doc:mark_dirty()
  if reload then
    core.try(reload_doc, doc)
  elseif not info then
    core.log("\"%s\" no longer exists on disk", doc:get_name())
  end
end


core.add_thread(function()
  while true do
    -- check all doc modified times
    for _, doc in ipairs(core.docs) do
      check_doc(doc)
      coroutine.yield()
    end

    -- wait for next scan
    coroutine.yield(config.project_scan_rate)
  end
end)


-- patch `Doc.save|load` to remember the file they leave behind
for _, name in ipairs { "load", "save" } do
  local original = Doc[name]
  Doc[name] = function(self, ...)
    original(self, ...)
    known[self] = system.get_file_info(self:get_filename())
  end
end
