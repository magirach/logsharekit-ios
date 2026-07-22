import Foundation

#if canImport(UIKit)
import UIKit

@MainActor
final class LogStreamerSessionOverlayManager {
    static let shared = LogStreamerSessionOverlayManager()

    private var isEnabled = true
    private var isExpanded = false
    private var isStopping = false
    private var sessionId: String?
    private var currentStats: LogStreamerSessionOverlayStats?
    private var overlayWindow: LogStreamerPassthroughWindow?
    private var overlayView: LogStreamerSessionOverlayView?

    private init() {}

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        guard enabled else {
            hide()
            return
        }
        renderIfPossible()
    }

    func sync(session: PersistedSession?, uploadedEvents: Int, bufferedEvents: Int, isForeground: Bool) {
        guard
            isEnabled,
            isForeground,
            let session,
            session.consentAccepted,
            session.state == .active
        else {
            hide()
            return
        }

        sessionId = session.sessionId
        currentStats = LogStreamerSessionOverlayStats(
            sessionId: session.sessionId,
            startedAt: SharedDateFormatter.iso8601.date(from: session.startedAt) ?? Date(),
            expiresAfterMinutes: session.stopPolicy.expiresAfterMinutes,
            uploadedEvents: uploadedEvents,
            bufferedEvents: bufferedEvents
        )
        ensureOverlayWindow()
        renderIfPossible()
    }

    private func ensureOverlayWindow() {
        guard let scene = activeWindowScene else { return }
        if overlayWindow?.windowScene === scene, overlayView != nil {
            overlayWindow?.isHidden = false
            return
        }

        let window = LogStreamerPassthroughWindow(windowScene: scene)
        let rootViewController = UIViewController()
        rootViewController.view.backgroundColor = .clear

        let overlayView = LogStreamerSessionOverlayView()
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.onToggleExpanded = { [weak self] in
            self?.toggleExpanded()
        }
        overlayView.onStop = { [weak self] in
            self?.stopSharing()
        }

        rootViewController.view.addSubview(overlayView)
        NSLayoutConstraint.activate([
            overlayView.trailingAnchor.constraint(equalTo: rootViewController.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            overlayView.bottomAnchor.constraint(equalTo: rootViewController.view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            overlayView.leadingAnchor.constraint(greaterThanOrEqualTo: rootViewController.view.safeAreaLayoutGuide.leadingAnchor, constant: 16)
        ])

        window.rootViewController = rootViewController
        window.backgroundColor = .clear
        window.windowLevel = .alert + 1
        window.isHidden = false

        self.overlayWindow = window
        self.overlayView = overlayView
    }

    private func renderIfPossible() {
        guard let overlayView else { return }
        guard let stats = currentStats ?? fallbackStats() else { return }
        overlayView.render(
            stats: stats,
            isExpanded: isExpanded,
            isStopping: isStopping
        )
        overlayWindow?.isHidden = false
    }

    private func toggleExpanded() {
        isExpanded.toggle()
        renderIfPossible()
    }

    private func stopSharing() {
        guard !isStopping else { return }
        isStopping = true
        renderIfPossible()

        Task { @MainActor [weak self] in
            await LogStreamerRuntime.shared.stopCurrentSessionFromUser()
            self?.isStopping = false
        }
    }

    private func hide() {
        isExpanded = false
        isStopping = false
        sessionId = nil
        currentStats = nil
        overlayWindow?.isHidden = true
        overlayWindow = nil
        overlayView = nil
    }

    private func fallbackStats() -> LogStreamerSessionOverlayStats? {
        guard let sessionId else { return nil }
        return LogStreamerSessionOverlayStats(
            sessionId: sessionId,
            startedAt: Date(),
            expiresAfterMinutes: 0, uploadedEvents: 0,
            bufferedEvents: 0
        )
    }

    private var activeWindowScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { scene in
            scene.activationState == .foregroundActive && scene.windows.contains(where: \.isKeyWindow)
        }) ?? scenes.first(where: { $0.activationState == .foregroundActive })
    }
}

private struct LogStreamerSessionOverlayStats {
    let sessionId: String
    let startedAt: Date
    let expiresAfterMinutes: Int
    let uploadedEvents: Int
    let bufferedEvents: Int
}

private final class LogStreamerPassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hitView = super.hitTest(point, with: event)
        if hitView === rootViewController?.view {
            return nil
        }
        return hitView
    }
}

