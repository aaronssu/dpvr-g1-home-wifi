/*
 * aglink_poweroff.c - minimal standalone static RV32 Linux binary
 *
 * Syncs filesystems and sends AG_VD_POWER_OFF (type=0x05, len=0) over the
 * kernel AGLINK Netlink channel (protocol 29) so the E907/BT MCU cleanly cuts
 * V821 SoC power (used by ap_keep.sh Stage-3 hard thermal shutdown in STA mode).
 *
 * Zero external library or relocation dependencies: all code in _start.
 */

#include <stdint.h>

#define SYS_write                   64
#define SYS_sync                    81
#define SYS_exit_group              94
#define SYS_getpid                  172
#define SYS_socket                  198
#define SYS_bind                    200
#define SYS_sendto                  206
#define SYS_clock_nanosleep_time64  407

#define AF_NETLINK      16
#define SOCK_RAW        3
#define AGLINK_NL_PROTO 29
#define CLOCK_MONOTONIC 1

static inline long sc0(long n) {
    register long r_a0 __asm__("a0");
    register long r_a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "=r"(r_a0) : "r"(r_a7) : "memory");
    return r_a0;
}

static inline long sc1(long n, long a0) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a7) : "memory");
    return r_a0;
}

static inline long sc3(long n, long a0, long a1, long a2) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a1 __asm__("a1") = a1;
    register long r_a2 __asm__("a2") = a2;
    register long r_a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a1), "r"(r_a2), "r"(r_a7) : "memory");
    return r_a0;
}

static inline long sc4(long n, long a0, long a1, long a2, long a3) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a1 __asm__("a1") = a1;
    register long r_a2 __asm__("a2") = a2;
    register long r_a3 __asm__("a3") = a3;
    register long r_a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a1), "r"(r_a2), "r"(r_a3), "r"(r_a7) : "memory");
    return r_a0;
}

static inline long sc6(long n, long a0, long a1, long a2, long a3, long a4, long a5) {
    register long r_a0 __asm__("a0") = a0;
    register long r_a1 __asm__("a1") = a1;
    register long r_a2 __asm__("a2") = a2;
    register long r_a3 __asm__("a3") = a3;
    register long r_a4 __asm__("a4") = a4;
    register long r_a5 __asm__("a5") = a5;
    register long r_a7 __asm__("a7") = n;
    __asm__ volatile("ecall" : "+r"(r_a0) : "r"(r_a1), "r"(r_a2), "r"(r_a3), "r"(r_a4), "r"(r_a5), "r"(r_a7) : "memory");
    return r_a0;
}

struct sockaddr_nl {
    uint16_t nl_family;
    uint16_t nl_pad;
    uint32_t nl_pid;
    uint32_t nl_groups;
};

struct nl_poweroff_msg {
    uint32_t nlmsg_len;
    uint16_t nlmsg_type;
    uint16_t nlmsg_flags;
    uint32_t nlmsg_seq;
    uint32_t nlmsg_pid;
    uint16_t ag_type;
    uint16_t ag_len;
};

struct timespec64 {
    int64_t tv_sec;
    int64_t tv_nsec;
};

__attribute__((noreturn, section(".text.entry")))
void _start(void) {
    sc0(SYS_sync);
    uint32_t pid = (uint32_t)sc1(SYS_getpid, 0);

    long fd = sc3(SYS_socket, AF_NETLINK, SOCK_RAW, AGLINK_NL_PROTO);
    if (fd < 0) sc1(SYS_exit_group, 1);

    struct sockaddr_nl local;
    local.nl_family = AF_NETLINK;
    local.nl_pad = 0;
    local.nl_pid = pid;
    local.nl_groups = 0;
    if (sc3(SYS_bind, fd, (long)&local, sizeof(local)) < 0) sc1(SYS_exit_group, 2);

    struct sockaddr_nl kernel;
    kernel.nl_family = AF_NETLINK;
    kernel.nl_pad = 0;
    kernel.nl_pid = 0;
    kernel.nl_groups = 0;

    struct nl_poweroff_msg msg;
    msg.nlmsg_len   = 20;     /* 16-byte nlmsghdr + 4-byte ag header */
    msg.nlmsg_type  = 0;
    msg.nlmsg_flags = 0;
    msg.nlmsg_seq   = 0;
    msg.nlmsg_pid   = pid;
    msg.ag_type     = 0x0005; /* AG_VD_POWER_OFF */
    msg.ag_len      = 0x0000;

    sc6(SYS_sendto, fd, (long)&msg, sizeof(msg), 0, (long)&kernel, sizeof(kernel));

    char out[8];
    out[0]='P'; out[1]='W'; out[2]='R'; out[3]='_'; out[4]='O'; out[5]='F'; out[6]='F'; out[7]='\n';
    sc3(SYS_write, 1, (long)out, 8);

    struct timespec64 ts;
    ts.tv_sec = 0;
    ts.tv_nsec = 250000000LL;
    sc4(SYS_clock_nanosleep_time64, CLOCK_MONOTONIC, 0, (long)&ts, 0);
    sc1(SYS_exit_group, 0);
    __builtin_unreachable();
}
