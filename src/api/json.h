#ifndef API_JSON_H
#define API_JSON_H

#include "api.h"
#include "cJSON.h"

/* Arrays carry a metatable, so that empty ones survive a round trip. JSON null
 * is a NULL light userdata in arrays and is left out of objects. */
void json_push(lua_State *L, const cJSON *value);

/* Returns NULL when a value has no JSON equivalent. */
cJSON *json_from_lua(lua_State *L, int index);

/* Marks the table at the top of the stack as an array. */
void json_mark_array(lua_State *L);

#endif
