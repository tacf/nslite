require "core.strict"
local common = require "core.common"
local config = require "core.config"
local style = require "core.style"
local command
local keymap
local RootView
local StatusView
local CommandView
local FindView
local Doc
local ContextMenu

local core = {}


local function project_scan_thread()
  local function diff_files(a, b)
    if #a ~= #b then return true end
    for i, v in ipairs(a) do
      if b[i].filename ~= v.filename
          or b[i].modified ~= v.modified then
        return true
      end
    end
  end

  local function compare_file(a, b)
    return a.filename < b.filename
  end

  -- `parents` holds the real paths being scanned, to stop at symlink cycles
  local function get_files(path, t, parents)
    coroutine.yield()
    local size_limit = config.file_size_limit * 10e5
    local directory = path == "" and core.project_dir
        or core.project_dir .. PATHSEP .. path
    local real = system.absolute_path(directory)
    if not real or parents[real] then return t end
    parents[real] = true
    local all = system.list_dir(directory) or {}
    local dirs, files = {}, {}

    for _, file in ipairs(all) do
      if not common.match_pattern(file, config.ignore_files) then
        local filename = (path ~= "" and path .. PATHSEP or "") .. file
        local info = system.get_file_info(core.project_dir .. PATHSEP .. filename)
        if info and info.size < size_limit then
          info.filename = filename
          table.insert(info.type == "dir" and dirs or files, info)
        end
      end
    end

    table.sort(dirs, compare_file)
    for _, f in ipairs(dirs) do
      table.insert(t, f)
      get_files(f.filename, t, parents)
    end
    parents[real] = nil

    table.sort(files, compare_file)
    for _, f in ipairs(files) do
      table.insert(t, f)
    end

    return t
  end

  while true do
    core.project_scan_requested = false
    -- get project files and replace previous table if the new table is
    -- different
    local t = get_files("", {}, {})
    if diff_files(core.project_files, t) then
      core.project_files = t
      core.redraw = true
    end

    -- wait for next scan
    if not core.project_scan_requested then
      coroutine.yield(config.project_scan_rate)
    end
  end
end


local function run_file(filename, description)
  local fn, err = loadfile(filename)
  if not fn then error("Error loading " .. description .. ":\n\t" .. err) end
  fn()
end


function core.init()
  command = require "core.command"
  keymap = require "core.keymap"
  RootView = require "core.rootview"
  StatusView = require "core.statusview"
  CommandView = require "core.commandview"
  FindView = require "core.findview"
  Doc = require "core.doc"
  ContextMenu = require "core.contextmenuview"

  local project_dir = EXEDIR
  local files = {}
  for i = 2, #ARGS do
    local info = system.get_file_info(ARGS[i]) or {}
    if info.type == "file" then
      table.insert(files, system.absolute_path(ARGS[i]))
    elseif info.type == "dir" then
      project_dir = ARGS[i]
    end
  end

  core.project_dir = assert(system.absolute_path(project_dir))

  core.frame_start = 0
  core.clip_rect_stack = { { 0, 0, 0, 0 } }
  core.log_items = {}
  core.docs = {}
  core.threads = setmetatable({}, { __mode = "k" })
  core.project_files = {}
  core.redraw = true

  core.root_view = RootView()
  core.command_view = CommandView()
  core.find_view = FindView()
  core.context_menu = ContextMenu()
  core.status_view = StatusView()

  core.root_view.root_node:split("down", core.status_view, true)
  core.root_view:add_floating_view(core.command_view)
  core.root_view:add_floating_view(core.find_view)
  core.root_view:add_floating_view(core.context_menu)

  core.project_scan_thread = core.add_thread(project_scan_thread)
  command.add_defaults()
  local got_plugin_error = not core.load_plugins()
  local got_user_error = not core.try(function()
    run_file(USERDIR .. PATHSEP .. "init.lua", "user module")
  end)
  local got_project_error = not core.load_project_module()
  require("core.sidebar").apply_layout()

  for _, filename in ipairs(files) do
    core.open_file(filename)
  end

  if got_plugin_error or got_user_error or got_project_error then
    command.perform("core:open-log")
  end
