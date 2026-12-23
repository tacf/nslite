local core = require "core"
local command = require "core.command"
local translate = require "core.doc.translate"


local function split(text, delim)
  local res, start = {}, 1
  while true do
    local s, e = text:find(delim, start, true)
    table.insert(res, text:sub(start, (s or 0) - 1))
    if not s then return res end
    start = e + 1
  end
end


-- runs of spaces separate a single column, and indentation is not a column
local function split_words(line)
  local indent, rest = line:match("^(%s*)(.*)$")
  local res = {}
  for word in rest:gmatch("[^ ]+") do table.insert(res, word) end
  res[1] = indent .. (res[1] or "")
  return res
end


local function text_length(text)
  return utf8.len(text) or #text
end


local function tabularize_lines(lines, delim)
  local rows = {}
  local cols = {}

  -- split lines at delimiters and get maximum width of columns
  for i, line in ipairs(lines) do
    rows[i] = delim == " " and split_words(line) or split(line, delim)
    for j, col in ipairs(rows[i]) do
      cols[j] = math.max(text_length(col), cols[j] or 0)
    end
  end

  -- pad columns with space and write them back to lines array
  for i, row in ipairs(rows) do
    for j = 1, #row - 1 do
      row[j] = row[j] .. string.rep(" ", cols[j] - text_length(row[j]))
    end
    lines[i] = table.concat(row, delim)
  end
end


command.add("core.docview", {
  ["tabularize:tabularize"] = function()
    core.command_view:enter("Tabularize On Delimiter", function(delim)
      if delim == "" then delim = " " end

      local doc = core.active_view.doc
      local line1, col1, line2, col2, swap = doc:get_selection(true)
      line1, col1 = doc:position_offset(line1, col1, translate.start_of_line)
      line2, col2 = doc:position_offset(line2, col2, translate.end_of_line)
      doc:set_selection(line1, col1, line2, col2, swap)

      doc:replace(function(text)
        local lines = split(text, "\n")
        tabularize_lines(lines, delim)
        return table.concat(lines, "\n")
      end)
    end)
  end,
})
