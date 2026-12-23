#include <SDL3/SDL.h>
#include "helpers.h"

void api_new_type(lua_State *L, const char *name, const luaL_Reg *methods) {
  luaL_newmetatable(L, name);
  luaL_setfuncs(L, methods, 0);
  lua_pushvalue(L, -1);
  lua_setfield(L, -2, "__index");
}

int api_push_sdl_result(lua_State *L, bool success) {
  if (success) {
    lua_pushboolean(L, true);
    return 1;
  }
  lua_pushnil(L);
  lua_pushstring(L, SDL_GetError());
  return 2;
}
