/* Freestanding Linux thread/mutex primitive for Zenith (x86-64).
   Raw syscalls only: clone(56), futex(202), mmap(9), munmap(11), gettid(186),
   exit(60), sched_yield(24). No libc, no TLS, no red zone (compiled with
   -mno-red-zone), position-independent: every internal reference is
   RIP-relative, so the flat image links at VMA 0 and runs at any base.

   Entry: zthr_entry(op, a1, a2, a3, a4, a5)  (SysV args, result in rax)
     op 1: thread_spawn(fn, arg)   -> handle > 0 | <0 error (-errno)
     op 2: thread_join(handle)     -> 0 | <0 error
     op 3: thread_sleep(ms)        -> 0
     op 4: thread_id()             -> tid of the calling thread
     op 5: thread_yield()          -> 0
     op 6: mutex_lock(m)           -> 0      (m: 8-byte zeroed storage, caller's)
     op 7: mutex_unlock(m)         -> 0
     op 8: mutex_trylock(m)        -> 0 locked | 1 already locked
     op 9: thread_count()          -> number of live spawned threads
     op 10: thread_alive(handle)   -> 1 running | 0 finished | <0 bad handle

   Handles are 1-based slot indexes into a fixed table (ZTHR_MAX threads).
   Each spawn mmaps a 1 MiB stack; join waits on a futex flag, munmaps the
   stack and releases the slot. The child starts in zthr_child_main (see
   tools/zthr.s: the clone trampoline passes the slot index on the new
   stack), records its tid, runs the user function and flips the flag.

   Errors follow the Linux raw-syscall convention and are returned as
   -errno (never a positive errno, no libc-style errno global):
     -9  EBADF   bad handle / handle already being joined / free slot
     -11 EAGAIN  slot table full
     -14 EFAULT  null mutex pointer
     -22 EINVAL  unknown op or wrong argc
   mutex_trylock returns 1 (not an error) when the mutex is already held.

   Concurrency: the slot table is claim-locked per slot with an atomic
   CAS on g_state[i] (0 free -> 1 running -> 2 joining -> 0), so parallel
   spawn/join from several threads cannot race for one slot; g_live is a
   relaxed atomic counter. Futex words (g_tid, g_done, mutex) are 32-bit
   `int` as the futex syscall requires — on x86-64 LE a long holding 0/1
   happens to work, but formally futex operates on a uint32_t. */
#include <stddef.h>

#define ZTHR_MAX      64
#define ZTHR_STACK    (1 << 20)     /* 1 MiB per thread */
#define ZTHR_STACK_GUARD 4096

#define SYS_READ      0
#define SYS_WRITE     1
#define SYS_CLOSE     3
#define SYS_MMAP      9
#define SYS_MUNMAP    11
#define SYS_CLONE     56
#define SYS_EXIT      60
#define SYS_WAIT4     61
#define SYS_SCHED_YIELD 24
#define SYS_FUTEX     202
#define SYS_GETTID    186
#define SYS_CLOCK_GETTIME 228

#define CLONE_VM      0x00000100
#define CLONE_FS      0x00000200
#define CLONE_FILES   0x00000400
#define CLONE_SIGHAND 0x00000800
#define CLONE_THREAD  0x00010000
#define CLONE_SYSVSEM 0x00040000
#define CLONE_PARENT_SETTID 0x00100000
#define CLONE_CHILD_CLEARTID 0x00200000

/* CHILD_CLEARTID НАМЕРЕННО опущен: его put_user(0) затирал бы g_tid[i] —
   тот же адрес, что и PARENT_SETTID. Если дочерний поток успевал
   завершиться до чтения g_tid[i] родителем, parent видел 0 и висел в
   `while (g_tid[i] == 0) futex_wait(&g_tid[i], 0)` навсегда. Публикация
   tid (PARENT_SETTID + запись в child_main) делается один раз и больше не
   обнуляется; завершение отслеживает g_done, его join и так ждёт. */
#define CLONE_FLAGS   (CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND | \
                       CLONE_THREAD | CLONE_SYSVSEM | CLONE_PARENT_SETTID | \
                       CLONE_CHILD_CLEARTID)

#define FUTEX_WAIT    0
#define FUTEX_WAKE    1
#define FUTEX_PRIVATE_FLAG 128

#define PROT_READ     1
#define PROT_WRITE    2
#define MAP_PRIVATE   0x02
#define MAP_ANONYMOUS 0x20

#define O_ERROR       (-1)

typedef long (*zthr_fn)(long);

/* ---- slot table (lives in .bss, emitted into the writable .text image) ----
   g_state/g_tid/g_done/g_live — volatile int: futex-слова обязаны быть
   32-битными, g_state читается/пишется только атомарами (CAS). */
static zthr_fn   g_fn[ZTHR_MAX];
static long      g_arg[ZTHR_MAX];
static volatile int g_tid[ZTHR_MAX];   /* tid of the running thread, 0 = none   */
static volatile int g_done[ZTHR_MAX];  /* 0 running / 1 finished (futex word)   */
static volatile int g_exit[ZTHR_MAX];  /* CHILD_CLEARTID: 1 alive / 0 gone      */
static volatile int g_state[ZTHR_MAX]; /* 0 free / 1 running / 2 joining        */
static void     *g_stack[ZTHR_MAX];
static volatile int g_live;            /* live (spawned, not yet joined) count  */

