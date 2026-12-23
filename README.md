# nslite - Not So Lite

Text editor based on [rxi/lite](https://github.com/rxi/lite).

- The editor is mainly a rendering engine built in C and constructed through the supplied Lua API.
- SDL3 is used as the main rendering library.
- stb_truetype is used for font loading
- stb_image and nanosvg are used for image loading
- libgit2 for git support
- Lua 5.5 is the base Lua version.

Features:

- Modern styled command prompt
- Modern styled search in document
- C-native document management (for increased performance -- improvements to come)
- C-native PCRE2 tokenizer with document-owned token caching
- Native LSP integration (completion, diagnostics, navigation, rename, formatting)
- Primary and secondary sidebars with project files and code symbols
- Built-in TTF and OTF font previews
- Built-in image previews with zooming and panning

## `Document` API

Document contents, filenames, line endings, file I/O, position traversal, and
text edits are owned by the C `document` module. The Lua `Doc` class remains the
editor-facing facade for selections, undo grouping, syntax highlighting, and
commands.

## Native tokenizer

Language plugins define syntax using PCRE2 patterns and symbol mappings in Lua.
The C `document` module compiles those definitions and tokenizes document lines
directly, while owning multiline state, token caches, and edit invalidation.
Lua only selects and configures the syntax and iterates over the resulting
tokens for rendering.

## Language servers

`clangd` is enabled for C and C++, and `gopls` for Go. A server starts when a
matching file is opened, and has to be installed separately. The status bar
shows its state and the number of problems in the file. For C projects, `clangd`
reads compiler flags from `compile_commands.json`.

`Mod` is `Ctrl`, or `Command` on macOS.

| Action                         | Default binding         |
| ------------------------------ | ----------------------- |
| Go to symbol in file           | `Mod+Shift+O`           |
| Go to definition               | `Mod+F12`, `Mod+click`  |
| Find references                | `Shift+F12`             |
| Go back or forward             | `Alt+Left`, `Alt+Right` |
| Next or previous problem       | `F8`, `Shift+F8`        |
| Fixes and refactorings         | `Mod+.`                 |
| Rename symbol                  | `F2`                    |
| Format file or selection       | `Mod+Shift+I`           |
| Trigger completion             | `Mod+Space`             |
| Show signature                 | `Mod+Shift+Space`       |
| Show details                   | `Alt+H`, mouse hover    |
| Switch between source and header | `Alt+O`               |

Declarations, type definitions, implementations, the list of problems and
restarting the servers are available from the command palette.

The C `lsp` module owns server communication and document synchronization.
`core.languageserver` manages the servers and `core.symbols` provides the symbols
of a file. The features are plugins built on both.

## Presentations

This is one drift from the original implementation. Alongside the move of most
core logic into native C (like document handling). We're extending the DocView
with a couple of so called `presentations`, which are basically just different
views for different purposes.

These "specialized" views live under `core.presentations` and on opening a file
the `core.filepresentation` selects the proper view to use. Plugins can register
additional filename patterns and open functions with `filepresentation.add`;
registrations define the order of priority -- last registered being the top one.

### Font View

Opening a TTF or OTF font displays a scrollable text samples at several sizes.
The shown glyphs are based on hardcoded strings defined in the plugin lua code,
so they may not match exactly what you'd expect to see (you can check the icons
font file used by this editor that is present in the main data/ folder as an
example of this).

### Image View

Editor allows the opening and view of most common types of image formats. This
is achieved by the use of the stb_image and nanosvg libraries and with them the
Lua api gets image rendering capabilities.

## Configuration

### Sidebars

The primary sidebar shows the project files and the secondary one the symbols of
the current file by category. `Mod+B` toggles the primary sidebar, `Mod+Alt+B`
the secondary one, and the `sidebar:swap-sides` command swaps them.

```lua
config.primary_sidebar_position = "right" -- "left" by default
config.secondary_sidebar_visible = false
```

### Indentation

Files use two spaces by default. `Makefile`, `makefile`, `GNUmakefile`, and files
ending in `.mk` or `.mak` use literal tabs displayed at eight spaces wide.

Configure indentation in your user `init.lua`:

```lua
local config = require "core.config"

config.tab_type = "soft"
config.indent_size = 2

table.insert(config.indent_rules, {
  files = { "%.py$", "%.pyw$" },
  tab_type = "soft",
  indent_size = 4,
})

-- Override the built-in Makefile display width.
table.insert(config.indent_rules, {
  files = { "^[Mm]akefile$", "^GNUmakefile$", "%.mk$", "%.mak$" },
  indent_size = 4,
})
```

Rules match basenames using Lua patterns. Later matching rules override only
the fields they specify. Unmatched and unsaved documents use the global settings.
Set `config.indent_rules = {}` to disable all filename overrides.

`tab_type = "soft"` inserts spaces and `tab_type = "hard"` inserts a literal tab.
`indent_size` must be a positive integer and controls indentation width and tab
display width. Invalid fields or patterns are logged and ignored. Settings apply
to editing and display without reformatting existing text.

## Development

### CMake

CMake 3.20 or newer is the underlying build system. Configure and build a debug
version with:

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug
cmake --build build
```

Use `Release` instead of `Debug` for an optimized build. Some project
dependencies are downloaded by CMake when the build directory is first
configured.

### Make

The Makefile provides shortcuts for the common CMake commands:

```sh
make          # debug build
make release  # release build
make run      # debug build, then run the editor
make clean    # remove the build directory
```

## License

This project is free software; you can redistribute it and/or modify it under
the terms of the MIT license. See [LICENSE](LICENSE) for details.

You can find the vendored libs and their respective licenses in `src/lib`.

The bundled [Nonicons](https://github.com/yamatsum/nonicons) font is also
MIT-licensed; its copyright notice and license are included in
[`data/fonts/nonicons.LICENSE.txt`](data/fonts/nonicons.LICENSE.txt).

## Motivation & Credits

This project is heavily influenced by some bigger ones, namely,
[Pragtical](https://github.com/pragtical/) and
[Lite-XL](https://github.com/lite-xl/lite-xl). The biggest motivator being,
[fred - FRiendly EDitor](https://fred-dev.tech/). Which made me want to do
things a bit differently than the other derivatives, in particular, move
some of the heavy lifting into the C side in order to implement some of the
more advanced and performant technics for text handling while preserving the
flexible aspect of using Lua as a configuration and _rendering definition_.
