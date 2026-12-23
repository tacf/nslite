#include <SDL3/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "platform/process.h"
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif
#ifdef __APPLE__
#include <spawn.h>
#include <mach-o/dyld.h>
#include <fcntl.h>
#include <limits.h>
extern char **environ;
#endif

/* Windows and macOS re-exec themselves and set this to mark the second copy.
   Exporting it by hand keeps nsl attached to the shell on every platform. */
static bool skip_detach(void) {
#ifdef _WIN32
  return GetEnvironmentVariableW(L"NSLITE_DETACHED", NULL, 0) != 0;
#else
  return getenv("NSLITE_DETACHED") != NULL;
#endif
}

bool process_detach(char **argv) {
  // TODO: i think we need to fix this to actually open a folder project
  (void) argv;

  if (skip_detach()) { return true; }

#ifdef _WIN32
  SetEnvironmentVariableW(L"NSLITE_DETACHED", L"1");

  wchar_t *cmd =
    _wcsdup(GetCommandLineW()); /* CreateProcessW may write to it */
  STARTUPINFOW si = { .cb = sizeof si };
  PROCESS_INFORMATION pi;

  BOOL ok = CreateProcessW(NULL, cmd, NULL, NULL, FALSE,
    DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP, NULL, NULL, &si,
    &pi); /* NULL env = inherit, marker included */
  free(cmd);
  if (!ok) { return false; }

  CloseHandle(pi.hProcess);
  CloseHandle(pi.hThread);
  ExitProcess(0); /* parent exits, shell gets its prompt back */
#elif defined(__APPLE__)
  // daemon(3) is fork() without exec(). On macOS that's unsafe once AppKit/
  // Metal are loaded (dyld loads them before main() runs): if fork() lands
  // while one of their background threads is mid class-init, the child loses
  // that thread and macOS aborts it on purpose rather than risk a deadlock
  // (see objc4's forkInitialize.m; same bug kills `qemu -daemonize` on macOS).
  //
  // posix_spawn() avoids this by starting a fresh process instead of cloning.
  // POSIX_SPAWN_SETSID and the setup below just replicate what daemon(1, 0)
  // does: detach from the terminal and send stdio to /dev/null.
  //
  // TLDR; we so fast macOS startup goes kaboom!!! and thinks there's something
  // wrong so it kills of the process. ObjC code can't run before macOS does
  // ... things :D
  // Ty Apple for all the fish!! Hopefully this works :fingers_crossed:

  setenv("NSLITE_DETACHED", "1", 1);

  char exe_path[PATH_MAX];
  uint32_t exe_path_size = sizeof(exe_path);
  if (_NSGetExecutablePath(exe_path, &exe_path_size) != 0) {
    fprintf(stderr, "Failed to resolve executable path\n");
    return false;
  }

  posix_spawn_file_actions_t actions;
  posix_spawn_file_actions_init(&actions);
  posix_spawn_file_actions_addopen(
    &actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(
    &actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
  posix_spawn_file_actions_addopen(
    &actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

  posix_spawnattr_t attr;
  posix_spawnattr_init(&attr);
  posix_spawnattr_setflags(
    &attr, POSIX_SPAWN_SETSID); /* detach from controlling terminal */

  pid_t pid;
  int res = posix_spawn(&pid, exe_path, &actions, &attr, argv, environ);

  posix_spawn_file_actions_destroy(&actions);
  posix_spawnattr_destroy(&attr);

  if (res != 0) {
    fprintf(stderr, "posix_spawn: %s\n", strerror(res));
    return false;
  }
  _exit(0); /* parent exits, shell gets its prompt back */
#else
  // daemon(3) detaches us from the controlling terminal; plain fork() is
  // safe here since, unlike on macOS(see above).
  if (daemon(1, 0) < 0) {
    perror("daemon");
    return false;
  }
  return true;
#endif
}

void process_executable_path(const char *argv0, char *buf, size_t size) {
  const char *basename = strrchr(argv0, '/');
  const char *windows_basename = strrchr(argv0, '\\');
  if (!basename || (windows_basename && windows_basename > basename)) {
    basename = windows_basename;
  }
  basename = basename ? basename + 1 : argv0;

  const char *basepath = SDL_GetBasePath();
  int written =
    basepath ? SDL_snprintf(buf, size, "%s%s", basepath, basename) : -1;
  if (written >= 0 && (size_t) written < size) { return; }

  SDL_strlcpy(buf, argv0, size);
}
