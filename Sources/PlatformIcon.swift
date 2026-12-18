import SwiftUI

/// 各支持网站的统一尺寸矢量品牌图标（适配浅色/深色模式与 Retina 缩放）。
struct PlatformIcon: View {
    let platform: Platform
    var size: CGFloat = 28

    private var cornerRadius: CGFloat { size * 0.24 }

    var body: some View {
        ZStack {
            background
            glyph
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var background: some View {
        switch platform {
        case .douyin:
            Color(red: 0.086, green: 0.094, blue: 0.137) // #161823
        case .xiaohongshu:
            Color(red: 1.0, green: 0.141, blue: 0.259) // #FF2442
        case .youtube:
            Color(red: 1.0, green: 0.0, blue: 0.0) // #FF0000
        case .bilibili:
            Color(red: 0.0, green: 0.682, blue: 0.925) // #00AEEC
        case .instagram:
            LinearGradient(
                colors: [
                    Color(red: 0.996, green: 0.855, blue: 0.459),
                    Color(red: 0.980, green: 0.494, blue: 0.118),
                    Color(red: 0.839, green: 0.161, blue: 0.463),
                    Color(red: 0.588, green: 0.184, blue: 0.745),
                    Color(red: 0.310, green: 0.365, blue: 0.882)
                ],
                startPoint: .bottomLeading,
                endPoint: .topTrailing
            )
        case .pinterest:
            Color(red: 0.902, green: 0.0, blue: 0.137) // #E60023
        case .vimeo:
            Color(red: 0.102, green: 0.718, blue: 0.918) // #1AB7EA
        case .tiktok:
            Color(red: 0.01, green: 0.01, blue: 0.01) // #010101
        case .twitter:
            Color(red: 0.06, green: 0.06, blue: 0.06) // #0F0F0F
        case .twitch:
            Color(red: 0.569, green: 0.275, blue: 1.0) // #9146FF
        case .facebook:
            Color(red: 0.094, green: 0.467, blue: 0.949) // #1877F2
        case .dailymotion:
            Color(red: 0.0, green: 0.400, blue: 0.863) // #0066DC
        case .weibo:
            Color(red: 0.902, green: 0.086, blue: 0.176) // #E6162D
        case .xigua:
            Color(red: 1.0, green: 0.200, blue: 0.320) // #FF3352
        case .wikimedia:
            Color(red: 0.97, green: 0.975, blue: 0.985)
        case .quark, .baidu, .alipan, .generic:
            Color.secondary.opacity(0.2)
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch platform {
        case .douyin, .tiktok:
            ZStack {
                MusicNoteGlyph()
                    .fill(Color(red: 0.145, green: 0.957, blue: 0.933)) // #25F4EE
                    .offset(x: -size * 0.032, y: -size * 0.025)
                MusicNoteGlyph()
                    .fill(Color(red: 0.996, green: 0.173, blue: 0.333)) // #FE2C55
                    .offset(x: size * 0.032, y: size * 0.025)
                MusicNoteGlyph()
                    .fill(.white)
            }
            .frame(width: size * 0.56, height: size * 0.62)

        case .xiaohongshu:
            Text("小红书")
                .font(.system(size: size * 0.26, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .tracking(-0.4)

        case .youtube:
            PlayTriangleGlyph()
                .fill(.white)
                .frame(width: size * 0.40, height: size * 0.38)
                .offset(x: size * 0.03)

        case .bilibili:
            BilibiliGlyph()
                .stroke(.white, style: StrokeStyle(lineWidth: size * 0.072, lineCap: .round, lineJoin: .round))
                .frame(width: size * 0.62, height: size * 0.56)

        case .instagram:
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.16, style: .continuous)
                    .stroke(.white, lineWidth: size * 0.068)
                    .frame(width: size * 0.58, height: size * 0.58)
                Circle()
                    .stroke(.white, lineWidth: size * 0.064)
                    .frame(width: size * 0.26, height: size * 0.26)
                Circle()
                    .fill(.white)
                    .frame(width: size * 0.075, height: size * 0.075)
                    .offset(x: size * 0.165, y: -size * 0.165)
            }

        case .pinterest:
            Text("P")
                .font(.system(size: size * 0.66, weight: .black, design: .serif))
                .italic()
                .foregroundStyle(.white)
                .offset(x: -size * 0.02, y: size * 0.01)

        case .vimeo:
            Text("v")
                .font(.system(size: size * 0.68, weight: .black, design: .rounded))
                .italic()
                .foregroundStyle(.white)
                .offset(x: -size * 0.02, y: -size * 0.03)

        case .twitter:
            XBrandGlyph()
                .fill(.white)
                .frame(width: size * 0.52, height: size * 0.48)

        case .twitch:
            TwitchGlyph()
                .fill(.white, style: FillStyle(eoFill: true))
                .frame(width: size * 0.54, height: size * 0.58)

        case .facebook:
            Text("f")
                .font(.system(size: size * 0.78, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .offset(x: size * 0.04, y: size * 0.08)

        case .dailymotion:
            Text("d")
                .font(.system(size: size * 0.66, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .offset(y: -size * 0.02)

        case .weibo:
            WeiboGlyph()
                .frame(width: size * 0.64, height: size * 0.52)

        case .xigua:
            ZStack {
                PlayTriangleGlyph()
                    .fill(.white)
                    .frame(width: size * 0.36, height: size * 0.36)
                    .offset(x: size * 0.02)
                Circle()
                    .fill(Color(red: 1.0, green: 0.200, blue: 0.320))
                    .frame(width: size * 0.07, height: size * 0.07)
                    .offset(x: -size * 0.03, y: -size * 0.04)
                Circle()
                    .fill(Color(red: 1.0, green: 0.200, blue: 0.320))
                    .frame(width: size * 0.055, height: size * 0.055)
                    .offset(x: size * 0.02, y: size * 0.045)
            }

        case .wikimedia:
            WikimediaGlyph()
                .frame(width: size * 0.64, height: size * 0.64)

        case .quark, .baidu, .alipan:
            Image(systemName: "icloud")
                .font(.system(size: size * 0.55))
        case .generic:
            Image(systemName: "globe")
                .font(.system(size: size * 0.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }
}

private struct PlayTriangleGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(rect.width, rect.height) * 0.12
        let p1 = CGPoint(x: rect.minX, y: rect.minY)
        let p2 = CGPoint(x: rect.maxX, y: rect.midY)
        let p3 = CGPoint(x: rect.minX, y: rect.maxY)
        path.move(to: CGPoint(x: p1.x, y: p1.y + r))
        path.addQuadCurve(to: CGPoint(x: p1.x + r, y: p1.y + r * 0.4), control: p1)
        path.addLine(to: CGPoint(x: p2.x - r, y: p2.y - r * 0.55))
        path.addQuadCurve(to: CGPoint(x: p2.x - r, y: p2.y + r * 0.55), control: p2)
        path.addLine(to: CGPoint(x: p3.x + r, y: p3.y - r * 0.4))
        path.addQuadCurve(to: CGPoint(x: p3.x, y: p3.y - r), control: p3)
        path.closeSubpath()
        return path
    }
}

private struct MusicNoteGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.62, y: 0))
        p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.68))
        p.addArc(center: CGPoint(x: w * 0.34, y: h * 0.68),
                 radius: w * 0.28, startAngle: .degrees(0), endAngle: .degrees(260), clockwise: false)
        p.addLine(to: CGPoint(x: w * 0.34, y: h * 0.54))
        p.addArc(center: CGPoint(x: w * 0.34, y: h * 0.68),
                 radius: w * 0.14, startAngle: .degrees(260), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: w * 0.48, y: 0))
        p.closeSubpath()

        var flag = Path()
        flag.move(to: CGPoint(x: w * 0.62, y: 0))
        flag.addCurve(to: CGPoint(x: w * 0.98, y: h * 0.25),
                      control1: CGPoint(x: w * 0.65, y: h * 0.15),
                      control2: CGPoint(x: w * 0.80, y: h * 0.24))
        flag.addLine(to: CGPoint(x: w * 0.98, y: h * 0.39))
        flag.addCurve(to: CGPoint(x: w * 0.62, y: h * 0.22),
                      control1: CGPoint(x: w * 0.80, y: h * 0.38),
                      control2: CGPoint(x: w * 0.68, y: h * 0.31))
        flag.closeSubpath()
        p.addPath(flag)
        return p
    }
}

private struct BilibiliGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.26, y: 0))
        p.addLine(to: CGPoint(x: w * 0.39, y: h * 0.19))
        p.move(to: CGPoint(x: w * 0.74, y: 0))
        p.addLine(to: CGPoint(x: w * 0.61, y: h * 0.19))
        p.addRoundedRect(in: CGRect(x: w * 0.04, y: h * 0.21, width: w * 0.92, height: h * 0.72),
                         cornerSize: CGSize(width: w * 0.18, height: w * 0.18))
        p.move(to: CGPoint(x: w * 0.28, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.39, y: h * 0.50))
        p.move(to: CGPoint(x: w * 0.72, y: h * 0.56))
        p.addLine(to: CGPoint(x: w * 0.61, y: h * 0.50))
        return p
    }
}

