/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 jumpstarter contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * OpenShell sandbox workaround: the sandbox denies even a no-op
 * setuid(getuid()) / setgid(getgid()) with EPERM. GNU make (Fedora/Debian
 * builds) launches recipe programs with posix_spawn and sets
 * POSIX_SPAWN_RESETIDS, so glibc's spawn child performs that id reset before
 * exec and every recipe fails with "make: <program>: Operation not permitted".
 *
 * The spawned process already runs as the sandbox uid/gid, so clearing
 * POSIX_SPAWN_RESETIDS grants nothing; it only avoids the denied no-op call.
 * This is a workaround for the runtime gap, not a security boundary change.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <spawn.h>

typedef int (*spawn_fn)(pid_t *, const char *, const posix_spawn_file_actions_t *,
                        const posix_spawnattr_t *, char *const[], char *const[]);

/* Clear RESETIDS around the real call, restoring the caller's attribute. */
static short without_resetids(const posix_spawnattr_t *attr)
{
	short flags = 0;

	if (attr == NULL || posix_spawnattr_getflags(attr, &flags) != 0)
		return -1;
	if ((flags & POSIX_SPAWN_RESETIDS) == 0)
		return -1;
	if (posix_spawnattr_setflags((posix_spawnattr_t *)attr,
				     flags & (short)~POSIX_SPAWN_RESETIDS) != 0)
		return -1;
	return flags;
}

static void restore_flags(const posix_spawnattr_t *attr, short flags)
{
	if (flags >= 0)
		posix_spawnattr_setflags((posix_spawnattr_t *)attr, flags);
}

int posix_spawn(pid_t *pid, const char *path,
		const posix_spawn_file_actions_t *file_actions,
		const posix_spawnattr_t *attrp, char *const argv[],
		char *const envp[])
{
	static spawn_fn real;
	short saved;
	int rc;

	if (real == NULL)
		real = (spawn_fn)dlsym(RTLD_NEXT, "posix_spawn");
	if (real == NULL)
		return ENOSYS;

	saved = without_resetids(attrp);
	rc = real(pid, path, file_actions, attrp, argv, envp);
	restore_flags(attrp, saved);
	return rc;
}

int posix_spawnp(pid_t *pid, const char *file,
		 const posix_spawn_file_actions_t *file_actions,
		 const posix_spawnattr_t *attrp, char *const argv[],
		 char *const envp[])
{
	static spawn_fn real;
	short saved;
	int rc;

	if (real == NULL)
		real = (spawn_fn)dlsym(RTLD_NEXT, "posix_spawnp");
	if (real == NULL)
		return ENOSYS;

	saved = without_resetids(attrp);
	rc = real(pid, file, file_actions, attrp, argv, envp);
	restore_flags(attrp, saved);
	return rc;
}
