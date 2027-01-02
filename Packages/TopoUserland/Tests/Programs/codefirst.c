// Threads that write an instruction, issue IC IVAU and run it, each while another
// thread runs that code for the first time: printed as one line for
// GuestCodeWriteTests. PAIRS writers and as many runners share PAGES one-page
// functions, each `movz x0, #v`, a run of `nop`, `ret`, and each used for one
// round. In a round the runner calls the page, which nothing has run before, and
// the writer, a delay later that differs from round to round, stores a new value,
// issues DC CVAU, DSB, IC IVAU, DSB and ISB, and calls it too. The writer has done
// what ARM asks of code that writes code, so its call returns the new value; one
// that does not is a mismatch, and the status is 1 if there were any.
//
// Each page is new because of how the emulator finds a page's blocks: in a table of
// 16384 lists, by page number. An IC IVAU that looks at a list without the lock
// misses a block being compiled only while the list has never held one, so a page
// used again shows nothing. The pages are contiguous and fewer than the lists.
//
// The writer stores through a second mapping of the page. The emulator marks a page
// it has compiled, and a store through that page's own mapping can drop its blocks;
// one through the other mapping does not, so the IC IVAU alone has to. The code is
// in a file of the working directory, `codefirst.region`, mapped twice; the
// directory has to be on a mount of the host's, since a guest tmpfs maps no file.
//
// `runs-of-old` on stderr is how many runners returned the old value: rounds whose
// store came after the runner's compile had read the page.
//
// Freestanding and static, so it runs on the bare minirootfs. `codefirst` beside
// this file is its build, made with Homebrew's llvm and lld:
//
//   llvm=$(brew --prefix llvm)/bin
//   $llvm/clang --target=aarch64-linux-gnu -O1 -ffreestanding -nostdlib -static \
//     -fno-stack-protector -fuse-ld=lld --ld-path=$(brew --prefix lld)/bin/ld.lld \
//     -o codefirst codefirst.c && $llvm/llvm-strip codefirst

typedef long L;
typedef unsigned int U32;
typedef unsigned long U64;

static L sc(L n, L a, L b, L c, L d, L e, L f) {
    register L x8 __asm__("x8") = n;
    register L x0 __asm__("x0") = a;
    register L x1 __asm__("x1") = b;
    register L x2 __asm__("x2") = c;
    register L x3 __asm__("x3") = d;
    register L x4 __asm__("x4") = e;
    register L x5 __asm__("x5") = f;
    __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory");
    return x0;
}

enum { FTRUNCATE = 46, OPENAT = 56, WRITE = 64, EXIT = 93, EXIT_GROUP = 94, SCHED_YIELD = 124, CLONE = 220, MMAP = 222 };

static void put(int fd, const char *s) { L n = 0; while (s[n]) n++; sc(WRITE, fd, (L)s, n, 0, 0, 0); }

static void num(int fd, L v) {
    char b[24]; int i = 23; b[i] = 0;
    do { b[--i] = '0' + v % 10; v /= 10; } while (v);
    put(fd, b + i);
}

static void fail(const char *s) { put(1, s); sc(EXIT_GROUP, 2, 0, 0, 0, 0, 0); }

enum { PAGE = 4096, PAIRS = 4, ROUNDS = 2048, PAGES = PAIRS * ROUNDS, NOPS = 200, OLD = 1, NEW = 2 };

static char *code;     // where it is run
static char *writable; // the same pages, where it is written
static volatile L go[PAIRS], ran[PAIRS]; // the round a writer has begun, and its runner has ended
static volatile L mismatches, old_runs, done;

static U32 movz(U32 v) { return 0xd2800000u | (v << 5); }

static U64 run(L page) { return ((U64 (*)(void))(code + page * PAGE))(); }

static void wait_for(volatile L *round, L r) {
    for (L n = 1; __atomic_load_n(round, __ATOMIC_ACQUIRE) < r; n++)
        if (n % 4096 == 0) sc(SCHED_YIELD, 0, 0, 0, 0, 0, 0);
}

