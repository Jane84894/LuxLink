import AppKit
import SwiftUI

/// LuxLink macOS 26+ Liquid Glass 设计系统几何与间距令牌。
enum LuxDesignMetrics {
    /// 主设置分组卡片外圆角半径。
    static let cardCornerRadius: CGFloat = 16
    /// 状态栏弹出面板卡片外圆角半径。
    static let popoverCardCornerRadius: CGFloat = 14
    /// 同心内层子元素允许的最小圆角半径。
    static let innerMinimumRadius: CGFloat = 10
    /// 主设置分组卡片默认内边距。
    static let cardPadding: CGFloat = 16
    /// 状态栏弹出面板卡片默认内边距。
    static let popoverCardPadding: CGFloat = 11
    /// 主设置详情区各分组卡片之间的垂直间距。
    static let sectionSpacing: CGFloat = 14
    /// 状态栏弹出面板各微件之间的垂直间距。
    static let popoverSpacing: CGFloat = 10
    /// 状态栏弹出面板固定宽度。
    static let popoverWidth: CGFloat = 356
}

// MARK: - 语义表面与同心容器辅助样式

private extension View {
    /// 为数据与表单内容卡片提供自适应明暗的语义底色、细描边与同心圆角容器，避免在滚动内容区叠加液态玻璃。
    func luxSemanticCardSurface(cornerRadius: CGFloat) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(
                Color(nsColor: .controlBackgroundColor).opacity(0.58),
                in: cardShape
            )
            .overlay(
                cardShape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
            .containerShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}

private enum LuxConcentricGeometry {
    static var innerShape: ConcentricRectangle {
        ConcentricRectangle(
            corners: .concentric(minimum: .fixed(LuxDesignMetrics.innerMinimumRadius)),
            isUniform: true
        )
    }
}

// MARK: - 分组卡片与弹出卡片容器

/// 主设置内容区语义分组卡片：提供分层图标标题栏、可选右侧附属控件及同心圆角容器边界。
struct LuxSectionCard<Accessory: View, Content: View>: View {
    private let title: String
    private let systemImage: String
    private let iconTint: Color
    private let accessory: Accessory
    private let content: Content

    init(
        title: String,
        systemImage: String,
        iconTint: Color = .accentColor,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() },
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.iconTint = iconTint
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: systemImage)
                    .font(.headline)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(iconTint)

                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 8)

                accessory
            }

            content
        }
        .padding(LuxDesignMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .luxSemanticCardSurface(cornerRadius: LuxDesignMetrics.cardCornerRadius)
    }
}

/// 状态栏弹出面板微件卡片容器：保持高对比度可读性与同心圆角几何。
struct LuxPopoverCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(
        padding: CGFloat = LuxDesignMetrics.popoverCardPadding,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .luxSemanticCardSurface(cornerRadius: LuxDesignMetrics.popoverCardCornerRadius)
    }
}

// MARK: - 表单与参数行控件

/// 参数滑块行：包含标题、可选说明文字、右对齐等宽数值读数与原生连续滑块。
struct LuxSliderRow: View {
    @Environment(\.isEnabled) private var isEnabled

    private let title: String
    private let subtitle: String?
    private let valueText: String
    @Binding private var value: Double
    private let range: ClosedRange<Double>
    private let step: Double
    private let tint: Color
    private let onEditingChanged: (Bool) -> Void

    init(
        title: String,
        subtitle: String? = nil,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1,
        tint: Color = .accentColor,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.valueText = valueText
        self._value = value
        self.range = range
        self.step = step
        self.tint = tint
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                Text(valueText)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isEnabled ? tint : .secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Slider(
                value: $value,
                in: range,
                step: step,
                onEditingChanged: onEditingChanged
            )
            .tint(tint)
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(valueText)
        }
    }
}

/// 统一开关行：始终使用 macOS 原生 `.switch` 样式，提供清晰的双行文字与辅助说明。
struct LuxSwitchRow: View {
    @Environment(\.isEnabled) private var isEnabled

    private let title: String
    private let subtitle: String?
    @Binding private var isOn: Bool
    private let controlSize: ControlSize

    init(
        _ title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        controlSize: ControlSize = .small
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.controlSize = controlSize
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(controlSize)
        }
    }
}

