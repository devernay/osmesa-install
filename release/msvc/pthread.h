/* Minimal pthread subset for building osdemo/osmesa_mt_test.c with MSVC (release/windows-msvc-build.sh
 * tests only: it is not part of the archives). */
#ifndef OSMESA_INSTALL_MSVC_PTHREAD_H
#define OSMESA_INSTALL_MSVC_PTHREAD_H
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN 1
#endif
#include <windows.h>
#include <stdlib.h>

typedef HANDLE pthread_t;
typedef SRWLOCK pthread_mutex_t;
#define PTHREAD_MUTEX_INITIALIZER SRWLOCK_INIT

static inline int pthread_mutex_lock(pthread_mutex_t *m) { AcquireSRWLockExclusive(m); return 0; }
static inline int pthread_mutex_unlock(pthread_mutex_t *m) { ReleaseSRWLockExclusive(m); return 0; }

typedef struct { void *(*f)(void *); void *a; } pthread_shim_start_;
static DWORD WINAPI pthread_shim_tramp_(LPVOID p)
{
    pthread_shim_start_ s = *(pthread_shim_start_ *)p;
    free(p);
    s.f(s.a);
    return 0;
}
static inline int pthread_create(pthread_t *t, const void *attr, void *(*f)(void *), void *a)
{
    pthread_shim_start_ *s = (pthread_shim_start_ *)malloc(sizeof *s);
    (void)attr;
    if (!s)
        return -1;
    s->f = f;
    s->a = a;
    *t = CreateThread(NULL, 0, pthread_shim_tramp_, s, 0, NULL);
    if (!*t) {
        free(s); /* the thread never ran, so the trampoline did not free it */
        return -1;
    }
    return 0;
}
static inline int pthread_join(pthread_t t, void **r)
{
    WaitForSingleObject(t, INFINITE);
    CloseHandle(t);
    if (r)
        *r = NULL;
    return 0;
}
#endif
