#include <SDL3/SDL.h>
#include <stdint.h>
#include "transport.h"

/* Guard against malformed servers growing transport buffers without bound. */
#define MAX_HEADER_SIZE (64 * 1024)
#define MAX_MESSAGE_SIZE (64 * 1024 * 1024)
#define MAX_BUFFER_SIZE (MAX_MESSAGE_SIZE + MAX_HEADER_SIZE)

/* Bound pipe I/O work performed during one editor update. */
#define READ_CHUNK_SIZE 8192
#define IO_BUDGET (256 * 1024)

/* Bytes before the offset are already consumed. */
typedef struct {
  char *data;
  size_t offset;
  size_t length;
  size_t capacity;
} Buffer;

struct LspTransport {
  SDL_Process *process;
  SDL_IOStream *input;
  SDL_IOStream *output;
  SDL_IOStream *log;
  Buffer reads;
  Buffer writes;
  char error[256];
};

static bool fail(LspTransport *transport, const char *message) {
  if (!transport->error[0]) {
    SDL_strlcpy(transport->error, message, sizeof(transport->error));
  }
  return false;
}

static bool fail_sdl(LspTransport *transport, const char *operation) {
  char message[256];
  SDL_snprintf(message, sizeof(message), "%s: %s", operation, SDL_GetError());
  return fail(transport, message);
}

static bool buffer_append(Buffer *buffer, const char *data, size_t length) {
  if (buffer->offset) {
    buffer->length -= buffer->offset;
    SDL_memmove(buffer->data, buffer->data + buffer->offset, buffer->length);
    buffer->offset = 0;
  }
  if (length > MAX_BUFFER_SIZE - buffer->length) { return false; }
  size_t required = buffer->length + length;
  if (required > buffer->capacity) {
    size_t capacity = SDL_max(required, buffer->capacity * 2);
    char *resized = SDL_realloc(buffer->data, capacity);
    if (!resized) { return false; }
    buffer->data = resized;
    buffer->capacity = capacity;
  }
  SDL_memcpy(buffer->data + buffer->length, data, length);
  buffer->length = required;
  return true;
}

static bool flush_writes(LspTransport *transport) {
  Buffer *writes = &transport->writes;
  while (writes->offset < writes->length) {
    size_t written = SDL_WriteIO(transport->input,
      writes->data + writes->offset, writes->length - writes->offset);
    if (!written) {
      if (SDL_GetIOStatus(transport->input) == SDL_IO_STATUS_NOT_READY) {
        return true;
      }
      return fail_sdl(transport, "failed to write to language server");
    }
    writes->offset += written;
  }
  writes->offset = writes->length = 0;
  return true;
}

/* Reads what is available into the buffer, or discards it without one. */
static bool drain(LspTransport *transport, SDL_IOStream *stream, Buffer *into) {
  char chunk[READ_CHUNK_SIZE];
  for (size_t total = 0; total < IO_BUDGET;) {
    size_t received = SDL_ReadIO(stream, chunk, sizeof(chunk));
    if (!received) {
      SDL_IOStatus status = SDL_GetIOStatus(stream);
      return status == SDL_IO_STATUS_NOT_READY || status == SDL_IO_STATUS_EOF
        || fail_sdl(transport, "failed to read from language server");
    }
    total += received;
    if (into && !buffer_append(into, chunk, received)) {
      return fail(transport, "language server sent too much data");
    }
  }
  return true;
}

static const char *find(const char *text, const char *end, const char *needle) {
  size_t length = SDL_strlen(needle);
  for (; (size_t) (end - text) >= length; text++) {
    if (SDL_memcmp(text, needle, length) == 0) { return text; }
  }
  return NULL;
}

static bool parse_content_length(
  const char *header, const char *end, size_t *result) {
  static const char name[] = "content-length:";
  const char *line = header;
  while (line < end) {
    const char *line_end = find(line, end, "\r\n");
    if (!line_end) { line_end = end; }
    if (SDL_strncasecmp(line, name, sizeof(name) - 1) == 0) {
      const char *at = line + sizeof(name) - 1;
      while (at < line_end && *at == ' ') { at++; }
      size_t value = 0;
      if (at == line_end) { return false; }
      for (; at < line_end && *at >= '0' && *at <= '9'; at++) {
        value = value * 10 + (size_t) (*at - '0');
        if (value > MAX_MESSAGE_SIZE) { return false; }
      }
      *result = value;
      return at == line_end;
    }
    line = line_end + 2;
  }
  return false;
}

