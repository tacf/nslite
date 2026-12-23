#include <math.h>
#include <stdbool.h>
#include "json.h"

#define JSON_ARRAY_TYPE "JsonArray"
#define JSON_MAX_DEPTH 64

void json_mark_array(lua_State *L) {
  luaL_newmetatable(L, JSON_ARRAY_TYPE);
  lua_setmetatable(L, -2);
}

static bool is_array(lua_State *L, int index) {
  if (lua_rawlen(L, index) > 0) { return true; }
  if (!lua_getmetatable(L, index)) { return false; }
  luaL_getmetatable(L, JSON_ARRAY_TYPE);
  bool result = lua_rawequal(L, -1, -2);
  lua_pop(L, 2);
  return result;
}

void json_push(lua_State *L, const cJSON *value) {
  luaL_checkstack(L, 4, "JSON is nested too deeply");
  const cJSON *item;
  if (cJSON_IsObject(value)) {
    lua_newtable(L);
    cJSON_ArrayForEach(item, value) {
      if (cJSON_IsNull(item)) { continue; }
      json_push(L, item);
      lua_setfield(L, -2, item->string);
    }
  } else if (cJSON_IsArray(value)) {
    lua_Integer i = 0;
    lua_newtable(L);
    json_mark_array(L);
    cJSON_ArrayForEach(item, value) {
      json_push(L, item);
      lua_rawseti(L, -2, ++i);
    }
  } else if (cJSON_IsString(value)) {
    lua_pushstring(L, value->valuestring);
  } else if (cJSON_IsNumber(value)) {
    double number = value->valuedouble;
    if (number == floor(number) && fabs(number) < 9007199254740992.0) {
      lua_pushinteger(L, (lua_Integer) number);
    } else {
      lua_pushnumber(L, number);
    }
  } else if (cJSON_IsBool(value)) {
    lua_pushboolean(L, cJSON_IsTrue(value));
  } else {
    lua_pushlightuserdata(L, NULL);
  }
}

static cJSON *convert(lua_State *L, int index, int depth);

static cJSON *convert_table(lua_State *L, int index, int depth) {
  bool array = is_array(L, index);
  cJSON *result = array ? cJSON_CreateArray() : cJSON_CreateObject();
  if (array) {
    lua_Integer count = (lua_Integer) lua_rawlen(L, index);
    for (lua_Integer i = 1; result && i <= count; i++) {
      lua_rawgeti(L, index, i);
      cJSON *item = convert(L, lua_gettop(L), depth + 1);
      lua_pop(L, 1);
      if (!item || !cJSON_AddItemToArray(result, item)) {
        cJSON_Delete(item);
        cJSON_Delete(result);
        return NULL;
      }
    }
    return result;
  }
  lua_pushnil(L);
  while (lua_next(L, index)) {
    /* converting a number key in place would confuse lua_next */
    bool named = lua_type(L, -2) == LUA_TSTRING;
    cJSON *item = named ? convert(L, lua_gettop(L), depth + 1) : NULL;
    if (!item || !cJSON_AddItemToObject(result, lua_tostring(L, -2), item)) {
      cJSON_Delete(item);
      cJSON_Delete(result);
      lua_pop(L, 2);
      return NULL;
    }
    lua_pop(L, 1);
  }
  return result;
}

static cJSON *convert(lua_State *L, int index, int depth) {
  if (depth > JSON_MAX_DEPTH || !lua_checkstack(L, 4)) { return NULL; }
  switch (lua_type(L, index)) {
  case LUA_TTABLE: return convert_table(L, index, depth);
  case LUA_TSTRING: return cJSON_CreateString(lua_tostring(L, index));
  case LUA_TNUMBER: return cJSON_CreateNumber(lua_tonumber(L, index));
  case LUA_TBOOLEAN: return cJSON_CreateBool(lua_toboolean(L, index));
  case LUA_TLIGHTUSERDATA: return cJSON_CreateNull();
  default: return NULL;
  }
}

cJSON *json_from_lua(lua_State *L, int index) {
  return convert(L, lua_absindex(L, index), 0);
}
