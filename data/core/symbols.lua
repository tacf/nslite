local core = require "core"
local languageserver = require "core.languageserver"


-- Symbols of a doc by category, requested from its language server.
local symbols = {}

symbols.categories = { "Macros", "Types", "Functions", "Variables", "Other" }

-- Seconds without edits before the symbols are requested again
local REFRESH_DELAY = 0.4

-- SymbolKind values of the protocol
local NAMESPACE_KINDS = { [2] = true, [3] = true, [4] = true }
local KIND_CATEGORIES = {
  [5] = "Types", [10] = "Types", [11] = "Types", [23] = "Types", [26] = "Types",
  [6] = "Functions", [9] = "Functions", [12] = "Functions", [25] = "Functions",
  [7] = "Variables", [8] = "Variables", [13] = "Variables", [14] = "Variables",
}


local function collect(doc, list, res, container)
  for _, symbol in ipairs(list) do
    if NAMESPACE_KINDS[symbol.kind] then
      collect(doc, symbol.children or {}, res, symbol.name)
    else
      local range = symbol.range or symbol.location.range
      local line, col = languageserver.from_position(
        doc, (symbol.selectionRange or range).start)
      local item = {
        name = symbol.name,
        detail = symbol.detail or "",
        container = container or symbol.containerName,
        category = KIND_CATEGORIES[symbol.kind] or "Other",
        line = line,
        col = col,
        last_line = languageserver.from_position(doc, range["end"]),
        children = {},
      }
      collect(doc, symbol.children or {}, item.children, symbol.name)
      table.insert(res, item)
    end
  end
  return res
end


-- Servers leave macros out, so find them in the text.
local function collect_macros(doc, res)
  for line, text in doc:each_line() do
    local col, name = text:match("^%s*#%s*define%s+()([%a_][%w_]*)")
    if name then
      table.insert(res, {
        name = name, detail = "", category = "Macros",
        line = line, col = col, last_line = line, children = {},
      })
    end
  end
end


local cache = setmetatable({}, { __mode = "k" })

local function request(entry, doc, server)
  server:request_doc("textDocument/documentSymbol", doc, nil, nil, nil,
    function(result, err)
      entry.loaded = true
      entry.error = err
      if result then
        entry.items = collect(doc, result, {})
        local _, language = languageserver.match(doc:get_filename() or "")
        if language == "c" or language == "cpp" then
          collect_macros(doc, entry.items)
        end
        table.sort(entry.items, function(a, b) return a.line < b.line end)
      end
      entry.version = entry.version + 1
      core.redraw = true
    end)
end


-- Returns the last known symbols, refreshing them after edits. `version` changes
-- with every update. Returns nil without a language server.
function symbols.get(doc)
  local server = languageserver.get(doc)
  if not server or not server:supports("documentSymbolProvider") then
    return nil, server and server.error
  end
  local entry = cache[doc]
  if not entry or entry.server ~= server then
    entry = { server = server, items = {}, version = 0 }
    cache[doc] = entry
  end
  local revision, now = doc:get_revision(), system.get_time()
  if entry.seen ~= revision then
    entry.seen, entry.changed = revision, now
  end
  if entry.requested ~= revision
      and (not entry.loaded or now - entry.changed > REFRESH_DELAY) then
    entry.requested = revision
    request(entry, doc, server)
  end
  return entry
end


return symbols
