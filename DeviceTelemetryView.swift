import Foundation
import SwiftUI
import UIKit

/// M3-inspired companion screen adapted to iOS.
///
/// Three surface states, packed into one screen with no long scrolling:
///   1. Photos permission request.
///   2. Idle / ready (brand mark + status badge + manual sync).
///   3. Active transfer (flashing progress halo, transferred / total, live MB/s).
struct DeviceTelemetryView: View {
    @ObservedObject var bridge: UsbHttpServer

    // Trust Store brand palette (dark M3 tonal surfaces).
    private let bgTop = Color(red: 0.03, green: 0.05, blue: 0.09)
    private let bgBottom = Color(red: 0.05, green: 0.09, blue: 0.15)
    private let surface = Color(red: 0.08, green: 0.11, blue: 0.17)
    private let surfaceHigh = Color(red: 0.12, green: 0.16, blue: 0.24)
    private let outline = Color.white.opacity(0.08)
    private let brand = Color(red: 0.13, green: 0.83, blue: 0.93)
    private let brandDeep = Color(red: 0.24, green: 0.52, blue: 0.96)
    private let success = Color(red: 0.20, green: 0.83, blue: 0.60)
    private let warning = Color(red: 0.98, green: 0.75, blue: 0.27)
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

    private var statusColor: Color {
        if permissionDenied { return danger }
        if permissionNeeded { return warning }
        return transferring ? brand : success
    }

    private var statusLabel: String {
        if permissionDenied { return "الإذن مرفوض" }
        if permissionNeeded { return "بانتظار إذن الصور" }
        return transferring ? "جاري النقل" : "متصل وجاهز"
    }

    private var friendlyStatus: String {
        if bridge.totalCount > 0 && bridge.importedCount > 0 {
            return "تم استيراد \(bridge.importedCount) من \(bridge.totalCount)"
        }
        return "بانتظار الملفات الجديدة من الكمبيوتر"
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [bgTop, bgBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                header
                Spacer(minLength: 0)
                stateCard
                Spacer(minLength: 0)
                footer
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 16)
        }
        .environment(\.layoutDirection, .rightToLeft)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            brandMark(size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("TRUST STORE")
                    .font(.system(size: 17, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("التطبيق المساعد · USB")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .environment(\.layoutDirection, .rightToLeft)
            .layoutPriority(1)
            Spacer(minLength: 6)
            statusBadge
        }
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            FlashHalo(color: statusColor)
                .frame(width: 14, height: 14)
            Text(statusLabel)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundColor(statusColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(statusColor.opacity(0.12))
        .overlay(
            Capsule().stroke(statusColor.opacity(0.35), lineWidth: 1)
        )
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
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
                .foregroundColor(Color(red: 0.02, green: 0.07, blue: 0.12))
        }
        .frame(width: size, height: size)
        .shadow(color: brand.opacity(0.35), radius: size * 0.18, y: 4)
    }

    // MARK: - State card

    @ViewBuilder
    private var stateCard: some View {
        Group {
            if permissionNeeded {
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
                    .foregroundColor(Color(red: 0.03, green: 0.07, blue: 0.12))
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
            brandMark(size: 88)
                .padding(.top, 4)

            Text("جاهز للاستيراد")
                .font(.system(size: 18, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("الاتصال جاهز")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundColor(success)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(success.opacity(0.12))
            .clipShape(Capsule())

            Text(friendlyStatus)
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)

            Button {
                bridge.scanAndImportPendingFiles()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .bold))
                    Text("مزامنة واستيراد الآن")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(brand)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    Capsule().fill(surfaceHigh)
                )
                .overlay(
                    Capsule().stroke(brand.opacity(0.35), lineWidth: 1)
                )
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
                FlashHalo(color: brand, showsCore: false)
                    .frame(width: 186, height: 186)
                Circle()
                    .stroke(surfaceHigh, lineWidth: 11)
                    .frame(width: 150, height: 150)
                Circle()
                    .trim(from: 0, to: max(progress, 0.015))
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
                    .animation(.easeOut(duration: 0.35), value: progress)

                VStack(spacing: 2) {
                    Text(progress >= 0.999 ? "100%" : String(format: "%.1f%%", progress * 100))
                        .font(.system(size: 34, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("المنقول / الكلي")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                    Text("\(bridge.importedCount) / \(bridge.totalCount)")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundColor(brand)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .padding(.horizontal, 18)
                .frame(width: 118)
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

/// Flashing concentric halo used as the live status indicator.
/// Runs on a 60 fps timeline with a 1.4s cadence so it matches the desktop
/// flash-orb rhythm without relying on implicit `withAnimation` state.
/// The rings are geometry-clamped so they always hug the progress ring and
/// never overflow (or get clipped by) the surrounding card/layout.
private struct FlashHalo: View {
    let color: Color
    var showsCore: Bool = true

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let cycle = 1.4
            let phase = (t.truncatingRemainder(dividingBy: cycle)) / cycle
            GeometryReader { geo in
                let side = min(geo.size.width, geo.size.height)
                let base = side * 0.72
                let pulse = CGFloat(0.90 + phase * 0.38)
                let pulse2 = CGFloat(
                    0.90 + ((phase + 0.45).truncatingRemainder(dividingBy: 1)) * 0.38
                )
                ZStack {
                    Circle()
                        .stroke(color.opacity(0.55 * (1 - phase)), lineWidth: max(1.0, side * 0.011))
                        .frame(width: base, height: base)
                        .scaleEffect(pulse)
                    Circle()
                        .stroke(
                            color.opacity(0.30 * (1 - phase)),
                            lineWidth: max(0.8, side * 0.007)
                        )
                        .frame(width: base, height: base)
                        .scaleEffect(pulse2)
                    if showsCore {
                        Circle()
                            .fill(color)
                            .frame(width: max(4, side * 0.035), height: max(4, side * 0.035))
                            .shadow(color: color.opacity(0.9), radius: 3)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}