// Threads 0 to PAIRS - 1 write; thread PAIRS + i is writer i's runner.
static void thread(L who) {
    L pair = who % PAIRS;
    for (L r = 1; r <= ROUNDS; r++) {
        L page = pair * ROUNDS + r - 1;
        if (who < PAIRS) {
            U32 *to = (U32 *)(writable + page * PAGE);
            __atomic_store_n(&go[pair], r, __ATOMIC_RELEASE);
            for (volatile L d = r % 256; d > 0; d--) {}
            *(volatile U32 *)to = movz(NEW);
            __asm__ volatile("dc cvau, %0\n dsb ish\n ic ivau, %1\n dsb ish\n isb"
                             :: "r"(to), "r"(code + page * PAGE) : "memory");
            if (run(page) != NEW) __atomic_fetch_add(&mismatches, 1, __ATOMIC_SEQ_CST);
            wait_for(&ran[pair], r);
        } else {
            wait_for(&go[pair], r);
            if (run(page) == OLD) __atomic_fetch_add(&old_runs, 1, __ATOMIC_SEQ_CST);
            __atomic_store_n(&ran[pair], r, __ATOMIC_RELEASE);
        }
    }
    __atomic_fetch_add(&done, 1, __ATOMIC_SEQ_CST);
    sc(EXIT, 0, 0, 0, 0, 0, 0);
}

// clone(2) with a stack of its own; the child calls thread(arg) and never returns here.
static L spawn(L arg, L stack_top) {
    register L x0 __asm__("x0") = 0x50f00; // VM, FS, FILES, SIGHAND, THREAD, SYSVSEM
    register L x1 __asm__("x1") = stack_top;
    register L x2 __asm__("x2") = 0;
    register L x3 __asm__("x3") = 0;
    register L x4 __asm__("x4") = 0;
    register L x5 __asm__("x5") = (L)thread;
    register L x6 __asm__("x6") = arg;
    register L x8 __asm__("x8") = CLONE;
    __asm__ volatile(
        "svc 0\n"
        "cbnz x0, 1f\n"
        "mov x0, x6\n"
        "blr x5\n"
        "1:\n"
        : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x6), "r"(x8) : "memory", "cc", "x30");
    return x0;
}

static char *map(L bytes, L prot, L flags, L fd) {
    L at = sc(MMAP, 0, bytes, prot, flags, fd, 0);
    if (at < 0 && at > -4096) fail("mmap failed\n");
    return (char *)at;
}

void _start(void) {
    L fd = sc(OPENAT, -100 /* AT_FDCWD */, (L)"codefirst.region", 01102 /* RDWR, CREAT, TRUNC */, 0600, 0, 0);
    if (fd < 0 || sc(FTRUNCATE, fd, (L)PAGES * PAGE, 0, 0, 0, 0) < 0) fail("no file\n");
    writable = map((L)PAGES * PAGE, 3 /* RW */, 1 /* shared */, fd);
    code = map((L)PAGES * PAGE, 5 /* RX */, 1 /* shared */, fd);
    for (L page = 0; page < PAGES; page++) {
        U32 *to = (U32 *)(writable + page * PAGE);
        to[0] = movz(OLD);
        for (int i = 1; i <= NOPS; i++) to[i] = 0xd503201fu;
        to[NOPS + 1] = 0xd65f03c0u; // ret
    }

    for (L t = 0; t < 2 * PAIRS; t++) {
        char *stack = map(65536, 3, 0x22 /* private, anonymous */, -1);
        if (spawn(t, (L)stack + 65536) < 0) fail("clone failed\n");
    }
    while (__atomic_load_n(&done, __ATOMIC_SEQ_CST) < 2 * PAIRS)
        sc(SCHED_YIELD, 0, 0, 0, 0, 0, 0);

    put(2, "runs-of-old="); num(2, old_runs); put(2, "\n");
    put(1, "pages="); num(1, PAGES); put(1, " pairs="); num(1, PAIRS);
    put(1, " mismatches="); num(1, mismatches); put(1, "\n");
    sc(EXIT_GROUP, mismatches ? 1 : 0, 0, 0, 0, 0, 0);
}
