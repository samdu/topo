// sendfile(2), printed as one line for GuestSendfileTests
// (patches/ish/0022-sendfile-unwritten.patch). From a file to a pipe with a
// slow reader, its sender stopped and continued all the while, first from the
// file's position and then from an offset the caller keeps: the reader gets
// every byte in order, and the sender never sees the stop as an error. Then
// without chance: a pipe that fills, and one with no reader, each leaving the
// position at what was sent; another reader of the same open file beside a
// sender that waits, which loses nothing to it; and both files closed under a
// sender that waits, which sends every byte all the same. Then an input that
// cannot seek, a pipe, which Linux refuses with EINVAL. Last a tmpfs the guest
// mounts: the second reader and the closed files again, and two readers of one
// open file.
//
// Freestanding and static, so it runs on the bare minirootfs. `sendfile`
// beside this file is its build, made with Homebrew's llvm and lld:
//
//   llvm=$(brew --prefix llvm)/bin
//   $llvm/clang --target=aarch64-linux-gnu -O1 -ffreestanding -nostdlib -static \
//     -fno-stack-protector -fuse-ld=lld --ld-path=$(brew --prefix lld)/bin/ld.lld \
//     -o sendfile sendfile.c && $llvm/llvm-strip sendfile

typedef long L;

static L sc(L n, L a, L b, L c, L d, L e) {
    register L x8 __asm__("x8") = n;
    register L x0 __asm__("x0") = a;
    register L x1 __asm__("x1") = b;
    register L x2 __asm__("x2") = c;
    register L x3 __asm__("x3") = d;
    register L x4 __asm__("x4") = e;
    __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4) : "memory");
    return x0;
}

enum { FCNTL = 25, MKDIRAT = 34, UNLINKAT = 35, UMOUNT2 = 39, MOUNT = 40, OPENAT = 56, CLOSE = 57, PIPE2 = 59, LSEEK = 62, READ = 63, WRITE = 64, SENDFILE = 71,
       EXIT_GROUP = 94, NANOSLEEP = 101, KILL = 129, SIGACTION = 134, CLONE = 220, WAIT4 = 260 };
enum { AT_FDCWD = -100, O_RDWR_CREAT_TRUNC = 02 | 0100 | 01000, SIGPIPE = 13, SIGCHLD = 17, SIGCONT = 18, SIGSTOP = 19 };
enum { WORDS = 262144 }; // a megabyte

static void put(const char *s) { L n = 0; while (s[n]) n++; sc(WRITE, 1, (L)s, n, 0, 0); }
static L fork(void) { return sc(CLONE, SIGCHLD, 0, 0, 0, 0); }
static void leave(L status) { for (;;) sc(EXIT_GROUP, status, 0, 0, 0, 0); }
static void nap(L ns) { L t[2] = {0, ns}; sc(NANOSLEEP, (L)t, 0, 0, 0, 0); }

static unsigned words[1024];
static const char *path = "/tmp/topo-sendfile";

// Waits up to ten seconds for a child's end, continuing it in case it is stopped.
static int reaped(L child, int *status) {
    for (int i = 0; i < 1000; i++) {
        if (sc(WAIT4, child, (L)status, 1, 0, 0) == child) return 1;
        sc(KILL, child, SIGCONT, 0, 0, 0);
        nap(10000000);
    }
    return 0;
}

static int round(int keeps) {
    L file = sc(OPENAT, AT_FDCWD, (L)path, O_RDWR_CREAT_TRUNC, 0600, 0);
    if (file < 0) { put("no file\n"); leave(2); }
    sc(UNLINKAT, AT_FDCWD, (L)path, 0, 0, 0);
    for (unsigned i = 0; i < WORDS; i += 1024) {
        for (unsigned j = 0; j < 1024; j++) words[j] = i + j;
        if (sc(WRITE, file, (L)words, sizeof words, 0, 0) != sizeof words) { put("no room\n"); leave(2); }
    }
    sc(LSEEK, file, 0, 0, 0, 0);
    int fds[2];
    sc(PIPE2, (L)fds, 0, 0, 0, 0);
    L sender = fork();
    if (sender == 0) {
        sc(CLOSE, fds[0], 0, 0, 0, 0);
        L sent, offset = 0;
        while ((sent = sc(SENDFILE, fds[1], file, keeps ? (L)&offset : 0, 1 << 24, 0)) > 0) {}
        leave(sent != 0);
    }
    sc(CLOSE, fds[1], 0, 0, 0, 0);
    L stopper = fork();
    if (stopper == 0)
        for (;;) {
            sc(KILL, sender, SIGSTOP, 0, 0, 0); nap(1000000);
            sc(KILL, sender, SIGCONT, 0, 0, 0); nap(1000000);
        }
    unsigned next = 0;
    int wrong = 0, reads = 0;
    for (;;) {
        // Whole words: the pipe may give any number of bytes.
        L have = 0, n = 0;
        while (have < (L)sizeof words && (n = sc(READ, fds[0], (L)words + have, sizeof words - have, 0, 0)) > 0) have += n;
        for (L i = 0; i < have / 4; i++) if (words[i] != next++) { wrong = 1; next = words[i] + 1; }
        if (n < 0) { put("(read failed) "); break; }
        if (n == 0) break;
        nap(2000000);
        if (++reads > 10000) { put("(no end) "); break; }
    }
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    sc(KILL, stopper, 9, 0, 0, 0);
    if (!reaped(stopper, 0)) put("(stopper stays) ");
    int status = 0;
    if (!reaped(sender, &status)) { put("(sender stays) "); status = 1; }
    sc(CLOSE, file, 0, 0, 0, 0);
    int bad = status || wrong || next != WORDS;
    put(status ? "sender failed" : bad ? "wrong bytes" : "every byte in order");
    return bad;
}

