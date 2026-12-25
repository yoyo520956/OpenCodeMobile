//
//  OCMShellKernel.m
//  OpenCode Mobile — embedded iSH (ARM64 Linux guest) bridge.
//
//  GPL-3.0. Adapted from OpenMinis' iSH integration and iSH upstream.
//

#ifndef ISH_INTERNAL
#define ISH_INTERNAL 1
#endif

#import "OCMShellKernel.h"
#import <pthread.h>
#import <stdatomic.h>
#import <sys/syslimits.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <sys/types.h>

#include "ish/kernel/init.h"
#include "ish/kernel/task.h"
#include "ish/kernel/calls.h"
#include "ish/kernel/signal.h"
#include "ish/kernel/fs.h"
#include "ish/fs/fake.h"
#include "ish/fs/path.h"
#include "ish/fs/tty.h"
#include "ish/fs/dev.h"
#include "ish/fs/devices.h"
#include "ish/fs/fd.h"
#include "ish/fs/real.h"
#include "ish/util/list.h"
#include "ish/util/sync.h"

#pragma mark - Result

@implementation OCMExecResult
@end

#pragma mark - globals

static OCMShellKernel *gKernel = nil;

static int ocm_decode_wait_status(int status) {
    if (status < 0) return -1;
    int sig = status & 0x7f;
    if (sig != 0) return 128 + sig;
    return (status >> 8) & 0xff;
}

#pragma mark - TTY driver

static int ocm_tty_write(struct tty *tty, const void *buf, size_t len, bool blocking) {
    (void)tty; (void)blocking;
    if (len == 0) return 0;
    NSData *data = [NSData dataWithBytes:buf length:len];
    OCMShellKernel *k = gKernel;
    void (^cb)(NSData *) = k.consoleOutput;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{ cb(data); });
    }
    return (int)len;
}

static int ocm_tty_init(struct tty *tty) { (void)tty; return 0; }
static void ocm_tty_cleanup(struct tty *tty) { (void)tty; }

static struct tty_driver_ops ocm_console_ops = {
    .init = ocm_tty_init,
    .write = ocm_tty_write,
    .cleanup = ocm_tty_cleanup,
};

DEFINE_TTY_DRIVER(ocm_console_driver, &ocm_console_ops, TTY_CONSOLE_MAJOR, 8);

static struct tty_driver ocm_pty_driver = { .ops = &ocm_console_ops };

#pragma mark - Exec context

@interface OCMExecCtx : NSObject {
@public
    atomic_int exited;
    atomic_int readersDone;
    atomic_int finished;
    int exitCode;
    pid_t guestPid;
    NSTimeInterval startedAt;
    int outFd;
    int errFd;
}
@property (nonatomic, copy) OCMLineCallback line;
@property (nonatomic, copy) OCMExecCompletion completion;
@property (nonatomic, strong) NSMutableString *outText;
@property (nonatomic, strong) NSMutableString *errText;
@property (nonatomic) BOOL timedOut;
@end

@implementation OCMExecCtx
- (instancetype)init {
    if ((self = [super init])) {
        atomic_init(&exited, 0);
        atomic_init(&readersDone, 0);
        atomic_init(&finished, 0);
        outFd = -1;
        errFd = -1;
        startedAt = [NSDate timeIntervalSinceReferenceDate];
        _outText = [NSMutableString new];
        _errText = [NSMutableString new];
    }
    return self;
}
@end

#pragma mark - Kernel

@interface OCMShellKernel ()
- (void)handleExitPid:(int)pid status:(int)status;
- (void)tryFinishCtx:(OCMExecCtx *)ctx;
- (void)startReaderFd:(int)fd ctx:(OCMExecCtx *)ctx isErr:(BOOL)isErr;
- (void)killPidGroupInternal:(int)pid;
@end

static void ocm_exit_hook(struct task *task, int code) {
    int pid = (int)task->pid;
    OCMShellKernel *k = gKernel;
    if (k == nil) return;
    [k handleExitPid:pid status:code];
}

@implementation OCMShellKernel {
    BOOL _booted;
    NSString *_rootfsPath;
    NSString *_dataPath;
    NSLock *_spawnLock;
    NSLock *_activeLock;
    NSMutableDictionary<NSNumber *, OCMExecCtx *> *_active;
    struct tty *_consoleTTY;
    int _consolePid;
}

+ (instancetype)shared {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gKernel = [[OCMShellKernel alloc] init]; });
    return gKernel;
}

