/*
 * aglink_keep.c - minimal standalone static RV32 Linux binary
 *
 * Keeps the DPVR G1 mode-2 download AP alive indefinitely by sending
 * AG_VD_GENERIC_RESPONSE (type=0x15, len=2, data={0x02, 0x08}) over the
 * kernel AGLINK Netlink channel (protocol 29) every 2 seconds, while
 * draining kernel ACKs and absorbing unsolicited AG_AD_DOWNLOAD_STOP (0x0e).
 *
 * Zero external library or relocation dependencies: all code in _start,
 * direct Linux RV32 ecall syscalls, stack-local buffers only.
 */

#include <stdint.h>

#define SYS_write                   64
#define SYS_exit_group              94
#define SYS_getpid                  172
#define SYS_socket                  198
#define SYS_bind                    200
#define SYS_sendto                  206
#define SYS_recvfrom                207
#define SYS_clock_nanosleep_time64  407

#define AF_NETLINK      16
#define SOCK_RAW        3
#define AGLINK_NL_PROTO 29
#define MSG_DONTWAIT    0x40
#define CLOCK_MONOTONIC 1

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

struct nl_aglink_msg {
    /* struct nlmsghdr (16 bytes) */
    uint32_t nlmsg_len;
    uint16_t nlmsg_type;
    uint16_t nlmsg_flags;
    uint32_t nlmsg_seq;
    uint32_t nlmsg_pid;
    /* aglink_tx_data payload (6 bytes + 2 pad = 8 bytes -> total 24 bytes) */
    uint16_t ag_type;
    uint16_t ag_len;
    uint8_t  ag_data[4];
};

struct timespec64 {
    int64_t tv_sec;
    int64_t tv_nsec;
};

__attribute__((noreturn, section(".text.entry")))
void _start(void) {
    uint32_t pid = (uint32_t)sc1(SYS_getpid, 0);

    long fd = sc3(SYS_socket, AF_NETLINK, SOCK_RAW, AGLINK_NL_PROTO);
    if (fd < 0) {
        char e[8];
        e[0]='E'; e[1]='S'; e[2]='O'; e[3]='C'; e[4]='K'; e[5]='\n';
        sc3(SYS_write, 1, (long)e, 6);
        sc1(SYS_exit_group, 1);
    }

    struct sockaddr_nl local;
    local.nl_family = AF_NETLINK;
    local.nl_pad = 0;
    local.nl_pid = pid;
    local.nl_groups = 0;

    if (sc3(SYS_bind, fd, (long)&local, sizeof(local)) < 0) {
        char e[8];
        e[0]='E'; e[1]='B'; e[2]='I'; e[3]='N'; e[4]='D'; e[5]='\n';
        sc3(SYS_write, 1, (long)e, 6);
        sc1(SYS_exit_group, 2);
    }

    struct sockaddr_nl kernel;
    kernel.nl_family = AF_NETLINK;
    kernel.nl_pad = 0;
    kernel.nl_pid = 0;
    kernel.nl_groups = 0;

    struct nl_aglink_msg msg;
    msg.nlmsg_len   = 24;
    msg.nlmsg_type  = 0;
    msg.nlmsg_flags = 0;
    msg.nlmsg_seq   = 0;
    msg.nlmsg_pid   = pid;
    msg.ag_type     = 0x0015; /* AG_VD_GENERIC_RESPONSE */
    msg.ag_len      = 0x0002;
    msg.ag_data[0]  = 0x02;   /* mode 2: download */
    msg.ag_data[1]  = 0x08;   /* media keepalive */
    msg.ag_data[2]  = 0x00;
    msg.ag_data[3]  = 0x00;

    {
        char ok[8];
        ok[0]='O'; ok[1]='K'; ok[2]=' '; ok[3]='k'; ok[4]='e'; ok[5]='e'; ok[6]='p'; ok[7]='\n';
        sc3(SYS_write, 1, (long)ok, 8);
    }

    uint8_t rxbuf[256];
    struct timespec64 ts;
    ts.tv_sec = 0;
    ts.tv_nsec = 250000000LL; /* 250 ms */

    uint32_t tick = 0;
    uint32_t beats = 0;

    for (;;) {
        if ((tick & 7u) == 0u) {
            /* Every 8 * 250 ms = 2.0 s, send media keepalive to E907/BT MCU */
            long sret = sc6(SYS_sendto, fd, (long)&msg, sizeof(msg), 0, (long)&kernel, sizeof(kernel));
            if (sret < 0) {
                char e[8];
                e[0]='E'; e[1]='T'; e[2]='X'; e[3]='\n';
                sc3(SYS_write, 1, (long)e, 4);
            } else {
                beats++;
                if (beats == 1u || (beats % 30u) == 0u) {
                    char b[8];
                    b[0]='B'; b[1]='E'; b[2]='A'; b[3]='T'; b[4]='\n';
                    sc3(SYS_write, 1, (long)b, 5);
                }
            }
        }

        /* Drain all pending incoming Netlink messages (2-byte ACK + any AG_AD_*) */
        for (int n = 0; n < 32; n++) {
            long r = sc6(SYS_recvfrom, fd, (long)rxbuf, sizeof(rxbuf), MSG_DONTWAIT, 0, 0);
            if (r <= 0) break;
            /*
             * Kernel aglink_netlink_send_msg(0, type, data, len) produces:
             *   nlmsghdr (16 bytes) + payload (len + 6 bytes).
             * Kernel ACK aglink_netlink_send_msg(1, 0, 0, 0) produces:
             *   nlmsghdr (16 bytes) + 2 bytes (total 18..20 bytes).
             * Log any non-ACK incoming frame (> 20 bytes) with its type byte.
             */
            if (r > 20) {
                uint8_t t = rxbuf[16];
                uint8_t hi = (uint8_t)(t >> 4);
                uint8_t lo = (uint8_t)(t & 0xf);
                char line[8];
                line[0] = 'R';
                line[1] = 'X';
                line[2] = ' ';
                line[3] = (char)(hi < 10 ? ('0' + hi) : ('a' + hi - 10));
                line[4] = (char)(lo < 10 ? ('0' + lo) : ('a' + lo - 10));
                line[5] = '\n';
                sc3(SYS_write, 1, (long)line, 6);
            }
        }

        sc4(SYS_clock_nanosleep_time64, CLOCK_MONOTONIC, 0, (long)&ts, 0);
        tick++;
    }
}
