#include <SDL3/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include "api/api.h"
#include "platform/process.h"
#include "platform/window.h"
#include "renderer.h"

static void set_global_string(
  lua_State *L, const char *name, const char *value) {
  lua_pushstring(L, value);
  lua_setglobal(L, name);
}

/* The icon doubles as the titlebar image -- only on custom title bar */
static void set_icon_global(lua_State *L) {
  WindowIcon icon = window_icon();
  RenImage **image = lua_newuserdata(L, sizeof(*image));
  *image =
    ren_new_image_from_rgba(icon.width, icon.height, icon.rgba, icon.size);
  luaL_setmetatable(L, API_TYPE_IMAGE);
  lua_setglobal(L, "WINDOW_ICON");
}

static void set_globals(lua_State *L, int argc, char **argv) {
  lua_createtable(L, argc, 0);
  for (int i = 0; i < argc; i++) {
    lua_pushstring(L, argv[i]);
    lua_rawseti(L, -2, i + 1);
  }
  lua_setglobal(L, "ARGS");

  char exe_path[2048];
  process_executable_path(argv[0], exe_path, sizeof(exe_path));
  set_global_string(L, "EXEFILE", exe_path);
  set_global_string(L, "VERSION", "1.11");
  set_global_string(L, "PLATFORM", SDL_GetPlatform());
  set_icon_global(L);

  lua_pushnumber(L, window_get_scale());
  lua_setglobal(L, "SCALE");
}

/* Startup lives in data/core/bootstrap.lua, which reports its own errors.
   Only a missing or unparsable data directory gets back here. */
static bool run_editor(lua_State *L) {
  static const char bootstrap[] =
    "EXEDIR = EXEFILE:match('^(.+)[/\\\\].*$')\n"
    "dofile(EXEDIR .. '/data/core/bootstrap.lua')";
  if (luaL_dostring(L, bootstrap) == LUA_OK) { return true; }

  const char *message = luaL_tolstring(L, -1, NULL);
  fprintf(stderr, "Error: %s\n", message);
  SDL_ShowSimpleMessageBox(
    SDL_MESSAGEBOX_ERROR, "nslite failed to start", message, NULL);
  return false;
}

int main(int argc, char **argv) {
  if (!process_detach(argv) || !window_create()) { return EXIT_FAILURE; }
  ren_init(window_handle());

  lua_State *L = luaL_newstate();
  luaL_openlibs(L);
  api_load_libs(L);
  set_globals(L, argc, argv);
  bool success = run_editor(L);

  lua_close(L);
  window_destroy();
  return success ? EXIT_SUCCESS : EXIT_FAILURE;
}