// The file's position after a sendfile that could not write all it read.
static int unwritten(void) {
    L file = sc(OPENAT, AT_FDCWD, (L)path, O_RDWR_CREAT_TRUNC, 0600, 0);
    sc(UNLINKAT, AT_FDCWD, (L)path, 0, 0, 0);
    for (int i = 0; i < 64; i++) sc(WRITE, file, (L)words, sizeof words, 0, 0);
    // Not a multiple of the 4 kB read at a time, so the pipe fills inside one.
    sc(LSEEK, file, 0, 0, 0, 0);
    int fds[2];
    sc(PIPE2, (L)fds, 04000, 0, 0, 0);
    sc(WRITE, fds[1], (L)"topo", 3, 0, 0);
    L sent = sc(SENDFILE, fds[1], file, 0, 1 << 20, 0);
    int bad = sent <= 0 || sc(LSEEK, file, 0, 1, 0, 0) != sent;
    L ignore[4] = {1, 0, 0, 0};
    sc(SIGACTION, SIGPIPE, (L)ignore, 0, 8, 0);
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    bad |= sc(SENDFILE, fds[1], file, 0, 8192, 0) != -32 || sc(LSEEK, file, 0, 1, 0, 0) != sent;
    sc(CLOSE, fds[1], 0, 0, 0, 0);

    return bad;
}

// A pipe filled to the last byte, and a child parked in a sendfile to it from
// `file`. The child shares the table of descriptors with CLONE_FILES in `flags`.
static L filled;
static L parked(L file, int *fds, L flags) {
    sc(PIPE2, (L)fds, 04000, 0, 0, 0);
    char byte = 0;
    for (filled = 0; sc(WRITE, fds[1], (L)&byte, 1, 0, 0) == 1; filled++) {}
    sc(FCNTL, fds[1], 4 /* F_SETFL */, 0, 0, 0);
    sc(FCNTL, fds[0], 4, 0, 0, 0);
    L sender = sc(CLONE, flags | SIGCHLD, 0, 0, 0, 0);
    if (sender == 0) leave(sc(SENDFILE, fds[1], file, 0, 1 << 20, 0) < 0);
    nap(200000000);
    return sender;
}

static L counted(void) {
    L file = sc(OPENAT, AT_FDCWD, (L)path, O_RDWR_CREAT_TRUNC, 0600, 0);
    sc(UNLINKAT, AT_FDCWD, (L)path, 0, 0, 0);
    for (unsigned i = 0; i < 65536; i += 1024) {
        for (unsigned j = 0; j < 1024; j++) words[j] = i + j;
        sc(WRITE, file, (L)words, sizeof words, 0, 0);
    }
    sc(LSEEK, file, 0, 0, 0, 0);
    return file;
}

// Another reader of the same open file while a sender that has written nothing
// waits: it reads from the start, and what it read is neither read again nor
// skipped once the sender is killed.
static int shared(void) {
    L file = counted();
    int fds[2], status = 0;
    L sender = parked(file, fds, 0);
    int bad = sc(READ, file, (L)words, sizeof words, 0, 0) != sizeof words || words[0] != 0;
    sc(KILL, sender, 9, 0, 0, 0);
    sc(WAIT4, sender, (L)&status, 0, 0, 0);
    bad |= sc(READ, file, (L)words, sizeof words, 0, 0) != sizeof words || words[0] != 1024;
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    sc(CLOSE, fds[1], 0, 0, 0, 0);
    sc(CLOSE, file, 0, 0, 0, 0);
    put(bad ? "lost" : "kept");
    put(status == 9 ? "" : " (not ended)");
    return bad || status != 9;
}

