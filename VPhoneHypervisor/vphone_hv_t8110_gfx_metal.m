#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "vphone_hv_t8110_gfx_metal.h"

#include <stdlib.h>
#include <string.h>

struct vphone_t8110_gfx_metal {
    id<MTLDevice>              device;
    id<MTLCommandQueue>        queue;
    id<MTLRenderPipelineState> pipe_color_opaque;
    id<MTLRenderPipelineState> pipe_color_blend;
    id<MTLRenderPipelineState> pipe_tex_opaque;
    id<MTLRenderPipelineState> pipe_tex_blend;
    id<MTLSamplerState>        sampler_nearest;
    id<MTLSamplerState>        sampler_linear;
    id<MTLTexture>             target_tex;
    uint32_t                   target_w;
    uint32_t                   target_h;
};

static NSString *const kG14Metal3DSource =
@"#include <metal_stdlib>\n"
 "using namespace metal;\n"
 "struct G14Vertex {\n"
 "    float4 pos;\n"
 "    float4 color;\n"
 "    float2 uv;\n"
 "    uint   flags;\n"
 "    uint   pad;\n"
 "};\n"
 "struct G14Varying {\n"
 "    float4 pos [[position]];\n"
 "    float4 color;\n"
 "    float2 uv;\n"
 "};\n"
 "vertex G14Varying g14_vs(const device G14Vertex *verts [[buffer(0)]], uint vid [[vertex_id]]) {\n"
 "    G14Varying out;\n"
 "    out.pos = verts[vid].pos;\n"
 "    out.color = verts[vid].color;\n"
 "    out.uv = verts[vid].uv;\n"
 "    return out;\n"
 "}\n"
 "fragment float4 g14_fs_color(G14Varying in [[stage_in]]) {\n"
 "    return in.color;\n"
 "}\n"
 "fragment float4 g14_fs_tex(G14Varying in [[stage_in]],\n"
 "                           texture2d<float> tex [[texture(0)]],\n"
 "                           sampler samp [[sampler(0)]]) {\n"
 "    return tex.sample(samp, in.uv) * in.color;\n"
 "}\n";

static id<MTLRenderPipelineState> build_pipeline(id<MTLDevice> dev,
                                                 id<MTLLibrary> lib,
                                                 NSString *fs_name,
                                                 bool blend) {
    id<MTLFunction> vs = [lib newFunctionWithName:@"g14_vs"];
    id<MTLFunction> fs = [lib newFunctionWithName:fs_name];
    if (!vs || !fs) return nil;

    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.vertexFunction = vs;
    desc.fragmentFunction = fs;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    if (blend) {
        desc.colorAttachments[0].blendingEnabled = YES;
        desc.colorAttachments[0].rgbBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].alphaBlendOperation = MTLBlendOperationAdd;
        desc.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        desc.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        desc.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        desc.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    }
    NSError *err = nil;
    return [dev newRenderPipelineStateWithDescriptor:desc error:&err];
}

