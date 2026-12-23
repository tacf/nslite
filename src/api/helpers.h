#ifndef API_HELPERS_H
#define API_HELPERS_H

#include <stdbool.h>
#include "api.h"

/* Creates a userdata type whose methods are its own __index, and leaves the
   metatable on the stack. */
void api_new_type(lua_State *L, const char *name, const luaL_Reg *methods);

/* Returns true, or nil and the SDL error. */
int api_push_sdl_result(lua_State *L, bool success);

#endif