// Both files closed under a waiting sender, their numbers taken by others: the
// call holds both, so once the pipe is read every byte comes, and then its end.
// (On Linux one call may send less than it was asked for; here it sends it all.)
static int closed(void) {
    L file = counted();
    int fds[2], other[2], status = 0;
    L sender = parked(file, fds, 0x400 /* CLONE_FILES */);
    sc(CLOSE, file, 0, 0, 0, 0);
    sc(CLOSE, fds[1], 0, 0, 0, 0);
    sc(PIPE2, (L)other, 0, 0, 0, 0);
    unsigned next = 0;
    int wrong = 0;
    L n, skip = filled;
    while (skip > 0 && (n = sc(READ, fds[0], (L)words, skip < (L)sizeof words ? skip : (L)sizeof words, 0, 0)) > 0) skip -= n;
    for (;;) {
        L have = 0;
        while (have < (L)sizeof words && (n = sc(READ, fds[0], (L)words + have, sizeof words - have, 0, 0)) > 0) have += n;
        for (L i = 0; i < have / 4; i++) if (words[i] != next++) wrong = 1;
        if (n <= 0) break;
    }
    if (!reaped(sender, &status)) status = 1;
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    sc(CLOSE, other[0], 0, 0, 0, 0);
    sc(CLOSE, other[1], 0, 0, 0, 0);
    int bad = wrong || next != 65536 || status;
    put(bad ? "lost" : "every byte in order");
    return bad;
}

// Two readers of one open file, each taking 64 bytes at a time: between them
// they read each word once.
static int readers(void) {
    int bad = 0;
    for (int turn = 0; turn < 5; turn++) {
        L file = counted();
        int fds[2];
        sc(PIPE2, (L)fds, 0, 0, 0, 0);
        L child[2];
        for (int i = 0; i < 2; i++)
            if ((child[i] = fork()) == 0) {
                L tally[2] = {0, 0}, n;
                while ((n = sc(READ, file, (L)words, 64, 0, 0)) > 0)
                    for (L j = 0; j < n / 4; j++) { tally[0]++; tally[1] += (L)words[j] * words[j]; }
                sc(WRITE, fds[1], (L)tally, sizeof tally, 0, 0);
                leave(0);
            }
        L all[2] = {0, 0}, tally[2], want = 0;
        for (int i = 0; i < 2; i++) { sc(READ, fds[0], (L)tally, sizeof tally, 0, 0); all[0] += tally[0]; all[1] += tally[1]; }
        for (L i = 0; i < 65536; i++) want += i * i;
        bad |= all[0] != 65536 || all[1] != want;
        for (int i = 0; i < 2; i++) sc(WAIT4, child[i], 0, 0, 0, 0);
        sc(CLOSE, fds[0], 0, 0, 0, 0);
        sc(CLOSE, fds[1], 0, 0, 0, 0);
        sc(CLOSE, file, 0, 0, 0, 0);
    }
    put(bad ? "lost" : "each word once");
    return bad;
}

void _start(void) {
    put("position: ");
    int bad = round(0);
    put(", offset: ");
    bad |= round(1);
    put(", unwritten: ");
    int lost = unwritten();
    put(lost ? "lost" : "not taken");
    put(", shared: ");
    bad |= lost | shared();
    put(", closed: ");
    bad |= closed();
    int in[2], out[2];
    sc(PIPE2, (L)in, 0, 0, 0, 0);
    sc(PIPE2, (L)out, 0, 0, 0, 0);
    sc(WRITE, in[1], (L)"topo", 4, 0, 0);
    L refused = sc(SENDFILE, out[1], in[0], 0, 4, 0);
    put(refused == -22 ? ", pipe: refused" : ", pipe: read");
    bad |= refused != -22;
    // The same on a tmpfs the guest mounts, whose reads are the kernel's own.
    static const char mount[] = "/tmp/topo-sendfile-tmpfs";
    sc(MKDIRAT, AT_FDCWD, (L)mount, 0700, 0, 0);
    if (sc(MOUNT, (L)"none", (L)mount, (L)"tmpfs", 0, 0) != 0) { put(", no tmpfs\n"); leave(2); }
    path = "/tmp/topo-sendfile-tmpfs/f";
    put(", tmpfs shared: ");
    bad |= shared();
    put(", closed: ");
    bad |= closed();
    put(", readers: ");
    bad |= readers();
    sc(UMOUNT2, (L)mount, 0, 0, 0, 0);
    sc(UNLINKAT, AT_FDCWD, (L)mount, 0x200, 0, 0);
    put("\n");
    leave(bad);
}
