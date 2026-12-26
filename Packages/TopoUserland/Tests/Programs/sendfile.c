// sendfile(2), printed as one line for GuestSendfileTests
// (patches/ish/0022-sendfile-unwritten.patch). From a file to a pipe with a
// slow reader, its sender stopped and continued all the while, first from the
// file's position and then from an offset the caller keeps: the reader gets
// every byte in order, and the sender never sees the stop as an error. What was
// read and not written is lost unless the position goes back, and what was
// written is sent again unless the caller's offset comes forward. Then without
// chance: a pipe that fills, and one with no reader, each leaving the position
// at what was sent. Then a file closed under a sender waiting on a full pipe,
// which is killed. Last an input that cannot seek, a pipe, which Linux refuses
// with EINVAL.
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

enum { UNLINKAT = 35, OPENAT = 56, CLOSE = 57, PIPE2 = 59, LSEEK = 62, READ = 63, WRITE = 64, SENDFILE = 71,
       EXIT_GROUP = 94, NANOSLEEP = 101, PPOLL = 73, KILL = 129, SIGACTION = 134, CLONE = 220, WAIT4 = 260 };
enum { AT_FDCWD = -100, O_RDWR_CREAT_TRUNC = 02 | 0100 | 01000, SIGPIPE = 13, SIGCHLD = 17, SIGCONT = 18, SIGSTOP = 19 };
enum { WORDS = 262144 }; // a megabyte

static void put(const char *s) { L n = 0; while (s[n]) n++; sc(WRITE, 1, (L)s, n, 0, 0); }
static L fork(void) { return sc(CLONE, SIGCHLD, 0, 0, 0, 0); }
static void leave(L status) { for (;;) sc(EXIT_GROUP, status, 0, 0, 0, 0); }
static void nap(L ns) { L t[2] = {0, ns}; sc(NANOSLEEP, (L)t, 0, 0, 0, 0); }

static unsigned words[1024];
static const char path[] = "/tmp/topo-sendfile";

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

    // The child shares the table of descriptors (CLONE_FILES), so this close is the last.
    sc(LSEEK, file, 0, 0, 0, 0);
    sc(PIPE2, (L)fds, 0, 0, 0, 0);
    L sender = sc(CLONE, 0x400 | SIGCHLD, 0, 0, 0, 0);
    if (sender == 0) { sc(SENDFILE, fds[1], file, 0, 1 << 20, 0); leave(0); }
    // Parked once the pipe has no room, POLLOUT: a close any sooner could come before the call.
    struct { int fd; short events, revents; } full = {fds[1], 4, 0};
    L now[2] = {0, 0};
    for (int i = 0; i < 2000 && sc(PPOLL, (L)&full, 1, (L)now, 0, 8) != 0; i++) nap(5000000);
    nap(20000000);
    sc(CLOSE, file, 0, 0, 0, 0);
    sc(KILL, sender, 9, 0, 0, 0);
    int status = 0;
    sc(WAIT4, sender, (L)&status, 0, 0, 0);
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    sc(CLOSE, fds[1], 0, 0, 0, 0);
    put(bad ? "lost" : "given back");
    put(status == 9 ? ", closed: ended" : ", closed: not ended");
    return bad || status != 9;
}

void _start(void) {
    put("position: ");
    int bad = round(0);
    put(", offset: ");
    bad |= round(1);
    put(", unwritten: ");
    bad |= unwritten();
    int in[2], out[2];
    sc(PIPE2, (L)in, 0, 0, 0, 0);
    sc(PIPE2, (L)out, 0, 0, 0, 0);
    sc(WRITE, in[1], (L)"topo", 4, 0, 0);
    L refused = sc(SENDFILE, out[1], in[0], 0, 4, 0);
    put(refused == -22 ? ", pipe: refused\n" : ", pipe: read\n");
    leave(bad || refused != -22);
}
