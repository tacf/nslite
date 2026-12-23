local core = require "core"
local command = require "core.command"
local common = require "core.common"
local contextmenu = require "core.contextmenu"
local keymap = require "core.keymap"
local languageserver = require "core.languageserver"
local navigation = require "core.navigation"
local style = require "core.style"
local translate = require "core.doc.translate"
local DocView = require "core.docview"
local ResultsView = require "plugins.projectsearch"
local StatusView = require "core.statusview"


-- The focused document view and its running server, if there is one.
local function get_target(provider)
  local view = core.active_view
  if getmetatable(view) ~= DocView then return end
  local server = languageserver.get(view.doc)
  if server and server:supports(provider) then return view, server end
end


local function get_word(doc, line, col)
  local col1, col2 = translate.word_bounds(doc, line, col)
  if col1 < col2 then return col1, col2, doc:get_text(line, col1, line, col2) end
end


-- Runs a request at the caret, reporting errors and empty results.
local function request_at_caret(provider, method, params, callback)
  local view, server = get_target(provider)
  local line, col = view.doc:get_selection()
  server:request_doc(method, view.doc, line, col, params, function(result, err)
    if err then
      core.error("LSP: %s", err)
    elseif not result or next(result) == nil then
      core.log("Nothing found")
    else
      callback(result, view.doc)
    end
  end)
end


------------------------------------------------------------------- locations

-- Servers return a location, a list of them, or a list of links.
local function get_locations(result)
  if result.uri then result = { result } end
  local res = {}
  for _, item in ipairs(result) do
    local filename = lsp.uri_to_path(item.targetUri or item.uri)
    local range = item.targetSelectionRange or item.range
    if filename then
      table.insert(res, { filename = filename, position = range.start })
    end
  end
  return res
end


local function go_to_location(location)
  navigation.go_to(location.filename, function(doc)
    return languageserver.from_position(doc, location.position)
  end)
end


