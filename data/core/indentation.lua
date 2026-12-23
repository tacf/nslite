local config = require "core.config"

local indentation = {}
local reported = {}

local function report(message)
  if not reported[message] then
    reported[message] = true
    require("core").error("Indentation configuration: %s", message)
  end
end

local function apply(settings, values, label)
  if values.tab_type ~= nil then
    if values.tab_type == "soft" or values.tab_type == "hard" then
      settings.tab_type = values.tab_type
    else
      report(label .. ".tab_type must be 'soft' or 'hard'")
    end
  end
  local size = values.indent_size
  if size ~= nil then
    if type(size) == "number" and size > 0 and size < math.huge
        and size == math.floor(size) then
      settings.indent_size = size
    else
      report(label .. ".indent_size must be a positive integer")
    end
  end
end

local function matches(filename, rule, label)
  if type(rule) ~= "table" or type(rule.files) ~= "table" then
    report(label .. ".files must be a list of Lua patterns")
    return false
  end
  for _, pattern in ipairs(rule.files) do
    if type(pattern) ~= "string" then
      report(label .. ".files must contain strings")
    else
      local ok, found = pcall(string.find, filename, pattern)
      if not ok then
        report(label .. ": invalid Lua pattern " .. pattern)
      elseif found then
        return true
      end
    end
  end
  return false
end

function indentation.get(filename)
  local settings = { tab_type = "soft", indent_size = 2 }
  apply(settings, config, "config")
  if not filename then return settings end

  local rules = config.indent_rules
  if rules == nil then return settings end
  if type(rules) ~= "table" then
    report("config.indent_rules must be a list")
    return settings
  end

  local basename = filename:match("[^/\\]*$")
  for index, rule in ipairs(rules) do
    local label = "config.indent_rules[" .. index .. "]"
    if matches(basename, rule, label) then
      apply(settings, rule, label)
    end
  end
  return settings
end

return indentation
