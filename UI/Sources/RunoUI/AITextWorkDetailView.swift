import SwiftUI
import RunoPresentation

// MARK: - Text task detail

/// A compact detail surface for text work. It explains the input, the local
/// processing boundary, and the result before the host starts its effect.
/// Nothing here mutates host data or assumes a particular journal model.
public struct AgentUITextWorkDetailView: View {
    @AgentUILocalized private var l
    @Environment(\.agentUIStyle) private var style
    public let detail: AgentUITextWorkDetail
    public let isEnabled: Bool
    public let isWorking: Bool
    public let unavailableMessage: String?
    public let onStart: () -> Void
    public let onSettings: () -> Void
    public let accessibilityIdentifier: String

    public init(
        detail: AgentUITextWorkDetail,
        isEnabled: Bool = true,
        isWorking: Bool = false,
        unavailableMessage: String? = nil,
        onStart: @escaping () -> Void,
        onSettings: @escaping () -> Void = {},
        accessibilityIdentifier: String = "runo.textWork"
    ) {
        self.detail = detail
        self.isEnabled = isEnabled
        self.isWorking = isWorking
        self.unavailableMessage = unavailableMessage
        self.onStart = onStart
        self.onSettings = onSettings
        self.accessibilityIdentifier = accessibilityIdentifier
    }

    public var body: some View { cappedContent.dynamicTypeSize(...DynamicTypeSize.xxLarge) }

    @ViewBuilder private var cappedContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: style.sectionSpacing) {
                intro
                sourceCard
                resultCard

                if !isEnabled {
                    setupCard
                }

                Button {
                    if isEnabled { onStart() } else { onSettings() }
                } label: {
                    Label(l(primaryActionTitle), systemImage: primaryActionSymbol)
                        .font(style.headline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 54)
                }
                .buttonStyle(.borderedProminent)
                .tint(isEnabled ? style.ready : style.attention)
                .disabled(isWorking)
                .accessibilityIdentifier("\(accessibilityIdentifier).start")
            }
            .padding(.horizontal, style.pageInset)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: style.maximumWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(detail.title)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: detail.symbol)
                    .font(style.title.weight(.semibold))
                    .foregroundStyle(style.ready)
                    .frame(width: 52, height: 52)
                    .background(style.ready.opacity(0.12), in: Circle())
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(l(detail.processingTitle))
                        .font(style.caption.weight(.semibold))
                        .foregroundStyle(style.ready)
                    Text(detail.title)
                        .font(style.title.weight(.bold))
                        .foregroundStyle(style.foreground)
                }
            }

            Text(detail.summary)
                .font(style.body)
                .foregroundStyle(style.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(accessibilityIdentifier).intro")
    }

    private var sourceCard: some View {
        detailCard(
            title: "입력",
            symbol: "doc.text",
            headline: detail.sourceTitle,
            message: detail.sourceDescription,
            identifier: "\(accessibilityIdentifier).source"
        )
    }

    private var resultCard: some View {
        detailCard(
            title: "결과",
            symbol: "checkmark.circle",
            headline: detail.resultTitle,
            message: detail.resultDescription,
            identifier: "\(accessibilityIdentifier).result"
        )
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l("AI를 준비해 주세요"), systemImage: "gearshape")
                .font(style.headline.weight(.semibold))
                .foregroundStyle(style.attention)
            Text(unavailableMessage ?? l("AI 설정에서 이 작업에 필요한 연결을 준비해 주세요."))
                .font(style.body)
                .foregroundStyle(style.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.attention.opacity(0.08), in: RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                .stroke(style.attention.opacity(0.28), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(accessibilityIdentifier).setup")
    }

    private func detailCard(
        title: String,
        symbol: String,
        headline: String,
        message: String,
        identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(l(title), systemImage: symbol)
                .font(style.caption.weight(.semibold))
                .foregroundStyle(style.secondaryForeground)
            Text(headline)
                .font(style.headline.weight(.semibold))
            Text(message)
                .font(style.body)
                .foregroundStyle(style.secondaryForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.surface, in: RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
                .stroke(style.rule, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var primaryActionTitle: String {
        if isWorking { return "작업 중" }
        return isEnabled ? detail.actionTitle : "AI 설정 열기"
    }

    private var primaryActionSymbol: String {
        if isWorking { return "hourglass" }
        return isEnabled ? "arrow.right.circle.fill" : "gearshape"
    }
}

