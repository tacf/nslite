#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "rencache.h"

/* a cache over the software renderer -- all drawing operations are stored as
 * commands when issued. At the end of the frame we write the commands to a grid
 * of hash values, take the cells that have changed since the previous frame,
 * merge them into dirty rectangles and redraw only those regions */

#define CELLS_X 80
#define CELLS_Y 50
#define MIN_CELL_SIZE 96
#define COMMAND_BUF_SIZE (1024 * 512)

/* shadow max opacity */
#define SHADOW_ALPHA 70

enum { FREE_FONT, FREE_IMAGE, SET_CLIP, DRAW_TEXT, DRAW_RECT, DRAW_IMAGE };

typedef struct {
  int type;
  size_t size;
  RenRect rect;
  RenColor color;
  RenFont *font;
  RenImage *image;
  int tab_width;
  char text[];
} Command;

static unsigned cells_buf1[CELLS_X * CELLS_Y];
static unsigned cells_buf2[CELLS_X * CELLS_Y];
static unsigned *cells_prev = cells_buf1;
static unsigned *cells = cells_buf2;
static RenRect rect_buf[CELLS_X * CELLS_Y / 2];
static _Alignas(Command) char command_buf[COMMAND_BUF_SIZE];
static size_t command_buf_idx;
static RenRect screen_rect;
static int cell_size = MIN_CELL_SIZE;
static bool show_debug;
static int frame_inset;

/* 32bit fnv-1a hash */
#define HASH_INITIAL 2166136261

static void hash(unsigned *h, const void *data, size_t size) {
  const unsigned char *p = data;
  while (size > 0) {
    *h = (*h ^ *p++) * 16777619;
    size--;
  }
}

static inline int cell_idx(int x, int y) { return x + y * CELLS_X; }

static inline bool rects_overlap(RenRect a, RenRect b) {
  return b.x + b.width >= a.x && b.x <= a.x + a.width && b.y + b.height >= a.y
    && b.y <= a.y + a.height;
}

static RenRect intersect_rects(RenRect a, RenRect b) {
  int x1 = SDL_max(a.x, b.x);
  int y1 = SDL_max(a.y, b.y);
  int x2 = SDL_min(a.x + a.width, b.x + b.width);
  int y2 = SDL_min(a.y + a.height, b.y + b.height);
  return (RenRect) { x1, y1, SDL_max(0, x2 - x1), SDL_max(0, y2 - y1) };
}

static RenRect merge_rects(RenRect a, RenRect b) {
  int x1 = SDL_min(a.x, b.x);
  int y1 = SDL_min(a.y, b.y);
  int x2 = SDL_max(a.x + a.width, b.x + b.width);
  int y2 = SDL_max(a.y + a.height, b.y + b.height);
  return (RenRect) { x1, y1, x2 - x1, y2 - y1 };
}

static Command *push_command(int type, size_t text_size) {
  /* keep every command aligned, the zeroed padding is part of the hash */
  size_t align = _Alignof(Command);
  size_t size = (sizeof(Command) + text_size + align - 1) / align * align;
  if (size > COMMAND_BUF_SIZE - command_buf_idx) {
    fprintf(stderr, "Warning: (" __FILE__ "): exhausted command buffer\n");
    return NULL;
  }
  Command *cmd = (Command *) (command_buf + command_buf_idx);
  command_buf_idx += size;
  memset(cmd, 0, size);
  cmd->type = type;
  cmd->size = size;
  return cmd;
}

static bool next_command(Command **prev) {
  if (*prev == NULL) {
    *prev = (Command *) command_buf;
  } else {
    *prev = (Command *) (((char *) *prev) + (*prev)->size);
  }
  return *prev != ((Command *) (command_buf + command_buf_idx));
}

void rencache_show_debug(bool enable) { show_debug = enable; }

void rencache_free_font(RenFont *font) {
  Command *cmd = push_command(FREE_FONT, 0);
  if (cmd) { cmd->font = font; }
}

void rencache_free_image(RenImage *image) {
  Command *cmd = push_command(FREE_IMAGE, 0);
  if (cmd) { cmd->image = image; }
}

