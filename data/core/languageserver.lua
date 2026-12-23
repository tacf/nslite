local core = require "core"
local config = require "core.config"
local Doc = require "core.doc"
local Object = require "core.utils.object"


-- Runs the servers of `config.lsp`, keeps them in sync with the open documents
-- and matches responses to requests. Editor features live in plugins.
local languageserver = {}

-- Seconds without edits before a change is sent without a request needing it
local SYNC_DELAY = 0.3
local METHOD_NOT_FOUND = -32601
local SYNC_INCREMENTAL = 2

local capabilities = {
  general = { positionEncodings = { "utf-16" } },
  workspace = { applyEdit = true, configuration = true },
  window = { workDoneProgress = true },
  textDocument = {
    synchronization = { didSave = true },
    publishDiagnostics = { relatedInformation = false },
    definition = { linkSupport = true },
    declaration = { linkSupport = true },
    typeDefinition = { linkSupport = true },
    implementation = { linkSupport = true },
    hover = { contentFormat = { "plaintext" } },
    documentSymbol = { hierarchicalDocumentSymbolSupport = true },
    completion = {
      completionItem = { snippetSupport = false },
      -- lets clangd offer members through a pointer after a dot
      editsNearCursor = true,
    },
    signatureHelp = { signatureInformation = {
      parameterInformation = { labelOffsetSupport = true },
      activeParameterSupport = true,
    } },
    codeAction = { codeActionLiteralSupport = { codeActionKind = {
      valueSet = { "quickfix", "refactor", "source" },
    } } },
  },
}


-- the server each doc is open on
local doc_servers = setmetatable({}, { __mode = "k" })

local Server = Object:extend()

function Server:new(settings)
  local command = settings.command or {}
  self.name = settings.name or (command[1] or "unnamed"):match("[^/\\]+$")
  self.pending = {}
  self.queue = {}
  self.last_id = 0
  -- uri and path that each doc was opened with
  self.docs = {}
  -- lists of diagnostics by absolute path
  self.diagnostics = {}

  local root = core.project_path(settings.root or core.project_dir)
  local err
  self.client, err = lsp.start(command, root)
  if not self.client then return self:fail(err) end
  self:initialize(root, settings.options)
  core.add_thread(function()
    while self.client do
      self:poll()
      coroutine.yield(next(self.pending) and 0.01 or 0.05)
    end
  end)
end

function Server:initialize(root, options)
  self:write("initialize", {
    processId = lsp.null,
    clientInfo = { name = "nslite" },
    rootUri = lsp.path_to_uri(root),
    workspaceFolders = { { uri = lsp.path_to_uri(root), name = "project" } },
    capabilities = capabilities,
    initializationOptions = options,
  }, function(result, err)
    if not result then return self:fail(err) end
    self.capabilities = result.capabilities or {}
    self:notify("initialized", {})
    local queue = self.queue
    self.queue = {}
    for _, send in ipairs(queue) do send() end
    core.redraw = true
  end)
end

function Server:fail(err)
  core.error("LSP: %s: %s", self.name, err)
  self:stop(err)
end

function Server:stop(reason)
  self.error = reason
  if self.client then self.client:close() end
  self.client = nil
  local pending = self.pending
  self.pending, self.queue, self.docs = {}, {}, {}
  self.diagnostics = {}
  for _, callback in pairs(pending) do core.try(callback, nil, reason) end
end

function Server:send(message)
  if not self.client then return end
  message.jsonrpc = "2.0"
  local ok, err = self.client:send(message)
  if not ok then self:fail(err) end
end

function Server:notify(method, params)
  self:send { method = method, params = params }
end

function Server:write(method, params, callback)
  if not self.client then return callback(nil, self.error) end
  self.last_id = self.last_id + 1
  self.pending[self.last_id] = callback
  self:send { id = self.last_id, method = method, params = params }
end

-- The callback receives the result, or nil and an error message. `params` can
-- be a function, called once the server is ready.
function Server:request(method, params, callback)
  if self.error then return callback(nil, self.error) end
  if not self.capabilities then
    return table.insert(self.queue, function()
      self:request(method, params, callback)
    end)
  end
  if type(params) == "function" then params = params() end
  self:write(method, params, callback)
end

-- Unknown until the server has started, so assume support until then.
function Server:supports(provider)
  if self.error then return false end
  return not self.capabilities or self.capabilities[provider] and true or false