/* ---- raw syscall helpers ---- */
static long sys1(long n, long a1)
{
    long r;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(n), "D"(a1)
                     : "rcx", "r11", "memory");
    return r;
}

static long sys2(long n, long a1, long a2)
{
    long r;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(n), "D"(a1), "S"(a2)
                     : "rcx", "r11", "memory");
    return r;
}

static long sys3(long n, long a1, long a2, long a3)
{
    long r;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(n), "D"(a1), "S"(a2), "d"(a3)
                     : "rcx", "r11", "memory");
    return r;
}

static long sys6(long n, long a1, long a2, long a3, long a4, long a5, long a6)
{
    long r;
    register long r10 __asm__("r10") = a4;
    register long r8  __asm__("r8")  = a5;
    register long r9  __asm__("r9")  = a6;
    __asm__ volatile("syscall"
                     : "=a"(r)
                     : "a"(n), "D"(a1), "S"(a2), "d"(a3), "r"(r10), "r"(r8), "r"(r9)
                     : "rcx", "r11", "memory");
    return r;
}

/* futex-слова обязаны быть 32-битными (uint32_t по контракту syscall'а):
   на x86-64 LE long со значениями 0/1 формально работает, но это не
   гарантия. Поэтому все futex-адреса — volatile int *. */
static long futex_wait(volatile int *addr, int val)
{
    return sys6(SYS_FUTEX, (long)addr, FUTEX_WAIT | FUTEX_PRIVATE_FLAG,
                val, 0, 0, 0);
}

static long futex_wake(volatile int *addr, int n)
{
    return sys6(SYS_FUTEX, (long)addr, FUTEX_WAKE | FUTEX_PRIVATE_FLAG,
                n, 0, 0, 0);
}

/* Ожидание с таймаутом (мс). Нужно для g_exit: ядро при выходе потока
   пишет 0 в CHILD_CLEARTID-слово, но (проверено экспериментально) НЕ делает
   futex-wake на этом слове — бессрочный futex_wait завис бы навсегда. */
static long futex_wait_ms(volatile int *addr, int val, long ms)
{
    struct { long sec; long nsec; } tv;
    tv.sec = ms / 1000;
    tv.nsec = (ms % 1000) * 1000000;
    return sys6(SYS_FUTEX, (long)addr, FUTEX_WAIT | FUTEX_PRIVATE_FLAG,
                val, (long)&tv, 0, 0);
}

static long now_ms(void)
{
    struct { long sec; long nsec; } ts;
    sys3(SYS_CLOCK_GETTIME, 1 /* CLOCK_MONOTONIC */, (long)&ts, 0);
    return ts.sec * 1000 + ts.nsec / 1000000;
}

/* ---- child body: runs on the fresh stack with the slot index as argument -- */
long zthr_child_main(long slot)
{
    long i = slot;
    long rc;
    /* g_tid[i] уже заполнен ядром через CLONE_PARENT_SETTID до возврата
       clone родителю — здесь его не трогаем (убирает гонку двух записей). */
    rc = g_fn[i](g_arg[i]);
    (void)rc;
    g_done[i] = 1;
    futex_wake(&g_done[i], 1);
    /* Дальше trampoline делает exit(0): ядро увидит CLONE_CHILD_CLEARTID
       на g_exit[i], запишет туда 0 и разбудит futex — join после этого
       безопасно munmap'ает стек (ребёнок уже покинул свой стек). */
    return 0;
}

/* tools/zthr.s: clone trampoline — SysV args, child enters here.
   parent_tid/child_tid — 32-битные адреса: ядро пишет int (tid / 0). */
extern long zthr_clone(long flags, void *stack_top, volatile int *parent_tid,
                       volatile int *child_tid, long tls, zthr_fn fn, long arg);

