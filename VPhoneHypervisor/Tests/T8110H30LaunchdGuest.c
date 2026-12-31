#include <stdint.h>
#include <stddef.h>

/* Freestanding memory helpers (also satisfy compiler-emitted memset/memcpy/bzero). */
void *memset(void *dst, int c, size_t n) {
    uint8_t *p = (uint8_t *)dst;
    for (size_t i = 0; i < n; i++) p[i] = (uint8_t)c;
    return dst;
}
void *memcpy(void *dst, const void *src, size_t n) {
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dst;
}
void bzero(void *dst, size_t n) { memset(dst, 0, n); }

static size_t cstrlen(const char *s) {
    size_t n = 0;
    while (s[n]) n++;
    return n;
}

/* ==================== Raw ARM64 BSD & Mach Traps ==================== */

static inline int64_t bsd_syscall6(int64_t num, uint64_t a0, uint64_t a1, uint64_t a2,
                                   uint64_t a3, uint64_t a4, uint64_t a5) {
    register uint64_t x0 __asm__("x0") = a0;
    register uint64_t x1 __asm__("x1") = a1;
    register uint64_t x2 __asm__("x2") = a2;
    register uint64_t x3 __asm__("x3") = a3;
    register uint64_t x4 __asm__("x4") = a4;
    register uint64_t x5 __asm__("x5") = a5;
    register int64_t x16 __asm__("x16") = num;
    uint64_t carry = 0;
    __asm__ volatile(
        "svc #0x80\n"
        "cset %[c], cs\n"
        : "+r"(x0), [c] "=r"(carry)
        : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x16)
        : "memory", "cc");
    return carry ? -(int64_t)x0 : (int64_t)x0;
}

static inline int64_t bsd_fork(int64_t *out_is_child) {
    register uint64_t x0 __asm__("x0") = 0;
    register uint64_t x1 __asm__("x1") = 0;
    register int64_t x16 __asm__("x16") = 2; /* SYS_fork */
    uint64_t carry = 0;
    __asm__ volatile(
        "svc #0x80\n"
        "cset %[c], cs\n"
        : "+r"(x0), "+r"(x1), [c] "=r"(carry)
        : "r"(x16)
        : "memory", "cc");
    if (out_is_child) *out_is_child = (int64_t)x1;
    return carry ? -(int64_t)x0 : (int64_t)x0;
}

static inline uint32_t mach_trap0(int64_t num) {
    register uint64_t x0 __asm__("x0") = 0;
    register int64_t x16 __asm__("x16") = num;
    __asm__ volatile("svc #0x80" : "=r"(x0) : "r"(x16) : "memory", "cc");
    return (uint32_t)x0;
}

static inline uint32_t mach_msg2_raw(void *data, uint64_t opt64, uint64_t bits_sz,
                                     uint64_t rem_loc, uint64_t vouch_id,
                                     uint64_t desc_rcv, uint64_t rcv_sz_prio, uint64_t timeout) {
    register uint64_t x0 __asm__("x0") = (uint64_t)(uintptr_t)data;
    register uint64_t x1 __asm__("x1") = opt64;
    register uint64_t x2 __asm__("x2") = bits_sz;
    register uint64_t x3 __asm__("x3") = rem_loc;
    register uint64_t x4 __asm__("x4") = vouch_id;
    register uint64_t x5 __asm__("x5") = desc_rcv;
    register uint64_t x6 __asm__("x6") = rcv_sz_prio;
    register uint64_t x7 __asm__("x7") = timeout;
    register int64_t x16 __asm__("x16") = -47; /* mach_msg2_trap */
    __asm__ volatile("svc #0x80"
                     : "+r"(x0)
                     : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x6), "r"(x7), "r"(x16)
                     : "memory", "cc");
    return (uint32_t)x0;
}

/* ==================== Console Output Helpers ==================== */

static int g_fd = 1;
static volatile uint64_t g_cow_sentinel = 0x1122334455667788ULL;

static void con_write(const char *s, size_t n) {
    (void)bsd_syscall6(4 /* SYS_write */, (uint64_t)g_fd, (uint64_t)(uintptr_t)s, n, 0, 0, 0);
}
static void con_puts(const char *s) { con_write(s, cstrlen(s)); }

static void con_hex64(uint64_t v) {
    static const char hex[] = "0123456789ABCDEF";
    char buf[18];
    buf[0] = '0'; buf[1] = 'x';
    int start = 15;
    while (start > 0 && ((v >> (start * 4)) & 0xfU) == 0) start--;
    size_t k = 2;
    for (int i = start; i >= 0; i--) buf[k++] = hex[(v >> (i * 4)) & 0xfU];
    con_write(buf, k);
}

static void con_u64(uint64_t v) {
    char buf[24];
    size_t k = 0;
    if (v == 0) { buf[k++] = '0'; }
    else {
        char tmp[24];
        size_t t = 0;
        while (v) { tmp[t++] = (char)('0' + (v % 10U)); v /= 10U; }
        while (t) buf[k++] = tmp[--t];
    }
    con_write(buf, k);
}

static void msleep_approx(uint32_t ms) {
    struct { int64_t tv_sec; int64_t tv_usec; } tv = {
        (int64_t)(ms / 1000U), (int64_t)((ms % 1000U) * 1000U)
    };
    (void)bsd_syscall6(93 /* SYS_select */, 0, 0, 0, 0, (uint64_t)(uintptr_t)&tv, 0);
}

/* ==================== Minimal Mach + IOKit MIG Client ==================== */

#define MACH_MSG_TYPE_COPY_SEND      19U
#define MACH_MSG_TYPE_MAKE_SEND_ONCE 21U
#define MACH_MSGH_BITS_COMPLEX       0x80000000U
#define MACH_MSGH_BITS(rem, loc)     ((uint32_t)(rem) | ((uint32_t)(loc) << 8))
#define MACH_MSG_PORT_DESCRIPTOR     0U
#define MACH_MSG_OOL_DESCRIPTOR      1U
#define MACH_MSG_PHYSICAL_COPY       0U
#define MACH64_SEND_MSG              0x1ULL
#define MACH64_RCV_MSG               0x2ULL
#define MACH64_MACH_MSG2             0x200000000ULL

#pragma pack(push, 4)
typedef struct {
    uint32_t msgh_bits;
    uint32_t msgh_size;
    uint32_t msgh_remote_port;
    uint32_t msgh_local_port;
    uint32_t msgh_voucher_port;
    int32_t  msgh_id;
} mach_msg_header_t;

