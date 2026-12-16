//
//  PTTripStatsView.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 8/6/2026.
//

import UIKit
import SnapKit
import PooTools

@objcMembers
public class PTTripStatsView: UIView {
    
    // 使用 StackView 让文字横向整齐排列
    private let stackView = UIStackView()
    private let bottomStackView = UIStackView()

    // 各项数据的展示 Label
    private let timeLabel = UILabel()       // 当前时间
    private lazy var runTimeLabel = {
        let view = baseLabel(image: (UIImage(systemName: "stopwatch.fill") ?? UIImage()).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()  // 运行时长
    private lazy var distanceLabel = {
        let view = baseLabel(image: (UIImage(systemName: "road.lanes") ?? UIImage()).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 总距离
    private lazy var avgSpeedLabel = {
        let view = baseLabel(image: (UIImage(systemName: "brakesignal.dashed") ?? UIImage()).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 平均速度
    private lazy var maxSpeedLabel = {
        let view = baseLabel(image: UIImage(.exclamationmark.brakesignal).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 最高速度
    private lazy var minSpeedLabel = {
        let view = baseLabel(image: (UIImage(systemName: "brakesignal") ?? UIImage()).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 最低速度
    
    private lazy var idleLabel = {
        let view = baseLabel(image: (UIImage(systemName: "parkingsign.circle") ?? UIImage()).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 怠速时间
    private lazy var bestLabel = {
        let view = baseLabel(image: UIImage(.hand.thumbsup).withTintColor(.white, renderingMode: .alwaysOriginal))
        return view
    }()   // 0_100时间
    
    private var clockTimer: Timer?
    private var presentationActive = false
    private var renderedTitles: [ObjectIdentifier: String] = [:]
    private let dateFormatter = DateFormatter()
    
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        refreshClock()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @MainActor deinit {
        clockTimer?.invalidate()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateClockOwnership()
    }

    func setPresentationActive(_ active: Bool) {
        presentationActive = active
        updateClockOwnership()
    }

    private func updateClockOwnership() {
        guard presentationActive, window != nil else {
            clockTimer?.invalidate()
            clockTimer = nil
            return
        }
        refreshClock()
        startClockTimer()
    }

    private func refreshClock() {
        let title = dateFormatter.string(from: Date())
        if timeLabel.text != title { timeLabel.text = title }
    }
    
    private func setupUI() {
        stackView.axis = .horizontal
        stackView.distribution = .equalSpacing // 自动等距散开
        stackView.alignment = .center
        
        bottomStackView.axis = .horizontal
        bottomStackView.distribution = .equalSpacing // 自动等距散开
        bottomStackView.alignment = .center
        
        addSubviews([timeLabel,stackView,bottomStackView])
        timeLabel.textAlignment = .center
        timeLabel.textColor = .white
        timeLabel.snp.makeConstraints { make in
            make.top.left.right.equalToSuperview()
            make.height.equalTo(24)
        }
        
        stackView.snp.makeConstraints { make in
            make.top.equalTo(self.timeLabel.snp.bottom)
            make.left.right.equalToSuperview().inset(15)
            make.height.equalTo(24)
        }
        
        bottomStackView.snp.makeConstraints { make in
            make.top.equalTo(self.stackView.snp.bottom)
            make.width.equalTo(150)
            make.centerX.equalToSuperview()
            make.height.equalTo(24)
        }
        
        // 配置所有 Label 基础样式并添加到 StackView
        let labels = [runTimeLabel, distanceLabel, avgSpeedLabel, maxSpeedLabel, minSpeedLabel]
        for label in labels {
            stackView.addArrangedSubview(label)
        }
        
        let labels_bottom = [idleLabel,bestLabel]
        for label in labels_bottom {
            bottomStackView.addArrangedSubview(label)
        }
        
        // 设置初始默认文本
        timeLabel.text = "--:--"
        runTimeLabel.setTitle("00:00:00", state: .normal)
        distanceLabel.setTitle("0.00 km", state: .normal)
        avgSpeedLabel.setTitle("0.00 km", state: .normal)
        maxSpeedLabel.setTitle("0.00 km", state: .normal)
        minSpeedLabel.setTitle("0.00 km", state: .normal)
        
        idleLabel.setTitle("00:00:00", state: .normal)
        bestLabel.setTitle("0s", state: .normal)

        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm" // 设置当前时间的格式
    }
    
    // MARK: - 独立时钟更新
    private func startClockTimer() {
        guard clockTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.presentationActive, self.window != nil else { return }
                self.refreshClock()
            }
        }
        clockTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func renderTitle(_ title: String, on button: PTActionLayoutButton) {
        let id = ObjectIdentifier(button)
        guard renderedTitles[id] != title else { return }
        renderedTitles[id] = title
        button.setTitle(title, state: .normal)
    }

    private func durationText(_ value: TimeInterval) -> String {
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { return "--:--:--" }
        let seconds = Int64(value)
        return String(format: "%02lld:%02lld:%02lld", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }

    private func speedText(_ value: Double) -> String {
        guard value.isFinite, value >= Double(Int64.min), value < Double(Int64.max) else { return "-- km/h" }
        return "\(Int64(value)) km/h"
    }

    // Purely display-side equality; sampling and stats semantics are unchanged.
    public func updateStats(with data: PTLiveTripStats) {
        renderTitle(durationText(data.runTime), on: runTimeLabel)
        renderTitle(data.distanceKm.isFinite ? String(format: "%.2f km", data.distanceKm) : "-- km", on: distanceLabel)
        renderTitle(speedText(data.avgSpeedKmh), on: avgSpeedLabel)
        renderTitle(speedText(data.maxSpeedKmh), on: maxSpeedLabel)
        renderTitle(speedText(data.minSpeedKmh), on: minSpeedLabel)
        renderTitle(durationText(data.idleTime), on: idleLabel)
        let best = data.best0To100Time ?? 0
        renderTitle(best.isFinite ? "\(best)s" : "--s", on: bestLabel)
    }
    
    private func baseLabel(image:UIImage) -> PTActionLayoutButton {
        let view = PTActionLayoutButton()
        view.layoutStyle = .leftImageRightTitle
        view.imageSize = .init(width: 16, height: 16)
        view.midSpacing = 5
        view.setTitleFont(UIFont.systemFont(ofSize: 13, weight: .medium), state: .normal)
        view.isUserInteractionEnabled = false
        view.setImage(image, state: .normal)
        view.setTitleColor(.white, state: .normal)
        view.progressLayerBorderColor = .clear
        return view
    }
}