end

local request_handlers = {
  ["workspace/configuration"] = function(_, params)
    local res = {}
    for i in ipairs(params.items) do res[i] = lsp.null end
    return lsp.array(res)
  end,
  ["workspace/applyEdit"] = function(_, params)
    return { applied = (core.try(languageserver.apply_workspace_edit, params.edit)) }
  end,
  ["window/workDoneProgress/create"] = function() return lsp.null end,
  ["client/registerCapability"] = function() return lsp.null end,
  ["client/unregisterCapability"] = function() return lsp.null end,
}

local notification_handlers = {
  ["textDocument/publishDiagnostics"] = function(self, params)
    local path = lsp.uri_to_path(params.uri)
    if path then self.diagnostics[path] = params.diagnostics end
    core.redraw = true
  end,
  ["window/showMessage"] = function(self, params)
    core.log("%s: %s", self.name, params.message)
  end,
}

function Server:handle(message)
  if message.method and message.id then
    local handler = request_handlers[message.method]
    self:send {
      id = message.id,
      result = handler and handler(self, message.params),
      error = not handler and {
        code = METHOD_NOT_FOUND, message = "Unsupported: " .. message.method,
      } or nil,
    }
  elseif message.method then
    local handler = notification_handlers[message.method]
    if handler then handler(self, message.params) end
  elseif message.id then
    local callback = self.pending[message.id]
    self.pending[message.id] = nil
    if callback then
      callback(message.result, message.error and message.error.message)
    end
  end
end

function Server:poll()
  local messages, err = self.client:poll()
  if not messages then return self:fail(err) end
  for _, message in ipairs(messages) do core.try(self.handle, self, message) end
end

function Server:close_doc(doc)
  local open = self.docs[doc]
  self.docs[doc] = nil
  self.diagnostics[open.path] = nil
  self:notify("textDocument/didClose", { textDocument = { uri = open.uri } })
  if self.client then self.client:forget(open.uri) end
end

-- Sends pending changes of a doc and returns its identifier.
function Server:sync(doc)
  local filename = doc:get_filename()
  local open = self.docs[doc]
  if open and open.filename ~= filename then
    self:close_doc(doc)
    open = nil
  end
  if not open then
    local path = system.absolute_path(filename) or filename
    open = { filename = filename, path = path, uri = lsp.path_to_uri(path) }
    self.docs[doc] = open
    doc_servers[doc] = self
  end
  if self.client then
    local kind = self.capabilities.textDocumentSync
    if type(kind) == "table" then kind = kind.change end
    local _, language = languageserver.match(filename)
    local ok, err = self.client:sync(
      doc._document, open.uri, language or "", kind == SYNC_INCREMENTAL)
    if not ok then self:fail(err) end
  end
  return { uri = open.uri }
end

-- Sends a request about a doc, or about a position when a line is given. The
-- callback only runs if the doc was not edited in the meantime.
function Server:request_doc(method, doc, line, col, params, callback)
  local revision
  self:request(method, function()
    params = params or {}
    params.textDocument = self:sync(doc)
    revision = doc:get_revision()
    if line then
      line, col = doc:sanitize_position(line, col)
      params.position = languageserver.to_position(doc, line, col)
    end
    return params
  end, function(result, err)
    if doc:get_revision() == revision or err then callback(result, err) end
  end)
end


-- servers by their entry in the configuration
local servers = setmetatable({}, { __mode = "k" })

local function find_match(entries, filename)
  for _, settings in ipairs(entries) do
    for _, language in ipairs(settings.languages or {}) do
      for _, pattern in ipairs(language.files or {}) do
        if filename:find(pattern) then
          return { settings = settings, language = language.id }
        end
      end
    end
  end
  return {}
end

-- matches by filename, valid for the configured list and its length
local matches = {}

