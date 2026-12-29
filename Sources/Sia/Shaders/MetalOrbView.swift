import SwiftUI
import MetalKit
import simd

struct OrbUniforms {
    var time: Float
    var audioLevel: Float
    var mode: Float // 0=idle, 1=listening, 2=thinking, 3=speaking, 4=error
    var padding: Float = 0
}

/// Sculptural Obsidian-Core Celestial Emblem rendered at 60fps on Metal.
/// Features a deep velvety obsidian vessel housing crisp, high-contrast 3D braided plasma filaments
/// with incandescent wave intersections and a hairline chromatic rim (auto-pauses when hidden).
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

            smoothedAudio = smoothedAudio * 0.72 + targetAudioLevel * 0.28
            smoothedMode = smoothedMode * 0.85 + targetMode * 0.15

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

        // Crisp sculptural 3D-projected orbital ribbon inside obsidian core
        float ribbonLoop(float2 p, float radius, float eccentricity, float tilt, float wobbleFreq, float wobbleAmp, float t, float sharpness) {
            float2 q = rot2D(p, tilt);
            float ang = atan2(q.y, q.x);
            float2 scaled = float2(q.x, q.y * eccentricity);
            float r = length(scaled);
            float targetR = radius + sin(ang * wobbleFreq + t) * wobbleAmp + cos(ang * (wobbleFreq - 1.0) - t * 0.7) * (wobbleAmp * 0.45);
            float d = abs(r - targetR);
            // Sharp luminous core + subtle atmospheric bloom
            float core = exp(-(d * d) / max(0.0004, sharpness));
            float glow = exp(-(d * d) / max(0.006, sharpness * 11.0)) * 0.34;
            return core + glow;
        }

        fragment float4 orbFragment(VertexOut in [[stage_in]],
                                    constant OrbUniforms &u [[buffer(0)]]) {
            float2 p = in.uv;
            float r = length(p);
            float t = u.time;
            float amp = clamp(u.audioLevel, 0.0, 1.0);

            // Crisp obsidian vessel with gentle voice-reactive breathing
            float outerR = 0.84 + amp * 0.035;
            float vesselMask = smoothstep(outerR + 0.022, outerR - 0.022, r);
            float rNorm = clamp(r / max(outerR, 0.001), 0.0, 1.0);
            float angle = atan2(p.y, p.x);

            // Phase weights
            float thinkW  = smoothstep(1.2, 2.0, u.mode) * (1.0 - smoothstep(2.1, 2.8, u.mode));
            float speakW  = smoothstep(2.2, 3.0, u.mode) * (1.0 - smoothstep(3.2, 3.8, u.mode));
            float errW    = smoothstep(3.3, 4.0, u.mode);
            float listenW = max(0.0, 1.0 - thinkW - speakW - errW);

            // High-contrast jewel palettes against deep obsidian
            // Listening: Electric Ice-Cyan + Royal Cobalt + Ultraviolet
            float3 l1 = float3(0.05, 0.90, 1.00);
            float3 l2 = float3(0.26, 0.48, 1.00);
            float3 l3 = float3(0.68, 0.32, 1.00);

            // Thinking: Luminous Orchid-Magenta + Warm Champagne Gold + Electric Indigo
            float3 t1 = float3(1.00, 0.30, 0.74);
            float3 t2 = float3(1.00, 0.76, 0.28);
            float3 t3 = float3(0.54, 0.32, 1.00);

            // Speaking: Bioluminescent Mint-Aqua + Ocean Sapphire + Soft Pearl-Violet
            float3 s1 = float3(0.10, 0.98, 0.82);
            float3 s2 = float3(0.18, 0.62, 1.00);
            float3 s3 = float3(0.76, 0.46, 1.00);

            // Error: Crisp Coral-Ruby + Warm Amber
            float3 e1 = float3(1.00, 0.32, 0.36);
            float3 e2 = float3(1.00, 0.58, 0.24);
            float3 e3 = float3(0.92, 0.18, 0.46);

            float3 c1 = l1 * listenW + t1 * thinkW + s1 * speakW + e1 * errW;
            float3 c2 = l2 * listenW + t2 * thinkW + s2 * speakW + e2 * errW;
            float3 c3 = l3 * listenW + t3 * thinkW + s3 * speakW + e3 * errW;

            float speed = 1.0 + thinkW * 1.15 + amp * 0.95;
            float baseRad = 0.40 + amp * 0.12 + speakW * 0.04;
            float wobble = 0.065 + amp * 0.085 + thinkW * 0.03;

            // 3 braided 3D-tilted harmonic light rings forming a sculptural celestial iris
            float ring1 = ribbonLoop(p, baseRad,        1.52,  t * 0.65 * speed,        2.0, wobble,        t * 2.1 * speed, 0.0028);
            float ring2 = ribbonLoop(p, baseRad * 0.96, 1.56, -t * 0.52 * speed + 1.05, 3.0, wobble * 0.85, -t * 1.8 * speed, 0.0026);
            float ring3 = ribbonLoop(p, baseRad * 0.92, 1.48,  t * 0.40 * speed + 2.10, 2.0, wobble * 0.95,  t * 2.5 * speed, 0.0030);

            // Central diamond-star energy core (pulses cleanly with voice & thinking)
            float2 starP = rot2D(p, t * 0.45 * speed);
            float starCross = exp(-(abs(starP.x) * 14.0 + abs(starP.y) * 5.2)) + exp(-(abs(starP.y) * 14.0 + abs(starP.x) * 5.2));
            float centerCore = exp(-(r * r) / (0.042 + amp * 0.045)) * (0.52 + amp * 0.55 + thinkW * 0.25);

            // Deep velvety obsidian interior with subtle inner depth vignette
            float3 obsidian = float3(0.022, 0.026, 0.048) * (1.15 - 0.45 * rNorm * rNorm);
            float3 col = obsidian;

            // Additive luminous filaments
            col += c1 * ring1 * (0.72 + amp * 0.35);
            col += c2 * ring2 * (0.64 + amp * 0.32);
            col += c3 * ring3 * (0.58 + amp * 0.28);

            // Incandescent white-hot highlights where ribbons intersect
            float overlap = clamp(ring1 * ring2 + ring2 * ring3 + ring1 * ring3, 0.0, 2.0);
            col += float3(0.94, 0.98, 1.00) * overlap * 0.42;

            // Crisp central energy star + core glow
            col += mix(c1, float3(1.0), 0.68) * centerCore * 0.72;
            col += float3(0.96, 0.99, 1.0) * starCross * (0.20 + amp * 0.30 + thinkW * 0.22);

            // Gentle filmic tone-map so colors stay electric & crisp (never muddy pastel)
            col = col / (1.0 + col * 0.48);

            // Razor-thin chromatic bezel edge (gives luxury hardware precision, NO fake white dot!)
            float bezelRing = exp(-pow((rNorm - 0.955) * 28.0, 2.0));
            float bezelShift = sin(angle * 2.0 - t * 1.2) * 0.5 + 0.5;
            float3 bezelColor = mix(mix(c1, c3, bezelShift), float3(0.95, 0.98, 1.0), 0.38);
            // Delicate top-edge specular glass arc
            float topArc = smoothstep(0.25, 0.95, p.y / max(r, 0.001)) * bezelRing * 0.55;

            float3 sphereColor = col + bezelColor * bezelRing * (0.48 + amp * 0.28) + float3(1.0) * topArc;

            // Tight, refined outer aura (never muddy)
            float haloD = max(0.0, r - outerR * 0.94) * 7.5;
            float outerAura = exp(-(haloD * haloD)) * (0.24 + amp * 0.26);
            float3 auraColor = mix(c1, c3, sin(angle + t) * 0.5 + 0.5);

            float3 finalRGB = sphereColor * vesselMask + auraColor * outerAura * (1.0 - vesselMask * 0.85);
            float finalA = clamp(vesselMask * 0.995 + outerAura * 0.46, 0.0, 1.0);

            return float4(finalRGB, finalA);
        }
        """
    }
}
