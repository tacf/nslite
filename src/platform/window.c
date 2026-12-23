#include <stdio.h>
#include "platform/window.h"
#ifdef __APPLE__
#include "platform/macos.h"
#endif
#include "../../icon.inl"

#define ICON_SIZE 64
#define SHADOW_PX 8

static SDL_Window *window;
static struct {
  int height;
  int drag_margin;
  int shadow;
} titlebar;

SDL_Window *window_handle(void) { return window; }

WindowIcon window_icon(void) {
  return (WindowIcon) { ICON_SIZE, ICON_SIZE, icon_rgba, icon_rgba_len };
}

static void set_window_icon(void) {
  SDL_Surface *surf = SDL_CreateSurfaceFrom(
    ICON_SIZE, ICON_SIZE, SDL_PIXELFORMAT_RGBA32, icon_rgba, ICON_SIZE * 4);
  SDL_SetWindowIcon(window, surf);
  SDL_DestroySurface(surf);
}

bool window_create(void) {
  SDL_Init(SDL_INIT_VIDEO);
  SDL_EnableScreenSaver();

  /* This ladies and gents is why we looooove graphics API and window
   * compositors - SDL does not yet provide a proper Wayland buffer
   * handling (probably because Wayland is awsome :'| ).
   * To have actual software rendered fake the window shadow when we
   * take over the window native title bar we need to rely on X11 +
   * OpenGL - merely for window composition - but we still blit into
   * the buffer/surface. THIS WAS NOT FUN !! */
  SDL_SetHint(SDL_HINT_VIDEO_X11_NET_WM_BYPASS_COMPOSITOR, "0");
  SDL_SetHint(SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "1");

  const SDL_DisplayMode *dm =
    SDL_GetCurrentDisplayMode(SDL_GetPrimaryDisplay());
  int dw = dm ? dm->w : 1280;
  int dh = dm ? dm->h : 720;

  SDL_WindowFlags flags = SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIDDEN
    | SDL_WINDOW_HIGH_PIXEL_DENSITY | SDL_WINDOW_TRANSPARENT;

  /* This is the hack for X11 to setup OpenGL in visual selection to be able to
   * fake window shadow since only this way we get the ability to use alpha
   * channel */
  const char *video_driver = SDL_GetCurrentVideoDriver();
  if (video_driver && SDL_strcmp(video_driver, "x11") == 0) {
    flags |= SDL_WINDOW_OPENGL;
  }

  window = SDL_CreateWindow("", dw * 4 / 5, dh * 4 / 5, flags);
  if (!window) {
    fprintf(stderr, "Failed to create window: %s\n", SDL_GetError());
    return false;
  }
#ifdef __APPLE__
  macos_disable_native_close_shortcut();
#endif
  SDL_StartTextInput(window);
  set_window_icon();
  return true;
}

void window_destroy(void) {
  SDL_DestroyWindow(window);
  window = NULL;
  SDL_Quit();
}

void window_show_once(void) {
  static bool shown = false;
  if (shown) { return; }
  shown = true;
  SDL_ShowWindow(window);
#ifdef __APPLE__
  // SDL_ShowWindow does not necessarily launch app in the foreground
  // on macos when launched from the terminal only when the hint is set
  // https://wiki.libsdl.org/SDL3/SDL_HINT_MAC_BACKGROUND_APP
  // instead of setting the hint globally we call RaiseWindow on macos
  SDL_RaiseWindow(window);
#endif
}

double window_get_scale(void) {
  float scale = SDL_GetWindowDisplayScale(window);
  return scale > 0.0f ? (double) scale : 1.0;
}

double window_get_pixel_density(void) {
  float density = SDL_GetWindowPixelDensity(window);
  return density > 0.0f ? (double) density : 1.0;
}

int window_shadow_inset(void) {
  SDL_WindowFlags filled = SDL_WINDOW_FULLSCREEN | SDL_WINDOW_MAXIMIZED;
  return SDL_GetWindowFlags(window) & filled ? 0 : titlebar.shadow;
}

static SDL_HitTestResult SDLCALL hit_test_titlebar(
  SDL_Window *win, const SDL_Point *point, void *data) {
  (void) data;
  int inset = window_shadow_inset();
  int width;
  SDL_GetWindowSize(win, &width, NULL);
  bool draggable = point->y >= inset && point->y < inset + titlebar.height
    && point->x >= inset && point->x < width - inset - titlebar.drag_margin;
  return draggable ? SDL_HITTEST_DRAGGABLE : SDL_HITTEST_NORMAL;
}

void window_configure_titlebar(int height, int drag_margin) {
  bool custom = height > 0;
  int old_inset = window_shadow_inset();
  titlebar.height = height;
  titlebar.drag_margin = drag_margin;
  titlebar.shadow = custom ? SHADOW_PX : 0;

  SDL_SetWindowBordered(window, !custom);
  SDL_SetWindowHitTest(window, custom ? hit_test_titlebar : NULL, NULL);

  /* resize window for shadow padding */
  int growth = (titlebar.shadow - old_inset) * 2;
  if (growth != 0) {
    int w, h;
    SDL_GetWindowSize(window, &w, &h);
    SDL_SetWindowSize(window, w + growth, h + growth);
  }
}
