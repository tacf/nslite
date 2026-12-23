#include <SDL3/SDL.h>
#include <ctype.h>
#include <stdint.h>
#include "platform/window.h"
#include "rencache.h"
#include "system.h"

/* Events, keyboard and mouse state */

static const char *button_name(int button) {
  switch (button) {
  case 1: return "left";
  case 2: return "middle";
  case 3: return "right";
  default: return "?";
  }
}

static char *key_name(
  char *destination, size_t destination_size, SDL_Keycode symbol) {
  SDL_strlcpy(destination, SDL_GetKeyName(symbol), destination_size);
  char *p = destination;
  while (*p) {
    *p = (char) tolower((unsigned char) *p);
    p++;
  }
  return destination;
}

/* events arrive in window points while the framebuffer is in pixels */
static void push_scaled(lua_State *L, double x, double y) {
  double density = window_get_pixel_density();
  lua_pushnumber(L, x * density);
  lua_pushnumber(L, y * density);
}

/* pushes a point relative to the content, inside the window shadow */
static void push_position(lua_State *L, double x, double y) {
  int inset = window_shadow_inset();
  push_scaled(L, x - inset, y - inset);
}

static int f_poll_event(lua_State *L) {
  char buf[16];
  SDL_Event e;
  int inset = window_shadow_inset();

  while (SDL_PollEvent(&e)) {
    switch (e.type) {
    case SDL_EVENT_QUIT:
    case SDL_EVENT_WINDOW_CLOSE_REQUESTED: lua_pushstring(L, "quit"); return 1;

    case SDL_EVENT_WINDOW_RESIZED:
      lua_pushstring(L, "resized");
      push_scaled(L, e.window.data1 - inset * 2, e.window.data2 - inset * 2);
      return 3;

    case SDL_EVENT_WINDOW_EXPOSED:
      rencache_invalidate();
      lua_pushstring(L, "exposed");
      return 1;

    case SDL_EVENT_WINDOW_FOCUS_GAINED:
      SDL_FlushEvent(SDL_EVENT_KEY_DOWN);
      break;

    case SDL_EVENT_DROP_FILE:
      lua_pushstring(L, "filedropped");
      lua_pushstring(L, e.drop.data);
      push_position(L, e.drop.x, e.drop.y);
      return 4;

    case SDL_EVENT_KEY_DOWN:
      lua_pushstring(L, "keypressed");
      lua_pushstring(L, key_name(buf, sizeof(buf), e.key.key));
      return 2;

    case SDL_EVENT_KEY_UP:
      lua_pushstring(L, "keyreleased");
      lua_pushstring(L, key_name(buf, sizeof(buf), e.key.key));
      return 2;

    case SDL_EVENT_TEXT_INPUT:
      lua_pushstring(L, "textinput");
      lua_pushstring(L, e.text.text);
      return 2;

    case SDL_EVENT_MOUSE_BUTTON_DOWN:
      if (e.button.button == 1) { SDL_CaptureMouse(true); }
      lua_pushstring(L, "mousepressed");
      lua_pushstring(L, button_name(e.button.button));
      push_position(L, e.button.x, e.button.y);
      lua_pushnumber(L, e.button.clicks);
      return 5;

    case SDL_EVENT_MOUSE_BUTTON_UP:
      if (e.button.button == 1) { SDL_CaptureMouse(false); }
      lua_pushstring(L, "mousereleased");
      lua_pushstring(L, button_name(e.button.button));
      push_position(L, e.button.x, e.button.y);
      return 4;

    case SDL_EVENT_MOUSE_MOTION:
      lua_pushstring(L, "mousemoved");
      push_position(L, e.motion.x, e.motion.y);
      push_scaled(L, e.motion.xrel, e.motion.yrel);
      return 5;

    case SDL_EVENT_MOUSE_WHEEL:
      lua_pushstring(L, "mousewheel");
      lua_pushnumber(L, e.wheel.y);
      return 2;

    default: break;
    }
  }

  return 0;
}

static int f_wait_event(lua_State *L) {
  double milliseconds = luaL_checknumber(L, 1) * 1000.0;
  /* negative waits forever */
  Sint32 timeout =
    milliseconds < 0.0 ? -1 : (Sint32) SDL_min(milliseconds, INT32_MAX);
  lua_pushboolean(L, SDL_WaitEventTimeout(NULL, timeout));
  return 1;
}

static SDL_Cursor *cursor_cache[SDL_SYSTEM_CURSOR_COUNT];

static const char *cursor_opts[] = { "arrow", "ibeam", "sizeh", "sizev", "hand",
  NULL };

static const int cursor_enums[] = { SDL_SYSTEM_CURSOR_DEFAULT,
  SDL_SYSTEM_CURSOR_TEXT, SDL_SYSTEM_CURSOR_EW_RESIZE,
  SDL_SYSTEM_CURSOR_NS_RESIZE, SDL_SYSTEM_CURSOR_POINTER };

static int f_set_cursor(lua_State *L) {
  int opt = luaL_checkoption(L, 1, "arrow", cursor_opts);
  int n = cursor_enums[opt];
  if (!cursor_cache[n]) { cursor_cache[n] = SDL_CreateSystemCursor(n); }
  SDL_SetCursor(cursor_cache[n]);
  return 0;
}

static const char *modifier_opts[] = { "ctrl", "shift", "alt", "cmd", NULL };

static const SDL_Keymod modifier_masks[] = { SDL_KMOD_CTRL, SDL_KMOD_SHIFT,
  SDL_KMOD_ALT, SDL_KMOD_GUI };

static int f_key_modifier_down(lua_State *L) {
  int opt = luaL_checkoption(L, 1, NULL, modifier_opts);
  lua_pushboolean(L, (SDL_GetModState() & modifier_masks[opt]) != 0);
  return 1;
}

static const luaL_Reg lib[] = { { "poll_event", f_poll_event },
  { "wait_event", f_wait_event }, { "set_cursor", f_set_cursor },
  { "key_modifier_down", f_key_modifier_down }, { NULL, NULL } };

void system_add_input(lua_State *L) { luaL_setfuncs(L, lib, 0); }
