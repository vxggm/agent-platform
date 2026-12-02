/* 共享终端 so —— pty 多路复用（照一代 libpty.so / TerminalService 语义）。
 *
 * 【铁律】一个会话一条 pty，用户交互终端与 AI 命令镜像共用同一条流，
 * 绝不开两条 —— 否则就是两套终端（一代 TerminalHostView.kt 注释原文）。
 *
 * 【接口（Dart FFI）】
 *   shx_pty_open()              -> master fd（非阻塞）
 *   shx_pty_spawn(m,cmd,argv,cwd,env) -> pid（子进程已挂 pty slave）
 *   shx_pty_read(m,buf,len)     -> n；EAGAIN/EINTR 返回 0（非阻塞轮询）
 *   shx_pty_write(m,data,len)   -> n
 *   shx_pty_resize(m,rows,cols) -> ioctl TIOCSWINSZ
 *   shx_pty_kill(pid)           -> SIGHUP
 *
 * ============================================================
 * 【为什么不用 openpty() / forkpty()】
 * ============================================================
 *   2026-12-02 run 46868920836 实测（NDK r27c），加了 _GNU_SOURCE 仍报：
 *     error: call to undeclared function 'openpty'
 *     error: call to undeclared function 'forkpty'
 *
 *   根因是 **API 级别**，不是宏：
 *     bionic 把 openpty/forkpty 标成 __INTRODUCED_IN(23)，
 *     我们的编译目标一个是 android26（arm64/x64），
 *     另一个是 **android21**（armv7a，为了兼容 32 位老机）。
 *     在 __ANDROID_API__ < 23 的编译单元里，这两个声明
 *     被 __INTRODUCED_IN 直接隐藏 —— 定义 _GNU_SOURCE 也拿不到。
 *
 *   两条路可选：
 *     A) 把 arm32 目标抬到 android23 —— 丢掉 API 21/22 老机（约 0.x% 设备）。
 *     B) 用 POSIX 原语自己实现 —— posix_openpt / grantpt / unlockpt /
 *        ptsname / fork / setsid / TIOCSCTTY 全都是 API 21 就有的。
 *
 *   选 B。理由：
 *     · 不牺牲任何设备的兼容性（Android 21 起可用）
 *     · 这三步本身就是 openpty 的标准实现（glibc/bionic 内部就这么干）
 *     · 桌面 glibc 下同样能编，一套代码跨平台，不需要 -lutil
 *
 * ============================================================
 * 【编译】
 * ============================================================
 *   Android (NDK/bionic)：
 *     aarch64-linux-android26-clang -shared -fPIC -O2 \
 *       shared_pty.c -o libshxpty-arm64.so
 *     ⚠ 不要加 -lutil：bionic 没有独立 libutil.so。
 *   桌面 (glibc)：
 *     gcc -shared -fPIC -O2 shared_pty.c -o libshxpty.so
 *     ⚠ 也不需要 -lutil 了 —— 本实现不依赖 libutil。
 *
 * ============================================================
 * 【_GNU_SOURCE】
 * ============================================================
 *   posix_openpt / ptsname / grantpt / unlockpt 在 glibc 下需要 _GNU_SOURCE
 *   （或在严格 POSIX 模式下需要 _XOPEN_SOURCE >= 600）。
 *   必须写在**所有 include 之前**，否则 features.h 已经处理过一次，
 *   写在后面完全无效。
 */
#define _GNU_SOURCE 1
#define _XOPEN_SOURCE 700

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#if defined(__ANDROID__)
#include <android/api-level.h>
#endif

/* ptsname 有两个版本：POSIX 的可重入版 ptsname_r 与老的静态缓冲版 ptsname。
 * bionic 从 API 23 起才有 ptsname_r（同样被 __INTRODUCED_IN 限制），
 * 所以这里统一走 ptsname（API 1 起就有），并自己拷一份。
 * 说明：单线程调用 + 立即拷贝，静态缓冲不会串数据。 */
static int shx_fill_slave_name(int master, char *out, size_t outLen) {
    const char *name = ptsname(master);
    if (name == NULL) return -1;
    size_t n = strlen(name);
    if (n + 1 > outLen) return -1;
    memcpy(out, name, n + 1);
    return 0;
}

int shx_pty_open(void) {
    /* 【openpty 的等价三步】 */
    int master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0) return -1;

    if (grantpt(master) != 0) {
        close(master);
        return -1;
    }
    if (unlockpt(master) != 0) {
        close(master);
        return -1;
    }

    /* 默认窗口 24x80（与 openpty 传 struct winsize 等价） */
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = 24;
    ws.ws_col = 80;
    ioctl(master, TIOCSWINSZ, &ws);

    /* master 端非阻塞：上层是 50ms 轮询 read，不能卡住 */
    int fl = fcntl(master, F_GETFL, 0);
    if (fl >= 0) fcntl(master, F_SETFL, fl | O_NONBLOCK);

    return master;
}

int shx_pty_spawn(int master, char *cmd, char **argv,
                  char *cwd, char **env) {
    /* 【forkpty 的等价实现】
     *   forkpty = openpty + fork + (子) setsid + 打开 slave +
     *             TIOCSCTTY 抢占控制终端 + dup2 到 0/1/2
     *   注意：master 由调用方通过 shx_pty_open() 提前开好并传进来，
     *   这里只需要 slave 的名字。 */
    char slaveName[256];
    if (shx_fill_slave_name(master, slaveName, sizeof(slaveName)) != 0) {
        return -1;
    }

    pid_t pid = fork();
    if (pid < 0) return -1;

    if (pid == 0) {
        /* ---------- 子进程 ---------- */

        /* 1) 脱离父会话，成为新会话首进程 —— 这样后面才能抢控制终端 */
        setsid();

        /* 2) 打开 slave 端（O_NOCTTY 先打开，避免抢错控制终端） */
        int slave = open(slaveName, O_RDWR | O_NOCTTY);
        if (slave < 0) _exit(126);

        /* 3) 抢占控制终端：forkpty 内部就是这一步 */
        ioctl(slave, TIOCSCTTY, (char *)0);

        /* 4) 0/1/2 全指向 slave */
        dup2(slave, STDIN_FILENO);
        dup2(slave, STDOUT_FILENO);
        dup2(slave, STDERR_FILENO);
        if (slave > STDERR_FILENO) close(slave);

        /* 5) 切到目标目录 */
        if (cwd != NULL && chdir(cwd) != 0) _exit(126);

        /* 6) 替换整个环境：容器内 PATH 与宿主不同 */
        if (env != NULL) {
            extern char **environ;
            environ = env;
        }

        execvp(cmd, argv);
        _exit(127);
    }

    /* ---------- 父进程 ---------- */
    return (int)pid;
}

int shx_pty_read(int master, char *buf, int len) {
    ssize_t n = read(master, buf, (size_t)len);
    /* EAGAIN = 暂无数据（非阻塞），EINTR = 被信号打断，都当 0 让上层继续轮询 */
    if (n < 0 && (errno == EAGAIN || errno == EINTR || errno == EWOULDBLOCK)) {
        return 0;
    }
    return (int)n;
}

int shx_pty_write(int master, const char *data, int len) {
    ssize_t n = write(master, data, (size_t)len);
    if (n < 0 && (errno == EAGAIN || errno == EINTR || errno == EWOULDBLOCK)) {
        return 0;
    }
    return (int)n;
}

int shx_pty_resize(int master, int rows, int cols) {
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    return ioctl(master, TIOCSWINSZ, &ws);
}

void shx_pty_kill(int pid) {
    kill((pid_t)pid, SIGHUP);
}