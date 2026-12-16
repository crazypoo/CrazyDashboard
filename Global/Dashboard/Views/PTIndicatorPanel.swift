//
//  PTIndicatorPanel.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 29/7/2026.
//

import UIKit
import SnapKit
import PooTools

@objcMembers
public class PTIndicatorPanel: PTDashboardBaseView {

    // EN: The owner can pause rendering while this reusable panel is off-screen.
    // ES: El propietario puede pausar el renderizado cuando este panel reutilizable no está visible.
    // 中文：页面不可见时，所属控制器可以暂停这个可复用面板的渲染。
    public var isActive = true
    private var displayedTCSModeSymbol: String?
    private var displayedBacklightSymbol: String?
    
    // MARK: - UI 组件 (指示灯图标)
    
    private let leftTurnIcon = UIImageView(image: UIImage(.arrow.left))
    private let lowBeamIcon = UIImageView(image: UIImage(systemName: "headlight.daytime"))
    private let highBeamIcon = UIImageView(image: UIImage(systemName: "headlight.high.beam.fill"))
    private let tcsIcon = UIImageView(image: UIImage(systemName: "car.2.fill")) // 用车身带滑痕图标代替 TCS
    private let absIcon = UIImageView(image: UIImage(systemName: "abs.circle.fill")) // ABS 专属图标
    private let kickstandIcon = UIImageView(image: UIImage(.exclamationmark.triangleFill)) // 边撑警告
    private let rightTurnIcon = UIImageView(image: UIImage(.arrow.right))
    private let tcsModeIcon = UIImageView(image: UIImage(systemName: "gauge.with.dots.needle.0percent"))
    private let backlightIcon = UIImageView(image: UIImage(.moon.fill))
    
    // 承载所有图标的横向容器
    private lazy var stackView: UIStackView = {
        let stack = UIStackView(arrangedSubviews: [
            leftTurnIcon, lowBeamIcon, highBeamIcon, tcsIcon, tcsModeIcon, absIcon, kickstandIcon, backlightIcon, rightTurnIcon
        ])
        stack.axis = .horizontal
        stack.distribution = .fillEqually // 等距分布
        stack.alignment = .center
        stack.spacing = 2.adapter // 图标之间的间距
        return stack
    }()
    
