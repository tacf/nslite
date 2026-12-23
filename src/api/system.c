#include <SDL3/SDL.h>
#include <ctype.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "system.h"

static int f_get_clipboard(lua_State *L) {
  char *text = SDL_GetClipboardText();
  if (!text) { return 0; }
  lua_pushstring(L, text);
  SDL_free(text);
  return 1;
}

static int f_set_clipboard(lua_State *L) {
  const char *text = luaL_checkstring(L, 1);
  SDL_SetClipboardText(text);
  return 0;
}

static int f_get_time(lua_State *L) {
  double n = (double) SDL_GetPerformanceCounter()
    / (double) SDL_GetPerformanceFrequency();
  lua_pushnumber(L, n);
  return 1;
}

static int f_sleep(lua_State *L) {
  double milliseconds = luaL_checknumber(L, 1) * 1000.0;
  if (milliseconds > 0.0) {
    Uint32 delay =
      milliseconds > UINT32_MAX ? UINT32_MAX : (Uint32) milliseconds;
    SDL_Delay(delay);
  }
  return 0;
}

static int f_exec(lua_State *L) {
  const char *cmd = luaL_checkstring(L, 1);
  int res = system(cmd);
  (void) res;
  return 0;
}

static int f_fuzzy_match(lua_State *L) {
  const char *str = luaL_checkstring(L, 1);
  const char *ptn = luaL_checkstring(L, 2);
  int score = 0;
  int run = 0;

  while (*str && *ptn) {
    while (*str == ' ') { str++; }
    while (*ptn == ' ') { ptn++; }
    if (tolower((unsigned char) *str) == tolower((unsigned char) *ptn)) {
      score += run * 10 - (*str != *ptn);
      run++;
      ptn++;
    } else {
      score -= 10;
      run = 0;
    }
    str++;
  }
  if (*ptn) { return 0; }

  lua_pushnumber(L, score - (int) strlen(str));
  return 1;
}

static const luaL_Reg lib[] = { { "get_clipboard", f_get_clipboard },
  { "set_clipboard", f_set_clipboard }, { "get_time", f_get_time },
  { "sleep", f_sleep }, { "exec", f_exec }, { "fuzzy_match", f_fuzzy_match },
  { NULL, NULL } };

int luaopen_system(lua_State *L) {
  luaL_newlib(L, lib);
  system_add_input(L);
  system_add_window(L);
  system_add_files(L);
  return 1;
}