-- Returns the configuration entry and language id of a file.
function languageserver.match(filename)
  local entries = config.lsp and config.lsp.servers or {}
  if matches.entries ~= entries or matches.count ~= #entries then
    matches = { entries = entries, count = #entries, by_name = {} }
  end
  local match = matches.by_name[filename] or find_match(entries, filename)
  matches.by_name[filename] = match
  return match.settings, match.language
end

-- Returns the server of a doc, starting it when needed.
function languageserver.get(doc)
  local filename = doc and doc:get_filename()
  local settings = filename and languageserver.match(filename)
  if not settings then return end
  servers[settings] = servers[settings] or Server(settings)
  return servers[settings]
end

function languageserver.get_running()
  local res = {}
  for _, server in pairs(servers) do
    if server.client then table.insert(res, server) end
  end
  return res
end

function languageserver.restart()
  for settings, server in pairs(servers) do
    servers[settings] = nil
    server:stop("Restarted")
  end
end

local no_diagnostics = {}

function languageserver.get_diagnostics(doc)
  local server = doc_servers[doc]
  local open = server and server.docs[doc]
  return open and server.diagnostics[open.path] or no_diagnostics
end


function languageserver.to_position(doc, line, col)
  local l, c = lsp.to_position(doc._document, line, col)
  return { line = l, character = c }
end

function languageserver.from_position(doc, position)
  return lsp.from_position(doc._document, position.line, position.character)
end

-- Returns line1, col1, line2, col2.
function languageserver.from_range(doc, range)
  local line1, col1 = languageserver.from_position(doc, range.start)
  return line1, col1, languageserver.from_position(doc, range["end"])
end


local function is_before(line1, col1, line2, col2)
  return line1 < line2 or line1 == line2 and col1 <= col2
end

-- Applies edits that all refer to the current text. The caret stays with the
-- text it is at.
function languageserver.apply_edits(doc, edits)
  local resolved = {}
  for i, edit in ipairs(edits) do
    resolved[i] = { index = i, text = edit.newText:gsub("\r", ""),
      languageserver.from_range(doc, edit.range) }
  end
  -- from the last to the first, so that earlier positions stay valid
  table.sort(resolved, function(a, b)
    if a[1] ~= b[1] then return a[1] > b[1] end
    if a[2] ~= b[2] then return a[2] > b[2] end
    return a.index > b.index
  end)
  for _, edit in ipairs(resolved) do
    local line1, col1, line2, col2 = table.unpack(edit)
    local line, col = doc:get_selection()
    local lines_after = doc:line_count() - line
    local bytes_after = #doc:get_line(line) - col
    doc:remove(line1, col1, line2, col2)
    doc:insert(line1, col1, edit.text)
    if is_before(line2, col2, line, col) then
      line = doc:line_count() - lines_after
      col = #doc:get_line(line) - bytes_after
    elseif is_before(line1, col1, line, col) then
      line, col = line1, col1
    end
    doc:set_selection(line, col)
  end
end

-- Open docs are left unsaved, other files are written directly.
function languageserver.apply_workspace_edit(edit)
  local files = {}
  for uri, edits in pairs(edit.changes or {}) do
    table.insert(files, { uri = uri, edits = edits })
  end
  for _, change in ipairs(edit.documentChanges or {}) do
    assert(change.textDocument, "File operations in edits are not supported")
    table.insert(files, { uri = change.textDocument.uri, edits = change.edits })
  end
  -- load everything first, so that a missing file leaves nothing half done
  for _, file in ipairs(files) do
    local path = assert(lsp.uri_to_path(file.uri), "Cannot edit " .. file.uri)
    file.doc, file.open = core.read_doc(path)
  end
  for _, file in ipairs(files) do
    languageserver.apply_edits(file.doc, file.edits)
    if not file.open then file.doc:save(file.doc:get_filename()) end
  end
  core.redraw = true
  return #files
end


local function sync_docs(seen)
  local open = {}
  for _, doc in ipairs(core.docs) do
    open[doc] = true
    local revision, now = doc:get_revision(), system.get_time()
    local last = seen[doc]
    if not last or last.revision ~= revision then
      last = { revision = revision, time = last and now or 0 }
      seen[doc] = last
    end
    local server = languageserver.get(doc)
    if server and server.capabilities and now - last.time > SYNC_DELAY then
      server:sync(doc)
    end
  end
  for _, server in pairs(servers) do
    for doc in pairs(server.docs) do
      if not open[doc] or languageserver.get(doc) ~= server then
        server:close_doc(doc)
      end
    end
  end
end

core.add_thread(function()
  local seen = setmetatable({}, { __mode = "k" })
  while true do
    core.try(sync_docs, seen)
    coroutine.yield(0.1)
  end
end)


local save = Doc.save
function Doc:save(...)
  save(self, ...)
  for _, server in pairs(servers) do
    if server.docs[self] and server.client then
      server:notify("textDocument/didSave", { textDocument = server:sync(self) })
    end
  end
end


return languageserver
