#ifndef RENDERER_H
#define RENDERER_H

#include <SDL3/SDL.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct RenImage RenImage;
typedef struct RenFont RenFont;

typedef struct { uint8_t b, g, r, a; } RenColor;
typedef struct { int x, y, width, height; } RenRect;


void ren_init(SDL_Window *win);
/* Acquires the window surface, required before any draw call of a frame. */
bool ren_begin_draw(void);
void ren_update_rects(RenRect *rects, int count);
void ren_set_clip_rect(RenRect rect);
void ren_get_size(int *x, int *y);

RenImage* ren_new_image_from_rgba(int width, int height, const void *data, size_t data_len);
RenImage* ren_load_image(const char *filename);
void ren_free_image(RenImage *image);
int ren_get_image_width(RenImage *image);
int ren_get_image_height(RenImage *image);

RenFont* ren_load_font(const char *filename, float size);
void ren_free_font(RenFont *font);
void ren_set_font_tab_width(RenFont *font, int n);
int ren_get_font_tab_width(RenFont *font);
int ren_get_font_width(RenFont *font, const char *text);
int ren_get_font_height(RenFont *font);

/* draw blends using the color alpha, fill overwrites pixels alpha included */
void ren_draw_rect(RenRect rect, RenColor color);
void ren_fill_rect(RenRect rect, RenColor color);
void ren_draw_image(RenImage *image, RenRect rect);
void ren_draw_text(RenFont *font, const char *text, int x, int y, RenColor color);

#endif
