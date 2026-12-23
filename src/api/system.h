#ifndef API_SYSTEM_H
#define API_SYSTEM_H

#include "api.h"

/* The Lua `system` table is flat, each area adds its functions to the table at
   the top of the stack. */
void system_add_input(lua_State *L);
void system_add_window(lua_State *L);
void system_add_files(lua_State *L);

#endif
