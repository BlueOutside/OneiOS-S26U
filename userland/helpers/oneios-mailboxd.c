// SPDX-License-Identifier: MIT
// oneios-mailboxd: runs the requests a boot addon left in /private/var/oneios/sapd/mailbox/queue and reports them.
//
// Why: a service started by oneios-init has no console and no stderr that reaches the host, so a helper's answers are
// invisible (oneios-mg ran with no line anywhere). This writes to the same device the other helpers use,
// /dev/oneios-oslog, in framed lines the host relays: `ONEIOS-MBX id=… n=… data=…` per chunk and
// `ONEIOS-MBX id=… exit=N out=… err=…` to finish. It never runs a shell: the request names an absolute program and
// its arguments, and the program must live under /private/var/oneios/{sapd,bin}.
//
// A request is key=value lines, in oneios-init's own idiom:
//     cmd=/private/var/oneios/sapd/oneios-mg
//     arg=HWModelStr
//     arg=ProductType
//     timeout=30
// Unknown keys are ignored; a request without an absolute cmd, or with a cmd outside those two directories, is
// refused with a line saying so rather than run.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define QUEUE "/private/var/oneios/sapd/mailbox/queue"
#define LOG_DEVICE "/dev/oneios-oslog"
#define CHUNK 3000

static int log_fd = -1;

// One framed line to the bridge's log device. Written whole: the host reads fixed lines, not a byte stream.
static void emit(const char *text) {
  if (log_fd < 0) return;
  char line[CHUNK + 96];
  int n = snprintf(line, sizeof line, "%s\n", text);
  if (n > 0) (void)!write(log_fd, line, (size_t)n);
}

// The program and its arguments, from one request file. Returns the argument count, 0 when the request is unusable.
static int read_request(const char *path, char *program, size_t program_size, char **argv, int argv_max) {
  FILE *f = fopen(path, "r");
  if (!f) return 0;
  int argc = 0, ok = 0;
  char line[512];
  while (fgets(line, sizeof line, f)) {
    line[strcspn(line, "\r\n")] = 0;
    if (!strncmp(line, "cmd=", 4)) {
      snprintf(program, program_size, "%s", line + 4);
      ok = program[0] == '/';
    } else if (!strncmp(line, "arg=", 4) && argc + 2 < argv_max) {
      argv[argc++] = strdup(line + 4);
    }
  }
  fclose(f);
  if (!ok) return 0;
  argv[argc] = NULL;
  return argc;
}

static void run(const char *id, const char *path) {
  char program[256];
  char *argv[32];
  int argc = read_request(path, program, sizeof program, argv, 32);
  if (argc == 0) {
    char line[320];
    snprintf(line, sizeof line, "ONEIOS-MBX id=%s refused=request", id);
    emit(line);
    return;
  }
  // Only our own two directories: this daemon must not become a launcher for anything else in the guest.
  if (strncmp(program, "/private/var/oneios/sapd/", 26) && strncmp(program, "/private/var/oneios/bin/", 25)) {
    char line[320];
    snprintf(line, sizeof line, "ONEIOS-MBX id=%s refused=path %s", id, program);
    emit(line);
    return;
  }

  int fds[2];
  if (pipe(fds)) {
    char line[320];
    snprintf(line, sizeof line, "ONEIOS-MBX id=%s refused=pipe errno=%d", id, errno);
    emit(line);
    return;
  }
  pid_t pid = fork();
  if (pid == 0) {
    dup2(fds[1], STDOUT_FILENO);
    dup2(fds[1], STDERR_FILENO);
    close(fds[0]);
    close(fds[1]);
    execv(program, argv);
    _exit(127);
  }
  close(fds[1]);
  if (pid < 0) {
    close(fds[0]);
    char line[320];
    snprintf(line, sizeof line, "ONEIOS-MBX id=%s refused=fork errno=%d", id, errno);
    emit(line);
    return;
  }

  // The output, chunked so no line is too long for the relay; each line carries the id and its sequence number.
  char buffer[CHUNK];
  ssize_t got;
  int chunk = 0;
  unsigned long total = 0;
  while ((got = read(fds[0], buffer, sizeof buffer)) > 0) {
    char line[CHUNK + 128];
    buffer[got < CHUNK ? got : CHUNK - 1] = 0;
    snprintf(line, sizeof line, "ONEIOS-MBX id=%s n=%d data=%s", id, chunk++, buffer);
    emit(line);
    total += (unsigned long)got;
  }
  close(fds[0]);
  int status = 0;
  waitpid(pid, &status, 0);
  char line[320];
  snprintf(line, sizeof line, "ONEIOS-MBX id=%s exit=%d out=%lu", id,
           WIFEXITED(status) ? WEXITSTATUS(status) : -1, total);
  emit(line);
  for (int i = 0; i < 32 && argv[i]; i++) free(argv[i]);
}

int main(void) {
  log_fd = open(LOG_DEVICE, O_WRONLY);
  if (log_fd < 0) return 0;  // no relay: nothing this daemon could report, so nothing to do
  DIR *dir = opendir(QUEUE);
  if (!dir) {
    emit("ONEIOS-MBX queue=absent");
    close(log_fd);
    return 0;
  }
  struct dirent *entry;
  while ((entry = readdir(dir))) {
    size_t length = strlen(entry->d_name);
    if (length < 5 || strcmp(entry->d_name + length - 4, ".req")) continue;
    char path[512];
    snprintf(path, sizeof path, "%s/%s", QUEUE, entry->d_name);
    char id[64];
    snprintf(id, sizeof id, "%.*s", (int)(length - 4), entry->d_name);
    emit("ONEIOS-MBX start");
    run(id, path);
  }
  closedir(dir);
  emit("ONEIOS-MBX done");
  close(log_fd);
  return 0;
}
