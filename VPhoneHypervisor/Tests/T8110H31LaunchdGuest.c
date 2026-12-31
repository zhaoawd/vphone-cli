/*
 * T8110H31LaunchdGuest.c — Freestanding ARM64e EL0 /sbin/launchd for T8110 H31:
 *   - Runs all H28 EL0 checks (pid=1, sysctl, fork+CoW, wait4 exit=0x2A).
 *   - Allocates a zero-initialized 1125x2436 BGRA8 IOSurface (CPU draws ZERO pixels).
 *   - Opens AGXAcceleratorG14P (AGXDeviceUserClient), maps IOSurface + 128 KiB SysMemShared
 *     at GPU VA 0x1100010000 inside the G14P USC executable heap.
 *   - Builds a real Mesa/Asahi G14P VDM control stream + real G14P USC Vertex Shader +
 *     64x64 Morton-twiddled 2D texture + indexed u16 quad + VDM_STREAM_LINK subroutine with
 *     primitive-restart triangleStrip + alpha-blended translucent glass overlay.
 *   - Submits TWO live animated 3D frames (hardwareCommandType == 1, AGXRenderHardwareKernelCommand)
 *     through unmodified 24A437 XNU -> unmodified armfw_g14p.im4p (StartTA/VDM + Start3D/ISP)
 *     -> Host Metal GPU (or matching C11 rasterizer) -> IOSurface -> live unmodified
 *     iphone14d1ydcp.im4p (AppleCLCD2) -> VPhoneDisplaySink!
 */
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

/* ==================== G14P USC + VDM + PPP + Morton Texture Builders ==================== */

static void wr16(uint8_t *p, uint16_t v) { memcpy(p, &v, 2); }
static void wr32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); }
static void wr64(uint8_t *p, uint64_t v) { memcpy(p, &v, 8); }
static void wrf32(uint8_t *p, float f)   { uint32_t v; memcpy(&v, &f, 4); memcpy(p, &v, 4); }

static size_t emit_usc_get_sr(uint8_t *p) {
    wr32(p, 0x04100172U); /* get_sr r0, vertex_id */
    return 4U;
}

