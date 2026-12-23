-- Entry point run by main.c. Resolves paths, then hands over to the core.
local function get_config_home()
  local function env(name)
    local value = os.getenv(name)
    return value ~= "" and value or nil
  end
  local function home_path(suffix)
    local home = os.getenv("HOME")
    return home and home .. suffix
  end

  if env("XDG_CONFIG_HOME") then return env("XDG_CONFIG_HOME") end
  if PLATFORM == "Windows" then return env("APPDATA") end
  if PLATFORM == "macOS" then return home_path("/Library/Application Support") end
  return home_path("/.config")
end


-- External user modules win over the bundled one.
local function get_user_dir()
  local config_home = get_config_home()
  local candidate = config_home and config_home .. "/nslite"
  local file = candidate and io.open(candidate .. "/init.lua", "rb")
  if not file then return EXEDIR .. "/data/user" end
  file:close()
  return candidate
end


local core

local function report_error(err)
  local message, trace = tostring(err), debug.traceback(nil, 2) or ""
  print("Error: " .. message)
  print(trace)
  system.show_error_dialog("nslite failed to start", message .. "\n\n" .. trace)

  if core and core.on_error then
    pcall(core.on_error, err)
  else
    local file = io.open(EXEDIR .. "/error.txt", "wb")
    if file then
      file:write("Error: ", message, "\n", trace)
      file:close()
    end
  end
  os.exit(1)
end


xpcall(function()
  SCALE = tonumber(os.getenv("LITE_SCALE")) or SCALE
  PATHSEP = package.config:sub(1, 1)
  BUNDLED_USERDIR = EXEDIR .. "/data/user"
  USERDIR = get_user_dir()
  package.path = table.concat({
    EXEDIR .. "/data/?/init.lua",
    EXEDIR .. "/data/?.lua",
    package.path,
    USERDIR .. "/?.lua",
    USERDIR .. "/?/init.lua",
  }, ";")

  core = require "core"
  core.init()
  core.run()
end, report_error)
