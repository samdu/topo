// accept(2) on a unix socket under eight clients that connect at once, send four
// bytes and read them back, printed as one line for GuestUnixSocketTests
// (patches/ish/0021-unix-accept-peer-lock.patch): first with an accept that
// blocks, then with a listener that does not, waited on with ppoll as an event
// loop does, then with a queue shorter than the clients and nothing accepting
// until it is full. Before them, two datagram sockets, one connecting to the other
// twice, which reads the four bytes sent and nothing ahead of them. After them, a
// server and its client that share one table of descriptors, as two threads do,
// each closing its end while the other opens one, and last a socket closed under
// another thread's connect. Each round has twenty seconds, the last sixty:
// an accept that holds the lock its connector needs, or a close needs, leaves
// both parked, and every client after them. A client that reads back other bytes
// than it sent was given the kernel's own. Every other client asks for a send
// buffer smaller than what the kernel writes ahead of its bytes.
//
// Freestanding and static, so it runs on the bare minirootfs. `unixaccept`
// beside this file is its build, made with Homebrew's llvm and lld:
//
//   llvm=$(brew --prefix llvm)/bin
//   $llvm/clang --target=aarch64-linux-gnu -O1 -ffreestanding -nostdlib -static \
//     -fno-stack-protector -fuse-ld=lld --ld-path=$(brew --prefix lld)/bin/ld.lld \
//     -o unixaccept unixaccept.c && $llvm/llvm-strip unixaccept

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

enum { CLOSE = 57, READ = 63, WRITE = 64, PPOLL = 73, EXIT_GROUP = 94, NANOSLEEP = 101, SCHED_YIELD = 124, KILL = 129, SOCKET = 198,
       BIND = 200, LISTEN = 201, ACCEPT = 202, CONNECT = 203, SETSOCKOPT = 208, CLONE = 220, WAIT4 = 260 };
enum { AF_UNIX = 1, SOCK_STREAM = 1, SOCK_DGRAM = 2, SOCK_NONBLOCK = 04000, POLLIN = 1, SIGKILL = 9, SIGCHLD = 17, WNOHANG = 1 };
enum { CLIENTS = 8, ROUNDS = 300, TURNS = 3000, CLOSES = 5000, CLONE_FILES = 0x400 };

static void put(const char *s) { L n = 0; while (s[n]) n++; sc(WRITE, 1, (L)s, n, 0, 0); }
static L fork(void) { return sc(CLONE, SIGCHLD, 0, 0, 0, 0); }
static void leave(L status) { for (;;) sc(EXIT_GROUP, status, 0, 0, 0, 0); }
static void nap(L ns) { L t[2] = {0, ns}; sc(NANOSLEEP, (L)t, 0, 0, 0, 0); }

// An abstract name, so nothing is left in the filesystem.
static struct { unsigned short family; char path[14]; } name = {AF_UNIX, "\0topo-accept"};

// Four bytes, whole; an accepted socket may not block.
static int take(L fd, char *b) {
    for (L have = 0; have < 4;) {
        L n = sc(READ, fd, (L)b + have, 4 - have, 0, 0);
        if (n == -11) nap(200000);
        else if (n <= 0) return 0;
        else have += n;
    }
    return 1;
}

static void serve(L listener) {
    for (;;) {
        L fd = sc(ACCEPT, listener, 0, 0, 0, 0);
        if (fd == -11) {
            struct { int fd; short events, revents; } p = {listener, POLLIN, 0};
            sc(PPOLL, (L)&p, 1, 0, 0, 0);
        }
        if (fd < 0) continue;
        char b[4];
        if (take(fd, b)) sc(WRITE, fd, (L)b, 4, 0, 0);
        sc(CLOSE, fd, 0, 0, 0, 0);
    }
}

