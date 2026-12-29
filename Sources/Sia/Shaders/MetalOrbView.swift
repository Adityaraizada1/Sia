import SwiftUI
import MetalKit
import simd

struct OrbUniforms {
    var flowPhase: Float     // Frame-integrated smooth cloud drift phase (never jumps with elapsed time!)
    var ripplePhase: Float   // Frame-integrated organic boundary ripple phase
    var audioLevel: Float    // Smooth voice energy (0...1)
    var mode: Float          // 0=idle, 1=listening, 2=thinking, 3=speaking, 4=error
}

/// ChatGPT-Voice-inspired living liquid sky-cloud sphere rendered at 60fps on Metal.
/// Uses frame-integrated phase (zero speed-explosion over long uptime!) so the clouds drift calmly
/// at rest and swell/ripple smoothly in sync with the AI's voice when speaking.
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
            if isActive {
                context.coordinator.resetFrameClock()
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?
        private var lastFrameTime = CACurrentMediaTime()

        var targetAudioLevel: Float = 0.0
        var targetMode: Float = 1.0
        private var smoothedAudio: Float = 0.0
        private var smoothedMode: Float = 1.0
        private var flowPhase: Float = 0.0
        private var ripplePhase: Float = 0.0

        func resetFrameClock() {
            lastFrameTime = CACurrentMediaTime()
        }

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

            let now = CACurrentMediaTime()
            let dt = Float(min(0.05, max(0.001, now - lastFrameTime)))
            lastFrameTime = now

            // Frame-rate independent smooth audio & mode interpolation (fluid rise, silky gentle settle)
            let audioRate: Float = targetAudioLevel > smoothedAudio ? 11.0 : 6.5
            smoothedAudio += (targetAudioLevel - smoothedAudio) * (1.0 - exp(-dt * audioRate))
            smoothedMode += (targetMode - smoothedMode) * (1.0 - exp(-dt * 6.0))

            // Smooth, calm phase integration — NEVER multiplies total uptime by changing amp!
            let isSpeakingMode = smoothedMode > 2.4 && smoothedMode < 3.5
            let isThinkingMode = smoothedMode > 1.5 && smoothedMode <= 2.4

            let flowSpeed: Float
            let rippleSpeed: Float
            if isSpeakingMode {
                // Moves smoothly and expressively WITH the AI's voice; calms down in pauses!
                flowSpeed = 0.24 + smoothedAudio * 0.72
                rippleSpeed = 1.05 + smoothedAudio * 2.10
            } else if isThinkingMode {
                flowSpeed = 0.56
                rippleSpeed = 1.75
            } else {
                // Listening / idle: gentle calm cloud drift, subtly responding to user's voice
                flowSpeed = 0.26 + smoothedAudio * 0.42
                rippleSpeed = 1.15 + smoothedAudio * 1.45
            }

            flowPhase += dt * flowSpeed
            ripplePhase += dt * rippleSpeed
            // Keep floats in bounded precision range cleanly over days of uptime
            if flowPhase > 1000.0 { flowPhase -= 1000.0 }
            if ripplePhase > 628.3185 { ripplePhase -= 628.3185 }

            var uniforms = OrbUniforms(
                flowPhase: flowPhase,
                ripplePhase: ripplePhase,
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
            float flowPhase;
            float ripplePhase;
            float audioLevel;
            float mode;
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

        float hash21(float2 p) {
            p = fract(p * float2(123.34, 456.21));
            p += dot(p, p + 45.32);
            return fract(p.x * p.y);
        }

        float valueNoise(float2 p) {
            float2 i = floor(p);
            float2 f = fract(p);
            float2 u = f * f * (3.0 - 2.0 * f);
            float a = hash21(i);
            float b = hash21(i + float2(1.0, 0.0));
            float c = hash21(i + float2(0.0, 1.0));
            float d = hash21(i + float2(1.0, 1.0));
            return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
        }

        float fbm(float2 p) {
            float v = 0.0;
            float a = 0.52;
            float2x2 m = float2x2(0.80, -0.60, 0.60, 0.80);
            for (int i = 0; i < 4; i++) {
                v += a * valueNoise(p);
                p = m * p * 2.04 + float2(1.7, 9.2);
                a *= 0.50;
            }
            return v;
        }

        fragment float4 orbFragment(VertexOut in [[stage_in]],
                                    constant OrbUniforms &u [[buffer(0)]]) {
            float2 p = in.uv;
            float r = length(p);
            float angle = atan2(p.y, p.x);
            float fp = u.flowPhase;
            float rp = u.ripplePhase;
            float amp = clamp(u.audioLevel, 0.0, 1.0);

            // Phase blend weights
            float thinkW  = smoothstep(1.2, 2.0, u.mode) * (1.0 - smoothstep(2.1, 2.8, u.mode));
            float speakW  = smoothstep(2.2, 3.0, u.mode) * (1.0 - smoothstep(3.2, 3.8, u.mode));
            float errW    = smoothstep(3.3, 4.0, u.mode);
            float listenW = max(0.0, 1.0 - thinkW - speakW - errW);

            // Organic liquid boundary motion: calm at rest, expressive & fluid when AI or user speaks!
            float edgeAmp = 0.008 + amp * (0.044 + speakW * 0.024) + thinkW * 0.012;
            float ripple = sin(angle * 3.0 + rp) * edgeAmp
                         + cos(angle * 4.0 - rp * 0.78) * (edgeAmp * 0.56)
                         + sin(angle * 2.0 - rp * 1.18) * (edgeAmp * 0.40);
            float baseRadius = 0.77 + amp * (0.055 + speakW * 0.032) + ripple;

            float sphereMask = smoothstep(baseRadius + 0.026, baseRadius - 0.026, r);
            float rNorm = clamp(r / max(baseRadius, 0.001), 0.0, 1.0);
            float z = sqrt(max(0.0, 1.0 - rNorm * rNorm));

            // Spherical projection with integrated cloud drift (silky & never hyper-fast!)
            float2 sp = p * (1.55 - 0.45 * z);

            float2 q = float2(
                fbm(sp + float2(fp * 0.65, -fp * 0.45)),
                fbm(sp + float2(-fp * 0.50 + 5.2, fp * 0.55 + 1.3))
            );
            float2 warp = float2(
                fbm(sp + 2.5 * q + float2(1.7, 9.2) + fp * 0.32),
                fbm(sp + 2.5 * q + float2(8.3, 2.8) - fp * 0.28)
            );
            float cloud = fbm(sp + 2.3 * warp);

            float crest = smoothstep(0.42, 0.84, cloud + 0.12 * sin(fp * 1.3 + q.x * 3.5) + amp * 0.16);
            float deepPool = smoothstep(0.62, 0.18, cloud);

            // Listening: Luminous Sky-Blue + Deep Cerulean + Pure Cloud White
            float3 lDeep  = float3(0.06, 0.34, 0.82);
            float3 lMid   = float3(0.24, 0.72, 0.99);
            float3 lCloud = float3(0.96, 0.99, 1.00);

            // Thinking: Soft Periwinkle-Blue + Electric Sky + Pearlescent Cloud White
            float3 tDeep  = float3(0.22, 0.24, 0.84);
            float3 tMid   = float3(0.48, 0.64, 1.00);
            float3 tCloud = float3(0.97, 0.96, 1.00);

            // Speaking: Vibrant Aqua-Sky + Bright Azure + Sunlit White Swell
            float3 sDeep  = float3(0.04, 0.48, 0.86);
            float3 sMid   = float3(0.18, 0.84, 0.98);
            float3 sCloud = float3(0.98, 1.00, 1.00);

            // Error: Soft Coral-Peach + Warm Cloud White
            float3 eDeep  = float3(0.86, 0.26, 0.32);
            float3 eMid   = float3(0.98, 0.54, 0.44);
            float3 eCloud = float3(1.00, 0.96, 0.95);

            float3 cDeep  = lDeep  * listenW + tDeep  * thinkW + sDeep  * speakW + eDeep  * errW;
            float3 cMid   = lMid   * listenW + tMid   * thinkW + sMid   * speakW + eMid   * errW;
            float3 cCloud = lCloud * listenW + tCloud * thinkW + sCloud * speakW + eCloud * errW;

            float3 col = mix(cMid, cDeep, deepPool * 0.82);
            col = mix(col, cCloud, crest * (0.76 + amp * 0.18));

            float dayShade = 0.86 + 0.18 * clamp(p.y * 0.65 + z * 0.55, 0.0, 1.0);
            col *= dayShade;

            float fresnel = pow(rNorm, 3.2);
            col = mix(col, cCloud, fresnel * 0.46);

            float haloD = max(0.0, r - baseRadius * 0.90) * 5.8;
            float outerGlow = exp(-(haloD * haloD)) * (0.24 + amp * (0.30 + speakW * 0.16));
            float3 haloCol = mix(cMid, cCloud, 0.35);

            float3 finalRGB = col * sphereMask + haloCol * outerGlow * (1.0 - sphereMask * 0.82);
            float finalA = clamp(sphereMask * 0.99 + outerGlow * 0.45, 0.0, 1.0);

            return float4(finalRGB, finalA);
        }
        """
    }
}