vphone_t8110_gfx_metal_t *vphone_t8110_gfx_metal_create(void) {
    const char *cpu_only = getenv("VPHONE_T8110_GFX_CPU_ONLY");
    if (cpu_only && cpu_only[0] == '1') return NULL;

    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return NULL;
        id<MTLCommandQueue> q = [dev newCommandQueue];
        if (!q) return NULL;

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kG14Metal3DSource options:nil error:&err];
        if (!lib) return NULL;

        id<MTLRenderPipelineState> p_co = build_pipeline(dev, lib, @"g14_fs_color", false);
        id<MTLRenderPipelineState> p_cb = build_pipeline(dev, lib, @"g14_fs_color", true);
        id<MTLRenderPipelineState> p_to = build_pipeline(dev, lib, @"g14_fs_tex", false);
        id<MTLRenderPipelineState> p_tb = build_pipeline(dev, lib, @"g14_fs_tex", true);
        if (!p_co || !p_cb || !p_to || !p_tb) return NULL;

        MTLSamplerDescriptor *sd_n = [[MTLSamplerDescriptor alloc] init];
        sd_n.minFilter = MTLSamplerMinMagFilterNearest;
        sd_n.magFilter = MTLSamplerMinMagFilterNearest;
        sd_n.mipFilter = MTLSamplerMipFilterNotMipmapped;
        sd_n.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sd_n.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> s_n = [dev newSamplerStateWithDescriptor:sd_n];

        MTLSamplerDescriptor *sd_l = [[MTLSamplerDescriptor alloc] init];
        sd_l.minFilter = MTLSamplerMinMagFilterLinear;
        sd_l.magFilter = MTLSamplerMinMagFilterLinear;
        sd_l.mipFilter = MTLSamplerMipFilterNotMipmapped;
        sd_l.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sd_l.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> s_l = [dev newSamplerStateWithDescriptor:sd_l];
        if (!s_n || !s_l) return NULL;

        vphone_t8110_gfx_metal_t *m = calloc(1U, sizeof(*m));
        if (!m) return NULL;
        m->device = dev;
        m->queue = q;
        m->pipe_color_opaque = p_co;
        m->pipe_color_blend = p_cb;
        m->pipe_tex_opaque = p_to;
        m->pipe_tex_blend = p_tb;
        m->sampler_nearest = s_n;
        m->sampler_linear = s_l;
        return m;
    }
}

void vphone_t8110_gfx_metal_destroy(vphone_t8110_gfx_metal_t *m) {
    if (!m) return;
    @autoreleasepool {
        m->target_tex = nil;
        m->sampler_nearest = nil;
        m->sampler_linear = nil;
        m->pipe_color_opaque = nil;
        m->pipe_color_blend = nil;
        m->pipe_tex_opaque = nil;
        m->pipe_tex_blend = nil;
        m->queue = nil;
        m->device = nil;
    }
    free(m);
}

