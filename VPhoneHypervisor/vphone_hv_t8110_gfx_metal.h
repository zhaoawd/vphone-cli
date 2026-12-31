#ifndef VPHONE_HV_T8110_GFX_METAL_H
#define VPHONE_HV_T8110_GFX_METAL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ============================================================================
 * Host Apple Silicon Metal 3D Backend for Live T8110 AGX G14P (--gfx-worker)
 *
 * Accelerates validated G14P 3D render passes (produced by unmodified
 * armfw_g14p.im4p StartTA/VDM + Start3D/ISP kicks) on the host Mac's physical
 * Apple Silicon Metal GPU when available, with graceful NULL fallback when
 * running headless/sandboxed (where vphone_hv_t8110_gfx_vm.c executes the
 * matching deterministic C11 software 3D rasterizer).
 * ============================================================================ */

#define VPHONE_T8110_3D_MAX_DRAWS      32U
#define VPHONE_T8110_3D_MAX_VERTS      4096U

typedef struct {
    float pos[4];   /* Clip-space (x, y, z, w) */
    float color[4]; /* Linear RGBA [0, 1] */
    float uv[2];    /* Normalized texture coordinates (u, v) */
    uint32_t flags;
    uint32_t pad;
} vphone_t8110_3d_vertex_t;

typedef struct {
    uint32_t first_vertex; /* Index into pass->vertices[] (already expanded to triangle list) */
    uint32_t vertex_count; /* Multiple of 3 (triangle list) */
    uint32_t blend_enable; /* 0 = opaque, 1 = srcAlpha / oneMinusSrcAlpha */
    uint32_t textured;     /* 0 = vertex color, 1 = 2D texture * vertex color */
    uint32_t tex_linear;   /* 0 = nearest, 1 = bilinear */
    uint32_t tex_width;
    uint32_t tex_height;
    uint32_t tex_stride;   /* Linear BGRA8 bytes per row */
    const uint8_t *tex_bgra; /* Untiled linear BGRA8 pixels (borrowed for call duration) */
    int32_t  scissor_x;
    int32_t  scissor_y;
    int32_t  scissor_w;
    int32_t  scissor_h;
} vphone_t8110_3d_draw_t;

typedef struct {
    uint32_t width;
    uint32_t height;
    float    clear_rgba[4];
    uint32_t clear_enable;
    uint32_t draw_count;
    vphone_t8110_3d_draw_t draws[VPHONE_T8110_3D_MAX_DRAWS];
    const vphone_t8110_3d_vertex_t *vertices;
    uint32_t vertex_count;
} vphone_t8110_3d_pass_t;

/* Clip both ends of the original half-open interval. Clamping the
 * origin first would move a partially visible rectangle into view.
 * A nonpositive extent selects the rest of the target on that axis. */
static inline bool vphone_t8110_3d_clip_axis(int32_t origin, int32_t extent, int32_t limit,
                                            int32_t *start, int32_t *end) {
    const int64_t far = extent > 0 ? (int64_t)origin + extent : limit;
    *start = origin < 0 ? 0 : origin;
    *end = far > limit ? limit : (int32_t)far;
    return *start < *end;
}

typedef struct vphone_t8110_gfx_metal vphone_t8110_gfx_metal_t;

/* Creates a host Metal 3D renderer, or returns NULL if Metal is unavailable
 * (e.g. inside a sandbox or when VPHONE_T8110_GFX_CPU_ONLY=1 is set). */
vphone_t8110_gfx_metal_t *vphone_t8110_gfx_metal_create(void);
void vphone_t8110_gfx_metal_destroy(vphone_t8110_gfx_metal_t *m);

/* Executes one G14P 3D render pass on the host Metal GPU and writes BGRA8
 * pixels into dst_bgra (height * dst_stride bytes). */
bool vphone_t8110_gfx_metal_render(vphone_t8110_gfx_metal_t *m,
                                   const vphone_t8110_3d_pass_t *pass,
                                   uint8_t *dst_bgra,
                                   uint32_t dst_stride);

/* Deterministic C11 software 3D rasterizer (matching Metal NDC, viewport,
 * nearest/bilinear sampling, scissor rect, and srcAlpha/oneMinusSrcAlpha
 * blending). Returns total pixels written. */
uint64_t vphone_t8110_gfx_sw_render_3d(const vphone_t8110_3d_pass_t *pass,
                                       uint8_t *dst_bgra,
                                       uint32_t dst_stride);

#ifdef __cplusplus
}
#endif

#endif /* VPHONE_HV_T8110_GFX_METAL_H */
