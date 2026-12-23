#include <SDL3/SDL.h>
#include <stdbool.h>
#include "platform/window.h"
#include "system.h"

/* Window state, titlebar and native dialogs */

static int f_set_window_title(lua_State *L) {
  const char *title = luaL_checkstring(L, 1);
  SDL_SetWindowTitle(window_handle(), title);
  return 0;
}

static const char *window_opts[] = { "normal", "maximized", "fullscreen", 0 };
enum { WIN_NORMAL, WIN_MAXIMIZED, WIN_FULLSCREEN };

/* the shadow inset follows the window state (see window_shadow_inset), so the
 * fullscreen flag has to actually be cleared here -- SDL_RestoreWindow only
 * undoes minimize/maximize */
static int f_set_window_mode(lua_State *L) {
  int n = luaL_checkoption(L, 1, "normal", window_opts);
  SDL_Window *window = window_handle();
  SDL_SetWindowFullscreen(window, n == WIN_FULLSCREEN);
  if (n == WIN_NORMAL) {
    SDL_RestoreWindow(window);
  } else if (n == WIN_MAXIMIZED) {
    SDL_MaximizeWindow(window);
  }
  return 0;
}

static int f_minimize_window(lua_State *L) {
  (void) L;
  SDL_MinimizeWindow(window_handle());
  return 0;
}

/* configure_titlebar(height, button_margin), height 0 is the native titlebar */
static int f_configure_titlebar(lua_State *L) {
  int height = (int) luaL_checknumber(L, 1);
  int margin = (int) luaL_checknumber(L, 2);
  window_configure_titlebar(height, margin);
  return 0;
}

static int f_window_has_focus(lua_State *L) {
  SDL_WindowFlags flags = SDL_GetWindowFlags(window_handle());
  lua_pushboolean(L, flags & SDL_WINDOW_INPUT_FOCUS);
  return 1;
}

static int f_show_confirm_dialog(lua_State *L) {
  const char *title = luaL_checkstring(L, 1);
  const char *msg = luaL_checkstring(L, 2);

  SDL_MessageBoxButtonData buttons[] = {
    { SDL_MESSAGEBOX_BUTTON_RETURNKEY_DEFAULT, 1, "Yes" },
    { SDL_MESSAGEBOX_BUTTON_ESCAPEKEY_DEFAULT, 0, "No" },
  };
  SDL_MessageBoxData data = {
    .flags = SDL_MESSAGEBOX_WARNING,
    .title = title,
    .message = msg,
    .numbuttons = 2,
    .buttons = buttons,
  };
  int buttonid = 0;
  SDL_ShowMessageBox(&data, &buttonid);
  lua_pushboolean(L, buttonid == 1);
  return 1;
}

static int f_show_error_dialog(lua_State *L) {
  const char *title = luaL_checkstring(L, 1);
  const char *msg = luaL_checkstring(L, 2);
  SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_ERROR, title, msg, NULL);
  return 0;
}

static const luaL_Reg lib[] = { { "set_window_title", f_set_window_title },
  { "set_window_mode", f_set_window_mode },
  { "minimize_window", f_minimize_window },
  { "configure_titlebar", f_configure_titlebar },
  { "window_has_focus", f_window_has_focus },
  { "show_error_dialog", f_show_error_dialog },
  { "show_confirm_dialog", f_show_confirm_dialog }, { NULL, NULL } };

void system_add_window(lua_State *L) { luaL_setfuncs(L, lib, 0); }