local function project_relative(filename)
  local prefix = core.project_dir .. PATHSEP
  return filename:find(prefix, 1, true) == 1 and filename:sub(#prefix + 1) or filename
end


local function show_results(title, locations)
  local results = {}
  local docs = {}
  for _, location in ipairs(locations) do
    local filename = location.filename
    docs[filename] = docs[filename] or core.read_doc(filename)
    local line, col = languageserver.from_position(docs[filename], location.position)
    table.insert(results, {
      file = project_relative(filename), line = line, col = col,
      text = location.text or docs[filename]:get_line(line):match("^%s*(.-)%s*$"),
    })
  end
  core.root_view:open_view(ResultsView(title, results))
end


local go_to_methods = {
  ["definition"] = "definitionProvider",
  ["declaration"] = "declarationProvider",
  ["type-definition"] = "typeDefinitionProvider",
  ["implementation"] = "implementationProvider",
}

for name, provider in pairs(go_to_methods) do
  local method = provider:gsub("Provider$", "")
  command.add(function() return get_target(provider) end, {
    ["lsp:go-to-" .. name] = function()
      request_at_caret(provider, "textDocument/" .. method, nil, function(result)
        local locations = get_locations(result)
        if #locations == 1 then
          go_to_location(locations[1])
        else
          show_results(name, locations)
        end
      end)
    end,
  })
end


command.add(function() return get_target("referencesProvider") end, {
  ["lsp:find-references"] = function()
    local params = { context = { includeDeclaration = true } }
    request_at_caret("referencesProvider", "textDocument/references", params,
      function(result, doc)
        local _, _, word = get_word(doc, doc:get_selection())
        show_results(word or "", get_locations(result))
      end)
  end,
})


--------------------------------------------------------------------- editing

command.add(function() return get_target("renameProvider") end, {
  ["lsp:rename-symbol"] = function()
    local view, server = get_target("renameProvider")
    local line, col = view.doc:get_selection()
    local _, _, word = get_word(view.doc, line, col)
    if not word then return core.log("Nothing to rename") end
    core.command_view:enter("Rename Symbol", function(name)
      if name == "" or name == word then return end
      server:request_doc("textDocument/rename", view.doc, line, col,
        { newName = name }, function(result, err)
          if not result then return core.error("LSP: %s", err or "Cannot rename") end
          local count = languageserver.apply_workspace_edit(result)
          core.log("Renamed %q to %q in %d file(s)", word, name, count)
        end)
    end)
    core.command_view:set_text(word, true)
  end,
})


command.add(function() return get_target("documentFormattingProvider") end, {
  -- formats the selection, or the whole document without one
  ["lsp:format"] = function()
    local view, server = get_target("documentFormattingProvider")
    local doc = view.doc
    local indent = doc:get_indent_settings()
    local method = "textDocument/formatting"
    local params = { options = {
      tabSize = indent.indent_size, insertSpaces = indent.tab_type == "soft",
    } }
    if doc:has_selection() and server:supports("documentRangeFormattingProvider") then
      local line1, col1, line2, col2 = doc:get_selection(true)
      method = "textDocument/rangeFormatting"
      params.range = {
        start = languageserver.to_position(doc, line1, col1),
        ["end"] = languageserver.to_position(doc, line2, col2),
      }
    end
    server:request_doc(method, doc, nil, nil, params, function(result, err)
      if err then return core.error("LSP: %s", err) end
      languageserver.apply_edits(doc, result or {})
      core.redraw = true
    end)
  end,
})


local function perform_action(server, action)
  if action.edit then languageserver.apply_workspace_edit(action.edit) end
  -- an action holds a command, or is one itself
  local cmd = type(action.command) == "table" and action.command
    or action.command and action
  if cmd then
    server:request("workspace/executeCommand",
      { command = cmd.command, arguments = cmd.arguments },
      function(_, err) if err then core.error("LSP: %s", err) end end)
  end
end

command.add(function() return get_target("codeActionProvider") end, {
  ["lsp:code-action"] = function()
    local view, server = get_target("codeActionProvider")
    local doc = view.doc
    local line1, col1, line2, col2 = doc:get_selection(true)
    local first = languageserver.to_position(doc, line1, col1)
    local last = languageserver.to_position(doc, line2, col2)
    local diagnostics = {}
    for _, item in ipairs(languageserver.get_diagnostics(doc)) do
      if item.range.start.line <= last.line and item.range["end"].line >= first.line then
        table.insert(diagnostics, item)
        -- cover the whole problem, wherever the caret is on its line
        if not doc:has_selection() then
          first, last = item.range.start, item.range["end"]
        end
      end
    end
    local params = {
      range = { start = first, ["end"] = last },
      context = { diagnostics = lsp.array(diagnostics) },
    }
    server:request_doc("textDocument/codeAction", doc, nil, nil, params,
      function(result, err)
        if err then return core.error("LSP: %s", err) end
        if not result or #result == 0 then return core.log("No actions available") end
        local items = {}
        for i, action in ipairs(result) do
          items[i] = { text = action.title, action = action }
        end
        core.command_view:enter("Code Action", function(_, item)
          if item then perform_action(server, item.action) end
        end, function(text)
          local res = {}
          for _, item in ipairs(items) do
            if system.fuzzy_match(item.text, text) then table.insert(res, item) end
          end
          return res
        end)
      end)
  end,
})


-- an extension of clangd
command.add(function()
  local view, server = get_target("definitionProvider")
  return view and server.name == "clangd"
end, {
  ["lsp:switch-source-header"] = function()
    local view, server = get_target("definitionProvider")
    server:request("textDocument/switchSourceHeader", function()
      return server:sync(view.doc)
    end, function(uri, err)
      local filename = uri and lsp.uri_to_path(uri)
      if filename then
        core.open_file(filename)
      else
        core.log("%s", err or "No matching source or header")
      end
    end)
  end,
})


command.add(nil, {
  ["lsp:restart-servers"] = languageserver.restart,

  ["lsp:list-problems"] = function()
    local locations = {}
    for _, server in ipairs(languageserver.get_running()) do
      for filename, list in pairs(server.diagnostics) do
        for _, item in ipairs(list) do
          table.insert(locations, {
            filename = filename, position = item.range.start,
            text = item.message:match("[^\n]*"),
          })
        end
      end
    end
    show_results("problems", locations)
  end,
})


------------------------------------------------------------------ status bar

local statusview_get_items = StatusView.get_items
function StatusView:get_items(...)
  local left, right = statusview_get_items(self, ...)
  local view = core.active_view
  if getmetatable(view) ~= DocView then return left, right end
  local server = languageserver.get(view.doc)
  if not server then return left, right end

  local color, state = style.text, ""
  if server.error then
    color, state = style.accent, " (error)"
  elseif not server.capabilities then
    color, state = style.dim, " (starting)"
  end
  table.insert(right, self.separator)
  table.insert(right, color)
  table.insert(right, "LSP: " .. server.name .. state)
  local problems = #languageserver.get_diagnostics(view.doc)
  if problems > 0 then
    table.insert(right, self.separator)
    table.insert(right, style.warning)
    table.insert(right, problems == 1 and "1 problem" or problems .. " problems")
  end
  return left, right
end


--------------------------------------------------------- links on mod + hover

local function clear_link(view)
  if view.lsp_link then core.redraw = true end
  view.lsp_link, view.lsp_link_request = nil, nil
end


local function request_link(view, server, line, col1, col2)
  local key = table.concat({ line, col1, view.doc:get_revision() }, ":")
  if view.lsp_link_request == key then return end
  clear_link(view)
  view.lsp_link_request = key
  server:request_doc("textDocument/definition", view.doc, line, col1, nil,
    function(result)
      local locations = result and get_locations(result) or {}
      if view.lsp_link_request ~= key or #locations == 0 then return end
      view.lsp_link = {
        line = line, col1 = col1, col2 = col2,
        revision = view.doc:get_revision(), location = locations[1],
      }
      core.redraw = true
    end)
end


local function link_contains(view, line, col)
  local link = view.lsp_link
  return link and link.revision == view.doc:get_revision()
    and line == link.line and col >= link.col1 and col < link.col2
end


local function update_link(view)
  local mouse = core.root_view.mouse
  local active, server = get_target("definitionProvider")
  if active ~= view or view.mouse_selecting
  or not system.key_modifier_down(common.primary_modifier())
  or not view:contains_text_point(mouse.x, mouse.y) then
    if view.lsp_link and view:contains_text_point(mouse.x, mouse.y) then
      system.set_cursor("ibeam")
    end
    return clear_link(view)
  end
  local line, col = view:resolve_screen_position(mouse.x, mouse.y)
  if not link_contains(view, line, col) then
    local col1, col2 = get_word(view.doc, line, col)
    if col1 then
      request_link(view, server, line, col1, col2)
    else
      clear_link(view)
    end
  end
  system.set_cursor(link_contains(view, line, col) and "hand" or "ibeam")
end


local docview_update = DocView.update
function DocView:update(...)
  docview_update(self, ...)
  update_link(self)
end


local docview_mouse_pressed = DocView.on_mouse_pressed
function DocView:on_mouse_pressed(button, x, y, clicks)
  if button == "left" and system.key_modifier_down(common.primary_modifier())
  and link_contains(self, self:resolve_screen_position(x, y)) then
    local location = self.lsp_link.location
    clear_link(self)
    return go_to_location(location)
  end
  return docview_mouse_pressed(self, button, x, y, clicks)
end


local docview_draw_line_body = DocView.draw_line_body
function DocView:draw_line_body(idx, x, y)
  docview_draw_line_body(self, idx, x, y)
  local link = self.lsp_link
  if not link or not link_contains(self, idx, link.col1) then return end

  local font = self:get_font()
  local x1 = x + self:get_col_x_offset(idx, link.col1)
  local x2 = x + self:get_col_x_offset(idx, link.col2)
  local ty = y + self:get_line_text_y_offset()
  local text = self.doc:get_text(idx, link.col1, idx, link.col2)
  renderer.draw_text(font, text, x1, ty, style.lsp_link)
  local thickness = math.max(1, math.floor(SCALE))
  renderer.draw_rect(
    x1, ty + font:get_height() - thickness, x2 - x1, thickness, style.lsp_link)
end


contextmenu.add(function() return get_target("definitionProvider") end, {
  { text = "Go To Definition", command = "lsp:go-to-definition" },
  { text = "Find References", command = "lsp:find-references" },
  { text = "Rename Symbol", command = "lsp:rename-symbol" },
  { text = "Code Action", command = "lsp:code-action" },
  { text = "Format", command = "lsp:format" },
})


keymap.add {
  ["mod+f12"] = "lsp:go-to-definition",
  ["shift+f12"] = "lsp:find-references",
  ["f2"] = "lsp:rename-symbol",
  ["mod+shift+i"] = "lsp:format",
  ["mod+."] = "lsp:code-action",
  ["alt+o"] = "lsp:switch-source-header",
}
