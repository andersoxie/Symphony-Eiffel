#ifndef SYM_LINUX_SPAWN_H
#define SYM_LINUX_SPAWN_H

#ifdef __linux__
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <unistd.h>

/* Generated Eiffel C may include system headers before this header. */
#ifndef __USE_GNU
extern int posix_spawn_file_actions_addclosefrom_np(posix_spawn_file_actions_t *, int);
#endif
extern char **environ;

/* All argv/envp entries and descriptors are borrowed until this call returns.
 * A NULL envp inherits the environment; -1 inherits a standard descriptor.
 * Return the child's PID, or -1 with errno set and no child to reap. */
static int sym_linux_spawn(char *const argv[], char *const envp[],
                           int input_fd, int output_fd, int error_fd, int new_group) {
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    int sources[3] = {input_fd, output_fd, error_fd};
    int duplicates[3] = {-1, -1, -1};
    pid_t pid;
    int error, i;

    if (argv == NULL || argv[0] == NULL) {
        errno = EINVAL;
        return -1;
    }
    for (i = 0; i < 3; ++i) {
        if (sources[i] != -1 && fcntl(sources[i], F_GETFD) == -1) {
            return -1;
        }
    }

    error = posix_spawn_file_actions_init(&actions);
    if (error != 0) {
        errno = error;
        return -1;
    }
    error = posix_spawnattr_init(&attributes);
    if (error != 0) {
        goto destroy_actions;
    }
    for (i = 0; i < 3; ++i) {
        int source = sources[i];
        if (source == -1) {
            continue;
        }
        /* Preserve a standard descriptor that an earlier dup2 may replace. */
        if (source < i) {
            duplicates[i] = fcntl(source, F_DUPFD_CLOEXEC, 3);
            if (duplicates[i] == -1) {
                error = errno;
                goto cleanup;
            }
            source = duplicates[i];
        }
        error = posix_spawn_file_actions_adddup2(&actions, source, i);
        if (error != 0) {
            goto cleanup;
        }
    }
    /* Close other workers' pipes too. glibc 2.34+ applies this in the child
     * after the redirects, without taking a snapshot of the parent's fds. */
    error = posix_spawn_file_actions_addclosefrom_np(&actions, 3);
    if (error != 0) {
        goto cleanup;
    }
    if (new_group) {
        error = posix_spawnattr_setpgroup(&attributes, 0);
        if (error != 0) {
            goto cleanup;
        }
        error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP);
        if (error != 0) {
            goto cleanup;
        }
    }
    error = posix_spawn(&pid, argv[0], &actions, &attributes, argv,
                        envp != NULL ? envp : environ);

cleanup:
    for (i = 0; i < 3; ++i) {
        if (duplicates[i] != -1) {
            close(duplicates[i]);
        }
    }
    posix_spawnattr_destroy(&attributes);
destroy_actions:
    posix_spawn_file_actions_destroy(&actions);
    if (error != 0) {
        errno = error;
        return -1;
    }
    return (int)pid;
}
#endif
#endif