long zthr_entry(long op, long a1, long a2, long a3, long a4, long a5)
{
    long i;
    (void)a3; (void)a4; (void)a5;

    if (op == 1) {                       /* spawn */
        void *stack;
        long handle = 0;
        /* Атомарный захват слота (CAS 0 -> 1): параллельные spawn из
           нескольких потоков не могут взять один слот, а join (1 -> 2)
           не пересечётся с выбором. */
        for (i = 0; i < ZTHR_MAX; i++) {
            int expect = 0;
            if (__atomic_compare_exchange_n(&g_state[i], &expect, 1, 0,
                                            __ATOMIC_ACQUIRE,
                                            __ATOMIC_RELAXED)) {
                handle = i + 1;
                break;
            }
        }
        if (handle == 0) return -11;     /* EAGAIN: table full */
        i = handle - 1;
        stack = (void *)sys6(SYS_MMAP, 0, ZTHR_STACK,
                             PROT_READ | PROT_WRITE,
                             MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if ((long)stack < 0 && (long)stack > -4096) {
            __atomic_store_n(&g_state[i], 0, __ATOMIC_RELEASE);
            return (long)stack;          /* -errno */
        }
        g_fn[i] = (zthr_fn)a1;
        g_arg[i] = a2;
        g_done[i] = 0;
        g_exit[i] = 1;                   /* CHILD_CLEARTID: 0 = child gone */
        g_stack[i] = stack;
        {
            /* parent_tid -> &g_tid[i] (ядро пишет tid до возврата),
               child_tid  -> &g_exit[i] (обнуление + futex-wake на выходе). */
            long tid = zthr_clone(CLONE_FLAGS,
                                  (char *)stack + ZTHR_STACK - ZTHR_STACK_GUARD,
                                  &g_tid[i], &g_exit[i], 0,
                                  zthr_child_main, i);
            if (tid < 0) {               /* clone failed: roll back */
                g_stack[i] = 0;
                g_fn[i] = 0;
                sys2(SYS_MUNMAP, (long)stack, ZTHR_STACK);
                __atomic_store_n(&g_state[i], 0, __ATOMIC_RELEASE);
                return tid;              /* -errno */
            }
        }
        /* CLONE_PARENT_SETTID пишет tid в &g_tid[i] ДО возврата clone
           (man clone), поэтому после syscall запись уже видна — ждать и
           futex_wake'ить здесь больше незачем (старый цикл зависал бы,
           если бы wake никто не прислал). */
        __atomic_add_fetch(&g_live, 1, __ATOMIC_RELAXED);
        return handle;
    }

    if (op == 2) {                       /* join */
        int expect;
        if (a1 < 1 || a1 > ZTHR_MAX) return -9;      /* EBADF */
        i = a1 - 1;
        /* CAS 1 -> 2: второй concurrent join того же handle получает -9
           вместо двойного munmap одного стека. */
        expect = 1;
        if (!__atomic_compare_exchange_n(&g_state[i], &expect, 2, 0,
                                         __ATOMIC_ACQUIRE,
                                         __ATOMIC_RELAXED))
            return -9;                   /* free / already being joined */
        while (g_done[i] == 0) futex_wait(&g_done[i], 0);
        /* g_done=1 не означает, что ребёнок уже покинул стек: ждём
           CHILD_CLEARTID-слово (ядро пишет 0 при выходе потока, но wake
           не делает — поэтому опрос с таймаутом), и только потом отдаём
           стек в munmap. */
        while (g_exit[i] != 0) futex_wait_ms(&g_exit[i], 1, 10);
        sys2(SYS_MUNMAP, (long)g_stack[i], ZTHR_STACK);
        g_stack[i] = 0;
        g_fn[i] = 0;
        g_arg[i] = 0;
        g_tid[i] = 0;
        g_done[i] = 0;
        g_exit[i] = 1;
        __atomic_store_n(&g_state[i], 0, __ATOMIC_RELEASE);
        __atomic_sub_fetch(&g_live, 1, __ATOMIC_RELAXED);
        return 0;
    }

    if (op == 3) {                       /* sleep(ms) — interruptible, coarse */
        long end = now_ms() + a1;
        long left;
        for (;;) {
            long cur = now_ms();
            if (cur >= end) break;
            left = end - cur;
            if (left > 50) left = 50;
            /* nanosleep (syscall 35) chunk */
            {
                struct { long sec; long nsec; } ts;
                ts.sec = left / 1000;
                ts.nsec = (left % 1000) * 1000000;
                sys2(35, (long)&ts, 0);   /* nanosleep(req, rem) */
            }
        }
        return 0;
    }

    if (op == 4) return sys1(SYS_GETTID, 0);          /* thread_id */
    if (op == 5) return sys1(SYS_SCHED_YIELD, 0);     /* yield     */

    if (op == 6 || op == 7 || op == 8) {              /* mutex family */
        volatile int *m = (volatile int *)a1;   /* futex word is 32-bit */
        if (m == 0) return -14;                       /* EFAULT */
        if (op == 7) {                                /* unlock */
            int old = __atomic_exchange_n(m, 0, __ATOMIC_RELEASE);
            if (old != 0) futex_wake(m, 1);
            return 0;
        }
        if (op == 8) {                                /* trylock */
            int expect = 0;
            if (__atomic_compare_exchange_n(m, &expect, 1, 0,
                                            __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
                return 0;
            return 1;
        }
        for (;;) {                                    /* lock */
            int expect = 0;
            if (__atomic_compare_exchange_n(m, &expect, 1, 0,
                                            __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
                return 0;
            futex_wait(m, 1);
        }
    }

    if (op == 9)                                      /* thread_count */
        return __atomic_load_n(&g_live, __ATOMIC_RELAXED);
    if (op == 10) {                                   /* alive(handle) */
        int st;
        if (a1 < 1 || a1 > ZTHR_MAX) return -9;
        i = a1 - 1;
        st = __atomic_load_n(&g_state[i], __ATOMIC_ACQUIRE);
        if (st == 0) return -9;           /* free slot = bad handle */
        return g_done[i] == 0 ? 1 : 0;
    }

    return -22;                                       /* EINVAL */
}
