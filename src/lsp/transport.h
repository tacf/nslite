#ifndef LSP_TRANSPORT_H
#define LSP_TRANSPORT_H

#include <stdbool.h>
#include <stddef.h>

/* Runs a language server and exchanges Content-Length framed messages with it
 * over non-blocking pipes. */
typedef struct LspTransport LspTransport;

/* Returns NULL and sets the SDL error on failure. */
LspTransport *lsp_transport_start(
  const char *const *arguments, const char *directory);
void lsp_transport_close(LspTransport *transport);

/* Queues a message, writing as much as the pipe takes. */
bool lsp_transport_send(
  LspTransport *transport, const char *body, size_t length);

/* Moves pending bytes both ways, up to a budget per call. */
bool lsp_transport_pump(LspTransport *transport);

/* Takes the next complete message, valid until the next pump. */
bool lsp_transport_next(
  LspTransport *transport, const char **body, size_t *length);

/* The failure that ended the connection, or NULL. */
const char *lsp_transport_error(const LspTransport *transport);

#endif
