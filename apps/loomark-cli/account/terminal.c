#include <moonbit.h>

#include <fcntl.h>
#include <signal.h>
#include <termios.h>
#include <unistd.h>

static struct termios with_typing_shown;
static const int ending_signals[] = {SIGHUP, SIGINT, SIGQUIT, SIGTERM};
#define ENDING_SIGNAL_COUNT (sizeof ending_signals / sizeof ending_signals[0])

static void show_typing_and_end(int number) {
  tcsetattr(STDIN_FILENO, TCSAFLUSH, &with_typing_shown);
  signal(number, SIG_DFL);
  raise(number);
}

MOONBIT_FFI_EXPORT int32_t loomark_stdin_is_terminal(void) {
  return isatty(STDIN_FILENO);
}

MOONBIT_FFI_EXPORT int32_t loomark_hide_typing(void) {
  if (tcgetattr(STDIN_FILENO, &with_typing_shown) != 0) return 0;
  for (size_t i = 0; i < ENDING_SIGNAL_COUNT; i++) {
    if (signal(ending_signals[i], show_typing_and_end) == SIG_IGN)
      signal(ending_signals[i], SIG_IGN);
  }
  struct termios hidden = with_typing_shown;
  hidden.c_lflag &= ~(tcflag_t)(ECHO | ECHONL);
  // A shell shows typing again when it resumes a suspended program.
  hidden.c_cc[VSUSP] = _POSIX_VDISABLE;
#ifdef VDSUSP
  hidden.c_cc[VDSUSP] = _POSIX_VDISABLE;
#endif
  // Setting succeeds even when only some of the changes were made.
  struct termios now;
  return tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) == 0 &&
         tcgetattr(STDIN_FILENO, &now) == 0 &&
         (now.c_lflag & (ECHO | ECHONL)) == 0;
}

// Input that nobody read may be a second paste of the token: discard it rather
// than leave it to the shell.
MOONBIT_FFI_EXPORT void loomark_show_typing(void) {
  tcsetattr(STDIN_FILENO, TCSAFLUSH, &with_typing_shown);
}

// A program started without one of its standard streams would otherwise get
// some socket of its own under that number and wait on it. Opened the wrong way
// round, each of them fails when it is used. This runs before any MoonBit code.
__attribute__((constructor)) static void hold_missing_standard_streams(void) {
  for (int stream = 0; stream <= 2; stream++) {
    if (fcntl(stream, F_GETFD) == -1)
      open("/dev/null", stream == 0 ? O_WRONLY : O_RDONLY);
  }
}
