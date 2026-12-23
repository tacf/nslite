local config = {}

config.project_scan_rate = 5
-- Files changed on disk: "prompt" asks before reloading, "auto" always reloads
config.file_change_mode = "prompt"
config.fps = 60
config.max_log_items = 80
config.message_timeout = 3
config.mouse_wheel_scroll = 50 * SCALE
config.file_size_limit = 10
config.ignore_files = "^%."
config.symbol_pattern = "[%a_][%w_]*"
config.non_word_chars = " \t\n/\\()\"':,.;<>~!@#$%^&*|+=[]{}`?-"
config.undo_merge_timeout = 0.3
config.max_undos = 10000
config.highlight_current_line = true
config.line_height = 1.2
config.caret_blink_period = 0.8
config.indent_size = 2
config.tab_type = "soft"
-- Match basenames with Lua patterns. Later rules override individual fields.
config.indent_rules = {
  {
    files = { "^[Mm]akefile$", "^GNUmakefile$", "%.mk$", "%.mak$" },
    tab_type = "hard",
    indent_size = 8,
  },
}
config.line_limit = 80

config.native_title_bar = false

-- The primary sidebar shows project files, the secondary one is opposite to it
-- and shows the symbols of the current file.
config.primary_sidebar_position = "left"
config.primary_sidebar_visible = true
config.secondary_sidebar_visible = true

-- Language servers start when a matching document is opened. Add or replace entries from user/init.lua as needed.
config.lsp = {
  servers = {
    {
      command = { "clangd", "--background-index" },
      languages = {
        { id = "c", files = { "%.c$", "%.h$" } },
        { id = "cpp", files = {
          "%.cc$", "%.cp$", "%.cxx$", "%.cpp$", "%.c%+%+$", "%.C$",
          "%.hh$", "%.hxx$", "%.hpp$", "%.h%+%+$", "%.inl$", "%.ino$",
        } },
      },
    },
    {
      command = { "gopls" },
      languages = {
        { id = "go", files = { "%.go$" } },
      },
    },
  },
}

return config