private final class LogStreamerSessionOverlayView: UIView {
    var onToggleExpanded: (() -> Void)?
    var onStop: (() -> Void)?

    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let shadowView = UIView()
    private let indicatorDot = UIView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let chevronImageView = UIImageView()
    private let stopButton = UIButton(type: .system)
    private let statsContainerStack = UIStackView()
    private let primaryStatsRow = UIStackView()
    private let secondaryStatsRow = UIStackView()
    private let sharedStatView = StatChipView(symbolName: "arrow.up.circle", title: "Shared")
    private let pendingStatView = StatChipView(symbolName: "tray.full", title: "Pending")
    private let elapsedStatView = StatChipView(symbolName: "clock", title: "Live")
    private let remainingStatView = StatChipView(symbolName: "hourglass", title: "Left")
    private let contentStack = UIStackView()
    private let headerStack = UIStackView()
    private var stats: LogStreamerSessionOverlayStats?
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(stats: LogStreamerSessionOverlayStats, isExpanded: Bool, isStopping: Bool) {
        self.stats = stats
        titleLabel.text = "Logs Sharing"
        detailLabel.text = "Session \(shortSessionId(from: stats.sessionId))"
        statsContainerStack.isHidden = !isExpanded
        detailLabel.isHidden = !isExpanded
        stopButton.isHidden = !isExpanded
        stopButton.isEnabled = !isStopping
        var stopConfig = stopButton.configuration ?? UIButton.Configuration.filled()
        stopConfig.title = isStopping ? "Stopping..." : "Stop Logs"
        stopButton.configuration = stopConfig
        chevronImageView.image = UIImage(systemName: isExpanded ? "chevron.down" : "chevron.up")
        accessibilityLabel = isExpanded ? "Logs sharing controls" : "Logs sharing indicator"
        updateStats()
        startTimerIfNeeded()

        UIView.animate(withDuration: 0.2) {
            self.layoutIfNeeded()
        }
    }

    private func setupView() {
        translatesAutoresizingMaskIntoConstraints = false
        accessibilityTraits = .button

        shadowView.translatesAutoresizingMaskIntoConstraints = false
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.18
        shadowView.layer.shadowRadius = 16
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 8)