// MARK: - 徽标、可选瓷砖与连接胶囊

/// 胶囊状态徽标：用于协议、连接点、零下压暗、微调状态与主屏标记。
struct LuxStatusBadge: View {
    private let text: String
    private let tint: Color
    private let systemImage: String?
    private let showsDot: Bool

    init(
        _ text: String,
        tint: Color = .accentColor,
        systemImage: String? = nil,
        showsDot: Bool = false
    ) {
        self.text = text
        self.tint = tint
        self.systemImage = systemImage
        self.showsDot = showsDot
    }

    var body: some View {
        HStack(spacing: 5) {
            if showsDot {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
            }

            if let systemImage, !systemImage.isEmpty {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
            }

            Text(text)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tint.opacity(0.14), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(tint.opacity(0.24), lineWidth: 0.5)
        )
    }
}

/// 同心圆角可选瓷砖：用于场景预设、布局模板与信号输入源网格，支持悬停与选中高亮。
struct LuxSelectableTile<Content: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    private let isSelected: Bool
    private let tint: Color
    private let action: () -> Void
    private let content: Content

    init(
        isSelected: Bool,
        tint: Color = .accentColor,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.isSelected = isSelected
        self.tint = tint
        self.action = action
        self.content = content()
    }

    var body: some View {
        let tileShape = LuxConcentricGeometry.innerShape
        let fillColor: Color = {
            if isSelected {
                return tint.opacity(0.14)
            }
            if isHovered && isEnabled {
                return Color.primary.opacity(0.065)
            }
            return Color.primary.opacity(0.035)
        }()
        let borderColor = isSelected ? tint.opacity(0.45) : Color.primary.opacity(0.08)

        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(fillColor, in: tileShape)
                .overlay(
                    tileShape.stroke(borderColor, lineWidth: isSelected ? 1 : 0.5)
                )
                .contentShape(tileShape)
                .opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// 悬浮液态玻璃状态提示胶囊：用于主设置底部安全区展示操作反馈或最近保存状态。
struct LuxFloatingToast: View {
    private let message: String
    private let systemImage: String
    private let tint: Color
    private let onDismiss: (() -> Void)?

    init(
        message: String,
        systemImage: String = "checkmark.circle.fill",
        tint: Color = .accentColor,
        onDismiss: (() -> Void)? = nil
    ) {
        self.message = message
        self.systemImage = systemImage
        self.tint = tint
        self.onDismiss = onDismiss
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)

            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("隐藏提示"))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, onDismiss == nil ? 12 : 8)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
    }
}

/// 外接显示器连接状态与通道协议胶囊，支持主设置工具栏（标准）与状态栏顶栏（紧凑）两种尺寸。
struct LuxDisplayConnectionPill: View {
    private let display: ExternalDisplayInfo?
    private let softwareDisplay: DisplayTopologyItem?
    private let compact: Bool

    init(display: ExternalDisplayInfo?, softwareDisplay: DisplayTopologyItem?, compact: Bool = false) {
        self.display = display
        self.softwareDisplay = softwareDisplay
        self.compact = compact
    }

    private var displayName: String? { display?.displayName ?? softwareDisplay?.name }
    private var channelLabel: String {
        if softwareDisplay != nil { return L10n.text("软件调光") }
        if let display { return display.isHDMIConverter ? "HDMI" : "DP/USB-C" }
        return L10n.text("软件调光")
    }

    var body: some View {
        let statusColor: Color = displayName != nil ? .green : .orange

        HStack(spacing: compact ? 5 : 6) {
            Circle()
                .fill(statusColor)
                .frame(width: compact ? 6 : 7, height: compact ? 6 : 7)

            if let displayName {
                Text(displayName)
                    .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(channelLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, compact ? 5 : 6)
                    .padding(.vertical, compact ? 1 : 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .fixedSize()
            } else {
                Text(L10n.text("未检测到外接显示器"))
                    .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, compact ? 7 : 10)
        .padding(.vertical, compact ? 3 : 4)
        .background(Color.primary.opacity(0.055), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        guard let displayName else {
            return L10n.text("未检测到外接显示器")
        }
        return "\(L10n.interpolate("已连接：{0}", displayName)) (\(channelLabel))"
    }
}