private struct XBrandGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.04, y: 0))
        p.addLine(to: CGPoint(x: w * 0.30, y: 0))
        p.addLine(to: CGPoint(x: w * 0.96, y: h))
        p.addLine(to: CGPoint(x: w * 0.70, y: h))
        p.closeSubpath()

        var cross = Path()
        cross.move(to: CGPoint(x: w * 0.80, y: 0))
        cross.addLine(to: CGPoint(x: w * 0.94, y: 0))
        cross.addLine(to: CGPoint(x: w * 0.20, y: h))
        cross.addLine(to: CGPoint(x: w * 0.06, y: h))
        cross.closeSubpath()
        p.addPath(cross)
        return p
    }
}

private struct TwitchGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: w * 0.16, y: 0))
        p.addLine(to: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h * 0.58))
        p.addLine(to: CGPoint(x: w * 0.72, y: h * 0.82))
        p.addLine(to: CGPoint(x: w * 0.46, y: h * 0.82))
        p.addLine(to: CGPoint(x: w * 0.28, y: h))
        p.addLine(to: CGPoint(x: w * 0.28, y: h * 0.82))
        p.addLine(to: CGPoint(x: 0, y: h * 0.82))
        p.addLine(to: CGPoint(x: 0, y: h * 0.18))
        p.closeSubpath()

        // Screen cutout with even-odd style fallback via subpaths
        p.addRect(CGRect(x: w * 0.22, y: h * 0.12, width: w * 0.64, height: h * 0.52))
        p.addRect(CGRect(x: w * 0.44, y: h * 0.26, width: w * 0.09, height: h * 0.24))
        p.addRect(CGRect(x: w * 0.64, y: h * 0.26, width: w * 0.09, height: h * 0.24))
        return p
    }
}