    // MARK: - 初始化
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
        resetAllIndicators() // 初始状态全部置灰关闭        
        PTBluetoothServerManager.shared.addDelegate(self)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    // MARK: - 布局设置
    private func setupUI() {
        self.backgroundColor = .clear // 背景透明
        
        // 统一设置图标的大小和渲染模式
        for icon in stackView.arrangedSubviews {
            guard let imageView = icon as? UIImageView else { continue }
            imageView.contentMode = .scaleAspectFit
            imageView.snp.makeConstraints { make in
                make.height.equalTo(imageView.snp.width)
            }
            
            // 🚨 光晕核心设置：允许阴影溢出边界
            imageView.layer.masksToBounds = false
        }
        
        addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
    
    // MARK: - 光晕开关核心引擎
    private func toggleGlow(for imageView: UIImageView, isOn: Bool, activeColor: UIColor) {
        // Compare the actual presentation values, not the upstream event.
        // Every warning/connection callback is still processed synchronously
        // on the same UI delivery path, including changes back to zero/off.
        let tint = isOn ? activeColor : UIColor.darkGray
        if imageView.tintColor != tint { imageView.tintColor = tint }
        let layer = imageView.layer
        if isOn {
            let glow = activeColor.cgColor
            if layer.shadowColor != glow { layer.shadowColor = glow }
            if layer.shadowRadius != 8 { layer.shadowRadius = 8 }
            if layer.shadowOffset != .zero { layer.shadowOffset = .zero }
            if layer.shadowOpacity != 0.9 { layer.shadowOpacity = 0.9 }
        } else if layer.shadowOpacity != 0 {
            layer.shadowOpacity = 0
        }
    }
    
    private func resetAllIndicators() {
        // A disconnect must stop an existing repeating turn-signal animation.
        setBlinkingGlow(for: leftTurnIcon, isBlinking: false, activeColor: .systemGreen)
        setBlinkingGlow(for: rightTurnIcon, isBlinking: false, activeColor: .systemGreen)
        toggleGlow(for: lowBeamIcon, isOn: false, activeColor: .systemGreen)
        toggleGlow(for: highBeamIcon, isOn: false, activeColor: .systemBlue)
        toggleGlow(for: tcsIcon, isOn: false, activeColor: .systemOrange)
        toggleGlow(for: absIcon, isOn: false, activeColor: .systemYellow)
        toggleGlow(for: kickstandIcon, isOn: false, activeColor: .systemRed)
        
        // 默认让新增的模式图标处于灰色状态
        toggleGlow(for: tcsModeIcon, isOn: false, activeColor: .systemOrange)
        toggleGlow(for: backlightIcon, isOn: false, activeColor: .GoldColor)
    }

    // EN: Reset every indicator when the dashboard session ends so no lamp remains stale.
    // ES: Restablece todos los indicadores al terminar la sesión del tablero para no conservar luces obsoletas.
    // 中文：仪表盘会话结束时重置所有指示灯，避免残留旧状态。
    public func resetForDisconnectedState() {
        let reset = { [weak self] in
            guard let self else { return }
            self.resetAllIndicators()
        }
        if Thread.isMainThread {
            reset()
        } else {
            DispatchQueue.main.async(execute: reset)
        }
    }
    
    // MARK: - 暴露给外部的更新接口    
    func updateControl(control: PTDashboardControl) {
        
        setBlinkingGlow(for: leftTurnIcon, isBlinking: control.isLeftTurnOn, activeColor: .systemGreen)
        setBlinkingGlow(for: rightTurnIcon, isBlinking: control.isRightTurnOn, activeColor: .systemGreen)
        toggleGlow(for: lowBeamIcon, isOn: control.isLowBeamOn, activeColor: .systemGreen)
        toggleGlow(for: highBeamIcon, isOn: control.isHighBeamOn, activeColor: .systemBlue)
        toggleGlow(for: tcsIcon, isOn: control.isTcsSystemReady, activeColor: .systemOrange)
        
        toggleGlow(for: tcsModeIcon, isOn: true, activeColor: .systemOrange)
        
        let symbol: String
        switch control.tcsMode {
        case .mode1: symbol = "gauge.with.dots.needle.50percent"
        case .mode2: symbol = "gauge.with.dots.needle.100percent"
        case .off, .unknown: symbol = "gauge.with.dots.needle.0percent"
        }
        if displayedTCSModeSymbol != symbol {
            displayedTCSModeSymbol = symbol
            tcsModeIcon.image = UIImage(systemName: symbol)
        }
    }
    
    func updateData2(data2: PTDashboardData2) {
        // EN: Do not present unconfirmed kickstand or backlight states as real vehicle facts.
        // ES: No muestres los estados no confirmados de caballete o luz como hechos reales del vehículo.
        // 中文：不要把尚未确认的边撑或背光状态显示成真实车辆状态。
        let isKickstandDown = data2.isKickstandDown ?? false
        toggleGlow(
            for: kickstandIcon,
            isOn: data2.isKickstandDown != nil && isKickstandDown,
            activeColor: .systemRed
        )

        let symbol: String
        switch data2.backlightMode {
        case .led2?: symbol = "sun.max.fill"
        case .led1?: symbol = "sun.min.fill"
        case .auto?: symbol = "circle.lefthalf.filled"
        case .led0?, .unknown?, nil: symbol = "moon.fill"
        }
        if displayedBacklightSymbol != symbol {
            displayedBacklightSymbol = symbol
            switch symbol {
            case "sun.max.fill": backlightIcon.image = UIImage(.sun.maxFill)
            case "sun.min.fill": backlightIcon.image = UIImage(.sun.minFill)
            case "circle.lefthalf.filled": backlightIcon.image = UIImage(.circle.lefthalfFilled)
            default: backlightIcon.image = UIImage(.moon.fill)
            }
        }
        toggleGlow(for: backlightIcon, isOn: data2.backlightMode != nil, activeColor: .GoldColor)
    }
    
    func updateABS(abs: PTAbsStatus) {
        switch abs.absWarningState {
        case .on:
            toggleGlow(for: absIcon, isOn: true, activeColor: .systemOrange)
        case .off, .unknown:
            toggleGlow(for: absIcon, isOn: false, activeColor: .systemOrange)
        }
    }
    
    func updateTCS(tcsShow: String) {
        toggleGlow(for: tcsIcon, isOn: tcsShow.bool, activeColor: .systemOrange)
    }
    
    private func setBlinkingGlow(for imageView: UIImageView, isBlinking: Bool, activeColor: UIColor) {
        if isBlinking {
            // 如果已经在执行闪烁动画，就不重复添加 (保留了你极佳的防重设计)
            guard imageView.layer.animation(forKey: "blinkAnimation") == nil else { return }
            
            // 1. 赋予激活时的颜色和光晕属性
            imageView.tintColor = activeColor
            imageView.layer.shadowColor = activeColor.cgColor
            imageView.layer.shadowRadius = 8.0
            imageView.layer.shadowOpacity = 0.9
            imageView.layer.shadowOffset = .zero
            
            // 2. 准备执行动画：初始透明度设为 0 (或 0.2，保留一点底色会更真实)
            imageView.alpha = 0.2
            
            // 3. 执行你的闪烁动画引擎
            UIView.animate(withDuration: 0.5,
                           delay: 0,
                           options: [.repeat, .autoreverse, .allowUserInteraction, .curveEaseInOut],
                           animations: {
                imageView.alpha = 1.0 // 峰值亮度
            }, completion: nil)
            
            // 给动画打个标签，防止重复添加
            imageView.layer.add(CAAnimation(), forKey: "blinkAnimation")
            
        } else {
            // 1. 关闭转向灯时，移除所有动画
            if imageView.layer.animationKeys()?.isEmpty == false {
                imageView.layer.removeAllAnimations()
            }

            // Restore the static off-state without repeatedly invalidating layers.
            if imageView.alpha != 1 { imageView.alpha = 1 }
            toggleGlow(for: imageView, isOn: false, activeColor: activeColor)
        }
    }
}

extension PTIndicatorPanel:PTBLEDashboardDelegate {
    func dashboardManager(_ manager: PTBluetoothServerManager, didChangeConnectionState isConnected: Bool) {
        guard !isConnected else { return }
        resetForDisconnectedState()
    }

    func dashboardManager(_ manager: PTBluetoothServerManager, dashboardData data: Any?) {
        guard isActive else { return }
        if let data2 = data as? PTDashboardData2 {
            // EN: Recheck visibility on the main queue so queued telemetry cannot repaint a hidden panel.
            // ES: Revisa la visibilidad en la cola principal para que la telemetría encolada no repinte un panel oculto.
            // 中文：在主队列再次检查可见状态，避免排队的遥测回调重绘隐藏面板。
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                self.updateData2(data2: data2)
            }
        } else if let control = data as? PTDashboardControl {
            // 3. 结合我们之前写的状态标签工具，更新到主线程的 UI 上
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                self.updateTCS(tcsShow: control.isTcsSystemReady ? "true" : "false")
                self.updateControl(control: control)
            }
        } else if let abs = data as? PTAbsStatus {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                self.updateABS(abs: abs)
            }
        } else if let tcsShow = data as? String {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive else { return }
                self.updateTCS(tcsShow: tcsShow)
            }
        }
    }
}
