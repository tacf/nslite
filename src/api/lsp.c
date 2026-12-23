#include <SDL3/SDL.h>
#include <stdint.h>
#include "document.h"
#include "helpers.h"
#include "json.h"
#include "lsp/transport.h"
#include "utils/path.h"
#include "utils/utf8.h"

typedef struct {
  char *data;
  size_t length;
} Text;

/* What the server knows about a document. Keeping the text allows sending only
 * the part that changed. */
typedef struct OpenDocument OpenDocument;
struct OpenDocument {
  char *uri;
  Text text;
  uint64_t revision;
  uint32_t version;
  OpenDocument *next;
};

typedef struct {
  LspTransport *transport;
  OpenDocument *documents;
} LspClient;

static LspClient *check_client(lua_State *L) {
  LspClient *client = luaL_checkudata(L, 1, API_TYPE_LSP_CLIENT);
  luaL_argcheck(L, client->transport, 1, "client is closed");
  return client;
}

/* Returns true, or nil and the reason the connection failed. */
static int push_result(lua_State *L, LspClient *client, bool success) {
  if (success) {
    lua_pushboolean(L, true);
    return 1;
  }
  const char *error = lsp_transport_error(client->transport);
  lua_pushnil(L);
  lua_pushstring(L, error ? error : "failed to encode message");
  return 2;
}

static bool send_json(LspClient *client, const cJSON *message) {
  char *text = message ? cJSON_PrintUnformatted(message) : NULL;
  bool success =
    text && lsp_transport_send(client->transport, text, SDL_strlen(text));
  cJSON_free(text);
  return success;
}

/* Servers reject messages with invalid UTF-8, and JSON text ends at a NUL. The
 * replacements keep the length in bytes and in UTF-16 units. */
static void replace_invalid_bytes(Text *text) {
  const char *end = text->data + text->length;
  for (char *at = text->data; at < end;) {
    uint32_t codepoint;
    const char *next = utf8_decode(at, end, &codepoint);
    if (!*at || (codepoint == 0xfffd && next == at + 1)) { *at = '?'; }
    at += next - at;
  }
}

static bool document_text(const Document *document, Text *text) {
  size_t count = document_line_count(document);
  size_t length;
  for (size_t i = 0; i < count; i++) {
    document_line(document, i, &length);
    text->length += length;
  }
  text->data = SDL_malloc(text->length + 1);
  if (!text->data) { return false; }
  char *at = text->data;
  for (size_t i = 0; i < count; i++) {
    const char *line = document_line(document, i, &length);
    SDL_memcpy(at, line, length);
    at += length;
  }
  *at = '\0';
  replace_invalid_bytes(text);
  return true;
}

static OpenDocument **find_open(LspClient *client, const char *uri) {
  OpenDocument **link = &client->documents;
  while (*link && SDL_strcmp((*link)->uri, uri) != 0) { link = &(*link)->next; }
  return link;
}

static void release_open(OpenDocument **link) {
  OpenDocument *open = *link;
  *link = open->next;
  SDL_free(open->uri);
  SDL_free(open->text.data);
  SDL_free(open);
}

static bool is_continuation(const Text *text, size_t offset) {
  return offset < text->length
    && ((unsigned char) text->data[offset] & 0xc0) == 0x80;
}

static bool add_position(
  cJSON *range, const char *name, const Text *text, size_t offset) {
  size_t line = 0, start = 0;
  for (size_t i = 0; i < offset; i++) {
    if (text->data[i] == '\n') {
      line++;
      start = i + 1;
    }
  }
  size_t character = utf8_utf16_length(text->data + start, offset - start);
  cJSON *position = cJSON_AddObjectToObject(range, name);
  return cJSON_AddNumberToObject(position, "line", (double) line)
    && cJSON_AddNumberToObject(position, "character", (double) character);
}

/* Describes the difference as the replacement of one range. */
static bool add_change(cJSON *change, const Text *old, const Text *new) {
  size_t limit = SDL_min(old->length, new->length);
  size_t prefix = 0;
  while (prefix < limit && old->data[prefix] == new->data[prefix]) { prefix++; }
  while (
    prefix && (is_continuation(old, prefix) || is_continuation(new, prefix))) {
    prefix--;
  }
  size_t suffix = 0;
  while (suffix < limit - prefix
    && old->data[old->length - suffix - 1]
      == new->data[new->length - suffix - 1]) {
    suffix++;
  }
  while (suffix && is_continuation(new, new->length - suffix)) { suffix--; }

  cJSON *range = cJSON_AddObjectToObject(change, "range");
  char *text = SDL_strndup(new->data + prefix, new->length - prefix - suffix);
  bool success = text && add_position(range, "start", old, prefix)
    && add_position(range, "end", old, old->length - suffix)
    && cJSON_AddStringToObject(change, "text", text);
  SDL_free(text);
  return success;
}