private struct WeiboGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Ellipse()
                    .fill(.white)
                    .frame(width: w * 0.80, height: h * 0.60)
                    .offset(x: -w * 0.06, y: h * 0.14)
                Ellipse()
                    .fill(Color(red: 0.902, green: 0.086, blue: 0.176))
                    .frame(width: w * 0.36, height: h * 0.28)
                    .offset(x: -w * 0.08, y: h * 0.17)
                Circle()
                    .fill(.white)
                    .frame(width: w * 0.10, height: w * 0.10)
                    .offset(x: -w * 0.13, y: h * 0.13)
                Path { p in
                    p.addArc(center: CGPoint(x: w * 0.62, y: h * 0.36),
                             radius: w * 0.18, startAngle: .degrees(-85), endAngle: .degrees(5), clockwise: false)
                    p.addArc(center: CGPoint(x: w * 0.62, y: h * 0.36),
                             radius: w * 0.31, startAngle: .degrees(-85), endAngle: .degrees(5), clockwise: false)
                }
                .stroke(.white, style: StrokeStyle(lineWidth: w * 0.075, lineCap: .round))
            }
        }
    }
}

private struct WikimediaGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                Circle()
                    .trim(from: 0.16, to: 0.84)
                    .stroke(Color(red: 0.0, green: 0.400, blue: 0.600),
                            style: StrokeStyle(lineWidth: s * 0.14, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: s * 0.82, height: s * 0.82)
                Circle()
                    .fill(Color(red: 0.600, green: 0.0, blue: 0.0))
                    .frame(width: s * 0.32, height: s * 0.32)
            }
            .frame(width: s, height: s)
        }
    }
}
