#ifndef NSL_PLATFORM_WINDOW_H
#define NSL_PLATFORM_WINDOW_H

#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stddef.h>

/* Owns the editor window and its chrome: icon, custom titlebar and shadow. */

typedef struct {
  int width, height;
  const void *rgba;
  size_t size;
} WindowIcon;

bool window_create(void);
void window_destroy(void);
SDL_Window *window_handle(void);
WindowIcon window_icon(void);

/* The window starts hidden and is revealed once it has content. */
void window_show_once(void);

// UI sizing: how large content should be drawn in the pixel framebuffer
double window_get_scale(void);

/* Coordinate conversion: SDL reports events in window points, but we render
   into a pixel-sized surface. Events must be scaled by the pixel density.
   window_get_scale(), "speaks" in desktop content scale, this one does not. */
double window_get_pixel_density(void);

/* Space reserved on each side for the shadow. Zero with a native titlebar and
   while maximized or fullscreen. */
int window_shadow_inset(void);

/* height > 0 enables the custom titlebar (borderless, shadow, hit test),
   height == 0 restores the native one. */
void window_configure_titlebar(int height, int drag_margin);

#endif