static cJSON *add_document(
  cJSON *message, const char *method, const char *uri, uint32_t version) {
  cJSON *params = cJSON_AddObjectToObject(message, "params");
  cJSON *document = cJSON_AddObjectToObject(params, "textDocument");
  bool success = cJSON_AddStringToObject(message, "jsonrpc", "2.0")
    && cJSON_AddStringToObject(message, "method", method)
    && cJSON_AddStringToObject(document, "uri", uri)
    && cJSON_AddNumberToObject(document, "version", version);
  return success ? params : NULL;
}

static bool send_open(
  LspClient *client, const char *uri, const char *language, const Text *text) {
  cJSON *message = cJSON_CreateObject();
  cJSON *params = add_document(message, "textDocument/didOpen", uri, 1);
  cJSON *document = cJSON_GetObjectItem(params, "textDocument");
  bool success = cJSON_AddStringToObject(document, "languageId", language)
    && cJSON_AddStringToObject(document, "text", text->data)
    && send_json(client, message);
  cJSON_Delete(message);
  return success;
}

static bool send_change(LspClient *client, const OpenDocument *open,
  const Text *text, bool incremental) {
  cJSON *message = cJSON_CreateObject();
  cJSON *params = add_document(
    message, "textDocument/didChange", open->uri, open->version + 1);
  cJSON *changes = cJSON_AddArrayToObject(params, "contentChanges");
  cJSON *change = cJSON_CreateObject();
  bool success = cJSON_AddItemToArray(changes, change);
  if (!success) { cJSON_Delete(change); }
  success = success
    && (incremental
        ? add_change(change, &open->text, text)
        : cJSON_AddStringToObject(change, "text", text->data) != NULL)
    && send_json(client, message);
  cJSON_Delete(message);
  return success;
}

static bool open_document(LspClient *client, const char *uri,
  const char *language, Text text, uint64_t revision) {
  OpenDocument *open = SDL_calloc(1, sizeof(*open));
  char *name = SDL_strdup(uri);
  if (!open || !name || !send_open(client, uri, language, &text)) {
    SDL_free(open);
    SDL_free(name);
    SDL_free(text.data);
    return false;
  }
  *open = (OpenDocument) { name, text, revision, 1, client->documents };
  client->documents = open;
  return true;
}

/* sync(document, uri, language_id, incremental): opens the document on the
 * server, or sends what changed since the last call. */
static int f_sync(lua_State *L) {
  LspClient *client = check_client(L);
  Document *document = document_check(L, 2);
  const char *uri = luaL_checkstring(L, 3);
  const char *language = luaL_checkstring(L, 4);
  bool incremental = lua_toboolean(L, 5);

  OpenDocument *open = *find_open(client, uri);
  uint64_t revision = document_revision(document);
  if (open && open->revision == revision) {
    return push_result(L, client, true);
  }
  Text text = { 0 };
  if (!document_text(document, &text)) {
    return luaL_error(L, "out of memory synchronizing document");
  }
  if (!open) {
    return push_result(
      L, client, open_document(client, uri, language, text, revision));
  }
  /* undoing an edit changes the revision but may restore the same text */
  bool changed = text.length != open->text.length
    || SDL_memcmp(text.data, open->text.data, text.length) != 0;
  bool success = !changed || send_change(client, open, &text, incremental);
  if (success) {
    SDL_free(open->text.data);
    open->text = text;
    open->revision = revision;
    open->version += changed;
  } else {
    SDL_free(text.data);
  }
  return push_result(L, client, success);
}

/* Forgets a document that was closed on the server. */
static int f_forget(lua_State *L) {
  LspClient *client = check_client(L);
  OpenDocument **link = find_open(client, luaL_checkstring(L, 2));
  if (*link) { release_open(link); }
  return 0;
}

static int f_send(lua_State *L) {
  LspClient *client = check_client(L);
  luaL_checktype(L, 2, LUA_TTABLE);
  cJSON *message = json_from_lua(L, 2);
  luaL_argcheck(L, message, 2, "value cannot be encoded as JSON");
  bool success = send_json(client, message);
  cJSON_Delete(message);
  return push_result(L, client, success);
}

/* Returns the list of received messages, or nil and the connection error. */
static int f_poll(lua_State *L) {
  LspClient *client = check_client(L);
  lsp_transport_pump(client->transport);
  lua_newtable(L);
  const char *body;
  size_t length;
  lua_Integer count = 0;
  while (lsp_transport_next(client->transport, &body, &length)) {
    cJSON *message = cJSON_ParseWithLength(body, length);
    if (!message) { continue; }
    json_push(L, message);
    cJSON_Delete(message);
    lua_rawseti(L, -2, ++count);
  }
  if (count == 0 && lsp_transport_error(client->transport)) {
    return push_result(L, client, false);
  }
  return 1;
}

