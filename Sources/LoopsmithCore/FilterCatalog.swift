extension VideoFilter {
    public static let groups: [(title: String, filters: [Kind])] = {
        let blur = Parameter("Radius", "Radius (px)", .slider(0...100, 8), digits: 0)
        let intensity = Parameter("Intensity", "Intensity", .slider(0...1, 1))
        let angle = Parameter("Angle", "Angle (°)", .slider(-180...180, 0), digits: 0)
        let sharpness = Parameter("Sharpness", "Sharpness", .slider(0...1, 0.7))
        let screen = [Parameter("Width", "Width (px)", .slider(2...50, 8), digits: 0), angle, sharpness]
        let width = Parameter("Width", "Width (px)", .slider(2...50, 6), digits: 0)
        let glow = [Parameter("Radius", "Radius (px)", .slider(0...100, 10), digits: 0),
                    Parameter("Intensity", "Intensity", .slider(0...1, 0.5))]
        let radius = Parameter("RadiusPercent", "Radius (%)", .slider(1...50, 45), digits: 0)
        return [
            ("Light & Color", [
                Kind("Color Controls", "ColorControls",
                     "Change brightness, contrast and color saturation.", [
                    Parameter("Saturation", "Saturation", .slider(0...2, 1)),
                    Parameter("Brightness", "Brightness", .slider(-1...1, 0)),
                    Parameter("Contrast", "Contrast", .slider(0.25...4, 1))
                ]),
                Kind("Exposure", "ExposureAdjust",
                     "Brighten or darken the picture in photographic stops.",
                     [Parameter("EV", "Exposure (EV)", .slider(-5...5, 0))]),
                Kind("Shadows & Highlights", "HighlightShadowAdjust",
                     "Lift dark areas or bring out detail in bright areas.", [
                    Parameter("ShadowAmount", "Shadows", .slider(-1...1, 0)),
                    Parameter("HighlightAmount", "Highlights", .slider(0.3...1, 1)),
                    Parameter("Radius", "Radius (px)", .slider(0...10, 0))
                ]),
                Kind("Gamma", "GammaAdjust",
                     "Shift midtone brightness while keeping black and white fixed.",
                     [Parameter("Power", "Gamma", .slider(0.25...4, 1))]),
                Kind("Tone Curve", "ToneCurve",
                     "Shape contrast by adjusting dark, middle and bright tones.", [
                    Parameter("Point1", "Shadows", .slider(0...1, 0.25)),
                    Parameter("Point2", "Midtones", .slider(0...1, 0.5)),
                    Parameter("Point3", "Highlights", .slider(0...1, 0.75))
                ]),
                Kind("Temperature & Tint", "TemperatureAndTint",
                     "Adjust the balance between warm and cool tones and between green and magenta.", [
                    Parameter("Temperature", "Temperature (K)", .slider(2000...12000, 6500), digits: 0),
                    Parameter("Tint", "Tint", .slider(-100...100, 0), digits: 0)
                ]),
                Kind("White Point", "WhitePointAdjust",
                     "Tint the picture by choosing a new color for white.",
                     [Parameter("Color", "White point", .color(RGB(1, 1, 1)))]),
                Kind("Hue", "HueAdjust",
                     "Rotate all colors around the color wheel.",
                     [angle]),
                Kind("Vibrance", "Vibrance",
                     "Adjust the strength of muted colors more than saturated colors.",
                     [Parameter("Amount", "Amount", .slider(-1...1, 0))])
            ]),
            ("Color Effects", [
                Kind("Invert", "ColorInvert",
                     "Replace each color with its opposite."),
                Kind("Monochrome", "ColorMonochrome",
                     "Shade the image with a single tint.",
                     [Parameter("Color", "Tint", .color(RGB(0.6, 0.45, 0.3))), intensity]),
                Kind("Sepia", "SepiaTone",
                     "Add the brown tones of an aged photograph.",
                     [intensity]),
                Kind("False Color", "FalseColor",
                     "Map shadows and highlights to two colors you choose.", [
                    Parameter("Color0", "Shadows", .color(RGB(0.3, 0, 0))),
                    Parameter("Color1", "Highlights", .color(RGB(1, 0.9, 0.8)))
                ]),
                Kind("Posterize", "ColorPosterize",
                     "Reduce the number of tones in each color channel to create flat bands.",
                     [Parameter("Levels", "Levels", .slider(2...30, 6), digits: 0)]),
                Kind("Thermal", "Thermal",
                     "Map brightness to a simulated heat map. This does not measure temperature."),
                Kind("X-Ray", "XRay",
                     "Create a cool, high-contrast photographic negative."),
                Kind("Maximum Channel", "MaximumComponent",
                     "Use the brightest red, green or blue component at each pixel as its gray level."),
                Kind("Minimum Channel", "MinimumComponent",
                     "Use the darkest red, green or blue component at each pixel as its gray level.")
            ]),
            ("Blur", [
                Kind("Gaussian Blur", "GaussianBlur",
                     "Soften the picture with a smooth blur.",
                     [blur], clampEdges: true),
                Kind("Box Blur", "BoxBlur",
                     "Average pixels in a square neighborhood.",
                     [Parameter("BoxRadius", "Radius (px)", .slider(0...49, 3), digits: 0)], clampEdges: true),
                Kind("Disc Blur", "DiscBlur",
                     "Average pixels inside a circular area.",
                     [blur], clampEdges: true),
                Kind("Bokeh Blur", "BokehBlur",
                     "Soften focus and turn bright spots into discs of light. Playback may slow down at large sizes.", [
                    Parameter("Radius", "Radius (px)", .slider(0...100, 20), digits: 0),
                    Parameter("RingAmount", "Ring amount", .slider(0...1, 0)),
                    Parameter("RingSize", "Ring size", .slider(0...0.2, 0.1)),
                    Parameter("Softness", "Softness", .slider(0.25...1, 1))
                ], clampEdges: true),
                Kind("Motion Blur", "MotionBlur",
                     "Smear each frame in one direction to suggest movement.", [
                    Parameter("Radius", "Radius (px)", .slider(0...100, 20), digits: 0),
                    angle
                ], clampEdges: true),
                Kind("Zoom Blur", "ZoomBlur",
                     "Create streaks radiating from the center of the picture.", [
                    Parameter("Amount", "Amount", .slider(-200...200, 20), digits: 0)
                ], centered: true, clampEdges: true)
            ]),
            ("Detail & Noise", [
                Kind("Sharpen", "SharpenLuminance",
                     "Increase edge contrast in the brightness channel.",
                     [Parameter("Sharpness", "Sharpness", .slider(0...2, 0.4))]),
                Kind("Unsharp Mask", "UnsharpMask",
                     "Sharpen edges with separate controls for radius and strength.", [
                    Parameter("Radius", "Radius (px)", .slider(0...100, 2.5)),
                    Parameter("Intensity", "Intensity", .slider(0...1, 0.5))
                ], clampEdges: true),
                Kind("Noise Reduction", "NoiseReduction",
                     "Smooth small variations while retaining larger edges.", [
                    Parameter("NoiseLevel", "Noise level", .slider(0...0.1, 0.02), digits: 3),
                    Parameter("Sharpness", "Sharpness", .slider(0...2, 0.4))
                ], clampEdges: true),
                Kind("Median Filter", "MedianFilter",
                     "Suppress isolated speckles using neighboring pixel values.")
            ]),
            ("Lighting", [
                Kind("Bloom", "Bloom",
                     "Spread light into a soft glow around highlights.",
                     glow, clampEdges: true),
                Kind("Gloom", "Gloom",
                     "Soften the picture and spread dark tones into surrounding areas.",
                     glow, clampEdges: true),
                Kind("Vignette", "VignetteEffect",
                     "Darken or brighten the edges around the center.", [
                    Parameter("Radius", "Radius (px)", .slider(0...2000, 150), digits: 0),
                    Parameter("Intensity", "Intensity", .slider(-1...1, 1)),
                    Parameter("Falloff", "Falloff", .slider(0...1, 0.5))
                ], centered: true)
            ]),
            ("Halftone", [
                Kind("CMYK Halftone", "CMYKHalftone",
                     "Simulate overlapping screens of cyan, magenta, yellow and black ink.", screen + [
                    Parameter("GCR", "Gray replacement", .slider(0...1, 1)),
                    Parameter("UCR", "Undercolor removal", .slider(0...1, 0.5))
                ], centered: true),
                Kind("Dot Screen", "DotScreen",
                     "Reproduce shading with a grid of dots.",
                     screen, centered: true),
                Kind("Line Screen", "LineScreen",
                     "Reproduce shading with parallel lines.",
                     [width, angle, sharpness], centered: true),
                Kind("Hatched Screen", "HatchedScreen",
                     "Use intersecting lines to simulate printed crosshatching.",
                     [width, angle, sharpness], centered: true),
                Kind("Circular Screen", "CircularScreen",
                     "Reproduce shading with concentric rings.",
                     [width, sharpness], centered: true)
            ]),
            ("Pixel & Mosaic", [
                Kind("Pixelate", "Pixellate",
                     "Replace fine detail with square color blocks.", [
                    Parameter("Scale", "Block size (px)", .slider(1...100, 8), digits: 0)
                ], centered: true, clampEdges: true),
                Kind("Hexagonal Pixelate", "HexagonalPixellate",
                     "Replace fine detail with hexagonal tiles.", [
                    Parameter("Scale", "Tile size (px)", .slider(1...100, 8), digits: 0)
                ], centered: true, clampEdges: true),
                Kind("Crystallize", "Crystallize",
                     "Break the picture into irregular, solid-colored cells.", [
                    Parameter("Radius", "Radius (px)", .slider(1...100, 20), digits: 0)
                ], centered: true, clampEdges: true),
                Kind("Pointillize", "Pointillize",
                     "Rebuild the picture with scattered dots of color.", [
                    Parameter("Radius", "Radius (px)", .slider(1...100, 20), digits: 0)
                ], centered: true, clampEdges: true)
            ]),
            ("Drawing & Edges", [
                Kind("Comic", "ComicEffect",
                     "Add ink outlines and simplified shading."),
                Kind("Line Drawing", "LineOverlay",
                     "Trace the picture with fine dark lines on a light background."),
                Kind("Edge Work", "EdgeWork",
                     "Draw broad white contours on black. Contours can change substantially on export. Check Export Preview before saving.",
                     [Parameter("Radius", "Radius (px)", .slider(0...20, 3))], clampEdges: true),
                Kind("Edges", "Edges",
                     "Show changes in color as bright edges against a dark background.",
                     [Parameter("Intensity", "Intensity", .slider(0...10, 1))], clampEdges: true)
            ]),
            ("Distortion", [
                Kind("Bump", "BumpDistortion",
                     "Bulge the center of the picture like a magnifying lens.",
                     [radius, Parameter("Scale", "Strength", .slider(-1...1, 0.5))], centered: true),
                Kind("Pinch", "PinchDistortion",
                     "Pull the picture inward around its center.",
                     [radius, Parameter("Scale", "Strength", .slider(0...2, 0.5))], centered: true),
                Kind("Twirl", "TwirlDistortion",
                     "Twist the center while leaving the outer area in place.", [
                    radius,
                    Parameter("Angle", "Angle (°)", .slider(-720...720, 180), digits: 0)
                ], centered: true),
                Kind("Vortex", "VortexDistortion",
                     "Wind the picture into a tight spiral around its center.", [
                    radius,
                    Parameter("Angle", "Angle (°)", .slider(-5400...5400, 3240), digits: 0)
                ], centered: true),
                Kind("Light Tunnel", "LightTunnel",
                     "Stretch colors outward around a circular opening.", [
                    Parameter("RadiusPercent", "Radius (%)", .slider(1...50, 28), digits: 0),
                    Parameter("Rotation", "Rotation (°)", .slider(0...90, 0), digits: 0)
                ], centered: true, clampEdges: true)
            ]),
            ("Photo Looks", [
                Kind("Chrome", "PhotoEffectChrome",
                     "Boost color and contrast for a vivid film look."),
                Kind("Fade", "PhotoEffectFade",
                     "Wash out colors and soften contrast."),
                Kind("Instant", "PhotoEffectInstant",
                     "Give the picture a warm instant-film look."),
                Kind("Mono", "PhotoEffectMono",
                     "Create a balanced black-and-white photograph."),
                Kind("Noir", "PhotoEffectNoir",
                     "Create a dramatic black-and-white image with deep shadows."),
                Kind("Process", "PhotoEffectProcess",
                     "Shift colors to suggest cross-processed film."),
                Kind("Tonal", "PhotoEffectTonal",
                     "Convert to black and white with softer tonal transitions."),
                Kind("Transfer", "PhotoEffectTransfer",
                     "Give colors a warm, faded print appearance.")
            ])
        ]
    }()
}
