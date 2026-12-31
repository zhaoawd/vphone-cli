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

/* MIG 205: host_get_io_main */
static uint32_t mig_host_get_io_main(uint32_t host, uint32_t *out_main) {
#pragma pack(push, 4)
    union {
        struct {
            mach_msg_header_t Head;
        } req;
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

/* MIG 2880: io_service_get_matching_service_bin (OSSerializeBinary) */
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

/* MIG 2862: io_service_open_extended */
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

/* MIG 2865: io_connect_method (inband <= 4096 bytes) */
static uint8_t g_mig_buf[8192];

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
    memcpy(p + off, &z64, 8U); off += 8U; /* ool_input */
    memcpy(p + off, &z64, 8U); off += 8U; /* ool_input_size */
    uint32_t want_st = st_out_sz ? *st_out_sz : 0U;
    uint32_t want_sc = sc_out_cnt ? *sc_out_cnt : 0U;
    memcpy(p + off, &want_st, 4U); off += 4U; /* inband_outputCnt */
    memcpy(p + off, &want_sc, 4U); off += 4U; /* scalar_outputCnt */
    memcpy(p + off, &z64, 8U); off += 8U; /* ool_output */
    memcpy(p + off, &z64, 8U); off += 8U; /* ool_output_size */

    hdr->msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
    hdr->msgh_size = (uint32_t)off;
    hdr->msgh_remote_port = conn;
    hdr->msgh_local_port = g_reply_port;
    hdr->msgh_id = 2865;

    uint32_t kr = do_mach_rpc(p, (uint32_t)off, 4300U);
    if (kr != 0) return kr;

    /* Reply layout: Head(24) + NDR(8) + RetCode(4) + inband_outputCnt(4) + inband_output[aligned]
     *               + scalar_outputCnt(4) + scalar_output[8*cnt] + ool_output_size(8) */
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

/* ==================== H29 Deterministic Test Pattern Renderer (1080x2340 BGRA) ==================== */

static void draw_h29_frame(uint8_t *base, uint32_t w, uint32_t h, uint32_t stride) {
    /* 8 SMPTE-style BGRA bars (little-endian 0xAARRGGBB -> bytes B,G,R,A) */
    static const uint32_t bars[8] = {
        0xFFFFFFFFU, /* White   */
        0xFFFFE500U, /* Yellow  */
        0xFF00E5FFU, /* Cyan    */
        0xFF00E540U, /* Green   */
        0xFFE500FFU, /* Magenta */
        0xFFFF2020U, /* Red     */
        0xFF2050FFU, /* Blue    */
        0xFF141820U, /* Charcoal */
    };
    for (uint32_t y = 0; y < h; y++) {
        uint32_t *row = (uint32_t *)(void *)(base + (size_t)y * stride);
        uint32_t base_col = 0xFF1A4FD6U; /* Royal blue top banner */
        if (y < 240U) {
            for (uint32_t x = 0; x < w; x++) row[x] = base_col;
        } else if (y < h / 2U) {
            for (uint32_t x = 0; x < w; x++) {
                uint32_t bi = (x * 8U) / w;
                if (bi > 7U) bi = 7U;
                row[x] = bars[bi];
            }
        } else {
            uint32_t c_left  = (y < (h * 3U) / 4U) ? 0xFF10B981U : 0xFFEF4444U; /* Emerald / Crimson */
            uint32_t c_right = (y < (h * 3U) / 4U) ? 0xFFF59E0BU : 0xFF8B5CF6U; /* Amber   / Violet  */
            uint32_t mid = w / 2U;
            for (uint32_t x = 0; x < mid; x++) row[x] = c_left;
            for (uint32_t x = mid; x < w; x++) row[x] = c_right;
        }
        /* Crisp 16px white frame border */
        if (y < 16U || y >= h - 16U) {
            for (uint32_t x = 0; x < w; x++) row[x] = 0xFFFFFFFFU;
        } else {
            for (uint32_t x = 0; x < 16U; x++) row[x] = 0xFFFFFFFFU;
            for (uint32_t x = w - 16U; x < w; x++) row[x] = 0xFFFFFFFFU;
        }
        /* 64x64 corner fiducial squares inset at (16,16) for exact programmatic pixel checks */
        if (y >= 16U && y < 80U) {
            for (uint32_t x = 16U; x < 80U; x++) row[x] = 0xFFFF0000U;            /* TL: pure Red */
            for (uint32_t x = w - 80U; x < w - 16U; x++) row[x] = 0xFF00FF00U;    /* TR: pure Green */
        } else if (y >= h - 80U && y < h - 16U) {
            for (uint32_t x = 16U; x < 80U; x++) row[x] = 0xFF0000FFU;            /* BL: pure Blue */
            for (uint32_t x = w - 80U; x < w - 16U; x++) row[x] = 0xFFFFFF00U;    /* BR: pure Yellow */
        }
    }
    __asm__ volatile("dsb sy" ::: "memory");
}

/* Append (key, uint32) pair to an OSSerializeBinary dictionary buffer. */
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

/* ==================== Entry Point (_h29_entry) ==================== */

static uint8_t g_surf_out[0xc68];
static uint8_t g_swap_tx[0x6e0];

static void run_h28_checks(void) {
    int64_t fd = bsd_syscall6(5 /* SYS_open */, (uint64_t)(uintptr_t)"/dev/console", 2 /* O_RDWR */, 0, 0, 0, 0);
    g_fd = (fd >= 0) ? (int)fd : 1;

    int64_t pid = bsd_syscall6(20 /* SYS_getpid */, 0, 0, 0, 0, 0, 0);
    con_puts("[T8110-EL0] /sbin/launchd alive! pid=");
    con_u64((uint64_t)pid);
    con_puts("\n");

    g_cow_sentinel = 0x81104828ULL;
    if (g_cow_sentinel != 0x81104828ULL) con_puts("[T8110-EL0] data rw err\n");

    int mib[2];
    char sbuf[64];
    size_t slen = sizeof(sbuf);
    mib[0] = 6; mib[1] = 1; /* CTL_HW, HW_MACHINE */
    if (bsd_syscall6(202 /* SYS_sysctl */, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)sbuf,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0 && slen > 1) {
        con_puts("[T8110-EL0] machine="); con_write(sbuf, slen - 1);
    }
    slen = sizeof(sbuf);
    mib[0] = 1; mib[1] = 2; /* CTL_KERN, KERN_OSRELEASE */
    if (bsd_syscall6(202, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)sbuf,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0 && slen > 1) {
        con_puts(" os="); con_write(sbuf, slen - 1);
    }
    uint32_t ncpu = 0; slen = sizeof(ncpu);
    mib[0] = 6; mib[1] = 3; /* CTL_HW, HW_NCPU */
    if (bsd_syscall6(202, (uint64_t)(uintptr_t)mib, 2, (uint64_t)(uintptr_t)&ncpu,
                     (uint64_t)(uintptr_t)&slen, 0, 0) == 0) {
        con_puts(" ncpu="); con_u64(ncpu);
    }
    con_puts("\n");

    int64_t is_child = 0;
    int64_t fpid = bsd_fork(&is_child);
    if (fpid >= 0 && is_child != 0) {
        g_cow_sentinel = 0xBEEF002AULL;
        int64_t cpid = bsd_syscall6(20, 0, 0, 0, 0, 0, 0);
        con_puts("[T8110-EL0] fork+CoW child ok!  pid=");
        con_u64((uint64_t)cpid);
        con_puts("\n");
        bsd_syscall6(1 /* SYS_exit */, 0x2A, 0, 0, 0, 0, 0);
        for (;;) {}
    } else if (fpid > 0) {
        int status = 0;
        (void)bsd_syscall6(7 /* SYS_wait4 */, (uint64_t)fpid, (uint64_t)(uintptr_t)&status, 0, 0, 0, 0);
        static const char hex[] = "0123456789ABCDEF";
        uint32_t ec = ((uint32_t)status >> 8) & 0xffU;
        char eb[3] = { hex[(ec >> 4) & 0xfU], hex[ec & 0xfU], '\n' };
        con_puts("[T8110-EL0] wait4 reaped child exit=");
        con_write(eb, 3);
    }
}

static void run_h29_display(void) {
    uint32_t host = mach_trap0(-29); /* host_self_trap */
    uint32_t task = mach_trap0(-28); /* task_self_trap */
    uint32_t mpo[6] = { 0x00001000U /* MPO_REPLY_PORT */, 0, 0, 0, 0, 0 };
    uint32_t rport = 0;
    {
        register uint64_t x0 __asm__("x0") = task;
        register uint64_t x1 __asm__("x1") = (uint64_t)(uintptr_t)mpo;
        register uint64_t x2 __asm__("x2") = 0;
        register uint64_t x3 __asm__("x3") = (uint64_t)(uintptr_t)&rport;
        register int64_t x16 __asm__("x16") = -24; /* _kernelrpc_mach_port_construct_trap */
        __asm__ volatile("svc #0x80" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x3), "r"(x16) : "memory", "cc");
        g_reply_port = (x0 == 0 && rport != 0) ? rport : mach_trap0(-26);
    }

    con_puts("[T8110-EL0] H29 mach host="); con_hex64(host);
    con_puts(" task="); con_hex64(task);
    con_puts(" reply="); con_hex64(g_reply_port); con_puts("\n");

    uint32_t io_main = 0;
    uint32_t kr = mig_host_get_io_main(host, &io_main);
    con_puts("[T8110-EL0] H29 io_main kr="); con_hex64(kr);
    con_puts(" port="); con_hex64(io_main); con_puts("\n");
    if (kr != 0 || io_main == 0) return;

    uint32_t surf_svc = 0, surf_conn = 0;
    kr = mig_get_matching_service(io_main,
        "IOSurfaceRoot", &surf_svc);
    con_puts("[T8110-EL0] H29 IOSurfaceRoot svc kr="); con_hex64(kr);
    con_puts(" port="); con_hex64(surf_svc); con_puts("\n");
    if (kr != 0 || surf_svc == 0) return;

    kr = mig_service_open(surf_svc, task, 0, &surf_conn);
    con_puts("[T8110-EL0] H29 IOSurfaceRoot open kr="); con_hex64(kr);
    con_puts(" conn="); con_hex64(surf_conn); con_puts("\n");
    if (kr != 0 || surf_conn == 0) return;

    uint32_t fb_svc = 0, fb_conn = 0;
    for (int tries = 0; tries < 75; tries++) {
        kr = mig_get_matching_service(io_main,
            "AppleCLCD2", &fb_svc);
        if (kr == 0 && fb_svc != 0) break;
        struct { int64_t tv_sec; int64_t tv_usec; } wtv = { 0, 200000 };
        (void)bsd_syscall6(93, 0, 0, 0, 0, (uint64_t)(uintptr_t)&wtv, 0);
    }
    kr = mig_get_matching_service(io_main,
        "AppleCLCD2", &fb_svc);
    if (kr != 0 || fb_svc == 0) {
        kr = mig_get_matching_service(io_main,
            "IOMobileFramebufferAP", &fb_svc);
    }
    con_puts("[T8110-EL0] H29 IOMFB svc kr="); con_hex64(kr);
    con_puts(" port="); con_hex64(fb_svc); con_puts("\n");
    if (kr != 0 || fb_svc == 0) return;

    kr = mig_service_open(fb_svc, task, 0, &fb_conn);
    con_puts("[T8110-EL0] H29 IOMFB open kr="); con_hex64(kr);
    con_puts(" conn="); con_hex64(fb_conn); con_puts("\n");
    if (kr != 0 || fb_conn == 0) return;

    uint64_t disp_sz[2] = { 0, 0 };
    uint32_t disp_sc_out = 2;
    kr = mig_connect_method(fb_conn, 8 /* get_display_size */, NULL, 0, NULL, 0,
                            disp_sz, &disp_sc_out, NULL, NULL);
    uint32_t dw = (uint32_t)disp_sz[0];
    uint32_t dh = (uint32_t)disp_sz[1];
    con_puts("[T8110-EL0] H29 get_display_size kr="); con_hex64(kr);
    con_puts(" "); con_u64(dw); con_puts("x"); con_u64(dh); con_puts("\n");
    if (dw == 0 || dh == 0) { dw = 1080U; dh = 2340U; }

    /* Ensure display power is ON (sel=12 request_power_change(1)) */
    uint64_t pwr_in = 1ULL;
    kr = mig_connect_method(fb_conn, 12, &pwr_in, 1, NULL, 0, NULL, NULL, NULL, NULL);
    con_puts("[T8110-EL0] H29 request_power_change(1) kr="); con_hex64(kr); con_puts("\n");

    /* Create BGRA IOSurface via sel=0 (OSSerializeBinary dict with IOSurfaceCacheMode=0x700 for IOMFB RT fetch) */
    uint32_t bpr = (dw * 4U + 63U) & ~63U;
    uint32_t alloc_sz = bpr * dh;
    uint8_t dict[512];
    size_t dpos = 0;
    uint32_t sig = 0x000000d3U, dhdr = 0x81000007U;
    memcpy(dict + dpos, &sig, 4U);  dpos += 4U;
    memcpy(dict + dpos, &dhdr, 4U); dpos += 4U;
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceWidth",           dw,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceHeight",          dh,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfacePixelFormat",     0x42475241U, 0); /* 'BGRA' */
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceBytesPerElement", 4U,          0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceBytesPerRow",     bpr,         0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceAllocSize",       alloc_sz,    0);
    dpos = osbin_put_u32(dict, dpos, "IOSurfaceCacheMode",       0x700U,      1);

    uint64_t create_flags = 0ULL;
    uint32_t out_sz = (uint32_t)sizeof(g_surf_out);
    memset(g_surf_out, 0, sizeof(g_surf_out));
    kr = mig_connect_method(surf_conn, 0 /* create_surface */, &create_flags, 1,
                            dict, (uint32_t)dpos,
                            NULL, NULL, g_surf_out, &out_sz);
    uint64_t surf_va = 0;
    uint32_t surf_id = 0;
    uint64_t got_alloc = 0;
    memcpy(&surf_va, g_surf_out + 0x00, 8U);
    memcpy(&surf_id, g_surf_out + 0x18, 4U);
    memcpy(&got_alloc, g_surf_out + 0x20, 8U);
    con_puts("[T8110-EL0] H29 IOSurface create kr="); con_hex64(kr);
    con_puts(" id="); con_u64(surf_id);
    con_puts(" va="); con_hex64(surf_va);
    con_puts(" sz="); con_u64(got_alloc); con_puts("\n");
    if (kr != 0 || surf_va == 0 || surf_id == 0) return;

    /* Lock (sel=2), draw deterministic BGRA test pattern, unlock (sel=3) */
    uint32_t lock_in[3] = { surf_id, 0U, 0U };
    uint32_t lock_out_sz = (uint32_t)sizeof(g_surf_out);
    uint32_t lkr = mig_connect_method(surf_conn, 2, NULL, 0, lock_in, 12U,
                                      NULL, NULL, g_surf_out, &lock_out_sz);
    draw_h29_frame((uint8_t *)(uintptr_t)surf_va, dw, dh, bpr);
    uint32_t seed_out = 0;
    uint32_t u_out_sz = 4U;
    uint32_t ukr = mig_connect_method(surf_conn, 3, NULL, 0, lock_in, 12U,
                                      NULL, NULL, &seed_out, &u_out_sz);
    con_puts("[T8110-EL0] H29 IOSurface draw done lock_kr="); con_hex64(lkr);
    con_puts(" unlock_kr="); con_hex64(ukr); con_puts("\n");

    /* IOMFB swap_start (sel=4) */
    uint64_t swap_id = 0;
    uint32_t swap_sc = 1;
    kr = mig_connect_method(fb_conn, 4, NULL, 0, NULL, 0, &swap_id, &swap_sc, NULL, NULL);
    con_puts("[T8110-EL0] H29 swap_start kr="); con_hex64(kr);
    con_puts(" swap_id="); con_u64(swap_id); con_puts("\n");
    if (kr != 0) return;

    /* IOMFB swap_submit (sel=5, 0x6e0-byte CLCDTransaction) */
    memset(g_swap_tx, 0, sizeof(g_swap_tx));
    uint32_t sw32 = (uint32_t)swap_id;
    int32_t rect[4] = { 0, 0, (int32_t)dw, (int32_t)dh };
    uint32_t mask = 1U;
    memcpy(g_swap_tx + 0x98, &sw32, 4U);
    memcpy(g_swap_tx + 0x9c, &surf_id, 4U);
    memcpy(g_swap_tx + 0xac, rect, 16U);   /* srcRect[0] */
    memcpy(g_swap_tx + 0x10c, rect, 16U);  /* dstRect[0] */
    memcpy(g_swap_tx + 0x14c, &mask, 4U);  /* layer_mask = bit 0 */

    kr = mig_connect_method(fb_conn, 5, NULL, 0, g_swap_tx, (uint32_t)sizeof(g_swap_tx),
                            NULL, NULL, NULL, NULL);
    con_puts("[T8110-EL0] H29 swap_submit kr="); con_hex64(kr);
    con_puts(" surf="); con_u64(surf_id);
    con_puts(" swap="); con_u64(swap_id); con_puts("\n");
}

void h29_entry(void) {
    run_h28_checks();
    run_h29_display();

    /* Stay alive cleanly as PID 1 via select(1s) */
    for (;;) {
        struct { int64_t tv_sec; int64_t tv_usec; } tv = { 1, 0 };
        (void)bsd_syscall6(93 /* SYS_select */, 0, 0, 0, 0, (uint64_t)(uintptr_t)&tv, 0);
    }
}
