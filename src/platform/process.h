#ifndef NSL_PLATFORM_PROCESS_H
#define NSL_PLATFORM_PROCESS_H

#include <stdbool.h>
#include <stddef.h>

/* Detach from the launching terminal. The parent process exits on success. */
bool process_detach(char **argv);
void process_executable_path(const char *argv0, char *buf, size_t size);

#endif