        addSubview(shadowView)
        NSLayoutConstraint.activate([
            shadowView.topAnchor.constraint(equalTo: topAnchor),
            shadowView.leadingAnchor.constraint(equalTo: leadingAnchor),
            shadowView.trailingAnchor.constraint(equalTo: trailingAnchor),
            shadowView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.layer.cornerRadius = 18
        blurView.layer.cornerCurve = .continuous
        blurView.clipsToBounds = true
        shadowView.addSubview(blurView)

        NSLayoutConstraint.activate([
            blurView.topAnchor.constraint(equalTo: shadowView.topAnchor),
            blurView.leadingAnchor.constraint(equalTo: shadowView.leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: shadowView.trailingAnchor),
            blurView.bottomAnchor.constraint(equalTo: shadowView.bottomAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: 260)
        ])

        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 10
        blurView.contentView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: blurView.contentView.topAnchor, constant: 12),
            contentStack.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor, constant: -14),
            contentStack.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor, constant: -12)
        ])

        indicatorDot.translatesAutoresizingMaskIntoConstraints = false
        indicatorDot.backgroundColor = .systemGreen
        indicatorDot.layer.cornerRadius = 5
        NSLayoutConstraint.activate([
            indicatorDot.widthAnchor.constraint(equalToConstant: 10),
            indicatorDot.heightAnchor.constraint(equalToConstant: 10)
        ])

        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.textColor = .label

        detailLabel.font = .preferredFont(forTextStyle: .subheadline)
        detailLabel.textColor = .secondaryLabel
        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .left

        chevronImageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(weight: .semibold)
        chevronImageView.tintColor = .secondaryLabel
        chevronImageView.setContentHuggingPriority(.required, for: .horizontal)

        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = 8
        headerStack.isUserInteractionEnabled = true
        headerStack.addArrangedSubview(indicatorDot)
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(UIView())
        headerStack.addArrangedSubview(chevronImageView)

        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(toggleExpanded))
        headerStack.addGestureRecognizer(tapGesture)

        primaryStatsRow.axis = .horizontal
        primaryStatsRow.alignment = .fill
        primaryStatsRow.distribution = .fillEqually
        primaryStatsRow.spacing = 6
        primaryStatsRow.addArrangedSubview(sharedStatView)
        primaryStatsRow.addArrangedSubview(pendingStatView)

        secondaryStatsRow.axis = .horizontal
        secondaryStatsRow.alignment = .fill
        secondaryStatsRow.distribution = .fillEqually
        secondaryStatsRow.spacing = 6
        secondaryStatsRow.addArrangedSubview(elapsedStatView)
        secondaryStatsRow.addArrangedSubview(remainingStatView)

        statsContainerStack.axis = .vertical
        statsContainerStack.alignment = .fill
        statsContainerStack.distribution = .fillEqually
        statsContainerStack.spacing = 6
        statsContainerStack.addArrangedSubview(primaryStatsRow)
        statsContainerStack.addArrangedSubview(secondaryStatsRow)

        var stopConfig = UIButton.Configuration.filled()
        stopConfig.title = "Stop Logs"
        stopConfig.baseBackgroundColor = .systemRed
        stopConfig.baseForegroundColor = .white
        stopConfig.cornerStyle = .capsule
        stopButton.configuration = stopConfig
        stopButton.addAction(UIAction { [weak self] _ in
            self?.onStop?()
        }, for: .touchUpInside)

        contentStack.addArrangedSubview(headerStack)
        contentStack.addArrangedSubview(statsContainerStack)
        contentStack.addArrangedSubview(detailLabel)
        contentStack.addArrangedSubview(stopButton)

        render(
            stats: LogStreamerSessionOverlayStats(
                sessionId: "",
                startedAt: Date(),
                expiresAfterMinutes: 0,
                uploadedEvents: 0,
                bufferedEvents: 0
            ),
            isExpanded: false,
            isStopping: false
        )
    }

    @objc
    private func toggleExpanded() {
        onToggleExpanded?()
    }

    private func shortSessionId(from sessionId: String) -> String {
        String(sessionId.prefix(8))
    }

    private func updateStats() {
        guard let stats else { return }

        let now = Date()
        let elapsed = max(0, Int(now.timeIntervalSince(stats.startedAt)))
        let expiryDate = stats.startedAt.addingTimeInterval(TimeInterval(stats.expiresAfterMinutes * 60))
        let remaining = max(0, Int(expiryDate.timeIntervalSince(now)))

        sharedStatView.setValue("\(stats.uploadedEvents)")
        pendingStatView.setValue("\(stats.bufferedEvents)")
        elapsedStatView.setValue(formatDuration(elapsed))
        remainingStatView.setValue(formatDuration(remaining))
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateStats()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func formatDuration(_ totalSeconds: Int) -> String {
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes >= 60 {
            let hours = minutes / 60
            let remainingMinutes = minutes % 60
            return String(format: "%dh %02dm", hours, remainingMinutes)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    deinit {
        timer?.invalidate()
    }
}

private final class StatChipView: UIView {
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let valueLabel = UILabel()
    private let stack = UIStackView()
    private let textStack = UIStackView()

    init(symbolName: String, title: String) {
        super.init(frame: .zero)
        setupView(symbolName: symbolName, title: title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setValue(_ value: String) {
        valueLabel.text = value
    }

    private func setupView(symbolName: String, title: String) {
        translatesAutoresizingMaskIntoConstraints = false
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        backgroundColor = UIColor.secondarySystemFill.withAlphaComponent(0.9)

        iconView.image = UIImage(systemName: symbolName)
        iconView.tintColor = .secondaryLabel
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        titleLabel.font = .systemFont(ofSize: 9, weight: .medium)
        titleLabel.textColor = .secondaryLabel
        titleLabel.text = title

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        valueLabel.textColor = .label
        valueLabel.textAlignment = .left

        textStack.axis = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1
        textStack.addArrangedSubview(titleLabel)
        textStack.addArrangedSubview(valueLabel)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(textStack)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
        ])
    }
}
#else
@MainActor
final class LogStreamerSessionOverlayManager {
    static let shared = LogStreamerSessionOverlayManager()

    private init() {}

    func setEnabled(_ enabled: Bool) {}

    func sync(session: PersistedSession?, uploadedEvents: Int, bufferedEvents: Int, isForeground: Bool) {}
}
#endif