- (instancetype)init {
    if ((self = [super init])) {
        _spawnLock = [NSLock new];
        _activeLock = [NSLock new];
        _active = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)booted { return _booted; }
- (NSString *)rootfsPath { return _rootfsPath; }

#pragma mark Exit / completion

- (void)handleExitPid:(int)pid status:(int)status {
    int code = ocm_decode_wait_status(status);
    OCMExecCtx *ctx = nil;
    [_activeLock lock];
    ctx = _active[@(pid)];
    [_activeLock unlock];
    if (ctx == nil) return;          // console shell or unknown pid: ignore
    ctx->exitCode = code;
    atomic_store(&ctx->exited, 1);
    [self tryFinishCtx:ctx];
}

- (void)tryFinishCtx:(OCMExecCtx *)ctx {
    if (!atomic_load(&ctx->exited)) return;
    if (atomic_load(&ctx->readersDone) < 2) return;
    int expected = 0;
    if (!atomic_compare_exchange_strong(&ctx->finished, &expected, 1)) return;

    [_activeLock lock];
    [_active removeObjectForKey:@(ctx->guestPid)];
    [_activeLock unlock];

    OCMExecResult *r = [OCMExecResult new];
    r.exitCode = ctx->exitCode;
    r.pid = ctx->guestPid;
    r.stdoutText = [ctx.outText copy];
    r.stderrText = [ctx.errText copy];
    r.duration = [NSDate timeIntervalSinceReferenceDate] - ctx->startedAt;
    r.timedOut = ctx.timedOut;
    OCMExecCompletion done = ctx.completion;
    if (done) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
    }
}

#pragma mark Boot

- (int)bootWithRootfsPath:(NSString *)rootfsPath {
    if (_booted) return 0;

    setenv("ISH_NETLINK_STUB", "1", 0);

    _rootfsPath = rootfsPath;
    _dataPath = [rootfsPath stringByAppendingPathComponent:@"data"];

    int err = mount_root(&fakefs, _dataPath.fileSystemRepresentation);
    if (err < 0) {
        NSLog(@"[OCM] mount_root failed: %d", err);
        return err;
    }

    err = become_first_process();
    if (err < 0) {
        NSLog(@"[OCM] become_first_process failed: %d", err);
        return err;
    }
    if (current != NULL) current->thread = pthread_self();

    // Device nodes (fakefs only)
    generic_mkdirat(AT_PWD, "/dev", 0755);
    generic_mkdirat(AT_PWD, "/dev/pts", 0755);
    generic_mkdirat(AT_PWD, "/dev/shm", 01777);
    generic_mkdirat(AT_PWD, "/proc", 0755);
    generic_mkdirat(AT_PWD, "/tmp", 01777);
    generic_mkdirat(AT_PWD, "/run", 0755);

    generic_mknodat(AT_PWD, "/dev/tty1", S_IFCHR|0666, dev_make(TTY_CONSOLE_MAJOR, 1));
    generic_mknodat(AT_PWD, "/dev/tty2", S_IFCHR|0666, dev_make(TTY_CONSOLE_MAJOR, 2));
    generic_mknodat(AT_PWD, "/dev/tty", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_TTY_MINOR));
    generic_mknodat(AT_PWD, "/dev/console", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_CONSOLE_MINOR));
    generic_mknodat(AT_PWD, "/dev/ptmx", S_IFCHR|0666, dev_make(TTY_ALTERNATE_MAJOR, DEV_PTMX_MINOR));
    generic_mknodat(AT_PWD, "/dev/null", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_NULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/zero", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_ZERO_MINOR));
    generic_mknodat(AT_PWD, "/dev/full", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_FULL_MINOR));
    generic_mknodat(AT_PWD, "/dev/random", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_RANDOM_MINOR));
    generic_mknodat(AT_PWD, "/dev/urandom", S_IFCHR|0666, dev_make(MEM_MAJOR, DEV_URANDOM_MINOR));

    do_mount(&procfs, "proc", "/proc", "", 0);
    do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);

    exit_hook = ocm_exit_hook;

    tty_drivers[TTY_CONSOLE_MAJOR] = &ocm_console_driver;
    set_console_device(TTY_CONSOLE_MAJOR, 1);
    create_stdio("/dev/console", TTY_CONSOLE_MAJOR, 1);

    _booted = YES;
    NSLog(@"[OCM] iSH kernel booted at %@", _dataPath);
    return 0;
}

#pragma mark Helpers

