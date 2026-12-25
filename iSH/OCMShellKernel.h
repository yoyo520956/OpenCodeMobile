//
//  OCMShellKernel.h
//  OpenCode Mobile — embedded iSH (ARM64 Linux guest) bridge.
//
//  Boots the iSH kernel in-process, mounts the bundled Alpine rootfs (fakefs),
//  spawns guest processes either as non-interactive pipes (for the AI agent's
//  tools) or on a PTY (for the built-in terminal tab).
//
//  Adapted from OpenMinis' iSH integration (GPL-3.0) and the iSH upstream
//  CLI start-up path (xX_main_Xx.h).
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCMExecResult : NSObject
@property (nonatomic) int exitCode;
@property (nonatomic) int pid;
@property (nonatomic, copy) NSString *stdoutText;
@property (nonatomic, copy) NSString *stderrText;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) BOOL timedOut;
@end

typedef void (^OCMLineCallback)(NSString *line, BOOL isStderr);
typedef void (^OCMExecCompletion)(OCMExecResult *result);

@interface OCMShellKernel : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL booted;
/// Host path of the fakefs rootfs dir (contains data/ and meta.db)
@property (nonatomic, copy, readonly) NSString *rootfsPath;

/// Boot the kernel. rootfsPath = .../alpine-rootfs (the dir holding data/ and meta.db).
- (int)bootWithRootfsPath:(NSString *)rootfsPath;

/// Run `/bin/sh -c command` with piped stdio, line callbacks and completion.
- (int)runCommand:(NSString *)command
              cwd:(nullable NSString *)cwd
              env:(nullable NSDictionary<NSString *, NSString *> *)env
          timeout:(NSTimeInterval)timeout
     lineCallback:(nullable OCMLineCallback)line
       completion:(OCMExecCompletion)done;

/// Run an executable directly with piped stdio.
- (int)runExecutable:(NSString *)executable
           arguments:(nullable NSArray<NSString *> *)arguments
                 cwd:(nullable NSString *)cwd
                 env:(nullable NSDictionary<NSString *, NSString *> *)env
           timeout:(NSTimeInterval)timeout
        lineCallback:(nullable OCMLineCallback)line
          completion:(OCMExecCompletion)done;

- (BOOL)killPid:(int)pid;
- (BOOL)killPidGroup:(int)pid;

#pragma mark - Interactive PTY console

@property (nonatomic, copy, nullable) void (^consoleOutput)(NSData *data);

/// Starts /bin/sh on a fresh PTY. Returns guest pid (>0) or negative error.
- (int)startConsoleWithColumns:(int)columns rows:(int)rows;
- (void)consoleInput:(NSData *)data;
- (void)setConsoleSize:(int)columns rows:(int)rows;
- (BOOL)killConsole;

#pragma mark - Rootfs helpers (called on host thread, kernel not required)

/// Returns the host dir that backs a guest path (…/alpine-rootfs/data/<path>).
- (NSString *)hostPathForGuestPath:(NSString *)guestPath;

/// Bind-mount a host directory into the guest at linuxPath (e.g. /var/ocm/workspace).
- (int)bindMountLinuxPath:(NSString *)linuxPath toHostPath:(NSString *)hostPath;

@end

NS_ASSUME_NONNULL_END
