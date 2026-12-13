// SPDX-License-Identifier: MIT
// oneios-cat: print a guest file the host cannot reach, through /dev/oneios-oslog.
//
// Why: the image set lives on the phone, not on the build machine, so a file inside the guest (a LaunchDaemon plist, a
// framework's helper binary) cannot be pulled with adb and cannot be extracted here. This reads it in the guest and writes
// framed lines to the log device the host already relays:
//     ONEIOS-CAT <path> @<offset> <hex bytes>        (the default: a hex dump)
//     ONEIOS-CAT <path> str <text>                   (--strings: printable runs, 6 characters or more)
//     ONEIOS-CAT <path>: <error>                     (a refusal or a read failure)
// `--max=BYTES` stops after that many input bytes, so a 2 MiB helper does not fill the 64 MiB relay.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define LOG_DEVICE "/dev/oneios-oslog"
#define CHUNK 400

static int log_fd = -1;

static void line(const char *text) {
  if (log_fd >= 0) {
    (void)!write(log_fd, text, strlen(text));
    (void)!write(log_fd, "\n", 1);
  }
}

// --strings: printable runs of 6 or more, which is what a first look at a binary wants.
static void dump_strings(const char *path, int in, unsigned long long max) {
  char text[CHUNK + 1];
  size_t used = 0;
  unsigned char buffer[4096];
  unsigned long long total = 0, offset = 0;
  ssize_t got;
  while ((max == 0 || total < max) && (got = read(in, buffer, sizeof buffer)) > 0) {
    for (ssize_t i = 0; i < got; i++) {
      unsigned char c = buffer[i];
      int printable = c >= 0x20 && c < 0x7f;
      if (printable && used < CHUNK) {
        text[used++] = (char)c;
        continue;
      }
      if (used >= 6) {
        text[used] = 0;
        char out[CHUNK + 256];
        snprintf(out, sizeof out, "ONEIOS-CAT %s str %s", path, text);
        line(out);
      }
      used = 0;
    }
    total += (unsigned long long)got;
    offset += (unsigned long long)got;
    if (max != 0 && total >= max) break;
  }
  if (used >= 6) {
    text[used] = 0;
    char out[CHUNK + 256];
    snprintf(out, sizeof out, "ONEIOS-CAT %s str %s", path, text);
    line(out);
  }
  char done[256];
  snprintf(done, sizeof done, "ONEIOS-CAT %s end %llu bytes", path, offset);
  line(done);
}

static void dump_hex(const char *path, int in, unsigned long long max) {
  unsigned char buffer[CHUNK];
  unsigned long long total = 0;
  ssize_t got;
  while ((max == 0 || total < max) && (got = read(in, buffer, sizeof buffer)) > 0) {
    size_t take = (size_t)got;
    if (max != 0 && total + take > max) take = (size_t)(max - total);
    char out[CHUNK * 2 + 256];
    int n = snprintf(out, sizeof out, "ONEIOS-CAT %s @%llu ", path, total);
    for (size_t i = 0; i < take && n + 2 < (int)sizeof out; i++) {
      n += snprintf(out + n, sizeof out - (size_t)n, "%02x", buffer[i]);
    }
    line(out);
    total += take;
    if (take < (size_t)got) break;
  }
  char done[256];
  snprintf(done, sizeof done, "ONEIOS-CAT %s end %llu bytes", path, total);
  line(done);
}

int main(int argc, char **argv) {
  if (argc < 2) return 2;
  const char *path = argv[1];
  int strings = 0;
  unsigned long long max = 0;
  for (int i = 2; i < argc; i++) {
    if (!strcmp(argv[i], "--strings")) {
      strings = 1;
    } else if (!strncmp(argv[i], "--max=", 6)) {
      max = strtoull(argv[i] + 6, NULL, 0);
    }
  }
  log_fd = open(LOG_DEVICE, O_WRONLY);
  if (log_fd < 0) return 0;  // no relay: nothing this program could report
  int in = open(path, O_RDONLY);
  if (in < 0) {
    char out[512];
    snprintf(out, sizeof out, "ONEIOS-CAT %s: cannot be opened", path);
    line(out);
    close(log_fd);
    return 1;
  }
  if (strings) {
    dump_strings(path, in, max);
  } else {
    dump_hex(path, in, max);
  }
  close(in);
  close(log_fd);
  return 0;
}