static void ocm_fill_default_env(NSMutableData *env) {
    const char *defaults[] = {
        "TERM=xterm-256color",
        "HOME=/root",
        "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/bin",
        "LANG=C.UTF-8",
        "CHARSET=UTF-8",
        "NO_COLOR=1",
        "PYTHONMALLOC=malloc",
        "PYTHONDONTWRITEBYTECODE=1",
        "GODEBUG=asyncpreemptoff=1",
        "GOMAXPROCS=2",
        "PAGER=cat",
        "EDITOR=vi",
    };
    for (size_t i = 0; i < sizeof(defaults)/sizeof(defaults[0]); i++) {
        [env appendBytes:defaults[i] length:strlen(defaults[i]) + 1];
    }
}

#pragma mark Spawn

- (int)spawnExecutable:(NSString *)executable
             arguments:(NSArray<NSString *> *)arguments
                   cwd:(NSString *)cwd
                   env:(NSDictionary<NSString *, NSString *> *)env
               timeout:(NSTimeInterval)timeout
          lineCallback:(OCMLineCallback)line
            completion:(OCMExecCompletion)done {

    if (!_booted) {
        OCMExecResult *r = [OCMExecResult new];
        r.exitCode = -1;
        r.stderrText = @"iSH kernel not booted";
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
        return -1;
    }

    int outPipe[2] = {-1, -1};
    int errPipe[2] = {-1, -1};
    if (pipe(outPipe) < 0 || pipe(errPipe) < 0) {
        if (outPipe[0] >= 0) { close(outPipe[0]); close(outPipe[1]); }
        if (errPipe[0] >= 0) { close(errPipe[0]); close(errPipe[1]); }
        NSLog(@"[OCM] pipe() failed: %s", strerror(errno));
        return -1;
    }
    fcntl(outPipe[0], F_SETFL, O_NONBLOCK);
    fcntl(errPipe[0], F_SETFL, O_NONBLOCK);

    OCMExecCtx *ctx = [OCMExecCtx new];
    ctx.line = line;
    ctx.completion = done;
    ctx->outFd = outPipe[0];
    ctx->errFd = errPipe[0];

    [_spawnLock lock];

    struct task *saved = current;
    int err = become_new_init_child();
    if (err < 0) {
        [_spawnLock unlock];
        current = saved;
        close(outPipe[0]); close(outPipe[1]);
        close(errPipe[0]); close(errPipe[1]);
        NSLog(@"[OCM] become_new_init_child failed: %d", err);
        return -1;
    }
    struct task *task = current;

    // stdin = /dev/null
    {
        struct fd *fd = adhoc_fd_create(&realfs_fdops);
        if (fd) { fd->real_fd = open("/dev/null", O_RDONLY); task->files->files[0] = fd; }
    }
    {
        struct fd *fd = adhoc_fd_create(&realfs_fdops);
        if (fd) { fd->real_fd = dup(outPipe[1]); task->files->files[1] = fd; }
    }
    {
        struct fd *fd = adhoc_fd_create(&realfs_fdops);
        if (fd) { fd->real_fd = dup(errPipe[1]); task->files->files[2] = fd; }
    }

    close(outPipe[1]);
    close(errPipe[1]);

    if (cwd.length > 0) {
        struct fd *pwd = generic_open(cwd.UTF8String, O_RDONLY_, 0);
        if (!IS_ERR(pwd)) fs_chdir(task->fs, pwd);
    }

    NSMutableData *argvBuf = [NSMutableData data];
    size_t argc = 0;
    {
        const char *s = executable.UTF8String;
        [argvBuf appendBytes:s length:strlen(s) + 1]; argc++;
    }
    for (NSString *a in arguments) {
        const char *s = a.UTF8String;
        [argvBuf appendBytes:s length:strlen(s) + 1]; argc++;
    }
    [argvBuf appendBytes:"" length:1];

    NSMutableData *envpBuf = [NSMutableData data];
    ocm_fill_default_env(envpBuf);
    for (NSString *key in env) {
        NSString *entry = [NSString stringWithFormat:@"%@=%@", key, env[key]];
        const char *s = entry.UTF8String;
        [envpBuf appendBytes:s length:strlen(s) + 1];
    }
    [envpBuf appendBytes:"" length:1];

    err = do_execve(executable.UTF8String, argc, argvBuf.bytes, envpBuf.bytes);
    if (err < 0) {
        [_spawnLock unlock];
        current = saved;
        close(outPipe[0]); close(errPipe[0]);
        NSLog(@"[OCM] do_execve failed: %d (%@)", err, executable);
        OCMExecResult *r = [OCMExecResult new];
        r.exitCode = err;
        r.stderrText = [NSString stringWithFormat:@"exec failed: %d", err];
        if (done) dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
        return err;
    }

    ctx->guestPid = task->pid;
    task_start(task);
    current = saved;
    [_spawnLock unlock];

    [_activeLock lock];
    _active[@(ctx->guestPid)] = ctx;
    [_activeLock unlock];

    [self startReaderFd:ctx->outFd ctx:ctx isErr:NO];
    [self startReaderFd:ctx->errFd ctx:ctx isErr:YES];

    if (timeout > 0) {
        __weak OCMShellKernel *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)),
                       dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (atomic_load(&ctx->finished)) return;
            ctx.timedOut = YES;
            [weakSelf killPidGroupInternal:ctx->guestPid];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                if (atomic_load(&ctx->finished)) return;
                atomic_store(&ctx->exited, 1);
                atomic_store(&ctx->readersDone, 2);
                [weakSelf tryFinishCtx:ctx];
            });
        });
    }

    return ctx->guestPid;
}

