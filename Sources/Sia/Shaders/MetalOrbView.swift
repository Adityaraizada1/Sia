import SwiftUI
import MetalKit
import simd

struct OrbUniforms {
    var time: Float
    var audioLevel: Float
    var mode: Float // 0=idle, 1=listening, 2=thinking, 3=speaking, 4=error
    var padding: Float = 0
}

/// Jewel-like Apple-Intelligence / Siri iridescent glass orb rendered at 60fps on Metal.
/// Automatically pauses GPU rendering when `isActive == false` for zero idle battery drain.
struct MetalOrbView: NSViewRepresentable {
    var audioLevel: Float
    var mode: Float
    var isActive: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.wantsLayer = true
        view.layer?.isOpaque = false
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = !isActive
        context.coordinator.setup(device: view.device)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.targetAudioLevel = audioLevel
        context.coordinator.targetMode = mode
        if nsView.isPaused == isActive {
            nsView.isPaused = !isActive
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?
        private var startTime = CACurrentMediaTime()

        var targetAudioLevel: Float = 0.0
        var targetMode: Float = 1.0
        private var smoothedAudio: Float = 0.0
        private var smoothedMode: Float = 1.0

        func setup(device: MTLDevice?) {
            guard let device else { return }
            self.device = device
            self.commandQueue = device.makeCommandQueue()

            do {
                let library = try device.makeLibrary(source: Self.metalShaderSource, options: nil)
                let vertexFunc = library.makeFunction(name: "orbVertex")
                let fragmentFunc = library.makeFunction(name: "orbFragment")

                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vertexFunc
                desc.fragmentFunction = fragmentFunc
                desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].rgbBlendOperation = .add
                desc.colorAttachments[0].alphaBlendOperation = .add
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

                self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
            } catch {
                NSLog("Sia MetalOrb shader compile error: \(error)")
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let pipelineState,
                  let commandQueue,
                  let renderPassDescriptor = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable else { return }

            smoothedAudio = smoothedAudio * 0.74 + targetAudioLevel * 0.26
            smoothedMode = smoothedMode * 0.86 + targetMode * 0.14

            var uniforms = OrbUniforms(
                time: Float(CACurrentMediaTime() - startTime),
                audioLevel: smoothedAudio,
                mode: smoothedMode
            )

            guard let commandBuffer = commandQueue.makeCommandBuffer(),
                  let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else { return }

            encoder.setRenderPipelineState(pipelineState)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<OrbUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }

        private static let metalShaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
        };

        struct OrbUniforms {
            float time;
            float audioLevel;
            float mode;
            float padding;
        };

        vertex VertexOut orbVertex(uint vid [[vertex_id]]) {
            float2 positions[4] = {
                float2(-1.0, -1.0),
                float2( 1.0, -1.0),
                float2(-1.0,  1.0),
                float2( 1.0,  1.0)
            };
            VertexOut out;
            out.position = float4(positions[vid], 0.0, 1.0);
            out.uv = positions[vid];
            return out;
        }

        float2 rot2D(float2 p, float a) {
            float c = cos(a);
            float s = sin(a);
            return float2(p.x * c - p.y * s, p.x * s + p.y * c);
        }

        float silkWave(float2 p, float t, float freq, float amp, float phase, float width) {
            float y = sin(p.x * freq + t + phase) * amp + cos(p.x * (freq * 0.58) - t * 0.85 + phase) * (amp * 0.52);
            float d = abs(p.y - y);
            return exp(-(d * d) / max(0.001, width));
        }

