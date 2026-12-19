#ifndef SYM_WORKSPACE_DELETE_H
#define SYM_WORKSPACE_DELETE_H

#ifdef _WIN32
#include <windows.h>

/* Keep the entry in place while its caller enumerates a real directory.
 * Reparse points are opened themselves and must always be treated as leaves. */
static void *sym_workspace_open(const void *path, int *kind, int *error) {
    BY_HANDLE_FILE_INFORMATION info;
    HANDLE handle;
    DWORD status;

    *error = 0;
    *kind = 0;
    handle = CreateFileW((LPCWSTR)path, FILE_READ_ATTRIBUTES | DELETE,
                         FILE_SHARE_READ, NULL, OPEN_EXISTING,
                         FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    if (handle == INVALID_HANDLE_VALUE) {
        status = GetLastError();
        if (status != ERROR_FILE_NOT_FOUND && status != ERROR_PATH_NOT_FOUND) {
            *error = (int)status;
        }
        return NULL;
    }

    if (!GetFileInformationByHandle(handle, &info)) {
        *error = (int)GetLastError();
        CloseHandle(handle);
        return NULL;
    }
    if (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
        *kind = 2;
    } else if (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
        *kind = 1;
    }
    return handle;
}

/* Set disposition on the pinned entry. Ignoring the read-only attribute for
 * this unlink preserves attributes on other hard links to the same Git object.
 * EiffelStudio's default target headers predate FileDispositionInfoEx. */
static int sym_workspace_delete_open(void *handle) {
    typedef BOOL (WINAPI *set_file_info_fn)(HANDLE, int, LPVOID, DWORD);
    enum { basic_disposition = 4, extended_disposition = 21 };
    const DWORD delete_flag = 0x01, posix_semantics = 0x02, ignore_readonly = 0x10;
    DWORD flags = delete_flag | posix_semantics | ignore_readonly;
    BOOLEAN delete_file = TRUE;
    DWORD status;
    set_file_info_fn set_file_info = (set_file_info_fn)GetProcAddress(
        GetModuleHandleW(L"kernel32.dll"), "SetFileInformationByHandle");

    if (set_file_info == NULL) {
        return ERROR_CALL_NOT_IMPLEMENTED;
    }
    if (set_file_info((HANDLE)handle, extended_disposition, &flags, sizeof(flags))) {
        return 0;
    }
    status = GetLastError();
    if (status != ERROR_INVALID_PARAMETER && status != ERROR_NOT_SUPPORTED &&
        status != ERROR_INVALID_FUNCTION && status != ERROR_CALL_NOT_IMPLEMENTED) {
        return (int)status;
    }
    if (!set_file_info((HANDLE)handle, basic_disposition, &delete_file, sizeof(delete_file))) {
        return (int)GetLastError();
    }
    return 0;
}

static void sym_workspace_close(void *handle) {
    CloseHandle((HANDLE)handle);
}
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

/* Descendants are looked up relative to a pinned directory. Never resolve a
 * previously inspected directory by pathname again to enumerate its children. */
static DIR *sym_workspace_open(DIR *parent, const char *name, int *exists, int *error) {
    int base = parent ? dirfd(parent) : AT_FDCWD;
    struct stat before, opened;
    DIR *dir;
    int fd;

    *error = *exists = 0;
    if (fstatat(base, name, &before, AT_SYMLINK_NOFOLLOW) != 0) {
        if (errno != ENOENT) *error = errno;
        return NULL;
    }
    *exists = 1;
    if (!S_ISDIR(before.st_mode)) return NULL;
    fd = openat(base, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        *error = errno;
        return NULL;
    }
    if (fstat(fd, &opened) != 0) {
        *error = errno;
    } else if (before.st_dev != opened.st_dev || before.st_ino != opened.st_ino) {
        *error = ESTALE;
    } else {
        dir = fdopendir(fd);
        if (dir) return dir;
        *error = errno;
    }
    close(fd);
    return NULL;
}

static char *sym_workspace_next(DIR *dir, int *error) {
    struct dirent *entry;
    errno = 0;
    entry = readdir(dir);
    if (!entry) *error = errno;
    return entry ? entry->d_name : NULL;
}

static int sym_workspace_delete_open(DIR *parent, const char *name, DIR *dir) {
    int base = parent ? dirfd(parent) : AT_FDCWD;
    struct stat opened, current;
    if (dir) {
        if (fstat(dirfd(dir), &opened) != 0 ||
            fstatat(base, name, &current, AT_SYMLINK_NOFOLLOW) != 0) return errno;
        if (opened.st_dev != current.st_dev || opened.st_ino != current.st_ino) return ESTALE;
    }
    return unlinkat(base, name, dir ? AT_REMOVEDIR : 0) == 0 || errno == ENOENT ? 0 : errno;
}
#endif

#endif