static int f_close(lua_State *L) {
  LspClient *client = luaL_checkudata(L, 1, API_TYPE_LSP_CLIENT);
  while (client->documents) { release_open(&client->documents); }
  lsp_transport_close(client->transport);
  client->transport = NULL;
  return 0;
}

/* start(command, directory): returns a client, or nil and an error. */
static int f_start(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  const char *directory = luaL_checkstring(L, 2);
  lua_Integer count = luaL_len(L, 1);
  luaL_argcheck(L, count > 0, 1, "expected a non-empty argument list");
  luaL_checkstack(L, (int) count + 8, "too many arguments");

  LspClient *client = lua_newuserdatauv(L, sizeof(*client), 0);
  *client = (LspClient) { 0 };
  luaL_setmetatable(L, API_TYPE_LSP_CLIENT);

  /* the strings stay on the stack while the process is created */
  const char **arguments =
    lua_newuserdatauv(L, ((size_t) count + 1) * sizeof(*arguments), 0);
  for (lua_Integer i = 0; i < count; i++) {
    lua_geti(L, 1, i + 1);
    luaL_argcheck(L, lua_type(L, -1) == LUA_TSTRING, 1, "expected strings");
    arguments[i] = lua_tostring(L, -1);
  }
  arguments[count] = NULL;
  client->transport = lsp_transport_start(arguments, directory);
  if (!client->transport) {
    lua_pushnil(L);
    lua_pushfstring(L, "failed to start %s: %s", arguments[0], SDL_GetError());
    return 2;
  }
  lua_pushvalue(L, -(int) count - 2);
  return 1;
}

static int push_owned_string(lua_State *L, char *text) {
  lua_pushstring(L, text);
  SDL_free(text);
  return 1;
}

static int f_path_to_uri(lua_State *L) {
  return push_owned_string(L, path_to_file_uri(luaL_checkstring(L, 1)));
}

/* Returns nil when the URI does not name a file. */
static int f_uri_to_path(lua_State *L) {
  return push_owned_string(L, file_uri_to_path(luaL_checkstring(L, 1)));
}

/* Protocol positions are zero based and count UTF-16 units. */
static int f_to_position(lua_State *L) {
  Document *document = document_check(L, 1);
  lua_Integer line = luaL_checkinteger(L, 2) - 1;
  lua_Integer column = luaL_checkinteger(L, 3) - 1;
  size_t length;
  luaL_argcheck(L, line >= 0 && (size_t) line < document_line_count(document),
    2, "invalid line");
  const char *text = document_line(document, (size_t) line, &length);
  size_t bytes = column < 0 ? 0 : SDL_min((size_t) column, length);
  lua_pushinteger(L, line);
  lua_pushinteger(L, (lua_Integer) utf8_utf16_length(text, bytes));
  return 2;
}

/* Returns the line and column of a position, clamped to the document. */
static int f_from_position(lua_State *L) {
  Document *document = document_check(L, 1);
  lua_Integer line = luaL_checkinteger(L, 2);
  lua_Integer character = luaL_checkinteger(L, 3);
  size_t count = document_line_count(document);
  size_t length;
  if (line >= (lua_Integer) count) {
    /* the end of a document is often given as the line after the last */
    line = (lua_Integer) count - 1;
    character = LUA_MAXINTEGER;
  }
  line = SDL_max(line, 0);
  const char *text = document_line(document, (size_t) line, &length);
  size_t offset =
    utf8_byte_offset_from_utf16(text, length, (size_t) SDL_max(character, 0));
  lua_pushinteger(L, line + 1);
  lua_pushinteger(L, (lua_Integer) offset + 1);
  return 2;
}

static int f_array(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  lua_settop(L, 1);
  json_mark_array(L);
  return 1;
}

static const luaL_Reg client_lib[] = { { "__gc", f_close },
  { "close", f_close }, { "sync", f_sync }, { "forget", f_forget },
  { "send", f_send }, { "poll", f_poll }, { NULL, NULL } };

static const luaL_Reg module_lib[] = { { "start", f_start },
  { "path_to_uri", f_path_to_uri }, { "uri_to_path", f_uri_to_path },
  { "to_position", f_to_position }, { "from_position", f_from_position },
  { "array", f_array }, { NULL, NULL } };

int luaopen_lsp(lua_State *L) {
  api_new_type(L, API_TYPE_LSP_CLIENT, client_lib);
  lua_pop(L, 1);
  luaL_newlib(L, module_lib);
  lua_pushlightuserdata(L, NULL);
  lua_setfield(L, -2, "null");
  return 1;
}
