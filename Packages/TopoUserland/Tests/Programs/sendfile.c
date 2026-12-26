// sendfile(2) from a file to a pipe with a slow reader, its sender stopped and
// continued all the while, printed as one line for GuestSendfileTests
// (patches/ish/0022-sendfile-unwritten.patch): first from the file's position,
// then from an offset the caller keeps. The reader gets every byte in order: a
// write the stop interrupts leaves what was read for it unsent, which is lost
// unless the position goes back, and sent twice unless the caller's offset
// comes forward. The sender never sees the stop as an error. Then an input that
// cannot seek, a pipe, which Linux refuses with EINVAL.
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
       EXIT_GROUP = 94, NANOSLEEP = 101, KILL = 129, CLONE = 220, WAIT4 = 260 };
enum { AT_FDCWD = -100, O_RDWR_CREAT_TRUNC = 02 | 0100 | 01000, SIGCHLD = 17, SIGCONT = 18, SIGSTOP = 19 };
enum { WORDS = 262144 }; // a megabyte

static void put(const char *s) { L n = 0; while (s[n]) n++; sc(WRITE, 1, (L)s, n, 0, 0); }
static L fork(void) { return sc(CLONE, SIGCHLD, 0, 0, 0, 0); }
static void leave(L status) { for (;;) sc(EXIT_GROUP, status, 0, 0, 0, 0); }
static void nap(L ns) { L t[2] = {0, ns}; sc(NANOSLEEP, (L)t, 0, 0, 0, 0); }

static unsigned words[1024];
static const char path[] = "/tmp/topo-sendfile";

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
    int wrong = 0;
    for (;;) {
        // Whole words: the pipe may give any number of bytes.
        L have = 0, n = 0;
        while (have < (L)sizeof words && (n = sc(READ, fds[0], (L)words + have, sizeof words - have, 0, 0)) > 0) have += n;
        for (L i = 0; i < have / 4; i++) if (words[i] != next++) { wrong = 1; next = words[i] + 1; }
        if (n <= 0) break;
        nap(2000000);
    }
    sc(KILL, stopper, 9, 0, 0, 0);
    sc(KILL, sender, SIGCONT, 0, 0, 0);
    int status = 0;
    sc(WAIT4, stopper, 0, 0, 0, 0);
    sc(WAIT4, sender, (L)&status, 0, 0, 0);
    sc(CLOSE, fds[0], 0, 0, 0, 0);
    sc(CLOSE, file, 0, 0, 0, 0);
    int bad = status || wrong || next != WORDS;
    put(status ? "sender failed" : bad ? "wrong bytes" : "every byte in order");
    return bad;
}

void _start(void) {
    put("position: ");
    int bad = round(0);
    put(", offset: ");
    bad |= round(1);
    int in[2], out[2];
    sc(PIPE2, (L)in, 0, 0, 0, 0);
    sc(PIPE2, (L)out, 0, 0, 0, 0);
    sc(WRITE, in[1], (L)"topo", 4, 0, 0);
    L refused = sc(SENDFILE, out[1], in[0], 0, 4, 0);
    put(refused == -22 ? ", pipe: refused\n" : ", pipe: read\n");
    leave(bad || refused != -22);
}
