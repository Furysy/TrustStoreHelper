import Foundation
import SwiftUI
import UIKit
import QuartzCore

/// M3-inspired companion screen adapted to iOS.
///
/// Three surface states, packed into one screen with no long scrolling:
///   1. Photos permission request.
///   2. Idle / ready (brand mark + status badge + manual sync).
///   3. Active transfer (flashing progress halo, transferred / total, live MB/s).
struct DeviceTelemetryView: View {
    @ObservedObject var bridge: UsbHttpServer
    @StateObject private var progressAnimator = SmoothProgressAnimator()

    @ObservedObject private var deletion = PhotoDeleteHandler.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completed = false
    @State private var shimmerStart: Date?

    // Trust Store brand palette (Material 3 dark + gold tonal surfaces).
    private let bgTop = Color(red: 0.043, green: 0.035, blue: 0.024)
    private let bgBottom = Color(red: 0.086, green: 0.067, blue: 0.039)
    private let surface = Color(red: 0.102, green: 0.086, blue: 0.059)
    private let surfaceHigh = Color(red: 0.149, green: 0.125, blue: 0.090)
    private let outline = Color(red: 0.937, green: 0.757, blue: 0.337).opacity(0.16)
    private let brand = Color(red: 0.937, green: 0.757, blue: 0.337)      // M3 gold
    private let brandDeep = Color(red: 0.725, green: 0.525, blue: 0.145) // deep amber
    private let success = Color(red: 0.937, green: 0.757, blue: 0.337)   // gold positive
    private let warning = Color(red: 1.000, green: 0.720, blue: 0.320)
    private let danger = Color(red: 0.94, green: 0.32, blue: 0.40)

    private var permissionNeeded: Bool {
        switch bridge.photoAuth {
        case "Authorized", "Limited":
            return false
        default:
            return true
        }
    }

    private var permissionDenied: Bool {
        bridge.photoAuth == "Denied" || bridge.photoAuth == "Restricted (Parental Controls)"
    }

    private var transferring: Bool {
        bridge.isScanning
            || bridge.isReceivingUpload
            || (bridge.totalCount > 0 && bridge.importedCount < bridge.totalCount)
    }

    private var progress: Double {
        guard bridge.totalCount > 0 else { return 0 }
        return min(1, max(0, Double(bridge.importedCount) / Double(bridge.totalCount)))
    }

    private var remaining: Int {
        max(0, bridge.totalCount - bridge.importedCount)
    }

    private var speedMBps: Double {
        bridge.transferBytesPerSecond / (1024 * 1024)
    }

    private var haloActivity: Double {
        if deletion.notice?.busy == true { return 1 }
        return transferring ? min(1, max(0.75, speedMBps / 12)) : 0
    }

    private var statusColor: Color {
        if permissionDenied { return danger }
        if permissionNeeded { return warning }
        return transferring ? brand : success
    }