typedef struct {
    uint32_t msgh_descriptor_count;
} mach_msg_body_t;

typedef struct {
    uint32_t name;
    uint32_t pad1;
    uint16_t pad2;
    uint8_t  disposition;
    uint8_t  type;
} mach_msg_port_descriptor_t;

typedef struct {
    uint64_t address;
    uint8_t  deallocate;
    uint8_t  copy;
    uint8_t  pad1;
    uint8_t  type;
    uint32_t size;
} mach_msg_ool_descriptor_t;

typedef struct {
    uint8_t mig_vers;
    uint8_t if_vers;
    uint8_t reserved1;
    uint8_t mig_encoding;
    uint8_t int_rep;
    uint8_t char_rep;
    uint8_t float_rep;
    uint8_t reserved2;
} ndr_record_t;

typedef struct {
    uint32_t msgh_trailer_type;
    uint32_t msgh_trailer_size;
} mach_msg_trailer_t;
#pragma pack(pop)

static const ndr_record_t k_ndr = { 0, 0, 0, 0, 1, 0, 0, 0 };
static uint32_t g_reply_port = 0;

static uint32_t do_mach_rpc(void *buf, uint32_t send_sz, uint32_t rcv_sz) {
    mach_msg_header_t *h = (mach_msg_header_t *)buf;
    uint32_t desc_cnt = (h->msgh_bits & MACH_MSGH_BITS_COMPLEX) ? *(uint32_t *)(h + 1) : 0U;
    uint64_t opt64 = MACH64_MACH_MSG2 | MACH64_SEND_MSG | MACH64_RCV_MSG;
    uint64_t bits_sz = (uint64_t)h->msgh_bits | ((uint64_t)send_sz << 32);
    uint64_t rem_loc = (uint64_t)h->msgh_remote_port | ((uint64_t)h->msgh_local_port << 32);
    uint64_t vouch_id = (uint64_t)h->msgh_voucher_port | ((uint64_t)(uint32_t)h->msgh_id << 32);
    uint64_t desc_rcv = (uint64_t)desc_cnt | ((uint64_t)h->msgh_local_port << 32);
    uint64_t rcv_sz_prio = (uint64_t)rcv_sz;
    return mach_msg2_raw(buf, opt64, bits_sz, rem_loc, vouch_id, desc_rcv, rcv_sz_prio, 0ULL);
}

static uint32_t mig_host_get_io_main(uint32_t host, uint32_t *out_main) {
#pragma pack(push, 4)
    union {
        struct { mach_msg_header_t Head; } req;
        struct {
            mach_msg_header_t Head;
            mach_msg_body_t msgh_body;
            mach_msg_port_descriptor_t io_main;
            mach_msg_trailer_t trailer;
        } rep;
        struct {
            mach_msg_header_t Head;
            ndr_record_t NDR;
            uint32_t RetCode;
            mach_msg_trailer_t trailer;
        } err;
    } msg;
#pragma pack(pop)
    memset(&msg, 0, sizeof(msg));
    msg.req.Head.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    msg.req.Head.msgh_size = (uint32_t)sizeof(msg.req);
    msg.req.Head.msgh_remote_port = host;
    msg.req.Head.msgh_local_port = g_reply_port;
    msg.req.Head.msgh_id = 205;
    uint32_t kr = do_mach_rpc(&msg, (uint32_t)sizeof(msg.req), (uint32_t)sizeof(msg.rep));
    if (kr != 0) return kr;
    if (!(msg.rep.Head.msgh_bits & MACH_MSGH_BITS_COMPLEX)) return msg.err.RetCode ? msg.err.RetCode : 0xe00002bcU;
    *out_main = msg.rep.io_main.name;
    return 0;
}

static uint32_t mig_get_matching_service(uint32_t io_main, const char *cls, uint32_t *out_svc) {
#pragma pack(push, 4)
    union {
        struct {
            mach_msg_header_t Head;
            ndr_record_t NDR;
            uint32_t matchingCnt;
            uint8_t matching[256];
        } req;
        struct {
            mach_msg_header_t Head;
            mach_msg_body_t msgh_body;
            mach_msg_port_descriptor_t service;
            mach_msg_trailer_t trailer;
        } rep;
        struct {
            mach_msg_header_t Head;
            ndr_record_t NDR;
            uint32_t RetCode;
            mach_msg_trailer_t trailer;
        } err;
    } msg;
#pragma pack(pop)
    memset(&msg, 0, sizeof(msg));
    uint8_t *b = msg.req.matching;
    size_t pos = 0;
    uint32_t w;
    w = 0x000000d3U; memcpy(b + pos, &w, 4U); pos += 4U;
    w = 0x81000001U; memcpy(b + pos, &w, 4U); pos += 4U;
    w = 0x08000010U; memcpy(b + pos, &w, 4U); pos += 4U;
    memcpy(b + pos, "IOProviderClass", 16U); pos += 16U;
    size_t clen = cstrlen(cls);
    w = 0x89000000U | (uint32_t)clen; memcpy(b + pos, &w, 4U); pos += 4U;
    size_t padded = (clen + 3U) & ~3U;
    memcpy(b + pos, cls, clen); pos += padded;
    msg.req.NDR = k_ndr;
    msg.req.matchingCnt = (uint32_t)pos;
    uint32_t send_sz = (uint32_t)(sizeof(msg.req) - 256U) + (uint32_t)pos;
    msg.req.Head.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    msg.req.Head.msgh_size = send_sz;
    msg.req.Head.msgh_remote_port = io_main;
    msg.req.Head.msgh_local_port = g_reply_port;
    msg.req.Head.msgh_id = 2880;
    uint32_t kr = do_mach_rpc(&msg, send_sz, (uint32_t)sizeof(msg.rep));
    if (kr != 0) return kr;
    if (!(msg.rep.Head.msgh_bits & MACH_MSGH_BITS_COMPLEX)) return msg.err.RetCode ? msg.err.RetCode : 0xe00002bcU;
    *out_svc = msg.rep.service.name;
    return 0;
}