end

local temp_uid = math.floor((system.get_time() * 1000) % 0xffffffff)
local temp_file_prefix = string.format(".nslite_temp_%08x", temp_uid)
local temp_file_counter = 0

local function delete_temp_files()
  for _, filename in ipairs(system.list_dir(EXEDIR)) do
    if filename:find(temp_file_prefix, 1, true) == 1 then
      os.remove(EXEDIR .. PATHSEP .. filename)
    end
  end
end

function core.temp_filename(ext)
  temp_file_counter = temp_file_counter + 1
  return EXEDIR .. PATHSEP .. temp_file_prefix
      .. string.format("%06x", temp_file_counter) .. (ext or "")
end

function core.quit(force)
  if force then
    delete_temp_files()
    os.exit()
  end
  local dirty = {}
  for _, doc in ipairs(core.docs) do
    if doc:is_dirty() then table.insert(dirty, doc:get_name()) end
  end
  if #dirty > 0 then
    local subject = #dirty == 1 and string.format("\"%s\" has", dirty[1])
        or string.format("%d docs have", #dirty)
    local text = subject .. " unsaved changes. Quit anyway?"
    if not system.show_confirm_dialog("Unsaved Changes", text) then return end
  end
  core.quit(true)
end

function core.load_plugins()
  local no_errors = true
  local files = system.list_dir(EXEDIR .. "/data/plugins")
  -- later plugins take priority in keymaps, so keep the order predictable
  table.sort(files)
  for _, filename in ipairs(files) do
    local modname = "plugins." .. filename:gsub("%.lua$", "")
    if core.try(require, modname) then
      core.log_quiet("Loaded plugin %q", modname)
    else
      no_errors = false
    end
  end
  return no_errors
end

function core.load_project_module()
  local filename = core.project_dir .. PATHSEP .. ".nslite_project.lua"
  if system.get_file_info(filename) then
    return core.try(function()
      run_file(filename, "project module")
      core.log_quiet("Loaded project module")
    end)
  end
  return true
end

function core.reload_module(name)
  local old = package.loaded[name]
  package.loaded[name] = nil
  local new = require(name)
  if type(old) == "table" and type(new) == "table" then
    for k, v in pairs(new) do old[k] = v end
    package.loaded[name] = old
  end
end

function core.set_active_view(view)
  assert(view, "Tried to set active view to nil")
  if view ~= core.active_view then
    core.last_active_view = core.active_view
    core.active_view = view
  end
  if view.doc and not view.floating then core.last_doc_view = view end
end

-- The document being worked on, also while a sidebar or palette has focus.
function core.get_doc_view()
  local view = core.active_view
  local root = core.root_view.root_node
  local node = root:get_node_for_view(view)
  if not node or node.locked then view = core.last_doc_view end
  return view and view.doc and root:get_node_for_view(view) and view or nil
end

local last_thread_id = 0

function core.add_thread(f, weak_ref)
  last_thread_id = last_thread_id + 1
  local key = weak_ref or last_thread_id
  local fn = function() return core.try(f) end
  core.threads[key] = { cr = coroutine.create(fn), wake = 0 }
  return core.threads[key]
end

-- Wake a sleeping scan, or repeat it if a mutation occurs mid-scan.
function core.request_project_scan()
  core.project_scan_requested = true
  if core.project_scan_thread then core.project_scan_thread.wake = 0 end
end

function core.push_clip_rect(x, y, w, h)
  local x2, y2, w2, h2 = table.unpack(core.clip_rect_stack[#core.clip_rect_stack])
  local r, b, r2, b2 = x + w, y + h, x2 + w2, y2 + h2
  x, y = math.max(x, x2), math.max(y, y2)
  b, r = math.min(b, b2), math.min(r, r2)
  w, h = r - x, b - y
  table.insert(core.clip_rect_stack, { x, y, w, h })
  renderer.set_clip_rect(x, y, w, h)
end

function core.pop_clip_rect()
  table.remove(core.clip_rect_stack)
  local x, y, w, h = table.unpack(core.clip_rect_stack[#core.clip_rect_stack])
  renderer.set_clip_rect(x, y, w, h)
end

function core.project_path(filename)
  if not filename or filename:match("^[/\\]") or filename:match("^%a:[/\\]") then
    return filename
  end
  return core.project_dir .. PATHSEP .. filename
end

function core.path_suggest(text)
  return common.path_suggest(text, core.project_path)
end

local function find_open_doc(filename)
  local abs_filename = system.absolute_path(filename)
  for _, doc in ipairs(core.docs) do
    local doc_filename = doc:get_filename()
    if abs_filename and doc_filename
        and abs_filename == system.absolute_path(doc_filename) then
      return doc
    end
  end
end

-- Returns the open doc of a file and true, or else loads it without opening it.
function core.read_doc(filename)
  local doc = find_open_doc(filename)
  return doc or Doc(filename), doc ~= nil
end

function core.open_doc(filename)
  filename = core.project_path(filename)
  local existing = filename and find_open_doc(filename)
  if existing then return existing end
  -- no existing doc for filename; create new
  local doc = Doc(filename)
  table.insert(core.docs, doc)
  core.log_quiet(filename and "Opened doc \"%s\"" or "Opened new doc", filename)
  return doc
end

function core.open_file(filename)
  filename = core.project_path(filename)
  return require("core.filepresentation").open(filename)
end

function core.get_views_referencing_doc(doc)
  local res = {}
  local views = core.root_view.root_node:get_children()
  for _, view in ipairs(views) do
    if view.doc == doc then table.insert(res, view) end
  end
  return res
end

local function log(icon, icon_color, fmt, ...)
  local text = string.format(fmt, ...)
  if icon then
    core.status_view:show_message(icon, icon_color, text)
  end

  local info = debug.getinfo(2, "Sl")
  local at = string.format("%s:%d", info.short_src, info.currentline)
  local item = { text = text, time = os.time(), at = at }
  table.insert(core.log_items, item)
  if #core.log_items > config.max_log_items then
    table.remove(core.log_items, 1)
  end
  return item
end


function core.log(...)
  return log("i", style.text, ...)
end

function core.log_quiet(...)
  return log(nil, nil, ...)
end

function core.error(...)
  return log("!", style.accent, ...)
end

function core.try(fn, ...)
  local err
  local ok, res = xpcall(fn, function(msg)
    local item = core.error("%s", msg)
    item.info = debug.traceback(nil, 2):gsub("\t", "")
    err = msg
  end, ...)
  if ok then
    return true, res
  end
  return false, err
end

local function shell_quote(arg)
  if PLATFORM == "Windows" then return string.format("%q", arg) end
  return "'" .. arg:gsub("'", "'\\''") .. "'"
end

-- Handlers return true when a key press triggered a binding.
local event_handlers = {
  textinput     = function(...) core.root_view:on_text_input(...) end,
  keypressed    = function(...) return core.root_view:on_key_pressed(...) end,
  keyreleased   = function(...) keymap.on_key_released(...) end,
  mousemoved    = function(...) core.root_view:on_mouse_moved(...) end,
  mousepressed  = function(...) core.root_view:on_mouse_pressed(...) end,
  mousereleased = function(...) core.root_view:on_mouse_released(...) end,
  mousewheel    = function(...) core.root_view:on_mouse_wheel(...) end,
  quit          = function() core.quit() end,

  filedropped = function(filename, x, y)
    local info = system.get_file_info(filename)
    if info and info.type == "dir" then
      system.exec(shell_quote(EXEFILE) .. " " .. shell_quote(filename))
    else
      local node = core.root_view.root_node:get_child_overlapping_point(x, y)
      node:set_active_view(node.active_view)
      core.try(core.open_file, filename)
    end
  end,
}

function core.on_event(type, ...)
  local handler = event_handlers[type]
  return handler and handler(...) or false
end

local function process_events()
  local did_keymap = false
  local mouse

  for type, a, b, c, d in system.poll_event do
    if type == "mousemoved" then
      -- merge all motion of a frame into one event
      mouse = mouse or { dx = 0, dy = 0 }
      mouse.x, mouse.y = a, b
      mouse.dx, mouse.dy = mouse.dx + c, mouse.dy + d
    elseif type == "textinput" and did_keymap then
      did_keymap = false
    else
      local _, res = core.try(core.on_event, type, a, b, c, d)
      did_keymap = res or did_keymap
    end
    core.redraw = true
  end
  if mouse then
    core.try(core.on_event, "mousemoved", mouse.x, mouse.y, mouse.dx, mouse.dy)
  end
end

local function close_unreferenced_docs()
  local referenced = {}
  for _, view in ipairs(core.root_view.root_node:get_children()) do
    if view.doc then referenced[view.doc] = true end
  end
  for i = #core.docs, 1, -1 do
    local doc = core.docs[i]
    if not referenced[doc] then
      table.remove(core.docs, i)
      core.log_quiet("Closed doc \"%s\"", doc:get_name())
    end
  end
end

local function update_window_title()
  local name = core.active_view:get_name()
  local title = (name ~= "---") and (name .. " - nslite") or "nslite"
  if title == core.window_title then return end
  system.set_window_title(title)
  core.window_title = title
  if core.root_view.titlebar then
    core.root_view.titlebar:set_title(title)
  end
end

local function draw_frame(width, height)
  renderer.begin_frame()
  core.clip_rect_stack[1] = { 0, 0, width, height }
  renderer.set_clip_rect(0, 0, width, height)
  core.root_view:draw()
  renderer.end_frame()
end

-- Returns whether a frame was drawn.
function core.step()
  process_events()

  local width, height = renderer.get_size()
  core.root_view.size.x, core.root_view.size.y = width, height
  core.root_view:update()
  if not core.redraw then return false end
  core.redraw = false

  close_unreferenced_docs()
  update_window_title()
  draw_frame(width, height)
  return true
end

local function run_thread(key, thread)
  local _, wait = assert(coroutine.resume(thread.cr))
  if coroutine.status(thread.cr) == "dead" then
    core.threads[key] = nil
  elseif wait then
    thread.wake = system.get_time() + wait
  end
end

local run_threads = coroutine.wrap(function()
  while true do
    local max_time = 1 / config.fps - 0.004
    local ran_any_threads = false

    -- threads may be added or collected while others run, so iterate a copy
    local keys = {}
    for key in pairs(core.threads) do table.insert(keys, key) end

    for _, key in ipairs(keys) do
      local thread = core.threads[key]
      if thread and thread.wake < system.get_time() then
        run_thread(key, thread)
        ran_any_threads = true
      end

      -- stop running threads if we're about to hit the end of frame
      if system.get_time() - core.frame_start > max_time then
        coroutine.yield()
      end
    end

    if not ran_any_threads then coroutine.yield() end
  end
end)


function core.run()
  while true do
    core.frame_start = system.get_time()
    local did_redraw = core.step()
    run_threads()
    if not did_redraw and not system.window_has_focus() then
      system.wait_event(0.25)
    end
    local elapsed = system.get_time() - core.frame_start
    system.sleep(math.max(0, 1 / config.fps - elapsed))
  end
end

function core.on_error(err)
  -- write error to file
  local fp = io.open(EXEDIR .. "/error.txt", "wb")
  if fp then
    fp:write("Error: " .. tostring(err) .. "\n")
    fp:write(debug.traceback(nil, 4))
    fp:close()
  end
  -- save copy of all unsaved documents
  for _, doc in ipairs(core.docs) do
    local filename = doc:get_filename()
    if doc:is_dirty() and filename then
      doc:save(filename .. "~")
    end
  end
end

return core