- (void)startReaderFd:(int)fd ctx:(OCMExecCtx *)ctx isErr:(BOOL)isErr {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableData *pending = [NSMutableData data];
        char buf[4096];
        NSTimeInterval lastData = [NSDate timeIntervalSinceReferenceDate];
        for (;;) {
            if (atomic_load(&ctx->finished)) break;
            struct pollfd p = { .fd = fd, .events = POLLIN };
            int pr = poll(&p, 1, 100);
            if (pr > 0) {
                ssize_t n = read(fd, buf, sizeof buf);
                if (n > 0) {
                    [pending appendBytes:buf length:(NSUInteger)n];
                    lastData = [NSDate timeIntervalSinceReferenceDate];

                    NSUInteger start = 0;
                    const uint8_t *bytes = pending.bytes;
                    NSUInteger len = pending.length;
                    for (NSUInteger i = 0; i < len; i++) {
                        if (bytes[i] != '\n') continue;
                        NSData *lineData = [pending subdataWithRange:NSMakeRange(start, i - start)];
                        NSString *s = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
                        if (s == nil) s = [[NSString alloc] initWithData:lineData encoding:NSISOLatin1StringEncoding];
                        if (s == nil) s = @"";
                        if ([s hasSuffix:@"\r"]) s = [s substringToIndex:s.length - 1];
                        if (isErr) { [ctx.errText appendString:s]; [ctx.errText appendString:@"\n"]; }
                        else { [ctx.outText appendString:s]; [ctx.outText appendString:@"\n"]; }
                        OCMLineCallback cb = ctx.line;
                        if (cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(s, isErr); });
                        start = i + 1;
                    }
                    if (start > 0) {
                        [pending replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
                    }
                } else if (n == 0) {
                    break;
                } else if (errno != EAGAIN && errno != EINTR) {
                    break;
                }
            } else {
                // No data for a while. If the process has exited and the pipe
                // is idle for over a second (a grandchild is holding it open),
                // stop waiting for EOF.
                if (atomic_load(&ctx->exited) &&
                    ([NSDate timeIntervalSinceReferenceDate] - lastData) > 1.0) {
                    break;
                }
            }
        }

        if (pending.length > 0) {
            NSString *s = [[NSString alloc] initWithData:pending encoding:NSUTF8StringEncoding];
            if (s == nil) s = [[NSString alloc] initWithData:pending encoding:NSISOLatin1StringEncoding];
            if (s == nil) s = @"";
            if (isErr) [ctx.errText appendString:s];
            else [ctx.outText appendString:s];
            OCMLineCallback cb = ctx.line;
            if (cb && s.length) dispatch_async(dispatch_get_main_queue(), ^{ cb(s, isErr); });
        }
        close(fd);
        if (isErr) ctx->errFd = -1; else ctx->outFd = -1;
        atomic_fetch_add(&ctx->readersDone, 1);
        [self tryFinishCtx:ctx];
    });
}

- (int)runCommand:(NSString *)command
              cwd:(NSString *)cwd
              env:(NSDictionary<NSString *, NSString *> *)env
          timeout:(NSTimeInterval)timeout
     lineCallback:(OCMLineCallback)line
       completion:(OCMExecCompletion)done {
    return [self spawnExecutable:@"/bin/sh"
                       arguments:@[@"-c", command ?: @""]
                             cwd:cwd
                             env:env
                         timeout:timeout
                    lineCallback:line
                      completion:done];
}

- (int)runExecutable:(NSString *)executable
           arguments:(NSArray<NSString *> *)arguments
                 cwd:(NSString *)cwd
                 env:(NSDictionary<NSString *, NSString *> *)env
             timeout:(NSTimeInterval)timeout
        lineCallback:(OCMLineCallback)line
          completion:(OCMExecCompletion)done {
    return [self spawnExecutable:executable
                       arguments:arguments ?: @[]
                             cwd:cwd
                             env:env
                         timeout:timeout
                    lineCallback:line
                      completion:done];
}