static uint32_t mig_service_open(uint32_t svc, uint32_t task, uint32_t type, uint32_t *out_conn) {
#pragma pack(push, 4)
    union {
        struct {
            mach_msg_header_t Head;
            mach_msg_body_t msgh_body;
            mach_msg_port_descriptor_t owningTask;
            mach_msg_ool_descriptor_t properties;
            ndr_record_t NDR;
            uint32_t connect_type;
            ndr_record_t ndr;
            uint32_t propertiesCnt;
        } req;
        struct {
            mach_msg_header_t Head;
            mach_msg_body_t msgh_body;
            mach_msg_port_descriptor_t connection;
            ndr_record_t NDR;
            uint32_t result;
            mach_msg_trailer_t trailer;
        } rep;
        struct {
            mach_msg_header_t Head;
            ndr_record_t NDR;
            uint32_t RetCode;
            mach_msg_trailer_t trailer;
        } err;
    } msg;
#pragma pack(pop)
    memset(&msg, 0, sizeof(msg));
    msg.req.msgh_body.msgh_descriptor_count = 2;
    msg.req.owningTask.name = task;
    msg.req.owningTask.disposition = MACH_MSG_TYPE_COPY_SEND;
    msg.req.owningTask.type = MACH_MSG_PORT_DESCRIPTOR;
    msg.req.properties.address = 0;
    msg.req.properties.size = 0;
    msg.req.properties.deallocate = 0;
    msg.req.properties.copy = MACH_MSG_PHYSICAL_COPY;
    msg.req.properties.type = MACH_MSG_OOL_DESCRIPTOR;
    msg.req.NDR = k_ndr;
    msg.req.connect_type = type;
    msg.req.ndr = k_ndr;
    msg.req.propertiesCnt = 0;
    msg.req.Head.msgh_bits = MACH_MSGH_BITS_COMPLEX |
                             MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    msg.req.Head.msgh_size = (uint32_t)sizeof(msg.req);
    msg.req.Head.msgh_remote_port = svc;
    msg.req.Head.msgh_local_port = g_reply_port;
    msg.req.Head.msgh_id = 2862;
    uint32_t kr = do_mach_rpc(&msg, (uint32_t)sizeof(msg.req), (uint32_t)sizeof(msg.rep));
    if (kr != 0) return kr;
    if (!(msg.rep.Head.msgh_bits & MACH_MSGH_BITS_COMPLEX)) return msg.err.RetCode ? msg.err.RetCode : 0xe00002bcU;
    if (msg.rep.result != 0) return msg.rep.result;
    *out_conn = msg.rep.connection.name;
    return 0;
}

static uint8_t g_mig_buf[6144];

static uint32_t mig_connect_method(uint32_t conn, uint32_t selector,
                                   const uint64_t *sc_in, uint32_t sc_in_cnt,
                                   const void *st_in, uint32_t st_in_sz,
                                   uint64_t *sc_out, uint32_t *sc_out_cnt,
                                   void *st_out, uint32_t *st_out_sz) {
    uint8_t *p = g_mig_buf;
    memset(p, 0, sizeof(g_mig_buf));
    mach_msg_header_t *hdr = (mach_msg_header_t *)p;
    size_t off = sizeof(mach_msg_header_t);
    memcpy(p + off, &k_ndr, 8U); off += 8U;
    memcpy(p + off, &selector, 4U); off += 4U;
    memcpy(p + off, &sc_in_cnt, 4U); off += 4U;
    if (sc_in_cnt > 0U) { memcpy(p + off, sc_in, (size_t)sc_in_cnt * 8U); off += (size_t)sc_in_cnt * 8U; }
    memcpy(p + off, &st_in_sz, 4U); off += 4U;
    if (st_in_sz > 0U) {
        memcpy(p + off, st_in, st_in_sz);
        off += (st_in_sz + 3U) & ~3U;
    }
    uint64_t z64 = 0ULL;
    memcpy(p + off, &z64, 8U); off += 8U;
    memcpy(p + off, &z64, 8U); off += 8U;
    uint32_t want_st = st_out_sz ? *st_out_sz : 0U;
    uint32_t want_sc = sc_out_cnt ? *sc_out_cnt : 0U;
    memcpy(p + off, &want_st, 4U); off += 4U;
    memcpy(p + off, &want_sc, 4U); off += 4U;
    memcpy(p + off, &z64, 8U); off += 8U;
    memcpy(p + off, &z64, 8U); off += 8U;

    hdr->msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    hdr->msgh_size = (uint32_t)off;
    hdr->msgh_remote_port = conn;
    hdr->msgh_local_port = g_reply_port;
    hdr->msgh_id = 2865;

    uint32_t kr = do_mach_rpc(p, (uint32_t)off, 4300U);
    if (kr != 0) return kr;

    uint32_t ret_code = 0;
    memcpy(&ret_code, p + 32, 4U);
    if (ret_code != 0) return ret_code;
    if (hdr->msgh_size <= 40U) return 0;

    size_t roff = 36U;
    uint32_t got_st = 0;
    memcpy(&got_st, p + roff, 4U); roff += 4U;
    if (st_out && st_out_sz) {
        uint32_t cp = got_st < *st_out_sz ? got_st : *st_out_sz;
        if (cp > 0U) memcpy(st_out, p + roff, cp);
        *st_out_sz = got_st;
    }
    roff += (got_st + 3U) & ~3U;
    uint32_t got_sc = 0;
    memcpy(&got_sc, p + roff, 4U); roff += 4U;
    if (sc_out && sc_out_cnt) {
        uint32_t cp = got_sc < *sc_out_cnt ? got_sc : *sc_out_cnt;
        if (cp > 0U) memcpy(sc_out, p + roff, (size_t)cp * 8U);
        *sc_out_cnt = got_sc;
    }
    return 0;
}

static size_t osbin_put_u32(uint8_t *buf, size_t pos, const char *key, uint32_t val, int is_last) {
    size_t klen = cstrlen(key) + 1U;
    uint32_t w = 0x08000000U | (uint32_t)klen;
    memcpy(buf + pos, &w, 4U); pos += 4U;
    size_t pad = (klen + 3U) & ~3U;
    memset(buf + pos, 0, pad);
    memcpy(buf + pos, key, klen); pos += pad;
    w = (is_last ? 0x84000020U : 0x04000020U);
    memcpy(buf + pos, &w, 4U); pos += 4U;
    uint64_t v64 = (uint64_t)val;
    memcpy(buf + pos, &v64, 8U); pos += 8U;
    return pos;
}

/* ==================== G14P USC + CDM Builders ==================== */

static void wr16(uint8_t *p, uint16_t v) { memcpy(p, &v, 2); }
static void wr32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void wr64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }

static size_t emit_usc_get_sr(uint8_t *p) {
    wr32(p, 0x04100172U); /* get_sr r0, thread_position_in_grid.x */
    return 4U;
}