static inline RenRect offset_rect(RenRect r) {
  return (RenRect) { r.x + frame_inset, r.y + frame_inset, r.width, r.height };
}

void rencache_set_clip_rect(RenRect rect) {
  Command *cmd = push_command(SET_CLIP, 0);
  if (cmd) { cmd->rect = intersect_rects(offset_rect(rect), screen_rect); }
}

void rencache_draw_rect(RenRect rect, RenColor color) {
  rect = offset_rect(rect);
  if (!rects_overlap(screen_rect, rect)) { return; }
  Command *cmd = push_command(DRAW_RECT, 0);
  if (cmd) {
    cmd->rect = rect;
    cmd->color = color;
  }
}

int rencache_draw_text(
  RenFont *font, const char *text, int x, int y, RenColor color) {
  RenRect rect = offset_rect((RenRect) {
    x, y, ren_get_font_width(font, text), ren_get_font_height(font) });

  if (rects_overlap(screen_rect, rect)) {
    size_t size = strlen(text) + 1;
    Command *cmd = push_command(DRAW_TEXT, size);
    if (cmd) {
      memcpy(cmd->text, text, size);
      cmd->color = color;
      cmd->font = font;
      cmd->rect = rect;
      cmd->tab_width = ren_get_font_tab_width(font);
    }
  }

  return x + rect.width;
}

void rencache_draw_image(RenImage *image, RenRect rect) {
  rect = offset_rect(rect);
  if (!rects_overlap(screen_rect, rect)) { return; }
  Command *cmd = push_command(DRAW_IMAGE, 0);
  if (cmd) {
    cmd->image = image;
    cmd->rect = rect;
  }
}

void rencache_invalidate(void) { memset(cells_prev, 0xff, sizeof(cells_buf1)); }

void rencache_begin_frame(int inset) {
  frame_inset = inset;
  /* reset all cells if the screen width/height has changed */
  int w, h;
  ren_get_size(&w, &h);
  if (screen_rect.width != w || h != screen_rect.height) {
    screen_rect.width = w;
    screen_rect.height = h;
    /* grow the cells when the screen would not fit in the grid */
    cell_size = SDL_max(w / CELLS_X, h / CELLS_Y) + 1;
    cell_size = SDL_max(cell_size, MIN_CELL_SIZE);
    rencache_invalidate();
  }
}

static void update_overlapping_cells(RenRect r, unsigned h) {
  int x1 = r.x / cell_size;
  int y1 = r.y / cell_size;
  int x2 = (r.x + r.width) / cell_size;
  int y2 = (r.y + r.height) / cell_size;

  for (int y = y1; y <= y2; y++) {
    for (int x = x1; x <= x2; x++) {
      int idx = cell_idx(x, y);
      hash(&cells[idx], &h, sizeof(h));
    }
  }
}

static void push_rect(RenRect r, int *count) {
  /* try to merge with existing rectangle */
  for (int i = *count - 1; i >= 0; i--) {
    RenRect *rp = &rect_buf[i];
    if (rects_overlap(*rp, r)) {
      *rp = merge_rects(*rp, r);
      return;
    }
  }
  /* couldn't merge with previous rectangle: push */
  rect_buf[(*count)++] = r;
}

static void hash_commands(void) {
  Command *cmd = NULL;
  RenRect cr = screen_rect;
  while (next_command(&cmd)) {
    if (cmd->type == SET_CLIP) { cr = cmd->rect; }
    RenRect r = intersect_rects(cmd->rect, cr);
    if (r.width == 0 || r.height == 0) { continue; }
    unsigned h = HASH_INITIAL;
    hash(&h, cmd, cmd->size);
    update_overlapping_cells(r, h);
  }
}

/* fills rect_buf with the pixel regions that changed since the last frame,
 * then swaps the cell buffers */