bool vphone_t8110_gfx_metal_render(vphone_t8110_gfx_metal_t *m,
                                   const vphone_t8110_3d_pass_t *pass,
                                   uint8_t *dst_bgra,
                                   uint32_t dst_stride) {
    if (!m || !pass || !dst_bgra || pass->width == 0U || pass->height == 0U ||
        dst_stride < pass->width * 4U || pass->draw_count > VPHONE_T8110_3D_MAX_DRAWS) {
        return false;
    }

    @autoreleasepool {
        if (!m->target_tex || m->target_w != pass->width || m->target_h != pass->height) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                          width:pass->width
                                                                                         height:pass->height
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModeShared;
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            m->target_tex = [m->device newTextureWithDescriptor:td];
            if (!m->target_tex) return false;
            m->target_w = pass->width;
            m->target_h = pass->height;
        }

        if (!pass->clear_enable) {
            MTLRegion reg = MTLRegionMake2D(0, 0, pass->width, pass->height);
            [m->target_tex replaceRegion:reg mipmapLevel:0 withBytes:dst_bgra bytesPerRow:dst_stride];
        }

        id<MTLBuffer> vbuf = nil;
        if (pass->vertex_count > 0U && pass->vertices != NULL) {
            size_t vbytes = (size_t)pass->vertex_count * sizeof(vphone_t8110_3d_vertex_t);
            vbuf = [m->device newBufferWithBytes:pass->vertices length:vbytes options:MTLResourceStorageModeShared];
            if (!vbuf) return false;
        }

        /* Retain per-draw source textures for the lifetime of this command buffer. */
        NSMutableArray<id<MTLTexture>> *draw_textures = [NSMutableArray arrayWithCapacity:pass->draw_count];
        for (uint32_t i = 0U; i < pass->draw_count; i++) {
            const vphone_t8110_3d_draw_t *d = &pass->draws[i];
            if (d->textured && d->tex_bgra && d->tex_width > 0U && d->tex_height > 0U &&
                d->tex_stride >= d->tex_width * 4U) {
                MTLTextureDescriptor *std = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                               width:d->tex_width
                                                                                              height:d->tex_height
                                                                                           mipmapped:NO];
                std.storageMode = MTLStorageModeShared;
                std.usage = MTLTextureUsageShaderRead;
                id<MTLTexture> t = [m->device newTextureWithDescriptor:std];
                if (!t) return false;
                [t replaceRegion:MTLRegionMake2D(0, 0, d->tex_width, d->tex_height)
                     mipmapLevel:0
                       withBytes:d->tex_bgra
                     bytesPerRow:d->tex_stride];
                [draw_textures addObject:t];
            } else {
                [draw_textures addObject:(id<MTLTexture>)[NSNull null]];
            }
        }

        id<MTLCommandBuffer> cmd = [m->queue commandBuffer];
        if (!cmd) return false;

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = m->target_tex;
        rpd.colorAttachments[0].loadAction = pass->clear_enable ? MTLLoadActionClear : MTLLoadActionLoad;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(pass->clear_rgba[0],
                                                               pass->clear_rgba[1],
                                                               pass->clear_rgba[2],
                                                               pass->clear_rgba[3]);
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [cmd renderCommandEncoderWithDescriptor:rpd];
        if (!enc) return false;

        MTLViewport vp = { 0.0, 0.0, (double)pass->width, (double)pass->height, 0.0, 1.0 };
        [enc setViewport:vp];

        for (uint32_t i = 0U; i < pass->draw_count; i++) {
            const vphone_t8110_3d_draw_t *d = &pass->draws[i];
            if (d->vertex_count < 3U || !vbuf || d->first_vertex + d->vertex_count > pass->vertex_count) {
                continue;
            }
            int32_t sx = d->scissor_x < 0 ? 0 : d->scissor_x;
            int32_t sy = d->scissor_y < 0 ? 0 : d->scissor_y;
            int32_t sw = d->scissor_w <= 0 ? (int32_t)pass->width : d->scissor_w;
            int32_t sh = d->scissor_h <= 0 ? (int32_t)pass->height : d->scissor_h;
            if (sx >= (int32_t)pass->width || sy >= (int32_t)pass->height) continue;
            if (sx + sw > (int32_t)pass->width)  sw = (int32_t)pass->width - sx;
            if (sy + sh > (int32_t)pass->height) sh = (int32_t)pass->height - sy;
            if (sw <= 0 || sh <= 0) continue;

            MTLScissorRect sr = { (NSUInteger)sx, (NSUInteger)sy, (NSUInteger)sw, (NSUInteger)sh };
            [enc setScissorRect:sr];

            id<MTLTexture> tex_obj = draw_textures[i];
            bool use_tex = (d->textured != 0U) && ((id)tex_obj != (id)[NSNull null]);
            id<MTLRenderPipelineState> pipe = use_tex
                ? (d->blend_enable ? m->pipe_tex_blend : m->pipe_tex_opaque)
                : (d->blend_enable ? m->pipe_color_blend : m->pipe_color_opaque);
            [enc setRenderPipelineState:pipe];
            [enc setVertexBuffer:vbuf offset:(NSUInteger)d->first_vertex * sizeof(vphone_t8110_3d_vertex_t) atIndex:0];
            if (use_tex) {
                [enc setFragmentTexture:tex_obj atIndex:0];
                [enc setFragmentSamplerState:(d->tex_linear ? m->sampler_linear : m->sampler_nearest) atIndex:0];
            }
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:d->vertex_count];
        }

        [enc endEncoding];
        [cmd commit];
        [cmd waitUntilCompleted];
        if (cmd.status != MTLCommandBufferStatusCompleted) return false;

        MTLRegion reg = MTLRegionMake2D(0, 0, pass->width, pass->height);
        [m->target_tex getBytes:dst_bgra bytesPerRow:dst_stride fromRegion:reg mipmapLevel:0];
        return true;
    }
}