static void call(void) {
    for (int i = 0; i < ROUNDS; i++) {
        L fd = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
        if (fd < 0) leave(1);
        int room = 4;
        if (i % 2) sc(SETSOCKOPT, fd, 1 /* SOL_SOCKET */, 7 /* SO_SNDBUF */, (L)&room, sizeof room);
        // A full backlog refuses on the host: asked again.
        while (sc(CONNECT, fd, (L)&name, sizeof name, 0, 0) < 0) nap(1000000);
        char b[4] = {0};
        sc(WRITE, fd, (L)"topo", 4, 0, 0);
        if (!take(fd, b) || b[0] != 't' || b[1] != 'o' || b[2] != 'p' || b[3] != 'o') leave(1);
        sc(CLOSE, fd, 0, 0, 0, 0);
    }
    leave(0);
}

// A queue shorter than the clients is full before anything accepts: a connect
// that waited for room there, holding the lock accept needs, would park both.
// The host's refuses at once instead (macOS 27.3; not measured on a phone).
static int round(int flags, L queue) {
    name.path[12] = queue < CLIENTS ? '5' : flags ? '2' : '1';
    L listener = sc(SOCKET, AF_UNIX, SOCK_STREAM | flags, 0, 0, 0);
    if (listener < 0 || sc(BIND, listener, (L)&name, sizeof name, 0, 0) < 0 || sc(LISTEN, listener, queue, 0, 0, 0) < 0) {
        put("no listener\n");
        leave(2);
    }
    L server = fork();
    if (server == 0) {
        if (queue < CLIENTS) nap(300000000);
        serve(listener);
    }
    L clients[CLIENTS];
    for (int i = 0; i < CLIENTS; i++) {
        clients[i] = fork();
        if (clients[i] == 0) call();
    }
    int left = CLIENTS, failed = 0;
    for (int tick = 0; left && tick < 2000; tick++) {
        for (int i = 0; i < CLIENTS; i++) {
            int status = 0;
            if (clients[i] <= 0 || sc(WAIT4, clients[i], (L)&status, WNOHANG, 0, 0) != clients[i]) continue;
            clients[i] = 0;
            left--;
            if (status) failed++;
        }
        nap(10000000);
    }
    for (int i = 0; i < CLIENTS; i++)
        if (clients[i] > 0) sc(KILL, clients[i], SIGKILL, 0, 0, 0);
    sc(KILL, server, SIGKILL, 0, 0, 0);
    sc(CLOSE, listener, 0, 0, 0, 0);
    put(left ? "stuck" : failed ? "wrong bytes" : "every client served");
    return left || failed;
}

// connect(2) again on a datagram socket is a new peer, and writes nothing.
static int datagrams(void) {
    name.path[12] = '0';
    L to = sc(SOCKET, AF_UNIX, SOCK_DGRAM | SOCK_NONBLOCK, 0, 0, 0), from = sc(SOCKET, AF_UNIX, SOCK_DGRAM, 0, 0, 0);
    int bad = sc(BIND, to, (L)&name, sizeof name, 0, 0) < 0;
    for (int i = 0; i < 2; i++) bad |= sc(CONNECT, from, (L)&name, sizeof name, 0, 0) < 0;
    char b[16] = {0};
    sc(WRITE, from, (L)"topo", 4, 0, 0);
    bad |= sc(READ, to, (L)b, sizeof b, 0, 0) != 4 || b[0] != 't' || b[3] != 'o';
    sc(CLOSE, from, 0, 0, 0, 0);
    sc(CLOSE, to, 0, 0, 0, 0);
    put(bad ? "wrong bytes" : "its own bytes");
    return bad;
}

