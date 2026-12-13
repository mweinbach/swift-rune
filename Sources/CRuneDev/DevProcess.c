#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE 1
#endif
#include "CRuneDev.h"
#include <stdlib.h>
#include <string.h>
#include <errno.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <io.h>
#else
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#endif

struct RuneDevProcess {
    int interactive;
    int stopped;
    int status;
#if defined(_WIN32)
    DWORD pid;
    HANDLE process, job;
    DWORD modes[3];
    int captured[3];
#else
    pid_t pid, parent_group;
    struct termios terminal;
    int captured;
#endif
};

uint32_t rune_dev_pid(const RuneDevProcess *child) {
    return child && !child->stopped ? (uint32_t)child->pid : 0;
}

int rune_dev_is_tty(int fd) {
#if defined(_WIN32)
    return _isatty(fd) != 0;
#else
    return isatty(fd) == 1;
#endif
}


#if defined(_WIN32)
static volatile LONG interrupt_flag;
static BOOL WINAPI dev_interrupt_handler(DWORD signal) {
    if (signal != CTRL_C_EVENT && signal != CTRL_BREAK_EVENT) return FALSE;
    InterlockedExchange(&interrupt_flag, 1);
    return TRUE;
}

int rune_dev_begin_interrupts(void) {
    InterlockedExchange(&interrupt_flag, 0);
    return SetConsoleCtrlHandler(dev_interrupt_handler, TRUE) != 0;
}
int rune_dev_interrupted(void) { return InterlockedCompareExchange(&interrupt_flag, 0, 0) != 0; }
void rune_dev_end_interrupts(void) { SetConsoleCtrlHandler(dev_interrupt_handler, FALSE); }

static HANDLE terminal_handle(int index) {
    const DWORD ids[3] = {STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE};
    return GetStdHandle(ids[index]);
}

/* Quote all arguments according to the Microsoft C runtime rules. A
   backslash needs doubling only before a quote or the closing delimiter. */
static char *command_line(const char *const *argv) {
    size_t capacity = 1;
    for (size_t i = 0; argv[i]; ++i) {
        size_t len = strlen(argv[i]);
        if (len > 131072 || capacity > 262144) return NULL;
        capacity += len * 2 + 3;
    }
    char *line = (char *)malloc(capacity);
    if (!line) return NULL;
    char *out = line;
    for (size_t i = 0; argv[i]; ++i) {
        if (i) *out++ = ' ';
        *out++ = '"';
        const char *text = argv[i];
        for (;;) {
            size_t escapes = 0;
            while (*text == '\\') { ++escapes; ++text; }
            if (!*text || *text == '"') escapes *= 2;
            while (escapes) { *out++ = '\\'; --escapes; }
            if (!*text) break;
            if (*text == '"') *out++ = '\\';
            *out++ = *text++;
        }
        *out++ = '"';
    }
    *out = 0;
    return line;
}

static wchar_t *wide(const char *utf8) {
    if (!utf8) return NULL;
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, NULL, 0);
    if (!n) return NULL;
    wchar_t *out = (wchar_t *)calloc((size_t)n, sizeof(wchar_t));
    if (!out || !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, out, n)) {
        free(out);
        return NULL;
    }
    return out;
}

static wchar_t *environment_block(const char *const *env) {
    size_t length = 2;
    for (size_t i = 0; env[i]; ++i) {
        size_t n = strlen(env[i]);
        if (n >= INT32_MAX || length >= INT32_MAX - n) return NULL;
        length += n + 1;
    }
    wchar_t *block = (wchar_t *)calloc(length, sizeof(wchar_t));
    if (!block) return NULL;
    size_t off = 0;
    for (size_t i = 0; env[i]; ++i) {
        int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, env[i], -1,
                                     block + off, (int)(length - off));
        if (n <= 0) { free(block); return NULL; }
        off += (size_t)n;
    }
    return block;
}