#pragma mark Kill

- (BOOL)killPid:(int)pid {
    if (pid <= 1) return NO;
    struct siginfo_ info = SIGINFO_NIL;
    BOOL ok = NO;
    lock(&pids_lock);
    struct task *t = pid_get_task((dword_t)pid);
    if (t) { send_signal(t, SIGKILL_, info); ok = YES; }
    unlock(&pids_lock);
    return ok;
}

static void ocm_kill_tree_locked(struct task *t, int depth) {
    if (t == NULL || depth > 48) return;
    struct siginfo_ info = SIGINFO_NIL;
    struct task *child;
    struct task *tmp;
    list_for_each_entry_safe(&t->children, child, tmp, siblings) {
        ocm_kill_tree_locked(child, depth + 1);
    }
    if (t->pid > 1) {
        send_signal(t, SIGKILL_, info);
        if (t->group != NULL) {
            struct task *it;
            list_for_each_entry(&t->group->threads, it, group_links) {
                if (it != NULL && it->pid > 1) send_signal(it, SIGKILL_, info);
            }
        }
    }
}

- (void)killPidGroupInternal:(int)pid {
    if (pid <= 1) return;
    lock(&pids_lock);
    struct task *t = pid_get_task((dword_t)pid);
    ocm_kill_tree_locked(t, 0);
    unlock(&pids_lock);
}

- (BOOL)killPidGroup:(int)pid {
    if (pid <= 1) return NO;
    [self killPidGroupInternal:pid];
    return YES;
}

#pragma mark Console PTY

- (int)startConsoleWithColumns:(int)columns rows:(int)rows {
    if (!_booted) return -1;

    [_spawnLock lock];
    struct task *saved = current;
    int err = become_new_init_child();
    if (err < 0) {
        [_spawnLock unlock];
        current = saved;
        return err;
    }
    struct tty *tty = pty_open_fake(&ocm_pty_driver);
    if (IS_ERR(tty)) {
        [_spawnLock unlock];
        current = saved;
        return -2;
    }
    struct winsize_ ws = { .row = (word_t)rows, .col = (word_t)columns, .xpixel = 0, .ypixel = 0 };
    tty_set_winsize(tty, ws);

    char slave[64];
    snprintf(slave, sizeof slave, "/dev/pts/%d", tty->num);
    err = create_stdio(slave, TTY_PSEUDO_SLAVE_MAJOR, tty->num);
    if (err < 0) {
        [_spawnLock unlock];
        current = saved;
        return err;
    }

    NSMutableData *argv_ = [NSMutableData data];
    const char *args[] = { "/bin/sh", "-l", NULL };
    for (int i = 0; args[i] != NULL; i++) {
        [argv_ appendBytes:args[i] length:strlen(args[i]) + 1];
    }

    NSMutableData *envp_ = [NSMutableData data];
    ocm_fill_default_env(envp_);
    [envp_ appendBytes:"" length:1];

    err = do_execve("/bin/sh", 2, argv_.bytes, envp_.bytes);
    if (err < 0) {
        [_spawnLock unlock];
        current = saved;
        return err;
    }
    struct task *task = current;
    int pid = (int)task->pid;
    task_start(task);

    _consoleTTY = tty;
    _consolePid = pid;
    current = saved;
    [_spawnLock unlock];

    return pid;
}

- (void)consoleInput:(NSData *)data {
    if (_consoleTTY != NULL && data.length > 0) {
        tty_input(_consoleTTY, data.bytes, data.length, false);
    }
}

- (void)setConsoleSize:(int)columns rows:(int)rows {
    if (_consoleTTY == NULL) return;
    struct winsize_ ws = { .row = (word_t)rows, .col = (word_t)columns, .xpixel = 0, .ypixel = 0 };
    tty_set_winsize(_consoleTTY, ws);
}

- (BOOL)killConsole {
    if (_consolePid > 1) {
        [self killPid:_consolePid];
        _consolePid = 0;
        _consoleTTY = NULL;
        return YES;
    }
    return NO;
}

#pragma mark Rootfs helpers

- (NSString *)hostPathForGuestPath:(NSString *)guestPath {
    NSString *clean = guestPath;
    while ([clean hasPrefix:@"/"]) clean = [clean substringFromIndex:1];
    return [_dataPath stringByAppendingPathComponent:clean];
}

- (int)bindMountLinuxPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath {
    return fakefs_bind_mount(linuxPath.UTF8String, hostPath.UTF8String, false);
}

@end