static size_t emit_usc_mov_imm(uint8_t *p, uint32_t dst_reg, uint32_t imm32) {
    uint64_t w = 0x62ULL | (1ULL << 8) | ((uint64_t)(dst_reg & 31U) << 10) | ((uint64_t)imm32 << 16);
    memcpy(p, &w, 6U);
    return 6U;
}

static size_t emit_usc_dev_xfer(uint8_t *p, uint32_t is_store, uint32_t reg, uint32_t base, uint32_t lanes) {
    uint32_t target = reg * 2U;
    uint32_t sz_bits = (lanes == 4U) ? 2U : 0U;
    uint32_t mask = (lanes == 4U) ? 15U : 1U;
    uint64_t w = 5ULL | ((uint64_t)(is_store & 1U) << 6) | (2ULL << 7) |
                 ((uint64_t)(target & 63U) << 10) | ((uint64_t)(base & 15U) << 16) |
                 (14ULL << 24) | ((uint64_t)((base >> 4) & 15U) << 36) |
                 ((uint64_t)((target >> 6) & 3U) << 40) | ((uint64_t)sz_bits << 42) |
                 (12ULL << 44) | (2ULL << 48) | ((uint64_t)mask << 52);
    wr64(p, w);
    return 8U;
}

static size_t emit_usc_fmadd(uint8_t *p, uint32_t dst, uint32_t ra, uint32_t rb, uint32_t rc) {
    uint64_t w = 0x3aULL | 0x8000ULL | (1ULL << 8) | ((uint64_t)(dst & 31U) << 10) |
                 ((uint64_t)((ra * 2U) & 63U) << 16) | (9ULL << 22) |
                 ((uint64_t)((rb * 2U) & 63U) << 28) | (9ULL << 34) |
                 ((uint64_t)((rc * 2U) & 63U) << 40) | (9ULL << 46);
    wr64(p, w);
    return 8U;
}

static void write_usc_pipeline(uint8_t *dst, uint64_t ubuf_va, uint32_t halfwords, uint32_t code_off) {
    uint64_t uniform = 0x1dULL | ((uint64_t)(halfwords & 63U) << 20) | ((ubuf_va >> 2) << 26);
    wr64(dst + 0, uniform);
    wr32(dst + 8, 0x904dU);
    wr16(dst + 12, 0x0c0dU);
    wr32(dst + 14, code_off);
    wr32(dst + 18, 0x0100048dU);
    wr16(dst + 22, 0x0088U);
}

static size_t emit_cdm_launch(uint8_t *dst, uint32_t pipe_off, uint32_t threads) {
    wr32(dst + 0,  2U);       /* direct CDM launch */
    wr32(dst + 4,  pipe_off); /* pipeline offset from usc_base */
    wr32(dst + 8,  threads);  /* grid_x */
    wr32(dst + 12, 1U);       /* grid_y */
    wr32(dst + 16, 1U);       /* grid_z */
    wr32(dst + 20, 64U);      /* local_x */
    wr32(dst + 24, 1U);       /* local_y */
    wr32(dst + 28, 1U);       /* local_z */
    return 32U;
}

/* ==================== H28 Checks + H30 Live AGX Compute + IOMFB Pipeline ==================== */

static uint8_t g_surf_out[0xc68];
static uint8_t g_swap_tx[0x6e0];
static uint8_t g_agx_tmp[0x440];

static void run_h28_checks(void) {
    int64_t fd = bsd_syscall6(5, (uint64_t)(uintptr_t)"/dev/console", 2, 0, 0, 0, 0);
    g_fd = (fd >= 0) ? (int)fd : 1;

    int64_t pid = bsd_syscall6(20, 0, 0, 0, 0, 0, 0);
    con_puts("[T8110-EL0] /sbin/launchd alive! pid=");
    con_u64((uint64_t)pid);
    con_puts("\n");

    g_cow_sentinel = 0x81104830ULL;

    int mib[2];
    char sbuf[64];
    size_t slen = sizeof(sbuf);
    mib[0] = 6; mib[1] = 1;
    if (bsd_syscall6(202, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)sbuf,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0 && slen > 1) {
        con_puts("[T8110-EL0] machine="); con_write(sbuf, slen - 1);
    }
    slen = sizeof(sbuf);
    mib[0] = 1; mib[1] = 2;
    if (bsd_syscall6(202, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)sbuf,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0 && slen > 1) {
        con_puts(" os="); con_write(sbuf, slen - 1);
    }
    uint32_t ncpu = 0; slen = sizeof(ncpu);
    mib[0] = 6; mib[1] = 3;
    if (bsd_syscall6(202, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)&ncpu,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0) {
        con_puts(" ncpu="); con_u64(ncpu);
    }
    con_puts("\n");

    int64_t is_child = 0;
    int64_t fpid = bsd_fork(&is_child);
    if (fpid >= 0 && is_child != 0) {
        g_cow_sentinel = 0xBEEF0030ULL;
        int64_t cpid = bsd_syscall6(20, 0, 0, 0, 0, 0, 0);
        con_puts("[T8110-EL0] fork+CoW child ok!  pid=");
        con_u64((uint64_t)cpid);
        con_puts("\n");
        bsd_syscall6(1, 0x2A, 0, 0, 0, 0, 0);
        for (;;) {}
    } else if (fpid > 0) {
        int status = 0;
        (void)bsd_syscall6(7, (uint64_t)fpid, (uint64_t)(uintptr_t)&status, 0, 0, 0, 0);
        static const char hex[] = "0123456789ABCDEF";
        uint32_t ec = ((uint32_t)status >> 8) & 0xffU;
        char eb[3] = { hex[(ec >> 4) & 0xfU], hex[ec & 0xfU], '\n' };
        con_puts("[T8110-EL0] wait4 reaped child exit=");
        con_write(eb, 3);
    }
}