static int start_process(RuneDevProcess *child, const char *const *argv,
                         const char *const *env, const char *cwd) {
    STARTUPINFOW startup;
    PROCESS_INFORMATION pi;
    memset(&startup, 0, sizeof(startup));
    memset(&pi, 0, sizeof(pi));
    startup.cb = sizeof(startup);
    if (child->interactive) {
        for (int i = 0; i < 3; ++i) {
            child->captured[i] = GetConsoleMode(terminal_handle(i), &child->modes[i]) != 0;
        }
    }
    char *line = command_line(argv);
    wchar_t *command = wide(line), *executable = wide(argv[0]), *directory = wide(cwd);
    wchar_t *environment = environment_block(env);
    free(line);
    int error = ERROR_INVALID_PARAMETER;
    if (command && executable && directory && environment) {
        DWORD flags = CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT | CREATE_SUSPENDED;
        if (CreateProcessW(executable, command, NULL, NULL, TRUE, flags,
                           environment, directory, &startup, &pi)) {
            child->pid = pi.dwProcessId;
            child->process = pi.hProcess;
            child->job = CreateJobObjectW(NULL, NULL);
            if (child->job) {
                JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
                memset(&limits, 0, sizeof(limits));
                limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
                if (!SetInformationJobObject(child->job, JobObjectExtendedLimitInformation,
                                              &limits, sizeof(limits)) ||
                    !AssignProcessToJobObject(child->job, pi.hProcess)) {
                    CloseHandle(child->job);
                    child->job = NULL;
                }
            }
            if (ResumeThread(pi.hThread) == (DWORD)-1) {
                error = (int)GetLastError();
                TerminateProcess(child->process, 1);
                CloseHandle(child->process);
                if (child->job) CloseHandle(child->job);
            } else error = 0;
            CloseHandle(pi.hThread);
        } else error = (int)GetLastError();
    }
    free(command);
    free(executable);
    free(directory);
    free(environment);
    return error;
}

static void reset_terminal(RuneDevProcess *child) {
    for (int i = 0; i < 3; ++i) {
        if (child->captured[i]) SetConsoleMode(terminal_handle(i), child->modes[i]);
    }
}

static int wait_process(RuneDevProcess *child, int blocking) {
    DWORD rc = WaitForSingleObject(child->process, blocking ? INFINITE : 0);
    if (rc == WAIT_TIMEOUT) return 0;
    if (rc != WAIT_OBJECT_0) return -1;
    DWORD code = 1;
    GetExitCodeProcess(child->process, &code);
    child->status = (int)code;
    CloseHandle(child->process);
    if (child->job) CloseHandle(child->job);
    return 1;
}

static void delay(uint32_t ms) { Sleep(ms); }
static void reset_ansi(void) {
    static const char seq[] = "\x1b[?1049l\x1b[?25h\x1b[0m";
    if (rune_dev_is_tty(2)) _write(2, seq, sizeof(seq) - 1);
}
#else

#include <pthread.h>

static volatile sig_atomic_t interrupt_flag;
static struct sigaction saved_int, saved_term;
static int registered;

static void dev_interrupt_handler(int signal) { interrupt_flag = signal; }

int rune_dev_begin_interrupts(void) {
    if (registered) return 0;
    struct sigaction action;
    memset(&action, 0, sizeof(action));
    sigemptyset(&action.sa_mask);
    action.sa_handler = dev_interrupt_handler;
    interrupt_flag = 0;
    if (sigaction(SIGINT, &action, &saved_int) != 0) return 0;
    if (sigaction(SIGTERM, &action, &saved_term) != 0) {
        sigaction(SIGINT, &saved_int, NULL);
        return 0;
    }
    registered = 1;
    return 1;
}
int rune_dev_interrupted(void) { return interrupt_flag != 0; }
void rune_dev_end_interrupts(void) {
    if (!registered) return;
    sigaction(SIGINT, &saved_int, NULL);
    sigaction(SIGTERM, &saved_term, NULL);
    registered = 0;
}

static void foreground(pid_t group, const struct termios *attrs) {
    /* Mask SIGTTOU on this thread only. It otherwise suspends the parent
       as it regains foreground control from an interactive child. */
    sigset_t ignored, previous;
    sigemptyset(&ignored);
    sigaddset(&ignored, SIGTTOU);
    if (pthread_sigmask(SIG_BLOCK, &ignored, &previous) != 0) return;
    if (group > 0) (void)tcsetpgrp(STDIN_FILENO, group);
    if (attrs) (void)tcsetattr(STDIN_FILENO, TCSANOW, attrs);
    pthread_sigmask(SIG_SETMASK, &previous, NULL);
}

static int start_process(RuneDevProcess *child, const char *const *argv,
                         const char *const *env, const char *cwd) {
    if (child->interactive && isatty(STDIN_FILENO)) {
        child->captured = tcgetattr(STDIN_FILENO, &child->terminal) == 0;
        pid_t group = getpgrp();
        if (group > 0 && group == tcgetpgrp(STDIN_FILENO)) child->parent_group = group;
    }

    posix_spawnattr_t attrs;
    posix_spawn_file_actions_t actions;
    int rc = posix_spawnattr_init(&attrs);
    if (rc) return rc;
    rc = posix_spawn_file_actions_init(&actions);
    if (rc) { posix_spawnattr_destroy(&attrs); return rc; }

    sigset_t defaults, empty;
    sigemptyset(&defaults);
    sigemptyset(&empty);
    sigaddset(&defaults, SIGINT);
    sigaddset(&defaults, SIGTERM);
    sigaddset(&defaults, SIGPIPE);
    sigaddset(&defaults, SIGTSTP);
    sigaddset(&defaults, SIGTTIN);
    sigaddset(&defaults, SIGTTOU);
    short flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK;
    rc = posix_spawnattr_setflags(&attrs, flags);
    if (!rc) rc = posix_spawnattr_setpgroup(&attrs, 0);
    if (!rc) rc = posix_spawnattr_setsigdefault(&attrs, &defaults);
    if (!rc) rc = posix_spawnattr_setsigmask(&attrs, &empty);
    if (!rc) rc = posix_spawn_file_actions_addchdir_np(&actions, cwd);
    if (!rc) rc = posix_spawnp(&child->pid, argv[0], &actions, &attrs,
                                (char *const *)argv, (char *const *)env);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attrs);
    if (!rc && child->parent_group > 0) {
        foreground(child->pid, NULL);
        (void)kill(-child->pid, SIGCONT);
    }
    return rc;
}