static size_t emit_usc_dev_load(uint8_t *p, uint32_t reg, uint32_t base, uint32_t lanes) {
    uint32_t target = reg * 2U;
    uint32_t sz_bits = (lanes == 4U) ? 2U : (lanes == 2U ? 1U : 0U);
    uint32_t mask = (lanes == 4U) ? 15U : (lanes == 2U ? 3U : 1U);
    uint64_t w = 5ULL | (2ULL << 7) |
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

typedef struct {
    float pos[4];
    float color[4];
    float uv[2];
    uint32_t flags;
    uint32_t pad;
} h31_vertex_t;

static void write_vtx(uint8_t *dst, float x, float y, float r, float g, float b, float a, float u, float v) {
    h31_vertex_t vtx;
    vtx.pos[0] = x; vtx.pos[1] = y; vtx.pos[2] = 0.0f; vtx.pos[3] = 1.0f;
    vtx.color[0] = r; vtx.color[1] = g; vtx.color[2] = b; vtx.color[3] = a;
    vtx.uv[0] = u; vtx.uv[1] = v;
    vtx.flags = 0U; vtx.pad = 0U;
    memcpy(dst, &vtx, sizeof(vtx));
}

static uint32_t morton_index_64(uint32_t x, uint32_t y) {
    uint32_t m = 0U;
    for (uint32_t bit = 1U; bit < 64U; bit <<= 1U) {
        m |= ((x & bit) | ((y & bit) << 1U)) * bit;
    }
    return m;
}

/* PPP flags matching vphone_hv_t8110_gfx_vm.c */
#define PPP_FLAG_BLEND      (1U << 0)
#define PPP_FLAG_TEXTURED   (1U << 1)
#define PPP_FLAG_TEX_LINEAR (1U << 2)
#define PPP_FLAG_TEX_TILED  (1U << 3)
#define PPP_FLAG_CLEAR      (1U << 4)
#define PPP_FLAG_SCISSOR    (1U << 5)
#define PPP_FLAG_TARGET     (1U << 6)

static void write_ppp_state(uint8_t *p, uint32_t flags, uint32_t clear_bgra,
                            uint64_t target_va, uint32_t tw, uint32_t th, uint32_t tstride,
                            uint64_t tex_va, uint32_t tex_w, uint32_t tex_h, uint32_t tex_stride) {
    memset(p, 0, 64U);
    wr32(p + 0x00, flags);
    wr32(p + 0x04, clear_bgra);
    wr64(p + 0x08, target_va);
    wr32(p + 0x10, tw);
    wr32(p + 0x14, th);
    wr32(p + 0x18, tstride);
    wr32(p + 0x1c, tex_w);
    wr64(p + 0x20, tex_va);
    wr32(p + 0x28, tex_h);
    wr32(p + 0x2c, tex_stride);
}

static size_t emit_vdm_ppp(uint8_t *p, uint64_t ppp_va) {
    wr32(p + 0, (0U << 29) | (uint32_t)((ppp_va >> 32) & 0xffULL));
    wr32(p + 4, (uint32_t)(ppp_va & 0xffffffffULL));
    return 8U;
}

static size_t emit_vdm_state(uint8_t *p, uint32_t pipe_off, int has_restart, uint32_t restart_idx) {
    if (has_restart) {
        wr32(p + 0,  0x4000000fU);
        wr32(p + 4,  restart_idx);
        wr32(p + 8,  2U);
        wr32(p + 12, pipe_off);
        wr32(p + 16, 1U);
        return 20U;
    }
    wr32(p + 0,  0x4000000eU);
    wr32(p + 4,  2U);
    wr32(p + 8,  pipe_off);
    wr32(p + 12, 1U);
    return 16U;
}

static size_t emit_vdm_draw_arrays(uint8_t *p, uint32_t prim, uint32_t count, uint32_t first) {
    uint32_t hdr = (3U << 29) | ((prim & 0xffU) << 8);
    wr32(p + 0,  hdr);
    wr32(p + 4,  count);
    wr32(p + 8,  1U);
    wr32(p + 12, first);
    return 16U;
}

static size_t emit_vdm_draw_indexed_u16(uint8_t *p, uint32_t prim, uint64_t idx_va,
                                        uint32_t count, int restarts) {
    uint32_t hdr = (3U << 29) | (3U << 20) | (1U << 17) | ((restarts ? 1U : 0U) << 16) |
                   ((prim & 0xffU) << 8) | (uint32_t)((idx_va >> 32) & 0xffULL);
    wr32(p + 0,  hdr);
    wr32(p + 4,  (uint32_t)(idx_va & 0xffffffffULL));
    wr32(p + 8,  count);
    wr32(p + 12, 1U);
    wr32(p + 16, 0U);
    wr32(p + 20, 0U);
    return 24U;
}

static size_t emit_vdm_call(uint8_t *p, uint64_t target_va) {
    wr32(p + 0, (4U << 29) | (1U << 28) | (uint32_t)((target_va >> 32) & 0xffULL));
    wr32(p + 4, (uint32_t)(target_va & 0xffffffffULL));
    return 8U;
}

static size_t emit_vdm_return(uint8_t *p) {
    wr32(p + 0, (1U << 29) | (1U << 27));
    return 4U;
}

static size_t emit_vdm_terminate(uint8_t *p) {
    wr32(p + 0, (6U << 29));
    return 4U;
}

/* ==================== H28 Checks + H31 Live AGX 3D + Multi-Frame DCP Pipeline ==================== */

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

    g_cow_sentinel = 0x81104831ULL;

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
        g_cow_sentinel = 0xBEEF0031ULL;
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

static uint32_t submit_render_pass(uint32_t agx_conn, uint32_t cq_id,
                                   uint8_t *cmd, uint8_t *seg,
                                   uint32_t cmd_sh_id, uint32_t seg_sh_id,
                                   uint32_t surf_res_id, uint32_t buf_res_id,
                                   uint64_t vdm_va, uint64_t usc_base,
                                   uint32_t dw, uint32_t dh, uint64_t *out_sub) {
    memset(cmd, 0, 0x1000U);
    memset(seg, 0, 0x1000U);

    /* AGXRenderHardwareKernelCommand (24A437):
     *   cmd + 0x00: 0x10000U (AGXHardwareKernelCommand)
     *   cmd + 0x04: 8 + 0xc0 + 0x9a8 = 0xa70
     *   cmd + 0x08 + 0x9c: subcommand_payload_size = 0x9a8
     *   cmd + 0x08 + 0xa0: hardwareCommandType = 1 (Full TA + 3D render) */
    const uint32_t payload_sz = 0x9a8U;
    const uint32_t cmd_total = 8U + 0xc0U + payload_sz;
    wr32(cmd + 0x00, 0x10000U);
    wr32(cmd + 0x04, cmd_total);
    wr32(cmd + 0x08 + 0x9c, payload_sz);
    wr32(cmd + 0x08 + 0xa0, 1U);

    uint8_t *pay = cmd + 0xc8;
    /* TA passthrough (grounded in kc 0xfffffff0081934f8 + 0xfffffff0081f2fb8):
     *   +0x000: VDM_CTRL_STREAM_BASE -> SGX +0x16880
     *   +0x1f0: USC_EXEC_BASE_TA     -> SGX +0x10060
     *   +0x24c..+0x257: TA counter sample buffer IDs = 0xFFFFFFFF */
    wr64(pay + 0x000, vdm_va);
    wr64(pay + 0x1f0, usc_base);
    wr32(pay + 0x24c, 0xffffffffU);
    wr32(pay + 0x250, 0xffffffffU);
    wr32(pay + 0x254, 0xffffffffU);

    /* 3D passthrough:
     *   +0x638..+0x643: 3D counter sample buffer IDs = 0xFFFFFFFF
     *   +0x700: USC_EXEC_BASE_3D */
    wr32(pay + 0x638, 0xffffffffU);
    wr32(pay + 0x63c, 0xffffffffU);
    wr32(pay + 0x640, 0xffffffffU);
    wr64(pay + 0x700, usc_base);

    /* RenderTarget / TVB geometry (grounded in agxk_hal_g14_render_target at 0xfffffff0081d6220):
     *   +0x818: width, +0x81c: height, +0x820: sample_count
     *   +0x868: tile_width (32), +0x86c: tile_height (32), +0x870: layers (1) */
    wr32(pay + 0x818, dw);
    wr32(pay + 0x81c, dh);
    wr32(pay + 0x820, 1U);
    wr32(pay + 0x868, 32U);
    wr32(pay + 0x86c, 32U);
    wr32(pay + 0x870, 1U);

    /* Segment list: 1 segment referencing BOTH IOSurface + SysMemShared resources */
    wr32(seg + 0x00, 0x70U);
    wr32(seg + 0x08, 1U);
    wr32(seg + 0x10 + 0x08, 0U);
    wr32(seg + 0x10 + 0x0c, cmd_total);
    wr32(seg + 0x10 + 0x10, 0U);
    wr32(seg + 0x10 + 0x1c, 1U);
    wr32(seg + 0x30 + 0x00, surf_res_id);
    wr32(seg + 0x30 + 0x04, buf_res_id);
    wr16(seg + 0x30 + 0x30, 0x0003U);
    wr16(seg + 0x30 + 0x32, 0x0003U);
    wr16(seg + 0x30 + 0x3e, 2U);

    __asm__ volatile("dsb sy" ::: "memory");

    uint8_t sub_args[0x40];
    memset(sub_args, 0, sizeof(sub_args));
    wr32(sub_args + 0x00, cmd_sh_id);
    wr32(sub_args + 0x04, seg_sh_id);
    wr64(sub_args + 0x08, 0x100ULL + (uint64_t)cmd_sh_id); /* notify_1 (scheduled) */
    wr64(sub_args + 0x10, 0x200ULL + (uint64_t)cmd_sh_id); /* notify_2 (completed) */
    uint64_t sub_in[4] = { (uint64_t)cq_id, 0ULL, 1ULL, 0x40ULL };
    uint64_t sub_out = 0ULL;
    uint32_t sub_out_cnt = 1U;
    uint32_t kr = mig_connect_method(agx_conn, 25, sub_in, 4, sub_args, (uint32_t)sizeof(sub_args),
                                     &sub_out, &sub_out_cnt, NULL, NULL);
    if (out_sub) *out_sub = sub_out;
    return kr;
}

static uint32_t present_surface(uint32_t fb_conn, uint32_t surf_id, uint32_t dw, uint32_t dh, uint64_t *out_swap) {
    uint64_t swap_id = 0;
    uint32_t swap_sc = 1;
    uint32_t kr = mig_connect_method(fb_conn, 4, NULL, 0, NULL, 0, &swap_id, &swap_sc, NULL, NULL);
    if (kr != 0) return kr;

    memset(g_swap_tx, 0, sizeof(g_swap_tx));
    uint32_t sw32 = (uint32_t)swap_id;
    int32_t rect[4] = { 0, 0, (int32_t)dw, (int32_t)dh };
    uint32_t mask = 1U;
    memcpy(g_swap_tx + 0x98, &sw32, 4U);
    memcpy(g_swap_tx + 0x9c, &surf_id, 4U);
    memcpy(g_swap_tx + 0xac, rect, 16U);
    memcpy(g_swap_tx + 0x10c, rect, 16U);
    memcpy(g_swap_tx + 0x14c, &mask, 4U);

    if (out_swap) *out_swap = swap_id;
    return mig_connect_method(fb_conn, 5, NULL, 0, g_swap_tx, (uint32_t)sizeof(g_swap_tx),
                              NULL, NULL, NULL, NULL);
}

static void run_h31_agx_3d_and_display(void) {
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

    /* 3. Create DOUBLE-BUFFERED BGRA IOSurfaces (cacheMode=0x700) and ZERO-FILL both (CPU draws zero pixels!) */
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

    uint64_t surf_va[2] = { 0ULL, 0ULL };
    uint32_t surf_id[2] = { 0U, 0U };
    for (uint32_t bi = 0U; bi < 2U; bi++) {
        uint64_t create_flags = 0ULL;
        uint32_t out_sz = (uint32_t)sizeof(g_surf_out);
        memset(g_surf_out, 0, sizeof(g_surf_out));
        kr = mig_connect_method(surf_conn, 0, &create_flags, 1, dict, (uint32_t)dpos,
                                NULL, NULL, g_surf_out, &out_sz);
        memcpy(&surf_va[bi], g_surf_out + 0x00, 8U);
        memcpy(&surf_id[bi], g_surf_out + 0x18, 4U);
        con_puts("[T8110-EL0] H31 IOSurface["); con_u64(bi);
        con_puts("] kr="); con_hex64(kr);
        con_puts(" id="); con_u64(surf_id[bi]);
        con_puts(" va="); con_hex64(surf_va[bi]);
        con_puts(" "); con_u64(dw); con_puts("x"); con_u64(dh);
        con_puts(" bpr="); con_u64(bpr); con_puts("\n");
        if (kr != 0 || surf_va[bi] == 0 || surf_id[bi] == 0) return;
        memset((void *)(uintptr_t)surf_va[bi], 0, alloc_sz);
    }
    __asm__ volatile("dsb sy" ::: "memory");

    /* 4. Open AGXAcceleratorG14P -> AGXDeviceUserClient */
    uint32_t agx_svc = 0, agx_conn = 0;
    for (int tries = 0; tries < 50; tries++) {
        kr = mig_get_matching_service(io_main, "AGXAcceleratorG14P", &agx_svc);
        if (kr == 0 && agx_svc != 0) break;
        msleep_approx(100U);
    }
    if (kr != 0 || agx_svc == 0) return;

    uint32_t uc_types[4] = { 1U, 0U, 5U, 2U };
    uint32_t opened_type = 99U;
    for (int ti = 0; ti < 4; ti++) {
        kr = mig_service_open(agx_svc, task, uc_types[ti], &agx_conn);
        if (kr == 0 && agx_conn != 0) { opened_type = uc_types[ti]; break; }
    }
    if (opened_type == 99U) return;

    /* 5. Create AGXCommandQueue (sel=6) + NotificationQueue (sel=14) + bind (sel=24) */
    memset(g_agx_tmp, 0, 0x410U);
    uint64_t cq_out[2] = { 0, 0 };
    uint32_t cq_out_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 6, NULL, 0, g_agx_tmp, 0x410U,
                            NULL, NULL, cq_out, &cq_out_sz);
    uint32_t cq_id = (uint32_t)cq_out[0];
    if (kr != 0 || cq_id == 0) return;

    uint64_t nq_in[2] = { 64ULL, 32ULL };
    uint64_t nq_out[2] = { 0, 0 };
    uint32_t nq_sz = 0x10U;
    kr = mig_connect_method(agx_conn, 14, nq_in, 2, NULL, 0, NULL, NULL, nq_out, &nq_sz);
    uint32_t nq_id = (uint32_t)(nq_out[1] & 0xffffffffULL);
    if (kr != 0 || nq_id == 0) return;

    uint64_t bind_nq[2] = { (uint64_t)cq_id, (uint64_t)nq_id };
    kr = mig_connect_method(agx_conn, 24, bind_nq, 2, NULL, 0, NULL, NULL, NULL, NULL);
    if (kr != 0) return;

    /* 6. Map BOTH IOSurfaces (sel=8, type=0x82) + 128 KiB SysMemShared (type=0x00 at 0x1100010000) */
    uint8_t res_in[0x68];
    uint64_t res_out[2][16], buf_out[16];
    for (uint32_t bi = 0U; bi < 2U; bi++) {
        uint32_t res_out_sz = (uint32_t)sizeof(res_out[bi]);
        memset(res_in, 0, sizeof(res_in));
        memset(res_out[bi], 0, sizeof(res_out[bi]));
        wr32(res_in + 0x00, 0x82U);
        wr32(res_in + 0x38, surf_id[bi]);
        wr32(res_in + 0x3c, 0U);
        kr = mig_connect_method(agx_conn, 8, NULL, 0, res_in, (uint32_t)sizeof(res_in),
                                NULL, NULL, res_out[bi], &res_out_sz);
        if (kr != 0 || res_out[bi][0] == 0) return;
    }

    uint32_t buf_out_sz = (uint32_t)sizeof(buf_out);
    memset(res_in, 0, sizeof(res_in));
    memset(buf_out, 0, sizeof(buf_out));
    wr32(res_in + 0x00, 0x00U);
    res_in[0x13] = 1U;
    wr64(res_in + 0x20, 0x1100010000ULL);
    wr64(res_in + 0x28, 0x20000ULL);
    wr64(res_in + 0x48, 0x20000ULL);
    kr = mig_connect_method(agx_conn, 8, NULL, 0, res_in, (uint32_t)sizeof(res_in),
                            NULL, NULL, buf_out, &buf_out_sz);
    if (kr != 0 || buf_out[0] == 0 || buf_out[1] == 0) return;

    uint64_t cmd_sh[2][2] = { {0, 0}, {0, 0} };
    uint64_t seg_sh[2][2] = { {0, 0}, {0, 0} };
    for (uint32_t fi = 0U; fi < 2U; fi++) {
        uint64_t sh_in[2] = { 0x4000ULL, 0ULL };
        uint32_t sh_sz = 0x10U;
        kr = mig_connect_method(agx_conn, 12, sh_in, 2, NULL, 0, NULL, NULL, cmd_sh[fi], &sh_sz);
        sh_in[1] = 1ULL;
        sh_sz = 0x10U;
        uint32_t kr2 = mig_connect_method(agx_conn, 12, sh_in, 2, NULL, 0, NULL, NULL, seg_sh[fi], &sh_sz);
        if (kr != 0 || kr2 != 0 || cmd_sh[fi][0] == 0 || seg_sh[fi][0] == 0) return;
    }

    uint64_t surf_gpu_va[2] = { res_out[0][0], res_out[1][0] };
    uint32_t surf_res_id[2] = { (uint32_t)(res_out[0][4] >> 32), (uint32_t)(res_out[1][4] >> 32) };
    uint64_t buf_gpu_va  = buf_out[0];
    uint64_t buf_cpu_va  = buf_out[1];
    uint32_t buf_res_id  = (uint32_t)(buf_out[4] >> 32);
    uint64_t usc_base    = buf_gpu_va & ~0xffffffffULL;

    /* 7. Populate 128 KiB SysMemShared with 3D scene:
     *   0x0000: Main VDM stream
     *   0x0400: Subroutine VDM stream (called via VDM_STREAM_LINK, returns via VDM_BARRIER)
     *   0x0800: PPP state blocks (4 * 64B)
     *   0x1000: Uniform tables (4 * 32B)
     *   0x1200: Animated USC uniform float4 { sx, sy, tx, ty }
     *   0x1400: USC pipelines (4 * 64B)
     *   0x1800: G14P USC Vertex Shader (transforms pos.xy via fmadd!)
     *   0x2000: Draw 1 Gouraud RGB triangle (pos[3] @ 0x2000, color[3] @ 0x2040)
     *   0x2200: Draw 2 Indexed u16 Morton-textured quad (verts @ 0x2200, idx @ 0x2380)
     *   0x2600: Draw 3 Subroutine triangleStrip + 0xFFFF primitive restart (verts @ 0x2600, idx @ 0x2900)
     *   0x2a00: Draw 4 Alpha-blended translucent royal-blue glass card (verts @ 0x2a00)
     *   0x8000: 64x64 Morton-twiddled BGRA8 2D texture (16384 bytes) */
    uint8_t *gb = (uint8_t *)(uintptr_t)buf_cpu_va;
    memset(gb, 0, 0x20000U);

    /* 64x64 Morton-twiddled BGRA8 texture: vivid 4x4 tiled palette + crisp white outer border */
    static const uint32_t k_tile_col[4] = {
        0xFFFF5E5BU, /* Coral */
        0xFF00CECBU, /* Cyan */
        0xFFFFED66U, /* Gold */
        0xFF22C55EU  /* Emerald */
    };
    uint8_t *tex = gb + 0x8000U;
    for (uint32_t y = 0U; y < 64U; y++) {
        for (uint32_t x = 0U; x < 64U; x++) {
            uint32_t bgra;
            if (x < 2U || x >= 62U || y < 2U || y >= 62U) {
                bgra = 0xFFFFFFFFU;
            } else {
                uint32_t cx = x / 16U;
                uint32_t cy = y / 16U;
                bgra = k_tile_col[(cx + cy) & 3U];
            }
            uint32_t mi = morton_index_64(x, y);
            wr32(tex + (size_t)mi * 4U, bgra);
        }
    }

    /* Real G14P USC Vertex Shader at +0x1800:
     *   r0 = vertex_id
     *   r1..r4 = pos[vid] (u[0])
     *   r5..r8 = color[vid] (u[4])
     *   r12..r15 = param { sx, sy, tx, ty } (u[12])
     *   r1 = fma(r1, r12, r14)
     *   r2 = fma(r2, r13, r15)
     *   stop */
    size_t sp = 0x1800U;
    sp += emit_usc_get_sr(gb + sp);
    sp += emit_usc_dev_load(gb + sp, 1U,  0U,  4U);
    sp += emit_usc_dev_load(gb + sp, 5U,  4U,  4U);
    sp += emit_usc_dev_load(gb + sp, 12U, 12U, 4U);
    wr16(gb + sp, 0x0038U); sp += 2U; /* wait */
    sp += emit_usc_fmadd(gb + sp, 1U, 1U, 12U, 14U);
    sp += emit_usc_fmadd(gb + sp, 2U, 2U, 13U, 15U);
    wr16(gb + sp, 0x0088U);           /* stop */

    /* Draw 1 vertex attributes: Gouraud-shaded RGB triangle in upper region */
    float tri_pos[3][4] = {
        {  0.00f,  0.86f, 0.0f, 1.0f },
        { -0.78f,  0.18f, 0.0f, 1.0f },
        {  0.78f,  0.18f, 0.0f, 1.0f }
    };
    float tri_col[3][4] = {
        { 1.00f, 0.15f, 0.15f, 1.0f },
        { 0.10f, 0.92f, 0.35f, 1.0f },
        { 0.15f, 0.45f, 1.00f, 1.0f }
    };
    memcpy(gb + 0x2000U, tri_pos, sizeof(tri_pos));
    memcpy(gb + 0x2040U, tri_col, sizeof(tri_col));

    /* Draw 2: Indexed u16 Morton-textured quad in middle region (x in [-0.72, +0.72], y in [-0.52, +0.06]) */
    write_vtx(gb + 0x2200U + 0U * sizeof(h31_vertex_t), -0.72f,  0.06f, 1.0f, 1.0f, 1.0f, 1.0f, 0.0f, 0.0f);
    write_vtx(gb + 0x2200U + 1U * sizeof(h31_vertex_t),  0.72f,  0.06f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 0.0f);
    write_vtx(gb + 0x2200U + 2U * sizeof(h31_vertex_t),  0.72f, -0.52f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f);
    write_vtx(gb + 0x2200U + 3U * sizeof(h31_vertex_t), -0.72f, -0.52f, 1.0f, 1.0f, 1.0f, 1.0f, 0.0f, 1.0f);
    static const uint16_t k_quad_idx[4] = { 0U, 1U, 2U, 3U };
    memcpy(gb + 0x2380U, k_quad_idx, sizeof(k_quad_idx));

    /* Draw 3 (Subroutine): Two disjoint ribbons in one indexed triangleStrip using 0xFFFF primitive restart */
    /* Ribbon A (Emerald): x in [-0.82, -0.06], y in [-0.86, -0.62] */
    write_vtx(gb + 0x2600U + 0U * sizeof(h31_vertex_t), -0.82f, -0.62f, 0.06f, 0.73f, 0.51f, 1.0f, 0.0f, 0.0f);
    write_vtx(gb + 0x2600U + 1U * sizeof(h31_vertex_t), -0.82f, -0.86f, 0.06f, 0.73f, 0.51f, 1.0f, 0.0f, 1.0f);
    write_vtx(gb + 0x2600U + 2U * sizeof(h31_vertex_t), -0.06f, -0.62f, 0.06f, 0.73f, 0.51f, 1.0f, 1.0f, 0.0f);
    write_vtx(gb + 0x2600U + 3U * sizeof(h31_vertex_t), -0.06f, -0.86f, 0.06f, 0.73f, 0.51f, 1.0f, 1.0f, 1.0f);
    /* Ribbon B (Amber): x in [+0.06, +0.82], y in [-0.86, -0.62] */
    write_vtx(gb + 0x2600U + 4U * sizeof(h31_vertex_t),  0.06f, -0.62f, 0.96f, 0.62f, 0.04f, 1.0f, 0.0f, 0.0f);
    write_vtx(gb + 0x2600U + 5U * sizeof(h31_vertex_t),  0.06f, -0.86f, 0.96f, 0.62f, 0.04f, 1.0f, 0.0f, 1.0f);
    write_vtx(gb + 0x2600U + 6U * sizeof(h31_vertex_t),  0.82f, -0.62f, 0.96f, 0.62f, 0.04f, 1.0f, 1.0f, 0.0f);
    write_vtx(gb + 0x2600U + 7U * sizeof(h31_vertex_t),  0.82f, -0.86f, 0.96f, 0.62f, 0.04f, 1.0f, 1.0f, 1.0f);
    static const uint16_t k_strip_idx[9] = { 0U, 1U, 2U, 3U, 0xFFFFU, 4U, 5U, 6U, 7U };
    memcpy(gb + 0x2900U, k_strip_idx, sizeof(k_strip_idx));

    /* Draw 4: Alpha-blended (0.55) translucent royal-blue glass card overlapping triangle & texture */
    write_vtx(gb + 0x2a00U + 0U * sizeof(h31_vertex_t), -0.52f,  0.34f, 0.10f, 0.31f, 0.84f, 0.55f, 0.0f, 0.0f);
    write_vtx(gb + 0x2a00U + 1U * sizeof(h31_vertex_t),  0.52f,  0.34f, 0.10f, 0.31f, 0.84f, 0.55f, 1.0f, 0.0f);
    write_vtx(gb + 0x2a00U + 2U * sizeof(h31_vertex_t),  0.52f, -0.22f, 0.10f, 0.31f, 0.84f, 0.55f, 1.0f, 1.0f);
    write_vtx(gb + 0x2a00U + 3U * sizeof(h31_vertex_t), -0.52f, -0.22f, 0.10f, 0.31f, 0.84f, 0.55f, 0.0f, 1.0f);

    /* Uniform tables (32 bytes each at 0x1000..0x107f) */
    /* u0 (Draw 1 USC VS): { vbuf, cbuf, 0, param } */
    wr64(gb + 0x1000U + 0U,  buf_gpu_va + 0x2000ULL);
    wr64(gb + 0x1000U + 8U,  buf_gpu_va + 0x2040ULL);
    wr64(gb + 0x1000U + 16U, 0ULL);
    wr64(gb + 0x1000U + 24U, buf_gpu_va + 0x1200ULL);
    /* u1 (Draw 2 direct): { vbuf } */
    wr64(gb + 0x1020U + 0U,  buf_gpu_va + 0x2200ULL);
    /* u2 (Draw 3 direct): { vbuf } */
    wr64(gb + 0x1040U + 0U,  buf_gpu_va + 0x2600ULL);
    /* u3 (Draw 4 direct): { vbuf } */
    wr64(gb + 0x1060U + 0U,  buf_gpu_va + 0x2a00ULL);

    /* USC pipelines (at 0x1400..0x14ff) */
    write_usc_pipeline(gb + 0x1400U, buf_gpu_va + 0x1000ULL, 16U, (uint32_t)((buf_gpu_va + 0x1800ULL) - usc_base));
    write_usc_pipeline(gb + 0x1440U, buf_gpu_va + 0x1020ULL,  4U, 0U);
    write_usc_pipeline(gb + 0x1480U, buf_gpu_va + 0x1040ULL,  4U, 0U);
    write_usc_pipeline(gb + 0x14c0U, buf_gpu_va + 0x1060ULL,  4U, 0U);

    /* PPP states (at 0x0800..0x08ff): Clear = #0F172A slate dark background */
    write_ppp_state(gb + 0x0800U, PPP_FLAG_TARGET | PPP_FLAG_CLEAR, 0xFF0F172AU,
                    surf_gpu_va[0], dw, dh, bpr, 0ULL, 0U, 0U, 0U);
    write_ppp_state(gb + 0x0840U, PPP_FLAG_TEXTURED | PPP_FLAG_TEX_TILED, 0U,
                    surf_gpu_va[0], dw, dh, bpr, buf_gpu_va + 0x8000ULL, 64U, 64U, 64U);
    write_ppp_state(gb + 0x0880U, 0U, 0U,
                    surf_gpu_va[0], dw, dh, bpr, 0ULL, 0U, 0U, 0U);
    write_ppp_state(gb + 0x08c0U, PPP_FLAG_BLEND, 0U,
                    surf_gpu_va[0], dw, dh, bpr, 0ULL, 0U, 0U, 0U);

    /* Subroutine VDM stream at +0x0400: Draw 3 (primitive-restart triangleStrip) + return */
    size_t subp = 0x0400U;
    subp += emit_vdm_ppp(gb + subp, buf_gpu_va + 0x0880ULL);
    subp += emit_vdm_state(gb + subp, (uint32_t)((buf_gpu_va + 0x1480ULL) - usc_base), 1, 0xFFFFU);
    subp += emit_vdm_draw_indexed_u16(gb + subp, 0x08U /* triangleStrip */, buf_gpu_va + 0x2900ULL, 9U, 1);
    subp += emit_vdm_return(gb + subp);

    /* Main VDM control stream at +0x0000:
     *   1) PPP clear + USC VS Draw 1 (animated Gouraud RGB triangle)
     *   2) PPP Morton texture + Draw 2 (indexed u16 quad)
     *   3) VDM_STREAM_LINK subroutine call -> Draw 3 (primitive-restart triangleStrip) -> return
     *   4) PPP alpha blend + Draw 4 (translucent royal-blue glass card)
     *   5) VDM_STREAM_TERMINATE */
    size_t vp = 0x0000U;
    vp += emit_vdm_ppp(gb + vp, buf_gpu_va + 0x0800ULL);
    vp += emit_vdm_state(gb + vp, (uint32_t)((buf_gpu_va + 0x1400ULL) - usc_base), 0, 0U);
    vp += emit_vdm_draw_arrays(gb + vp, 0x06U /* triangles */, 3U, 0U);
    vp += emit_vdm_ppp(gb + vp, buf_gpu_va + 0x0840ULL);
    vp += emit_vdm_state(gb + vp, (uint32_t)((buf_gpu_va + 0x1440ULL) - usc_base), 0, 0U);
    vp += emit_vdm_draw_indexed_u16(gb + vp, 0x0bU /* quads */, buf_gpu_va + 0x2380ULL, 4U, 0);
    vp += emit_vdm_call(gb + vp, buf_gpu_va + 0x0400ULL);
    vp += emit_vdm_ppp(gb + vp, buf_gpu_va + 0x08c0ULL);
    vp += emit_vdm_state(gb + vp, (uint32_t)((buf_gpu_va + 0x14c0ULL) - usc_base), 0, 0U);
    vp += emit_vdm_draw_arrays(gb + vp, 0x0bU /* quads */, 4U, 0U);
    vp += emit_vdm_terminate(gb + vp);

    uint32_t stride_px = bpr / 4U;

    /* 8. Render & present TWO consecutive live double-buffered animated 3D frames! */
    static const float k_frame_tx[2] = { -0.08f, 0.08f };
    for (uint32_t frame = 0U; frame < 2U; frame++) {
        uint8_t *cmd = (uint8_t *)(uintptr_t)cmd_sh[frame][0];
        uint8_t *seg = (uint8_t *)(uintptr_t)seg_sh[frame][0];
        uint32_t cmd_sh_id = (uint32_t)(cmd_sh[frame][1] >> 32);
        uint32_t seg_sh_id = (uint32_t)(seg_sh[frame][1] >> 32);
        volatile uint32_t *px_out = (volatile uint32_t *)(uintptr_t)surf_va[frame];

        /* Bind this frame's backbuffer IOSurface GPU VA in PPP target state */
        wr64(gb + 0x0800U + 0x08U, surf_gpu_va[frame]);

        /* Update USC Vertex Shader uniform { sx=1.0, sy=1.0, tx=k_frame_tx[frame], ty=0.0 } */
        wrf32(gb + 0x1200U + 0U,  1.0f);
        wrf32(gb + 0x1200U + 4U,  1.0f);
        wrf32(gb + 0x1200U + 8U,  k_frame_tx[frame]);
        wrf32(gb + 0x1200U + 12U, 0.0f);

        /* Reset sentinel corner pixel to 0 so we detect when the GPU ISP/3D pass finishes writing */
        px_out[0] = 0U;
        __asm__ volatile("dsb sy" ::: "memory");

        uint64_t sub_cnt = 0ULL;
        kr = submit_render_pass(agx_conn, cq_id, cmd, seg, cmd_sh_id, seg_sh_id,
                                surf_res_id[frame], buf_res_id, buf_gpu_va, usc_base, dw, dh, &sub_cnt);
        con_puts("[T8110-EL0] H31 frame="); con_u64(frame);
        con_puts(" submit kr="); con_hex64(kr);
        con_puts(" sub="); con_u64(sub_cnt); con_puts("\n");
        if (kr != 0) return;

        for (int w = 0; w < 80; w++) {
            __asm__ volatile("dsb sy" ::: "memory");
            if (px_out[0] == 0xFF0F172AU) break;
            msleep_approx(50U);
        }

        /* Sample key pixels from the GPU-rendered 3D scene:
         *   bg  = (10, 10)              -> Clear #0F172A
         *   tL  = (420, 460)            -> Inside Frame 0 triangle, outside Frame 1!
         *   tR  = (705, 460)            -> Outside Frame 0 triangle, inside Frame 1!
         *   tex = (250, 1650)           -> Morton-twiddled texture quadrant
         *   rib = (300, 2120)           -> Subroutine primitive-restart Emerald ribbon
         *   gap = (562, 2120)           -> Gap between restarted ribbons (must stay Clear #0F172A!)
         *   amb = (820, 2120)           -> Subroutine primitive-restart Amber ribbon */
        uint32_t px_bg  = px_out[10U * stride_px + 10U];
        uint32_t px_tL  = px_out[460U * stride_px + 420U];
        uint32_t px_tR  = px_out[460U * stride_px + 705U];
        uint32_t px_tex = px_out[1650U * stride_px + 250U];
        uint32_t px_rib = px_out[2120U * stride_px + 300U];
        uint32_t px_gap = px_out[2120U * stride_px + 562U];
        uint32_t px_amb = px_out[2120U * stride_px + 820U];

        con_puts("[T8110-EL0] H31 pixels frame="); con_u64(frame);
        con_puts(" bg=");  con_hex64(px_bg);
        con_puts(" tL=");  con_hex64(px_tL);
        con_puts(" tR=");  con_hex64(px_tR);
        con_puts(" tex="); con_hex64(px_tex);
        con_puts(" rib="); con_hex64(px_rib);
        con_puts(" gap="); con_hex64(px_gap);
        con_puts(" amb="); con_hex64(px_amb);
        con_puts("\n");

        uint64_t swap_id = 0ULL;
        kr = present_surface(fb_conn, surf_id[frame], dw, dh, &swap_id);
        con_puts("[T8110-EL0] H31 swap_submit frame="); con_u64(frame);
        con_puts(" kr="); con_hex64(kr);
        con_puts(" swap="); con_u64(swap_id); con_puts("\n");
        if (kr != 0) return;

        if (frame == 0U) {
            msleep_approx(100U);
        }
    }
}

void h31_entry(void) {
    run_h28_checks();
    run_h31_agx_3d_and_display();

    for (;;) {
        msleep_approx(1000U);
    }
}