    private var statusLabel: String {
        if permissionDenied { return "الإذن مرفوض" }
        if permissionNeeded { return "بانتظار إذن الصور" }
        if transferring { return "جاري النقل" }
        return deletion.notice?.busy == true ? "جاري الحذف" : "متصل وجاهز"
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [bgTop, bgBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [brand.opacity(0.14), brand.opacity(0.04), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 460
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            GeometryReader { bounds in
                VStack(spacing: 0) {
                    statusBadge
                        .padding(.top, bounds.safeAreaInsets.top >= 50 ? 1 : 10)
                    GeometryReader { content in
                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 16) {
                                header
                                Spacer(minLength: 0)
                                stateCard
                                Spacer(minLength: 0)
                                footer
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 20)
                            .frame(minHeight: content.size.height)
                        }
                    }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
        .onAppear { deletion.monitorDeletes(phase == .active) }
        .onChange(of: phase) { deletion.monitorDeletes($0 == .active) }
        .onDisappear { deletion.monitorDeletes(false) }
        .task(id: shimmerStart) {
            completed = shimmerStart != nil
            guard completed else { return }
            do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
            completed = false
        }
        .animation(.easeInOut(duration: 0.32), value: deletion.notice)
        .onChange(of: deletion.notice) { notice in
            shimmerStart = notice?.success == true ? Date() : nil
        }
        .onChange(of: transferring) { active in
            if active {
                shimmerStart = nil
            } else if bridge.importedCount > 0 && bridge.importedCount == bridge.totalCount
                        && bridge.lastError.isEmpty && deletion.notice == nil {
                shimmerStart = Date()
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                brandMark(size: 44)
                Text("TRUST STORE")
                    .font(.system(size: 21, weight: .heavy, design: .rounded))
                    .tracking(1.0)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .allowsTightening(true)
                    .layoutPriority(1)
                Spacer(minLength: 0)
            }
        }
    }

    private var statusBadge: some View {
        let deleting = deletion.notice?.busy == true
        let active = deleting || transferring
        let done = completed && !active
        let tint = done ? Color(red: 0.21, green: 0.86, blue: 0.61) : statusColor
        let importing = bridge.totalCount > 0
            ? "جاري الاستيراد \(bridge.importedCount) / \(bridge.totalCount)"
            : "جاري استيراد الملفات..."
        let label = deleting ? (deletion.notice?.text ?? statusLabel)
            : transferring ? importing : done ? "تم بنجاح" : statusLabel
        let icon = deleting ? "trash.fill" : transferring ? "arrow.down.circle.fill"
            : done ? "checkmark.circle.fill" : permissionNeeded ? "lock.fill" : "link"
        return HStack(spacing: 7) {
            Image(systemName: icon)
            Text(label).lineLimit(1).minimumScaleFactor(0.75)
        }
        .font(.system(size: 13, weight: .semibold, design: .rounded))
        .foregroundColor(tint)
        .padding(.horizontal, active ? 24 : 15)
        .frame(height: active ? 40 : 32)
        .background(Capsule().fill(Color.black))
        .overlay(
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active || reduceMotion)) { tick in
                let pulse = active && !reduceMotion ? 0.72 + 0.24 * sin(tick.date.timeIntervalSinceReferenceDate * 4) : 0.7
                Capsule().stroke(tint.opacity(pulse), lineWidth: active || done ? 1.5 : 1)
                    .shadow(color: tint.opacity(active || done ? pulse : 0.25), radius: active || done ? 7 : 3)
            }
        )
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78), value: active)
        .animation(.easeInOut(duration: 0.2), value: done)
        .accessibilityElement(children: .combine)
    }

    private func brandMark(size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [brand, brandDeep],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text("TS")
                .font(.system(size: size * 0.34, weight: .black, design: .rounded))
                .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.02))
        }
        .frame(width: size, height: size)
        .shadow(color: brand.opacity(0.35), radius: size * 0.18, y: 4)
    }

    // MARK: - State card

    @ViewBuilder
    private var stateCard: some View {
        Group {
            if permissionNeeded && deletion.notice == nil {
                permissionCard
            } else if transferring {
                transferCard
            } else {
                readyCard
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(outline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
    }

    private var permissionCard: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(warning.opacity(0.12))
                    .frame(width: 92, height: 92)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(warning)
            }

            Text(permissionDenied ? "الوصول إلى الصور مغلق" : "نحتاج إذن الوصول إلى الصور")
                .font(.system(size: 17, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Text(
                permissionDenied
                    ? "فعّل «الصور» من إعدادات الآيفون ثم عد إلى التطبيق لبدء الحفظ التلقائي."
                    : "يُستخدم الوصول لحفظ الصور والفيديوهات المستوردة عبر USB في ألبوم الكاميرا مباشرة."
            )
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundColor(.white.opacity(0.62))
            .multilineTextAlignment(.center)
            .lineSpacing(3)
            .padding(.horizontal, 6)

            Button {
                bridge.requestPhotoPermission()
            } label: {
                Text(permissionDenied ? "فتح الإعدادات" : "السماح بالوصول إلى الصور")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundColor(Color(red: 0.10, green: 0.07, blue: 0.02))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [brand, brandDeep],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var readyCard: some View {
        VStack(spacing: 14) {
            ZStack {
                // Free, unbounded halo (no ring / border). The centre stays
                // empty during standby — no status dot.
                FlashHalo(color: brand, showsCore: false, showsBackdrop: false,
                          activity: haloActivity, shimmerStart: shimmerStart)
                    .frame(width: 168, height: 168)
            }
            .frame(width: 168, height: 168)
            .padding(.top, 0)

            Text(deletion.notice?.text ?? "جاهز للمزامنة")
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.8)

            Text("بانتظار الأوامر من الكمبيوتر")
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .opacity(deletion.notice == nil ? 1 : 0)
                .accessibilityHidden(deletion.notice != nil)

            Button {
                bridge.scanAndImportPendingFiles()
                PhotoDeleteHandler.shared.checkAndProcessPendingDelete()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .bold))
                    Text("مزامنة الآن")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(bgTop)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    Capsule().fill(LinearGradient(
                        colors: [Color(red: 1, green: 0.88, blue: 0.59), brand],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                )
                .shadow(color: brand.opacity(0.18), radius: 9, y: 4)
            }
            .buttonStyle(.plain)
            .disabled(bridge.isScanning)
        }
    }

    private var transferCard: some View {
        VStack(spacing: 16) {
            HStack {
                HStack(spacing: 8) {
                    FlashHalo(color: brand)
                        .frame(width: 16, height: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("جاري استيراد الوسائط")
                            .font(.system(size: 15.5, weight: .heavy, design: .rounded))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text("يتم الحفظ في ألبوم الكاميرا")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundColor(.white.opacity(0.55))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                Spacer(minLength: 6)
                Text(statusLabel)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundColor(brand)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            ZStack {
                // Flashing halo around the live progress arc (same cadence as the
                // desktop flash orb); the percentage and counters sit inside it.
                FlashHalo(color: brand, showsCore: false, activity: haloActivity)
                    .frame(width: 186, height: 186)
                Circle()
                    .stroke(surfaceHigh, lineWidth: 11)
                    .frame(width: 150, height: 150)
                Circle()
                    .trim(from: 0, to: max(progressAnimator.value, 0.015))
                    .stroke(
                        AngularGradient(
                            colors: [brand, brandDeep, brand],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 11, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 150, height: 150)
                    .shadow(color: brand.opacity(0.4), radius: 8)

                VStack(spacing: 0) {
                    Text(progressAnimator.value >= 0.999 ? "100%" : String(format: "%.1f%%", progressAnimator.value * 100))
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("المنقول / الكلي")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.5))
                        .lineLimit(1)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 5)
                    Text("\(bridge.importedCount) / \(bridge.totalCount)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(brand)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.top, 5)
                    Text(speedMBps > 0.05 ? String(format: "%.1f MB/s", speedMBps) : "0.0 MB/s")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.top, 4)
                }
                .frame(width: 120)
            }
            .padding(.vertical, 2)

            HStack(spacing: 10) {
                metricTile(
                    icon: "speedometer",
                    label: "السرعة",
                    value: speedMBps > 0.05 ? String(format: "%.1f MB/s", speedMBps) : "—"
                )
                metricTile(
                    icon: "clock.arrow.circlepath",
                    label: "المتبقي",
                    value: "\(remaining)"
                )
            }

            if !bridge.lastError.isEmpty {
                Text(bridge.lastError)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundColor(danger)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .onAppear { progressAnimator.snap(to: progress) }
        .onChange(of: progress) { newValue in
            progressAnimator.animate(to: newValue)
        }
    }

    private func metricTile(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(brand)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(surfaceHigh)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "iphone")
                .font(.system(size: 9.5, weight: .bold))
            Text(UIDevice.current.name)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text("\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
        }
        .foregroundColor(.white.opacity(0.38))
    }
}

/// Drives the live percentage + arc with frame-rate exponential smoothing so
/// the number climbs continuously instead of snapping on every batch update.
private final class SmoothProgressAnimator: ObservableObject {
    @Published private(set) var value: Double = 0
    private var target: Double = 0
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    func snap(to v: Double) {
        target = min(1, max(0, v))
        value = target
        stop()
    }

    func animate(to v: Double) {
        target = min(1, max(0, v))
        guard link == nil else { return }
        lastTimestamp = CACurrentMediaTime()
        let l = CADisplayLink(target: self, selector: #selector(step(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func step(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = max(0.001, now - lastTimestamp)
        lastTimestamp = now
        let diff = target - value
        if abs(diff) < 0.0004 {
            if value != target { value = target }
            stop()
            return
        }
        // ~180 ms exponential ease — smooth, continuous, never snapping.
        let k = 1 - exp(-dt / 0.18)
        value += diff * k
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    deinit {
        link?.invalidate()
    }
}

/// Exact SwiftUI port of the desktop tool's flashing halo (`ApplePairingOrb`).
///
/// The WebGL orb renders a Fibonacci-sphere dot shell (3,400 points, `bandJitter`
/// 0.72 + i·73 % 100 / 310), rotates it on Y then X, breathes it with
/// `1 + 0.025·sin(t·2 + seed·2π)`, projects with `1 / (2.55 − z·0.72)` and
/// `·1.48`, and grades each dot by depth (`alpha = 0.22…0.96`, `dotSize =
/// 2.1 + depth·3.1`) through the blue → cyan → ice-white gradient with additive
/// glow. This view reproduces that geometry, palette, dot spacing, and the
/// fixed radial readability scrim, on a 60 fps timeline with the 1.4s flash
/// cadence. The orb never stops: `activity` (0…1) accelerates its rotation,
/// breathing and glow cadence while a transfer is streaming.
private struct FlashHalo: View {
    let color: Color
    var showsCore: Bool = true
    /// Draws the dark readability scrim inside the shell. Disable it for the
    /// unbounded standby halo so no visible circular boundary appears.
    var showsBackdrop: Bool = true
    /// 0 = idle baseline cadence, 1 = fastest transfer cadence.
    var activity: Double = 0
    var shimmerStart: Date?

    private func tint(at date: Date) -> Color {
        guard let start = shimmerStart else { return color }
        let elapsed = date.timeIntervalSince(start)
        guard elapsed > 0, elapsed < 1.5 else { return color }
        let mix = 0.74 * sin(.pi * elapsed / 1.5)
        return Color(red: 0.937 - 0.73 * mix, green: 0.757 + 0.12 * mix,
                     blue: 0.337 + 0.30 * mix)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: false)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let a = min(1, max(0, activity))
            // Idle 1.4s breathing loop; active tightens toward 0.8s.
            let cycle = 1.4 - 0.6 * a
            let phase = (t.truncatingRemainder(dividingBy: cycle)) / cycle
            // Always-on glow, 0.80…1.00 brightness, faster while transferring.
            let flash = 0.80 + 0.20 * sin(phase * 2 * .pi)
            // Synchronous drawing keeps every 60 fps frame in step with the
            // display instead of being coalesced by the async rasteriser.
            Canvas(opaque: false, rendersAsynchronously: false) { ctx, size in
                HaloOrb.draw(color: tint(at: context.date), showsCore: showsCore, showsBackdrop: showsBackdrop,
                             in: &ctx, size: size, time: t, flash: flash, activity: a)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Shared geometry/rendering for the ported desktop orb.
private enum HaloOrb {
    struct Particle {
        let x: Double
        let y: Double
        let z: Double
        let seedX: Double
        let seedY: Double
    }

    /// Desktop reference size (px) used to scale dot sizes and the scrim inset.
    private static let referenceSize = 272.0
    private static let bandCount = 8

    static let full: [Particle] = make(3400)
    static let compact: [Particle] = make(620)

    private static func make(_ count: Int) -> [Particle] {
        var out: [Particle] = []
        out.reserveCapacity(count)
        let golden = Double.pi * (3 - 5.0.squareRoot())
        for i in 0..<count {
            let y = 1 - (Double(i) / Double(count - 1)) * 2
            let radiusAtY = max(0, 1 - y * y).squareRoot()
            let theta = golden * Double(i)
            let bandJitter = 0.72 + Double((i * 73) % 100) / 310.0
            out.append(
                Particle(
                    x: cos(theta) * radiusAtY * bandJitter,
                    y: y * bandJitter,
                    z: sin(theta) * radiusAtY * bandJitter,
                    seedX: Double((i * 199) % 1000) / 1000.0,
                    seedY: Double((i * 577) % 1000) / 1000.0
                )
            )
        }
        return out
    }

    private static func components(_ color: Color) -> (Double, Double, Double) {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    private static func lerp(
        _ a: (Double, Double, Double),
        _ b: (Double, Double, Double),
        _ t: Double
    ) -> Color {
        let k = min(1, max(0, t))
        return Color(
            red: a.0 + (b.0 - a.0) * k,
            green: a.1 + (b.1 - a.1) * k,
            blue: a.2 + (b.2 - a.2) * k
        )
    }

    /// Same palette ramp as the shader, retuned to the M3 gold theme:
    /// deep amber → caller colour → ice-white spark.
    private static func gradientColor(base: (Double, Double, Double), depth: Double) -> Color {
        let blue = (0.360, 0.235, 0.060)  // deep amber
        let ice = (0.98, 0.94, 0.86)      // warm ice spark
        let deep = (base.0 * 0.45 + blue.0 * 0.55,
                    base.1 * 0.45 + blue.1 * 0.55,
                    base.2 * 0.45 + blue.2 * 0.55)
        let mix = 0.35 + 0.65 * depth
        if mix < 0.75 {
            return lerp(deep, base, mix / 0.75)
        }
        return lerp(base, ice, (mix - 0.75) / 0.25)
    }

    static func draw(
        color: Color,
        showsCore: Bool,
        showsBackdrop: Bool,
        in ctx: inout GraphicsContext,
        size: CGSize,
        time: Double,
        flash: Double,
        activity: Double
    ) {
        let side = min(size.width, size.height)
        guard side > 0 else { return }
        let scale = side / referenceSize
        let cx = size.width / 2
        let cy = size.height / 2
        let points = side < 60 ? compact : full
        let base = components(color)
        let a = min(1, max(0, activity))

        // Idle orbit 0.85 rad/s (desktop rhythm) speeding up to ~3.2 rad/s,
        // plus the shader's 0.45 tilt.
        let spin = 0.85 * (1 + 2.75 * a)
        let angle = time * spin
        let tilt = time * (spin * 0.45)
        let cY = cos(angle)
        let sY = sin(angle)
        let cX = cos(tilt * 0.3)
        let sX = sin(tilt * 0.3)

        var paths = [Path](repeating: Path(), count: bandCount)
        var glowPaths = [Path](repeating: Path(), count: bandCount)
        var bright = Path()

        for p in points {
            let x1 = p.x * cY - p.z * sY
            let z1 = p.x * sY + p.z * cY
            var x = x1
            var y = p.y * cX - z1 * sX
            var z = p.y * sX + z1 * cX

            // Organic swirl (shader swirlAmp 0.14 while flashing), livelier
            // with transfer speed.
            let swirl = 0.05 + 0.09 * a
            x += sin(time * (0.9 + 1.6 * a) + p.seedX * 2 * .pi) * swirl
            y += cos(time * (0.75 + 1.4 * a) + p.seedY * 2 * .pi) * swirl

            // Dot pulse breathes faster while data is streaming.
            let pulseHz = 2 + 6 * a
            let breathe = 1 + (0.02 + 0.02 * a) * sin(time * pulseHz + p.seedX * 2 * .pi)
            x *= breathe
            y *= breathe
            z *= breathe

            // Keep the centre hollow so the stats stay crisp.
            let xyLen = (x * x + y * y).squareRoot()
            if xyLen < 0.32, abs(z) > 0.2 {
                x *= 1.15
                y *= 1.15
            }

            let persp = 1 / (2.55 - z * 0.72)
            let sx = cx + CGFloat(x * persp * 1.48) * side * 0.5
            let sy = cy + CGFloat(y * persp * 1.48) * side * 0.5
            let depth = min(1, max(0, (z + 1.2) * 0.42))
            let band = min(bandCount - 1, Int(depth * Double(bandCount)))
            let dot = max(0.5, (2.1 + depth * 3.1) * scale * 0.5)
            let rect = CGRect(x: sx - dot / 2, y: sy - dot / 2, width: dot, height: dot)
            paths[band].addEllipse(in: rect)
            // Soft glow layer under every dot (shader: smoothstep radial falloff).
            let halo = dot * 2.2
            glowPaths[band].addEllipse(
                in: CGRect(x: sx - halo / 2, y: sy - halo / 2, width: halo, height: halo)
            )
            if depth > 0.82 {
                // Bright ice-white sparks, same subset the shader tints to white.
                let spark = dot * 1.9
                bright.addEllipse(
                    in: CGRect(x: sx - spark / 2, y: sy - spark / 2, width: spark, height: spark)
                )
            }
        }

        ctx.blendMode = .plusLighter
        // Outer bloom layer hugging the shell.
        let bloomInset = side * 0.14
        ctx.fill(
            Path(ellipseIn: CGRect(x: bloomInset, y: bloomInset,
                                   width: side - bloomInset * 2, height: side - bloomInset * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: color.opacity(0.00), location: 0.00),
                    .init(color: color.opacity(0.10 * flash), location: 0.55),
                    .init(color: color.opacity(0.22 * flash), location: 0.86),
                    .init(color: color.opacity(0.00), location: 1.00),
                ]),
                center: CGPoint(x: cx, y: cy),
                startRadius: 0,
                endRadius: (side - bloomInset * 2) / 2
            )
        )

        for band in 0..<bandCount {
            let d = Double(band) / Double(max(1, bandCount - 1))
            let alpha = (0.22 + 0.74 * pow(d, 1.25)) * flash
            if !glowPaths[band].isEmpty {
                ctx.fill(
                    glowPaths[band],
                    with: .color(gradientColor(base: base, depth: d).opacity(alpha * 0.30))
                )
            }
            guard !paths[band].isEmpty else { continue }
            ctx.fill(paths[band], with: .color(gradientColor(base: base, depth: d).opacity(alpha)))
        }
        if !bright.isEmpty {
            ctx.fill(bright, with: .color(Color(red: 0.95, green: 0.98, blue: 1.0)
                .opacity(0.55 * flash)))
        }
        ctx.blendMode = .normal

        // Fixed radial readability scrim (desktop: inset-8, 0.68 → 0.38 → 0).
        if showsBackdrop && side >= 60 {
            let inset = side * 0.118
            ctx.fill(
                Path(ellipseIn: CGRect(x: inset, y: inset,
                                       width: side - inset * 2, height: side - inset * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.043, green: 0.035, blue: 0.024).opacity(0.68),
                              location: 0.00),
                        .init(color: Color(red: 0.043, green: 0.035, blue: 0.024).opacity(0.38),
                              location: 0.54),
                        .init(color: Color(red: 0.043, green: 0.035, blue: 0.024).opacity(0.00),
                              location: 0.82),
                    ]),
                    center: CGPoint(x: cx, y: cy),
                    startRadius: 0,
                    endRadius: (side - inset * 2) / 2
                )
            )
        }

        if showsCore {
            let core = max(1.2, side * 0.05)
            ctx.fill(
                Path(ellipseIn: CGRect(x: cx - core, y: cy - core,
                                       width: core * 2, height: core * 2)),
                with: .color(color.opacity(flash))
            )
        }
    }
}