static int collect_dirty_rects(void) {
  int count = 0;
  int max_x = screen_rect.width / cell_size + 1;
  int max_y = screen_rect.height / cell_size + 1;
  for (int y = 0; y < max_y; y++) {
    for (int x = 0; x < max_x; x++) {
      int idx = cell_idx(x, y);
      if (cells[idx] != cells_prev[idx]) {
        push_rect((RenRect) { x, y, 1, 1 }, &count);
      }
      cells_prev[idx] = HASH_INITIAL;
    }
  }

  /* expand rects from cells to pixels */
  for (int i = 0; i < count; i++) {
    RenRect r = rect_buf[i];
    rect_buf[i] = intersect_rects((RenRect) { r.x * cell_size, r.y * cell_size,
                                    r.width * cell_size, r.height * cell_size },
      screen_rect);
  }

  unsigned *tmp = cells;
  cells = cells_prev;
  cells_prev = tmp;
  return count;
}

static void draw_region(RenRect region) {
  ren_set_clip_rect(region);
  Command *cmd = NULL;
  while (next_command(&cmd)) {
    switch (cmd->type) {
    case SET_CLIP: ren_set_clip_rect(intersect_rects(cmd->rect, region)); break;
    case DRAW_RECT: ren_draw_rect(cmd->rect, cmd->color); break;
    case DRAW_TEXT:
      ren_set_font_tab_width(cmd->font, cmd->tab_width);
      ren_draw_text(cmd->font, cmd->text, cmd->rect.x, cmd->rect.y, cmd->color);
      break;
    case DRAW_IMAGE: ren_draw_image(cmd->image, cmd->rect); break;
    default: break;
    }
  }

  if (show_debug) {
    RenColor color = { (uint8_t) rand(), (uint8_t) rand(), (uint8_t) rand(),
      50 };
    ren_draw_rect(region, color);
  }
}

/* draw window shadow (this applies when title bar is being drawn by the
 * engine and not by native ui).
 * Draw quads with alpha increasing quadratically up to SHADOW_ALPHA
 * against the actual editor content. */
static void draw_shadow(int *rect_count) {
  int w = screen_rect.width;
  int h = screen_rect.height;
  int s = frame_inset;
  ren_set_clip_rect(screen_rect);
  for (int i = 0; i < s; i++) {
    float t = (float) (i + 1) / s;
    uint8_t a = (uint8_t) (SHADOW_ALPHA * t * t + 0.5f);
    RenColor color = { 0, 0, 0, a };
    ren_fill_rect((RenRect) { i, i, w - i * 2, 1 }, color);
    ren_fill_rect((RenRect) { i, h - i - 1, w - i * 2, 1 }, color);
    ren_fill_rect((RenRect) { i, i + 1, 1, h - i * 2 - 2 }, color);
    ren_fill_rect((RenRect) { w - i - 1, i + 1, 1, h - i * 2 - 2 }, color);
  }
  /* add shadow border to dirty rects so it gets pushed to screen */
  if (*rect_count + 4 <= CELLS_X * CELLS_Y / 2) {
    rect_buf[(*rect_count)++] = (RenRect) { 0, 0, w, s };
    rect_buf[(*rect_count)++] = (RenRect) { 0, h - s, w, s };
    rect_buf[(*rect_count)++] = (RenRect) { 0, s, s, h - s * 2 };
    rect_buf[(*rect_count)++] = (RenRect) { w - s, s, s, h - s * 2 };
  }
}

static void release_resources(void) {
  Command *cmd = NULL;
  while (next_command(&cmd)) {
    if (cmd->type == FREE_FONT) {
      ren_free_font(cmd->font);
    } else if (cmd->type == FREE_IMAGE) {
      ren_free_image(cmd->image);
    }
  }
}

void rencache_end_frame(void) {
  if (ren_begin_draw()) {
    hash_commands();
    int rect_count = collect_dirty_rects();
    for (int i = 0; i < rect_count; i++) { draw_region(rect_buf[i]); }
    if (frame_inset > 0) { draw_shadow(&rect_count); }
    if (rect_count > 0) { ren_update_rects(rect_buf, rect_count); }
  }

  /* resources referenced by this frame can be released after drawing */
  release_resources();
  command_buf_idx = 0;
}