bool lsp_transport_next(
  LspTransport *transport, const char **body, size_t *length) {
  Buffer *reads = &transport->reads;
  if (reads->offset == reads->length) { return false; }
  const char *start = reads->data + reads->offset;
  const char *end = reads->data + reads->length;
  const char *header_end = find(start, end, "\r\n\r\n");
  if (!header_end) {
    return (size_t) (end - start) > MAX_HEADER_SIZE
      && fail(transport, "language server sent an oversized header");
  }
  size_t content_length;
  if (!parse_content_length(start, header_end, &content_length)) {
    return fail(transport, "language server sent an invalid header");
  }
  *body = header_end + 4;
  *length = content_length;
  if ((size_t) (end - *body) < content_length) { return false; }
  reads->offset = (size_t) (*body - reads->data) + content_length;
  return true;
}

bool lsp_transport_pump(LspTransport *transport) {
  if (transport->error[0] || !flush_writes(transport)
    || !drain(transport, transport->output, &transport->reads)
    || !drain(transport, transport->log, NULL)) {
    return false;
  }
  int exit_code;
  if (SDL_WaitProcess(transport->process, false, &exit_code)) {
    char message[64];
    SDL_snprintf(message, sizeof(message),
      "language server exited with code %d", exit_code);
    return fail(transport, message);
  }
  return true;
}

bool lsp_transport_send(
  LspTransport *transport, const char *body, size_t length) {
  char header[64];
  int header_length =
    SDL_snprintf(header, sizeof(header), "Content-Length: %zu\r\n\r\n", length);
  if (transport->error[0]) { return false; }
  if (length > MAX_MESSAGE_SIZE
    || !buffer_append(&transport->writes, header, (size_t) header_length)
    || !buffer_append(&transport->writes, body, length)) {
    return fail(transport, "too much data queued for the language server");
  }
  return flush_writes(transport);
}

const char *lsp_transport_error(const LspTransport *transport) {
  return transport->error[0] ? transport->error : NULL;
}

static SDL_Process *create_process(
  const char *const *arguments, const char *directory) {
  SDL_PropertiesID properties = SDL_CreateProperties();
  SDL_SetPointerProperty(
    properties, SDL_PROP_PROCESS_CREATE_ARGS_POINTER, (void *) arguments);
  SDL_SetStringProperty(
    properties, SDL_PROP_PROCESS_CREATE_WORKING_DIRECTORY_STRING, directory);
  const char *streams[] = { SDL_PROP_PROCESS_CREATE_STDIN_NUMBER,
    SDL_PROP_PROCESS_CREATE_STDOUT_NUMBER,
    SDL_PROP_PROCESS_CREATE_STDERR_NUMBER };
  for (size_t i = 0; i < SDL_arraysize(streams); i++) {
    SDL_SetNumberProperty(properties, streams[i], SDL_PROCESS_STDIO_APP);
  }
  SDL_Process *process = SDL_CreateProcessWithProperties(properties);
  SDL_DestroyProperties(properties);
  return process;
}

LspTransport *lsp_transport_start(
  const char *const *arguments, const char *directory) {
  LspTransport *transport = SDL_calloc(1, sizeof(*transport));
  if (!transport) { return NULL; }
  transport->process = create_process(arguments, directory);
  if (transport->process) {
    transport->input = SDL_GetProcessInput(transport->process);
    transport->output = SDL_GetProcessOutput(transport->process);
    transport->log =
      SDL_GetPointerProperty(SDL_GetProcessProperties(transport->process),
        SDL_PROP_PROCESS_STDERR_POINTER, NULL);
  }
  if (!transport->input || !transport->output || !transport->log) {
    lsp_transport_close(transport);
    return NULL;
  }
  return transport;
}

void lsp_transport_close(LspTransport *transport) {
  if (!transport) { return; }
  if (transport->process) {
    SDL_KillProcess(transport->process, true);
    SDL_WaitProcess(transport->process, true, NULL);
    SDL_DestroyProcess(transport->process);
  }
  SDL_free(transport->reads.data);
  SDL_free(transport->writes.data);
  SDL_free(transport);
}
