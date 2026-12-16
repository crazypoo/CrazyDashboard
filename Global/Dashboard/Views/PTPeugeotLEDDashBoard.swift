//
//  PTPeugeotLEDDashBoard.swift
//  PTSpeed
//
//  Created by 邓杰豪 on 14/8/2026.
//

import UIKit
import PooTools
import SnapKit

class PTPeugeotLEDDashBoard: UIView {
    
    let leftFuelGauge = PTArcGaugeView(type: .fuel)
    let rightTempGauge = PTArcGaugeView(type: .temperature)
    
    lazy var ledNavView:PTPeugeotDashBoardNavView = {
        let view = PTPeugeotDashBoardNavView()
        view.navSuccess = { [weak self] in
            PTGCDManager.shared.runOnMain { [weak self] in
                self?.speedLabel.isHidden = false
                self?.ledNavView.isHidden = true
            }
        }
        return view
    }()
    
    lazy var fuelIcon:UIImageView = {
        let view = UIImageView(image: UIImage(systemName: "fuelpump.fill"))
        return view
    }()
    
    lazy var therIcon:UIImageView = {
        let view = UIImageView(image: UIImage(systemName: "thermometer"))
        return view
    }()
    
    lazy var tempVoltageLabel : UILabel = {
        let view = UILabel()
        view.numberOfLines = 2
        view.textAlignment = .right
        view.font = .appfont(size: 14,bold: true)
        view.textColor = .white
        return view
    }()
    
    lazy var dateTimeLabel : UILabel = {
        let view = UILabel()
        view.numberOfLines = 2
        view.textAlignment = .left
        view.font = .appfont(size: 14,bold: true)
        view.textColor = .white
        return view
    }()

    private var clockTimer: Timer?
    private lazy var clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "dd/MM/yy\nHH:mm"
        return formatter
    }()
    
    private let bottomBar = UIStackView()
    public let odoLabel = UILabel()
    public let rangeLabel = UILabel()
    public let consumptionLabel = UILabel()
    public let tripLabel = UILabel()

    lazy var speedLabel:UILabel = {
        let view = UILabel()
        view.font = .appfont(size: 34,bold:true)
        view.textAlignment = .center
        view.textColor = .white
        view.text = "0"
        return view
    }()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        
        addSubviews([leftFuelGauge,rightTempGauge,tempVoltageLabel,dateTimeLabel,bottomBar,fuelIcon,therIcon,speedLabel,ledNavView])
        leftFuelGauge.snp.makeConstraints { make in
            make.centerY.equalToSuperview()
            make.left.equalToSuperview()
            // 🌟 必须明确宽度和高度，否则 bounds.height 为 0，无法画圆！
            make.width.equalTo(44)
            make.height.equalTo(150)
        }
        leftFuelGauge.progress = 0
        
        rightTempGauge.snp.makeConstraints { make in
            make.right.equalToSuperview()
            make.width.height.equalTo(self.leftFuelGauge)
            make.centerY.equalToSuperview()
        }
        
        tempVoltageLabel.snp.makeConstraints { make in
            make.top.right.equalToSuperview()
        }
        
        dateTimeLabel.snp.makeConstraints { make in
            make.top.left.equalToSuperview()
        }
        
        startRealTimeClock()
        
        bottomBar.axis = .horizontal
        bottomBar.distribution = .equalSpacing
        bottomBar.alignment = .center
        let bottomLabels = [odoLabel, rangeLabel, consumptionLabel, tripLabel]
        for label in bottomLabels {
            label.font = .appfont(size: 13,bold:true)
            label.textColor = .white
            bottomBar.addArrangedSubview(label)
        }

        bottomBar.snp.makeConstraints { make in
            make.left.equalToSuperview()
            make.right.equalToSuperview()
            make.bottom.equalToSuperview()
            make.height.equalTo(44)
        }
        
        fuelIcon.snp.makeConstraints { make in
            make.size.equalTo(18.adapter)
            make.left.equalTo(self.leftFuelGauge)
            make.bottom.equalTo(self.leftFuelGauge)
        }
        
        therIcon.snp.makeConstraints { make in
            make.size.bottom.equalTo(self.fuelIcon)
            make.right.equalTo(self.rightTempGauge)
        }
        
        speedLabel.snp.makeConstraints { make in
            make.centerX.centerY.equalToSuperview()
        }
        
        ledNavView.snp.makeConstraints { make in
            make.left.equalTo(self.leftFuelGauge.snp.right)
            make.right.equalTo(self.rightTempGauge.snp.left)
            make.bottom.equalTo(self.leftFuelGauge)
            make.top.equalTo(self.dateTimeLabel.snp.bottom)
        }
    }
    
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            clockTimer?.invalidate()
            clockTimer = nil
        } else {
            startRealTimeClock()
        }
    }

    public func startRealTimeClock() {
        updateClockUI()
        clockTimer?.invalidate()
        clockTimer = nil
        guard window != nil else { return }

        // One timer per attached view. Align the first tick to the next
        // wall-clock minute instead of leaving the displayed minute stale.
        let elapsed = Date().timeIntervalSince1970
        let nextMinute = Date(timeIntervalSince1970: (floor(elapsed / 60) + 1) * 60)
        let timer = Timer(fire: nextMinute, interval: 60, repeats: true) { [weak self] timer in
            guard let self, self.window != nil else {
                timer.invalidate()
                return
            }
            self.updateClockUI()
        }
        clockTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateClockUI() {
        let text = clockFormatter.string(from: Date())
        if dateTimeLabel.text != text { dateTimeLabel.text = text }
    }

    @MainActor deinit {
        clockTimer?.invalidate()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