static void run_h30_agx_and_display(void) {
    uint32_t host = mach_trap0(-29);
    uint32_t task = mach_trap0(-28);
    uint32_t mpo[6] = { 0x00001000U, 0, 0, 0, 0, 0 };
    uint32_t rport = 0;
    {
        register uint64_t x0 __asm__("x0") = task;
        register uint64_t x1 __asm__("x1") = (uint64_t)(uintptr_t)mpo;
        register uint64_t x2 __asm__("x2") = 0;
        register uint64_t x3 __asm__("x3") = (uint64_t)(uintptr_t)&rport;
        register int64_t x16 __asm__("x16") = -24;
        __asm__ volatile("svc #0x80" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x16) : "memory", "cc");
        g_reply_port = (x0 == 0 && rport != 0) ? rport : mach_trap0(-26);
    }

    uint32_t io_main = 0;
    uint32_t kr = mig_host_get_io_main(host, &io_main);
    if (kr != 0 || io_main == 0) return;

    /* 1. Open IOSurfaceRoot */
    uint32_t surf_svc = 0, surf_conn = 0;
    kr = mig_get_matching_service(io_main, "IOSurfaceRoot", &surf_svc);
    if (kr != 0 || surf_svc == 0) return;
    kr = mig_service_open(surf_svc, task, 0, &surf_conn);
    if (kr != 0 || surf_conn == 0) return;

    /* 2. Open AppleCLCD2 / IOMFB */
    uint32_t fb_svc = 0, fb_conn = 0;
    for (int tries = 0; tries < 75; tries++) {
        kr = mig_get_matching_service(io_main, "AppleCLCD2", &fb_svc);
        if (kr == 0 && fb_svc != 0) break;
        msleep_approx(200U);
    }
    if (kr != 0 || fb_svc == 0) {
        kr = mig_get_matching_service(io_main, "IOMobileFramebufferAP", &fb_svc);
    }
    if (kr != 0 || fb_svc == 0) return;
    kr = mig_service_open(fb_svc, task, 0, &fb_conn);
    if (kr != 0 || fb_conn == 0) return;

    uint64_t disp_sz[2] = { 0, 0 };
    uint32_t disp_sc_out = 2;
    (void)mig_connect_method(fb_conn, 8, NULL, 0, NULL, 0, disp_sz, &disp_sc_out, NULL, NULL);
    uint32_t dw = (uint32_t)disp_sz[0], dh = (uint32_t)disp_sz[1];
    if (dw == 0 || dh == 0) { dw = 1125U; dh = 2436U; }
    uint64_t pwr_in = 1ULL;
    (void)mig_connect_method(fb_conn, 12, &pwr_in, 1, NULL, 0, NULL, NULL, NULL, NULL);

    /* 3. Create BGRA IOSurface (cacheMode=0x700) and ZERO-FILL it (CPU draws zero pixels!) */
    uint32_t bpr = (dw * 4U + 63U) & ~63U;
    uint32_t alloc_sz = bpr * dh;
    uint8_t dict[512];
    size_t dpos = 0;
    uint32_t sig = 0x000000d3U, dhdr = 0x81000007U;
    memcpy(dict + dpos, &sig, 4U);  dpos += 4U;
    memcpy(dict + dpos, &dhdr, 4U); dpos += 4U;
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceWidth",           dw,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceHeight",          dh,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfacePixelFormat",     0x42475241U, 0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceBytesPerElement", 4U,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceBytesPerRow",     bpr,         0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceAllocSize",       alloc_sz,    0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceCacheMode",       0x700U,      1);

    uint64_t create_flags = 0ULL;
    uint32_t out_sz = (uint32_t)sizeof(g_surf_out);
    memset(g_surf_out, 0, sizeof(g_surf_out));
    kr = mig_connect_method(surf_conn, 0, &create_flags, 1, dict, (uint32_t)dpos,
                            NULL, NULL, g_surf_out, &out_sz);
    uint64_t surf_va = 0; uint32_t surf_id = 0;
    memcpy(&surf_va, g_surf_out + 0x00, 8U);
    memcpy(&surf_id, g_surf_out + 0x18, 4U);
    con_puts("[T8110-EL0] H30 IOSurface kr="); con_hex64(kr);
    con_puts(" id="); con_u64(surf_id);
    con_puts(" va="); con_hex64(surf_va);
    con_puts(" "); con_u64(dw); con_puts("x"); con_u64(dh);
    con_puts(" bpr="); con_u64(bpr); con_puts("\n");
    if (kr != 0 || surf_va == 0 || surf_id == 0) return;

    /* Explicitly zero the IOSurface so CPU never draws the final frame. */
    memset((void *)(uintptr_t)surf_va, 0, alloc_sz);
    __asm__ volatile("dsb sy" ::: "memory");

    /* 4. Open AGXAcceleratorG14P -> AGXDeviceUserClient */
    uint32_t agx_svc = 0, agx_conn = 0;
    for (int tries = 0; tries < 50; tries++) {
        kr = mig_get_matching_service(io_main, "AGXAcceleratorG14P", &agx_svc);
        if (kr == 0 && agx_svc != 0) break;
        msleep_approx(100U);
    }
    con_puts("[T8110-EL0] H30 AGXAcceleratorG14P svc kr="); con_hex64(kr);
    con_puts(" port="); con_hex64(agx_svc); con_puts("\n");
    if (kr != 0 || agx_svc == 0) return;

    uint32_t uc_types[4] = { 1U, 0U, 5U, 2U };
    uint32_t opened_type = 99U;
    for (int ti = 0; ti < 4; ti++) {
        kr = mig_service_open(agx_svc, task, uc_types[ti], &agx_conn);
        con_puts("[T8110-EL0] H30 AGX open type="); con_u64(uc_types[ti]);
        con_puts(" kr="); con_hex64(kr); con_puts(" conn="); con_hex64(agx_conn); con_puts("\n");
        if (kr == 0 && agx_conn != 0) { opened_type = uc_types[ti]; break; }
    }
    if (opened_type == 99U) return;

    /* 5. Query sel=0 (config) & sel=2 (device info) */
    uint32_t info_sz = 0x218U;
    memset(g_agx_tmp, 0, sizeof(g_agx_tmp));
    kr = mig_connect_method(agx_conn, 2, NULL, 0, NULL, 0, NULL, NULL, g_agx_tmp, &info_sz);
    con_puts("[T8110-EL0] H30 AGX sel=2 kr="); con_hex64(kr);
    con_puts(" sz="); con_u64(info_sz); con_puts("\n");

    /* 6. Create AGXCommandQueue (sel=6) + IOGPUNotificationQueue (sel=17) + bind (sel=24) */
    memset(g_agx_tmp, 0, 0x410U);
    uint64_t cq_out[2] = { 0, 0 };
    uint32_t cq_out_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 6, NULL, 0, g_agx_tmp, 0x410U,
                            NULL, NULL, cq_out, &cq_out_sz);
    uint32_t cq_id = (uint32_t)cq_out[0];
    con_puts("[T8110-EL0] H30 AGX new_cq kr="); con_hex64(kr);
    con_puts(" cq_id="); con_u64(cq_id);
    con_puts(" trace="); con_hex64(cq_out[1]); con_puts("\n");
    if (kr != 0 || cq_id == 0) return;

    uint64_t nq_in[2] = { 64ULL, 32ULL };
    uint64_t nq_out[2] = { 0, 0 };
    uint32_t nq_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 14, nq_in, 2, NULL, 0, NULL, NULL, nq_out, &nq_sz);
    uint32_t nq_id = (uint32_t)(nq_out[1] & 0xffffffffULL);
    con_puts("[T8110-EL0] H30 AGX new_nq kr="); con_hex64(kr);
    con_puts(" nq_id="); con_u64(nq_id);
    con_puts(" va="); con_hex64(nq_out[0]); con_puts("\n");
    if (kr != 0 || nq_id == 0) return;

    uint64_t bind_nq[2] = { (uint64_t)cq_id, (uint64_t)nq_id };
    kr = mig_connect_method(agx_conn, 24, bind_nq, 2, NULL, 0, NULL, NULL, NULL, NULL);
    con_puts("[T8110-EL0] H30 AGX set_nq kr="); con_hex64(kr); con_puts("\n");
    if (kr != 0) return;

    /* 7. Map IOSurface into GPU UAT (sel=8, type=0x82; AGXNewResourceArgs requires >= 0x68 bytes) */
    uint8_t res_in[0x68];
    uint64_t res_out[16];
    uint32_t res_out_sz = (uint32_t)sizeof(res_out);
    memset(res_in, 0, sizeof(res_in));
    memset(res_out, 0, sizeof(res_out));
    wr32(res_in + 0x00, 0x82U);   /* IOSurface resource */
    wr32(res_in + 0x38, surf_id); /* IOSurfaceID */
    wr32(res_in + 0x3c, 0U);      /* plane 0 */
    kr = mig_connect_method(agx_conn, 8, NULL, 0, res_in, (uint32_t)sizeof(res_in),
                            NULL, NULL, res_out, &res_out_sz);
    con_puts("[T8110-EL0] H30 AGX new_res(IOSurface) kr="); con_hex64(kr);
    con_puts(" sz="); con_u64(res_out_sz);
    for (int i = 0; i < 6; i++) { con_puts(" w"); con_u64((uint64_t)i); con_puts("="); con_hex64(res_out[i]); }
    con_puts("\n");

    /* 8. Allocate 64 KiB SysMemShared GPU buffer in the 0x1100000000 USC executable heap
     * (sel=8, type=0x00, res_in[0x13]=1, fixed GPU VA=0x1100010000, len=0x10000 -> AGX heap 1) */
    uint64_t buf_out[16];
    uint32_t buf_out_sz = (uint32_t)sizeof(buf_out);
    memset(res_in, 0, sizeof(res_in));
    memset(buf_out, 0, sizeof(buf_out));
    wr32(res_in + 0x00, 0x00U);             /* SysMemShared */
    res_in[0x13] = 1U;                      /* AGXResource::getMappingFlags custom range enable */
    wr64(res_in + 0x20, 0x1100010000ULL);   /* pinned inside USC_EXEC_BASE_CDM (0x1100000000) */
    wr64(res_in + 0x28, 0x10000ULL);        /* mapped length */
    wr64(res_in + 0x48, 0x10000ULL);        /* 64 KiB allocation size */
    kr = mig_connect_method(agx_conn, 8, NULL, 0, res_in, (uint32_t)sizeof(res_in),
                            NULL, NULL, buf_out, &buf_out_sz);
    con_puts("[T8110-EL0] H30 AGX new_res(SysMem) kr="); con_hex64(kr);
    con_puts(" sz="); con_u64(buf_out_sz);
    for (int i = 0; i < 6; i++) { con_puts(" w"); con_u64((uint64_t)i); con_puts("="); con_hex64(buf_out[i]); }
    con_puts("\n");

    /* 9. Create cmd_shmem (type=0) and seg_shmem (type=1) via sel=12 */
    uint64_t sh_in[2] = { 0x4000ULL, 0ULL };
    uint64_t cmd_sh[2] = { 0, 0 }, seg_sh[2] = { 0, 0 };
    uint32_t sh_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 12, sh_in, 2, NULL, 0, NULL, NULL, cmd_sh, &sh_sz);
    con_puts("[T8110-EL0] H30 AGX shmem(cmd) kr="); con_hex64(kr);
    con_puts(" va="); con_hex64(cmd_sh[0]); con_puts(" id="); con_u64(cmd_sh[1] >> 32); con_puts("\n");

    sh_in[1] = 1ULL;
    sh_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 12, sh_in, 2, NULL, 0, NULL, NULL, seg_sh, &sh_sz);
    con_puts("[T8110-EL0] H30 AGX shmem(seg) kr="); con_hex64(kr);
    con_puts(" va="); con_hex64(seg_sh[0]); con_puts(" id="); con_u64(seg_sh[1] >> 32); con_puts("\n");

    if (cmd_sh[0] == 0 || seg_sh[0] == 0 || res_out[0] == 0 || buf_out[0] == 0) return;

    /* Extract GPU VA / CPU VA / resource IDs from IOGPUNewResourceReturnData:
     * Standard IOGPU layout: [0x00]=gpu_va, [0x08]=cpu_va, [0x10]=res_id (or check log!) */
    uint64_t surf_gpu_va = res_out[0];
    uint64_t buf_gpu_va  = buf_out[0];
    uint64_t buf_cpu_va  = buf_out[1];
    if (surf_gpu_va == 0 || buf_gpu_va == 0 || buf_cpu_va == 0) return;

    /* 10. Build real G14P CDM stream + USC shaders inside SysMemShared buffer! */
    uint8_t *gb = (uint8_t *)(uintptr_t)buf_cpu_va;
    memset(gb, 0, 0x10000U);
    uint64_t usc_base = buf_gpu_va & ~0xffffffffULL;

    /* Offsets inside 64 KiB SysMemShared buffer:
     *   0x0000: CDM stream
     *   0x1000: FP32 input buffer (8 floats: 1.0 .. 8.0)
     *   0x1100: FP32 output buffer (8 floats: expected 2.25 .. 16.25)
     *   0x2000: Uniform buffers (16 bytes each)
     *   0x3000: USC pipelines (64 bytes aligned each)
     *   0x4000: USC shader binaries (64 bytes aligned each) */
    static const uint32_t k_fp32_in[8] = {
        0x3f800000U, 0x40000000U, 0x40400000U, 0x40800000U,
        0x40a00000U, 0x40c00000U, 0x40e00000U, 0x41000000U
    };
    memcpy(gb + 0x1000, k_fp32_in, sizeof(k_fp32_in));

    /* Shader 0 (at +0x4000): FP32 compute kernel dst[i] = fma(src[i], 2.0f, 0.25f) */
    size_t sp = 0x4000U;
    sp += emit_usc_get_sr(gb + sp);
    sp += emit_usc_dev_xfer(gb + sp, 0U, 1U, 0U, 1U); /* device_load r1, u[0], r0 */
    wr16(gb + sp, 0x0038U); sp += 2U;                 /* wait */
    sp += emit_usc_mov_imm(gb + sp, 2U, 0x40000000U); /* r2 = 2.0f */
    sp += emit_usc_mov_imm(gb + sp, 3U, 0x3e800000U); /* r3 = 0.25f */
    sp += emit_usc_fmadd(gb + sp, 4U, 1U, 2U, 3U);    /* r4 = fma(r1, r2, r3) */
    sp += emit_usc_dev_xfer(gb + sp, 1U, 4U, 4U, 1U); /* device_store r4, u[4], r0 */
    wr16(gb + sp, 0x0088U);                           /* stop */

    /* Uniform 0 (at +0x2000): { in_va, out_va } */
    wr64(gb + 0x2000, buf_gpu_va + 0x1000ULL);
    wr64(gb + 0x2008, buf_gpu_va + 0x1100ULL);
    write_usc_pipeline(gb + 0x3000, buf_gpu_va + 0x2000ULL, 8U, (uint32_t)((buf_gpu_va + 0x4000ULL) - usc_base));

    /* Shaders 1..12: 4-lane BGRA8 framebuffer bands directly into IOSurface! */
    static const uint32_t k_band_y0[12] = {
        0U, 16U, 240U, 480U, 720U, 960U, 1200U, 1440U, 1680U, 1920U, 2160U, 2420U
    };
    static const uint32_t k_band_y1[12] = {
        16U, 240U, 480U, 720U, 960U, 1200U, 1440U, 1680U, 1920U, 2160U, 2420U, 2436U
    };
    static const uint32_t k_band_col[12] = {
        0xFFFFFFFFU, /* Top border: White */
        0xFF1A4FD6U, /* Banner: Royal Blue */
        0xFFFFFFFFU, /* SMPTE White */
        0xFFFFE500U, /* SMPTE Yellow */
        0xFF00E5FFU, /* SMPTE Cyan */
        0xFF00E540U, /* SMPTE Green */
        0xFFE500FFU, /* SMPTE Magenta */
        0xFFFF2020U, /* SMPTE Red */
        0xFF2050FFU, /* SMPTE Blue */
        0xFF10B981U, /* Emerald */
        0xFF8B5CF6U, /* Violet */
        0xFFFFFFFFU  /* Bottom border: White */
    };

    size_t cdm_pos = 0U;
    cdm_pos += emit_cdm_launch(gb + cdm_pos, (uint32_t)((buf_gpu_va + 0x3000ULL) - usc_base), 8U);
    wr32(gb + cdm_pos, (3U << 29) | 0xfffffU); cdm_pos += 4U; /* CDM barrier */

    uint32_t vecs_per_row = bpr / 16U; /* 4 BGRA pixels per 4-lane thread */
    for (uint32_t bi = 0U; bi < 12U; bi++) {
        uint32_t y0 = k_band_y0[bi];
        uint32_t y1 = k_band_y1[bi] <= dh ? k_band_y1[bi] : dh;
        if (y1 <= y0) continue;
        uint32_t col = k_band_col[bi];
        size_t c_off = 0x4100U + (size_t)bi * 0x40U;
        size_t p_off = 0x3040U + (size_t)bi * 0x40U;
        size_t u_off = 0x2010U + (size_t)bi * 0x10U;

        size_t cp = c_off;
        cp += emit_usc_get_sr(gb + cp);
        cp += emit_usc_mov_imm(gb + cp, 1U, col);
        cp += emit_usc_mov_imm(gb + cp, 2U, col);
        cp += emit_usc_mov_imm(gb + cp, 3U, col);
        cp += emit_usc_mov_imm(gb + cp, 4U, col);
        cp += emit_usc_dev_xfer(gb + cp, 1U, 1U, 0U, 4U); /* 4-lane device_store -> 4 BGRA pixels */
        wr16(gb + cp, 0x0088U);

        wr64(gb + u_off, surf_gpu_va + (uint64_t)y0 * (uint64_t)bpr);
        write_usc_pipeline(gb + p_off, buf_gpu_va + (uint64_t)u_off, 4U,
                           (uint32_t)((buf_gpu_va + (uint64_t)c_off) - usc_base));
        cdm_pos += emit_cdm_launch(gb + cdm_pos,
                                   (uint32_t)((buf_gpu_va + (uint64_t)p_off) - usc_base),
                                   (y1 - y0) * vecs_per_row);
    }
    wr32(gb + cdm_pos, 2U << 29); cdm_pos += 4U; /* CDM stream end */
    wr32(gb + cdm_pos, 0U);       cdm_pos += 4U;

    /* 11. Populate cmd_shmem + seg_shmem and submit via sel=25! */
    uint8_t *cmd = (uint8_t *)(uintptr_t)cmd_sh[0];
    uint8_t *seg = (uint8_t *)(uintptr_t)seg_sh[0];
    memset(cmd, 0, 0x1000U);
    memset(seg, 0, 0x1000U);

    /* Kernel command: 8-byte header + 0xc0 AGXHardwareKernelCommand + 0x270 Compute payload */
    uint32_t cmd_total = 8U + 0xc0U + 0x270U;
    wr32(cmd + 0x00, 0x10000U);   /* AGXHardwareKernelCommand */
    wr32(cmd + 0x04, cmd_total);
    /* AGXHardwareKernelCommand wire header at cmd + 0x08 (0xc0 bytes):
     *   +0x9c = subcommand_payload_size (0x270)
     *   +0xa0 = hardwareCommandType (3 = AGXComputeHardwareKernelCommand) */
    wr32(cmd + 0x08 + 0x9c, 0x270U);
    wr32(cmd + 0x08 + 0xa0, 3U);

    /* Compute passthrough payload at cmd + 0xc8 (0x270 bytes):
     * Grounded in 24A437 AGXComputeHardwareKernelCommand (kc 0x118c078 -> 0x117f9f8):
     *   +0x08 -> x20+0x4b0 -> cdmRegs64[+0x08] (CDM_CTRL_STREAM_START -> SGX +0x1a420)
     *   +0x10 -> x20+0x4b8 -> cdmRegs64[+0x10] (CDM_CTRL_STREAM_END)
     *   +0x28 -> x20+0x4d0 -> cdmRegs64[+0x38]
     *   +0x60 -> x20+0x508 -> cdmRegs64[+0x30] (USC_EXEC_BASE_CDM -> SGX +0x10070)
     *   +0x25c/+0x260/+0x264 = 0xFFFFFFFF (no counter sample buffer) */
    uint8_t *cpay = cmd + 0xc8;
    wr64(cpay + 0x00, buf_gpu_va);
    wr64(cpay + 0x08, buf_gpu_va + (uint64_t)cdm_pos);
    wr64(cpay + 0x10, usc_base);
    wr64(cpay + 0x28, usc_base);
    wr64(cpay + 0x60, usc_base);
    wr32(cpay + 0x25c, 0xffffffffU);
    wr32(cpay + 0x260, 0xffffffffU);
    wr32(cpay + 0x264, 0xffffffffU);

    /* Segment list header (0x10 bytes) + 1 SegmentResourceListHeader (0x20 bytes)
     * + 1 64-byte IOGPUSegmentResourceDescriptorGroup listing both GPU resources (IOSurface + SysMem)
     * so IOGPU/AGX makes both resident in the process's UAT page tables (GptB[ctx]) before kick! */
    uint32_t surf_res_id = (uint32_t)(res_out[4] >> 32);
    uint32_t buf_res_id  = (uint32_t)(buf_out[4] >> 32);
    wr32(seg + 0x00, 0x70U);      /* total length: 0x10 + 0x20 + 0x40 */
    wr32(seg + 0x08, 1U);         /* segment_count = 1 */
    wr32(seg + 0x10 + 0x08, 0U);  /* kernel_commands_start_offset */
    wr32(seg + 0x10 + 0x0c, cmd_total); /* kernel_commands_end_offset */
    wr32(seg + 0x10 + 0x10, 0U);  /* sideband_end_offset */
    wr32(seg + 0x10 + 0x1c, 1U);  /* resource_group_count = 1 */
    /* 64-byte IOGPUSegmentResourceDescriptorGroup at seg + 0x30:
     *   +0x00..+0x17: uint32_t resource_id[6]
     *   +0x30..+0x3b: uint16_t resource_flags[6] (0x0003 = read+write)
     *   +0x3e:        uint16_t resource_id_count (2) */
    wr32(seg + 0x30 + 0x00, surf_res_id);
    wr32(seg + 0x30 + 0x04, buf_res_id);
    wr16(seg + 0x30 + 0x30, 0x0003U);
    wr16(seg + 0x30 + 0x32, 0x0003U);
    wr16(seg + 0x30 + 0x3e, 2U);

    __asm__ volatile("dsb sy" ::: "memory");

    /* sel=25 s_submit_command_buffers: inSc={cq_id, 0, 1, 0x40}, inSt=0x40 bytes */
    uint8_t sub_args[0x40];
    memset(sub_args, 0, sizeof(sub_args));
    wr32(sub_args + 0x00, (uint32_t)(cmd_sh[1] >> 32)); /* cmd shmem id */
    wr32(sub_args + 0x04, (uint32_t)(seg_sh[1] >> 32)); /* seg shmem id */
    uint64_t sub_in[4] = { (uint64_t)cq_id, 0ULL, 1ULL, 0x40ULL };
    uint64_t sub_out = 0ULL;
    uint32_t sub_out_cnt = 1U;
    kr = mig_connect_method(agx_conn, 25, sub_in, 4, sub_args, (uint32_t)sizeof(sub_args),
                            &sub_out, &sub_out_cnt, NULL, NULL);
    con_puts("[T8110-EL0] H30 AGX submit kr="); con_hex64(kr);
    con_puts(" submitted="); con_u64(sub_out); con_puts("\n");

    /* Wait up to 3s for GPU completion (check FP32 output + IOSurface pixel) */
    volatile uint32_t *fp_out = (volatile uint32_t *)(void *)(gb + 0x1100);
    volatile uint32_t *px_out = (volatile uint32_t *)(uintptr_t)surf_va;
    for (int w = 0; w < 60; w++) {
        __asm__ volatile("dsb sy" ::: "memory");
        if (fp_out[0] != 0U && px_out[0] != 0U) break;
        msleep_approx(50U);
    }
    con_puts("[T8110-EL0] H30 GPU result fp0="); con_hex64(fp_out[0]);
    con_puts(" fp7="); con_hex64(fp_out[7]);
    con_puts(" px0="); con_hex64(px_out[0]);
    con_puts(" px_banner="); con_hex64(px_out[40U * (bpr / 4U) + 100U]);
    con_puts("\n");

    /* 12. Present GPU-rendered IOSurface through AppleCLCD2 / IOMFB -> live DCP! */
    uint64_t swap_id = 0;
    uint32_t swap_sc = 1;
    kr = mig_connect_method(fb_conn, 4, NULL, 0, NULL, 0, &swap_id, &swap_sc, NULL, NULL);
    if (kr != 0) return;

    memset(g_swap_tx, 0, sizeof(g_swap_tx));
    uint32_t sw32 = (uint32_t)swap_id;
    int32_t rect[4] = { 0, 0, (int32_t)dw, (int32_t)dh };
    uint32_t mask = 1U;
    memcpy(g_swap_tx + 0x98, &sw32, 4U);
    memcpy(g_swap_tx + 0x9c, &surf_id, 4U);
    memcpy(g_swap_tx + 0xac, rect, 16U);
    memcpy(g_swap_tx + 0x10c, rect, 16U);
    memcpy(g_swap_tx + 0x14c, &mask, 4U);

    kr = mig_connect_method(fb_conn, 5, NULL, 0, g_swap_tx, (uint32_t)sizeof(g_swap_tx),
                            NULL, NULL, NULL, NULL);
    con_puts("[T8110-EL0] H30 swap_submit kr="); con_hex64(kr);
    con_puts(" surf="); con_u64(surf_id);
    con_puts(" swap="); con_u64(swap_id); con_puts("\n");
}

void h30_entry(void) {
    run_h28_checks();
    run_h30_agx_and_display();

    for (;;) {
        msleep_approx(1000U);
    }
}