// Last: a kernel that parks these two parks every later close of a socket too.
static int shared(void) {
    name.path[12] = '3';
    L pair = fork();
    if (pair == 0) {
        L listener = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
        sc(BIND, listener, (L)&name, sizeof name, 0, 0);
        if (sc(LISTEN, listener, 16, 0, 0, 0) < 0) leave(1);
        L client = sc(CLONE, CLONE_FILES | SIGCHLD, 0, 0, 0, 0);
        for (int i = 0; i < TURNS; i++) {
            if (client) {
                char b[4];
                L fd = sc(ACCEPT, listener, 0, 0, 0, 0);
                if (sc(READ, fd, (L)b, 4, 0, 0) != 1 || b[0] != 't') leave(1);
                sc(CLOSE, fd, 0, 0, 0, 0);
            } else {
                L fd = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
                while (sc(CONNECT, fd, (L)&name, sizeof name, 0, 0) < 0) nap(1000000);
                sc(WRITE, fd, (L)"t", 1, 0, 0);
                sc(CLOSE, fd, 0, 0, 0, 0);
            }
        }
        leave(0);
    }
    int status = -1;
    for (int tick = 0; tick < 2000 && sc(WAIT4, pair, (L)&status, WNOHANG, 0, 0) != pair; tick++) nap(10000000);
    if (status == -1) sc(KILL, pair, SIGKILL, 0, 0, 0);
    put(status == -1 ? "stuck" : status ? "wrong bytes" : "every turn taken");
    return status;
}

// A socket closed by one thread while another's connect(2) is on it, and its
// number taken by the next: the kernel lists it for accept, so must hold it.
static char stack[16384] __attribute__((aligned(16)));
static int closing(void) {
    name.path[12] = '4';
    L listener = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
    if (sc(BIND, listener, (L)&name, sizeof name, 0, 0) < 0 || sc(LISTEN, listener, 64, 0, 0, 0) < 0) { put("no listener"); return 1; }
    L server = fork();
    if (server == 0) for (;;) sc(CLOSE, sc(ACCEPT, listener, 0, 0, 0, 0), 0, 0, 0, 0);
    L beside[2];
    for (int i = 0; i < 2; i++)
        if ((beside[i] = fork()) == 0)
            for (;;) {
                L fd = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
                sc(CONNECT, fd, (L)&name, sizeof name, 0, 0);
                sc(CLOSE, fd, 0, 0, 0, 0);
            }
    L pair = fork();
    if (pair == 0) {
        static volatile L now;
        L other = sc(CLONE, CLONE_FILES | 0x100 /* CLONE_VM */ | SIGCHLD, (L)(stack + sizeof stack), 0, 0, 0);
        if (other == 0)
            for (;;) {
                L fd = now;
                // Not a bare spin: the kernel parks a thread's first write to a page while
                // another of its process runs a loop with no system call in it.
                if (!fd) { sc(SCHED_YIELD, 0, 0, 0, 0, 0); continue; }
                sc(CLOSE, fd, 0, 0, 0, 0);
                now = 0;
            }
        for (int i = 0; i < CLOSES; i++) {
            L fd = sc(SOCKET, AF_UNIX, SOCK_STREAM, 0, 0, 0);
            now = fd;
            sc(CONNECT, fd, (L)&name, sizeof name, 0, 0);
            while (now) sc(SCHED_YIELD, 0, 0, 0, 0, 0);
        }
        sc(KILL, other, SIGKILL, 0, 0, 0);
        leave(0);
    }
    int status = -1;
    for (int tick = 0; tick < 6000 && sc(WAIT4, pair, (L)&status, WNOHANG, 0, 0) != pair; tick++) nap(10000000);
    sc(KILL, pair, SIGKILL, 0, 0, 0);
    for (int i = 0; i < 2; i++) sc(KILL, beside[i], SIGKILL, 0, 0, 0);
    sc(KILL, server, SIGKILL, 0, 0, 0);
    sc(CLOSE, listener, 0, 0, 0, 0);
    put(status ? "stuck" : "held");
    return status;
}

void _start(void) {
    put("datagram: ");
    int bad = datagrams();
    put(", blocking: ");
    bad |= round(0, 16);
    put(", polled: ");
    bad |= round(SOCK_NONBLOCK, 16);
    put(", full: ");
    bad |= round(0, 4);
    put(", shared: ");
    bad |= shared();
    put(", closing: ");
    bad |= closing();
    put("\n");
    leave(bad != 0);
}
