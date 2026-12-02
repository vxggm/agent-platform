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
 * 【编译】
 *   Android (NDK/bionic)：
 *     aarch64-linux-android26-clang -shared -fPIC -O2 \
 *       shared_pty.c -o libshxpty-arm64.so
 *     ⚠ **不要加 -lutil**：bionic 没有独立 libutil.so，
 *       forkpty/openpty 直接在 libc 里。
 *   桌面 (glibc)：额外 -lutil（forkpty/openpty 在 libutil）。
 *
 * 【_GNU_SOURCE 必须写在所有 include 之前】
 *   2026-12-02 run 46867982150 实测（NDK r27c）：
 *     error: call to undeclared function 'openpty'
 *     error: call to undeclared function 'forkpty'
 *   bionic 的 <pty.h> 把这两个声明包在 __USE_GNU 里，
 *   而 __USE_GNU 只在定义了 _GNU_SOURCE 时才会被 features.h 打开。
 *   写在 include 之后无效（features.h 已被处理过一次），必须放最前面。
 */
#define _GNU_SOURCE 1

#include <fcntl.h>
#include <pty.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <errno.h>

int shx_pty_open(void) {
    int master;
    struct winsize ws;
    ws.ws_row = 24;
    ws.ws_col = 80;
    if (openpty(&master, NULL, NULL, NULL, &ws) != 0) return -1;
    fcntl(master, F_SETFL, fcntl(master, F_GETFL, 0) | O_NONBLOCK);
    return master;
}

int shx_pty_spawn(int master, char *cmd, char **argv,
                  char *cwd, char **env) {
    (void)master;
    pid_t pid = forkpty(NULL, NULL, NULL, NULL);
    if (pid < 0) return -1;
    if (pid == 0) {
        if (cwd != NULL && chdir(cwd) != 0) _exit(126);
        if (env != NULL) {
            /* 替换整个环境：容器内 PATH 与宿主不同 */
            extern char **environ;
            environ = env;
        }
        execvp(cmd, argv);
        _exit(127);
    }
    return (int)pid;
}

int shx_pty_read(int master, char *buf, int len) {
    ssize_t n = read(master, buf, (size_t)len);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) return 0;
    return (int)n;
}

int shx_pty_write(int master, const char *data, int len) {
    return (int)write(master, data, (size_t)len);
}

int shx_pty_resize(int master, int rows, int cols) {
    struct winsize ws;
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    return ioctl(master, TIOCSWINSZ, &ws);
}

void shx_pty_kill(int pid) {
    kill((pid_t)pid, SIGHUP);
}