static void reset_terminal(RuneDevProcess *child) {
    foreground(child->parent_group, child->captured ? &child->terminal : NULL);
}

static int wait_process(RuneDevProcess *child, int blocking) {
    int status;
    pid_t pid;
    do { pid = waitpid(child->pid, &status, blocking ? 0 : WNOHANG); }
    while (pid < 0 && errno == EINTR);
    if (pid < 0) return -1;
    if (!pid) return 0;
    child->status = WIFEXITED(status) ? WEXITSTATUS(status) :
                    (WIFSIGNALED(status) ? 128 + WTERMSIG(status) : 1);
    return 1;
}

static void delay(uint32_t ms) {
    struct timespec time = {0, (long)ms * 1000000L};
    while (nanosleep(&time, &time) < 0 && errno == EINTR) {}
}

static void reset_ansi(void) {
    static const char seq[] = "\x1b[?1049l\x1b[?25h\x1b[0m";
    if (isatty(STDERR_FILENO)) {
        ssize_t ignored = write(STDERR_FILENO, seq, sizeof(seq) - 1);
        (void)ignored;
    }
}
#endif

RuneDevProcess *rune_dev_spawn(const char *const *argv, const char *const *env,
                               const char *directory, int interactive, int *error_code) {
    if (error_code) *error_code = EINVAL;
    if (!argv || !argv[0] || !env || !directory) return NULL;
    RuneDevProcess *child = (RuneDevProcess *)calloc(1, sizeof(RuneDevProcess));
    if (!child) { if (error_code) *error_code = ENOMEM; return NULL; }
    child->interactive = interactive;
    int rc = start_process(child, argv, env, directory);
    if (error_code) *error_code = rc;
    if (rc) { free(child); return NULL; }
    return child;
}

static int collect(RuneDevProcess *child, int blocking) {
    if (child->stopped) return 1;
    int result = wait_process(child, blocking);
    if (result != 0) {
        child->stopped = 1;
        if (child->interactive) {
            reset_terminal(child);
            if (child->status || result < 0) reset_ansi();
        }
    }
    return result;
}

int rune_dev_try_wait(RuneDevProcess *child, int *status) {
    if (!child) return -1;
    int rc = collect(child, 0);
    if (rc == 1 && status) *status = child->status;
    return rc;
}

static int wait_ms(RuneDevProcess *child, uint32_t left) {
    while (collect(child, 0) == 0) {
        if (!left) return 0;
        uint32_t step = left > 25 ? 25 : left;
        delay(step);
        left -= step;
    }
    return 1;
}

void rune_dev_stop(RuneDevProcess *child, uint32_t grace_ms) {
    if (!child || collect(child, 0) != 0 || !child->pid) return;
#if defined(_WIN32)
    if (grace_ms) {
        uint32_t first = grace_ms > 500 ? 500 : grace_ms;
        GenerateConsoleCtrlEvent(CTRL_C_EVENT, child->pid);
        if (wait_ms(child, first)) goto done;
        GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, child->pid);
        if (wait_ms(child, grace_ms - first)) goto done;
    }
    if (child->job) TerminateJobObject(child->job, 1);
    TerminateProcess(child->process, 1);
#else
    if (grace_ms) {
        uint32_t first = grace_ms > 1000 ? grace_ms - 500 : grace_ms / 2;
        (void)kill(-child->pid, SIGINT);
        if (wait_ms(child, first)) goto done;
        (void)kill(-child->pid, SIGTERM);
        if (wait_ms(child, grace_ms - first)) goto done;
    }
    (void)kill(-child->pid, SIGKILL);
    (void)kill(child->pid, SIGKILL);
#endif
    (void)collect(child, 1);
done:
    if (!child->interactive || child->status == 0) reset_ansi();
}

void rune_dev_destroy(RuneDevProcess *child) {
    if (!child) return;
    rune_dev_stop(child, 3000);
    free(child);
}