        fragment float4 orbFragment(VertexOut in [[stage_in]],
                                    constant OrbUniforms &u [[buffer(0)]]) {
            float2 p = in.uv;
            float r = length(p);
            float t = u.time;
            float amp = clamp(u.audioLevel, 0.0, 1.0);

            float radius = 0.78 + amp * 0.055;
            float sphereMask = smoothstep(radius + 0.028, radius - 0.028, r);

            // Soft luminous halo right outside the glass boundary
            float haloD = max(0.0, r - radius * 0.90) * 5.2;
            float outerGlow = exp(-(haloD * haloD)) * (0.26 + amp * 0.28);

            // True spherical lens refraction warp
            float rNorm = clamp(r / max(radius, 0.001), 0.0, 1.0);
            float z = sqrt(max(0.0, 1.0 - rNorm * rNorm));
            float2 refracted = p * (0.76 + 0.34 * (1.0 - z));
            float angle = atan2(p.y, p.x);

            float speed = (u.mode > 1.5 && u.mode < 2.5) ? 2.35 : (1.12 + amp * 1.25);
            float wAmp = 0.21 + amp * 0.19;

            // 4 layered translucent aurora silk ribbons
            float2 p1 = rot2D(refracted,  t * 0.44 * speed + 0.25);
            float2 p2 = rot2D(refracted, -t * 0.38 * speed + 1.35);
            float2 p3 = rot2D(refracted,  t * 0.30 * speed + 2.45);
            float2 p4 = rot2D(refracted, -t * 0.52 * speed + 3.70);

            float rib1 = silkWave(p1, t * 1.9 * speed, 3.1, wAmp,        0.0, 0.044 + amp * 0.025);
            float rib2 = silkWave(p2, t * 1.6 * speed, 3.7, wAmp * 0.92, 1.8, 0.040 + amp * 0.022);
            float rib3 = silkWave(p3, t * 2.2 * speed, 2.8, wAmp * 1.06, 3.6, 0.052 + amp * 0.028);
            float rib4 = silkWave(p4, t * 2.5 * speed, 4.2, wAmp * 0.78, 5.1, 0.034 + amp * 0.018);

            // Curated Apple Intelligence / Siri palettes
            float3 lBase = float3(0.03, 0.05, 0.14);
            float3 l1    = float3(0.08, 0.84, 1.00);
            float3 l2    = float3(0.52, 0.24, 0.98);
            float3 l3    = float3(0.98, 0.34, 0.78);
            float3 l4    = float3(0.28, 0.60, 1.00);

            float3 tBase = float3(0.07, 0.03, 0.15);
            float3 t1    = float3(0.98, 0.28, 0.68);
            float3 t2    = float3(0.50, 0.24, 1.00);
            float3 t3    = float3(1.00, 0.72, 0.24);
            float3 t4    = float3(0.24, 0.78, 1.00);

            float3 sBase = float3(0.02, 0.07, 0.14);
            float3 s1    = float3(0.10, 0.95, 0.82);
            float3 s2    = float3(0.22, 0.54, 1.00);
            float3 s3    = float3(0.72, 0.38, 0.98);
            float3 s4    = float3(0.95, 0.42, 0.78);

            float3 eBase = float3(0.14, 0.03, 0.06);
            float3 e1    = float3(0.98, 0.30, 0.36);
            float3 e2    = float3(0.84, 0.16, 0.44);
            float3 e3    = float3(0.98, 0.58, 0.30);
            float3 e4    = float3(0.95, 0.36, 0.52);

            float thinkW  = smoothstep(1.2, 2.0, u.mode) * (1.0 - smoothstep(2.1, 2.8, u.mode));
            float speakW  = smoothstep(2.2, 3.0, u.mode) * (1.0 - smoothstep(3.2, 3.8, u.mode));
            float errW    = smoothstep(3.3, 4.0, u.mode);
            float listenW = max(0.0, 1.0 - thinkW - speakW - errW);

            float3 cBase = lBase * listenW + tBase * thinkW + sBase * speakW + eBase * errW;
            float3 c1    = l1 * listenW + t1 * thinkW + s1 * speakW + e1 * errW;
            float3 c2    = l2 * listenW + t2 * thinkW + s2 * speakW + e2 * errW;
            float3 c3    = l3 * listenW + t3 * thinkW + s3 * speakW + e3 * errW;
            float3 c4    = l4 * listenW + t4 * thinkW + s4 * speakW + e4 * errW;

            float3 col = cBase * (0.72 + 0.38 * z);
            col += c1 * rib1 * (0.66 + amp * 0.30);
            col += c2 * rib2 * (0.58 + amp * 0.25);
            col += c3 * rib3 * (0.48 + amp * 0.24);
            col += c4 * rib4 * (0.40 + amp * 0.22);

            col = col / (1.0 + col * 0.56);

            float fresnel = (rNorm * rNorm * rNorm);
            float rimShift = sin(angle * 2.0 - t * 1.4) * 0.5 + 0.5;
            float3 prismaticRim = mix(mix(c1, c3, rimShift), float3(0.94, 0.97, 1.0), 0.42);
            float topSpec = exp(-length(p - float2(-0.24, 0.28)) * 7.5) * 0.58;
            float bottomGlow = exp(-length(p - float2(0.18, -0.34)) * 5.2) * 0.22;

            float3 sphereColor = col * (0.88 + 0.12 * z)
                + prismaticRim * fresnel * 0.62
                + float3(0.97, 0.99, 1.0) * topSpec
                + mix(c2, c3, 0.5) * bottomGlow;

            float3 haloColor = mix(c1, c3, sin(angle + t * 1.2) * 0.5 + 0.5);
            float3 finalRGB = sphereColor * sphereMask + haloColor * outerGlow * (1.0 - sphereMask * 0.85);
            float finalA = clamp(sphereMask * 0.985 + outerGlow * 0.56, 0.0, 1.0);

            return float4(finalRGB, finalA);
        }
        """
    }
}
