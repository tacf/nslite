#include <SDL3/SDL.h>
#include <stdbool.h>
#include <string.h>
#include "helpers.h"
#include "system.h"
#include "utils/path.h"

/* Filesystem access, SDL3 handles UTF-8 filenames on every platform. */

typedef struct {
  lua_State *L;
  int count;
} ListDirData;

static SDL_EnumerationResult SDLCALL list_dir_entry(
  void *userdata, const char *dirname, const char *fname) {
  (void) dirname;
  ListDirData *data = userdata;
  if (strcmp(fname, ".") == 0 || strcmp(fname, "..") == 0) {
    return SDL_ENUM_CONTINUE;
  }
  lua_pushstring(data->L, fname);
  lua_rawseti(data->L, -2, ++data->count);
  return SDL_ENUM_CONTINUE;
}

static int f_list_dir(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  lua_newtable(L);
  ListDirData data = { L, 0 };
  if (!SDL_EnumerateDirectory(path, list_dir_entry, &data)) {
    lua_pop(L, 1);
    return api_push_sdl_result(L, false);
  }
  return 1;
}

static int f_absolute_path(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  char *cwd = NULL;
  char *joined = NULL;
  if (path_is_absolute(path)) {
    joined = SDL_strdup(path);
  } else {
    cwd = SDL_GetCurrentDirectory();
    if (cwd) { SDL_asprintf(&joined, "%s%s", cwd, path); }
  }
  SDL_free(cwd);
  char *res = path_canonicalize(joined);
  SDL_free(joined);
  if (!res || !SDL_GetPathInfo(res, NULL)) {
    SDL_free(res);
    return 0;
  }
  lua_pushstring(L, res);
  SDL_free(res);
  return 1;
}

/* 
 * f_create_file exposes file creation to lua api. "wx" -> create if not exist.
 *
 * Exclusive creation must also refuse dangling symlinks and files that appear
 * between a UI existence check and submission. Never open them with "wb". 
 */
static int f_create_file(lua_State *L) {
  const char *filename = luaL_checkstring(L, 1);

  SDL_IOStream *file = SDL_IOFromFile(filename, "wx");
  return api_push_sdl_result(L, file && SDL_CloseIO(file));
}

/* Note: SDL_RenamePath replaces an existing destination. */
static int f_rename_file(lua_State *L) {
  const char *oldpath = luaL_checkstring(L, 1);
  const char *newpath = luaL_checkstring(L, 2);
  return api_push_sdl_result(L, SDL_RenamePath(oldpath, newpath));
}

static int f_remove_file(lua_State *L) {
  return api_push_sdl_result(L, SDL_RemovePath(luaL_checkstring(L, 1)));
}

static int f_same_path(lua_State *L) {
  const char *a = luaL_checkstring(L, 1);
  const char *b = luaL_checkstring(L, 2);
#ifdef _WIN32
  lua_pushboolean(L, SDL_strcasecmp(a, b) == 0);
#else
  lua_pushboolean(L, SDL_strcmp(a, b) == 0);
#endif
  return 1;
}

static int f_get_file_info(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);

  SDL_PathInfo info;
  if (!SDL_GetPathInfo(path, &info)) { return api_push_sdl_result(L, false); }

  lua_newtable(L);
  lua_pushnumber(L, (lua_Number) info.modify_time);
  lua_setfield(L, -2, "modified");

  lua_pushnumber(L, (lua_Number) info.size);
  lua_setfield(L, -2, "size");

  if (info.type == SDL_PATHTYPE_FILE) {
    lua_pushstring(L, "file");
  } else if (info.type == SDL_PATHTYPE_DIRECTORY) {
    lua_pushstring(L, "dir");
  } else {
    lua_pushnil(L);
  }
  lua_setfield(L, -2, "type");

  return 1;
}

static const luaL_Reg lib[] = { { "list_dir", f_list_dir },
  { "absolute_path", f_absolute_path }, { "create_file", f_create_file },
  { "rename_file", f_rename_file }, { "remove_file", f_remove_file },
  { "same_path", f_same_path }, { "get_file_info", f_get_file_info },
  { NULL, NULL } };

void system_add_files(lua_State *L) { luaL_setfuncs(L, lib, 0); }
