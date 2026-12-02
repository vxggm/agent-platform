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
 * 编译：clang -shared -fPIC -O2 shared_pty.c -o libshxpty.so -lutil
 */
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