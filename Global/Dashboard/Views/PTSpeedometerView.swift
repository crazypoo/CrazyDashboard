//
//  PTSpeedometerView.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 7/6/2026.
//

import UIKit
import SnapKit
import PooTools

/// 赛道风格专属仪表盘指针
public class PTNeedleView: UIView {
    
    // MARK: - 属性
    public var needleColor: UIColor = .red {
        didSet { shapeLayer.fillColor = needleColor.cgColor }
    }
    
    private let shapeLayer = CAShapeLayer()
    
    // MARK: - 初始化
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }
    
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }
    
    private func setupUI() {
        self.backgroundColor = .clear // 必须透明，否则会有矩形黑边
        shapeLayer.fillColor = needleColor.cgColor
        // 抗锯齿优化，确保指针边缘在旋转时依然锐利
        shapeLayer.contentsScale = UIScreen.main.scale
        layer.addSublayer(shapeLayer)
    }
    
    // MARK: - 核心路径绘制
    public override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        
        let width = bounds.width
        let height = bounds.height
        let baseRadius = width / 2.0 // 底座圆的半径等于视图宽度的一半
        
        // 底座圆心坐标 (位于视图底部，向上偏移一个半径的距离)
        let baseCenter = CGPoint(x: width / 2.0, y: height - baseRadius)
        // 针尖坐标 (位于视图顶部正中央)
        let topPoint = CGPoint(x: width / 2.0, y: 0)
        
        let path = UIBezierPath()
        
        // 1. 画底部圆弧 (从右侧 0 度画到左侧 180 度，绕过底部)
        // 注意：iOS 坐标系 Y 轴朝下，所以顺时针 (clockwise: true) 是从右往下再到左
        path.addArc(withCenter: baseCenter,
                    radius: baseRadius,
                    startAngle: 0,
                    endAngle: .pi,
                    clockwise: true)
        
        // 2. 从左侧边缘连接到顶部针尖
        path.addLine(to: topPoint)
        
        // 3. 闭合路径 (系统会自动从针尖连回起始的右侧边缘)
        path.close()
        
        shapeLayer.path = path.cgPath
    }
}

@objcMembers
public class PTSpeedometerView: UIView {
    
    // MARK: - 🚨 仪表盘方向枚举 (已扩展 4 种方向)
    public enum Direction {
        case clockwise          // 开口在右 (起点右下，顺时针)
        case counterClockwise   // 开口在左 (起点左下，逆时针)
        case bottomOpening      // 开口在下 (起点左下，顺时针跨越顶部)
        case topOpening         // 开口在上 (起点左上，逆时针跨越底部)
    }
    
    // MARK: - 新增：指针与刻度的扫略方向控制
    public enum SweepDirection {
        case standard // 标准方向 (按设定好的物理轨迹扫略)
        case reversed // 镜像反向 (起点与终点对调，常用于右侧对称表盘)
    }

    // MARK: - 外部可配属性 (动态刷新)
    
    /// 指针和刻度的扫略方向，修改后自动刷新
    public var sweepDirection: SweepDirection = .standard {
        didSet { reloadAppearance() }
    }

    // MARK: - 🚨 核心魔法：动态轨迹转换器
        
    /// 实际绘制的起始角度
    private var actualStartAngle: CGFloat {
        return sweepDirection == .standard ? arcStartAngle : arcEndAngle
    }
    
    /// 实际绘制的结束角度
    private var actualEndAngle: CGFloat {
        return sweepDirection == .standard ? arcEndAngle : arcStartAngle
    }
    
    /// 实际的指针行进方向 (顺时针/逆时针)
    private var actualIsClockwise: Bool {
        return sweepDirection == .standard ? isClockwiseDrawing : !isClockwiseDrawing
    }

    /// 仪表盘方向，修改后自动刷新布局和刻度
    public var direction: Direction = .clockwise {
        didSet { reloadAppearance() }
    }
    
    public enum GaugeType {
        case speedometer // 速度盘 (纯色刻度)
        case tachometer  // 转速盘 (支持红区警示色)
    }
    
    /// 当前仪表盘的作用类型
    public var gaugeType: GaugeType = .speedometer {
        didSet { reloadAppearance() }
    }
    
    /// 转速红区数值范围 (仅当 gaugeType 为 .tachometer 时生效)
    public var redlineRange: ClosedRange<CGFloat> = 9000...10000 {
        didSet { reloadAppearance() }
    }
    
    /// 刻度文字的默认颜色
    public var scaleTextColor: UIColor = .white {
        didSet { reloadAppearance() }
    }

    /// 满表时速
    public var maxSpeed: CGFloat = 300.0 {
        didSet { reloadAppearance() }
    }
    
    /// 刻度的数值步长 (决定显示多少个数字，例如 30 就是每隔 30 画一个主刻度)
    public var tickStep: CGFloat = 30.0 {
        didSet { reloadAppearance() }
    }
    
    public var majorTickStep: CGFloat = 10.0 {
        didSet { reloadAppearance() }
    }

    /// 进度条颜色
    public var progressColor: UIColor = .systemRed {
        didSet { progressLayer.strokeColor = progressColor.cgColor }
    }
    
    /// 指针颜色
    public var needleColor: UIColor = .red {
        didSet { needleView.needleColor = needleColor }
    }
    
    // MARK: - UI 组件
    private let needleView = PTNeedleView()
    private let speedLabel = UILabel()
    public let unitLabel = UILabel()
    public let altitudeLabel = UILabel()
    public let pressureLabel = UILabel()
    
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let scaleLayer = CALayer()
    
    // 内部状态
    private var currentSpeedRaw: CGFloat = 0
    private var previousSize: CGSize = .zero
    
    // MARK: - 🚨 角度体系动态计算
    
    /// 统一判断当前方向是否为顺时针绘制
    private var isClockwiseDrawing: Bool {
        return direction == .clockwise || direction == .bottomOpening
    }
    
    /// 计算圆弧起点
    private var arcStartAngle: CGFloat {
        switch direction {
        case .clockwise:          return .pi / 4       // 45° (右下)
        case .counterClockwise:   return .pi * 3 / 4   // 135° (左下)
        case .bottomOpening:      return .pi * 3 / 4   // 135° (左下)
        case .topOpening:         return .pi * 5 / 4   // 225° (左上)
        }
    }
    
    /// 计算圆弧终点
    private var arcEndAngle: CGFloat {
        switch direction {
        case .clockwise:          return .pi * 7 / 4   // 315° (右上)
        case .counterClockwise:   return -.pi * 3 / 4  // -135° (左上)
        case .bottomOpening:      return .pi / 4       // 45° (右下)
        case .topOpening:         return -.pi / 4      // -45° (右上)
        }
    }
    
    private let totalSweepAngle: CGFloat = .pi * 1.5 // 固定扫过 270 度
    
    private var isStartupAnimating: Bool = false
    private var sweepDisplayLink: CADisplayLink?
    private var sweepStartTime: CFTimeInterval = 0
    private var sweepDuration: TimeInterval = 1.2 // 自检动画总时长 (1.2秒极速扫表)
    private var sweepCompletion: (() -> Void)?

    private var resetDisplayLink: CADisplayLink?
    private var resetStartTime: CFTimeInterval = 0
    private var resetStartSpeed: CGFloat = 0
    private let resetDuration: TimeInterval = 0.85 // 归零总时长：0.85秒物理惯性感最好

    deinit {
        sweepDisplayLink?.invalidate()
        resetDisplayLink?.invalidate()
    }

    // MARK: - 初始化
    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public override func layoutSubviews() {
        super.layoutSubviews()
        
        // 确保 bounds 已经有实际大小
        guard bounds.width > 0, bounds.height > 0 else { return }
        
        if previousSize != bounds.size {
            previousSize = bounds.size
            
            // 同步更新 CAShapeLayer 和基础 Layer 的 frame
            trackLayer.frame = bounds
            progressLayer.frame = bounds
            scaleLayer.frame = bounds
            
            // 重新计算并绘制圆弧和刻度
            reloadAppearance()
        }
    }
    
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        suspendPresentationAnimations()
    }

    // Only the presentation owner calls this on visibility loss. No
    // telemetry or connection state is changed.
    func suspendPresentationAnimations() {
        // CADisplayLink owns its target; detach must break that retention.
        let completion = sweepCompletion
        sweepDisplayLink?.invalidate()
        sweepDisplayLink = nil
        sweepCompletion = nil
        isStartupAnimating = false
        resetDisplayLink?.invalidate()
        resetDisplayLink = nil
        stopRedlineFlashing()
        needleView.layer.removeAllAnimations()
        progressLayer.removeAllAnimations()
        completion?()
    }

    // MARK: - 基础 UI 设置
    private func setupUI() {
        self.backgroundColor = UIColor.black.withAlphaComponent(0.6)

        // 1. 轨道层
        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.strokeColor = UIColor.darkGray.withAlphaComponent(0.5).cgColor
        trackLayer.lineWidth = 8
        trackLayer.lineCap = .round
        layer.addSublayer(trackLayer)
        
        // 2. 进度层
        progressLayer.fillColor = UIColor.clear.cgColor
        progressLayer.strokeColor = progressColor.cgColor
        progressLayer.lineWidth = 8
        progressLayer.lineCap = .round
        progressLayer.strokeEnd = 0
        layer.addSublayer(progressLayer)
        
        layer.addSublayer(scaleLayer)

        // 3. 数字标签
        speedLabel.textAlignment = .center
        speedLabel.textColor = .white
        speedLabel.font = .appfont(size: 55)
        speedLabel.text = "0"
        
        unitLabel.textAlignment = .center
        unitLabel.textColor = .lightGray
        unitLabel.font = .appfont(size: 14)
        unitLabel.text = "km/h"
        
        altitudeLabel.textColor = .white
        altitudeLabel.font = .appfont(size: 13)
        altitudeLabel.text = "海拔: -- m"
        
        pressureLabel.textColor = UIColor.white.withAlphaComponent(0.7)
        pressureLabel.font = .appfont(size: 13)
        pressureLabel.text = "气压: -- hPa"
        
        addSubviews([speedLabel, unitLabel, altitudeLabel, pressureLabel])
        
        speedLabel.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.centerY.equalToSuperview().offset(-10)
        }
        
        unitLabel.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalTo(speedLabel.snp.bottom).offset(-5)
        }

        // 4. 指针
        needleView.needleColor = needleColor
        needleView.layer.anchorPoint = CGPoint(x: 0.5, y: 0.94)
        addSubview(needleView)
        
        needleView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.equalTo(12)
            make.height.equalTo(100)
        }
    }
    
    // MARK: - 核心重绘引擎
    public func reloadAppearance() {
        guard bounds.width > 0 else { return }
        
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let radius = bounds.width / 2
        
        // 1. 重新绘制轨道圆弧 (🚨 使用 isClockwiseDrawing)
        let path = UIBezierPath(arcCenter: center,
                                radius: radius,
                                startAngle: actualStartAngle,
                                endAngle: actualEndAngle,
                                clockwise: actualIsClockwise)
        
        trackLayer.path = path.cgPath
        progressLayer.path = path.cgPath
        
        // 2. 清空旧刻度并重新渲染新刻度
        scaleLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        drawScaleMarks(center: center, radius: radius)
        
        // 3. 动态调整副标签 (海拔/气压) 的位置和对齐方式 (🚨 使用 isClockwiseDrawing)
        altitudeLabel.textAlignment = isClockwiseDrawing ? .right : .left
        pressureLabel.textAlignment = isClockwiseDrawing ? .right : .left
        
        altitudeLabel.snp.remakeConstraints { make in
            make.centerY.equalToSuperview()
            if isClockwiseDrawing {
                make.left.equalTo(speedLabel.snp.right).offset(5)
                make.right.equalToSuperview().inset(5)
            } else {
                make.right.equalTo(speedLabel.snp.left).offset(-5)
                make.left.equalToSuperview().inset(5)
            }
        }
        
        pressureLabel.snp.remakeConstraints { make in
            make.left.right.equalTo(altitudeLabel)
            make.top.equalTo(altitudeLabel.snp.bottom).offset(4)
        }
        
        // 4. 修正指针高度
        needleView.snp.updateConstraints { make in
            make.height.equalTo(radius - 5)
        }
        
        // 5. 保持当前速度的指针位置正确
        updateSpeed(currentSpeedRaw, animated: false)
    }
    
    // MARK: - 绘制刻度
    private func drawScaleMarks(center: CGPoint, radius: CGFloat) {
        let safeStep = tickStep > 0 ? tickStep : 10.0
        let tickCount = Int(maxSpeed / safeStep)
        
        let safeMajorStep = majorTickStep > 0 ? majorTickStep : safeStep
        
        for i in 0...tickCount {
            let currentSpeed = CGFloat(i) * safeStep
            let speedRatio = currentSpeed / maxSpeed
            
            // 计算刻度角度 (依赖是否顺时针)
            let angle: CGFloat
            if actualIsClockwise {
                angle = actualStartAngle + (speedRatio * totalSweepAngle)
            } else {
                angle = actualStartAngle - (speedRatio * totalSweepAngle)
            }
            
            // 只要能被 1000 整除，或者是满表最后一格，就是主刻度
            let isThousandMark = currentSpeed.truncatingRemainder(dividingBy: safeMajorStep) == 0
            let isMajorTick = isThousandMark || i == tickCount
            
            // 🚨 统一判断：当前刻度是否属于红区警示范围
            let isRedline = (gaugeType == .tachometer && redlineRange.contains(currentSpeed))
            
            // 主副刻度的长度区分
            let tickLength: CGFloat = isMajorTick ? 14.0 : 6.0
            
            let outerPoint = CGPoint(x: center.x + radius * cos(angle),
                                     y: center.y + radius * sin(angle))
            let innerPoint = CGPoint(x: center.x + (radius - tickLength) * cos(angle),
                                     y: center.y + (radius - tickLength) * sin(angle))
            
            let tickPath = UIBezierPath()
            tickPath.move(to: outerPoint)
            tickPath.addLine(to: innerPoint)
            
            let tickLayer = CAShapeLayer()
            tickLayer.path = tickPath.cgPath
            
            // 🚨 核心改动 1：刻度线颜色逻辑
            if isRedline {
                // 如果是红区，线条统一染红（副刻度使用稍微带点透明度的红色以保持层次感）
                tickLayer.strokeColor = isMajorTick ? UIColor.systemRed.cgColor : UIColor.systemRed.withAlphaComponent(0.6).cgColor
            } else {
                // 正常区域，主刻度白，副刻度灰
                tickLayer.strokeColor = isMajorTick ? UIColor.white.cgColor : UIColor.lightGray.cgColor
            }
            
            tickLayer.lineWidth = isMajorTick ? 2.5 : 1.5
            scaleLayer.addSublayer(tickLayer)
            
            // 绘制文字 (只在主刻度绘制)
            if isMajorTick {
                let textRadius = radius - tickLength - 22
                let textCenter = CGPoint(x: center.x + textRadius * cos(angle),
                                         y: center.y + textRadius * sin(angle))
                
                let textLayer = CATextLayer()
                
                // 更智能的数值换算器：保留小数点支持
                let displayValue: String
                if maxSpeed >= 1000 {
                    let scaled = currentSpeed / 1000.0
                    if scaled.truncatingRemainder(dividingBy: 1) == 0 {
                        displayValue = String(format: "%.0f", scaled)
                    } else {
                        displayValue = String(format: "%.1f", scaled)
                    }
                } else {
                    displayValue = "\(Int(currentSpeed))"
                }
                
                textLayer.string = displayValue
                textLayer.font = UIFont.appfont(size: 14)
                textLayer.fontSize = UIFont.appfont(size: 14).pointSize
                
                // 🚨 核心改动 2：复用 isRedline 判断文字颜色
                if isRedline {
                    textLayer.foregroundColor = UIColor.systemRed.cgColor
                } else {
                    textLayer.foregroundColor = scaleTextColor.cgColor
                }
                
                textLayer.alignmentMode = .center
                textLayer.contentsScale = UIScreen.main.scale
                
                let textWidth: CGFloat = 36
                let textHeight: CGFloat = 16
                textLayer.frame = CGRect(x: textCenter.x - textWidth/2,
                                         y: textCenter.y - textHeight/2,
                                         width: textWidth, height: textHeight)
                
                scaleLayer.addSublayer(textLayer)
            }
        }
    }

    // MARK: - 更新数据
    public func updateSpeed(_ currentSpeed: CGFloat, animated: Bool = true) {
        guard !isStartupAnimating else { return }
        if resetDisplayLink != nil { return } // 正在归零中，屏蔽残余的蓝牙数据
        guard currentSpeed.isFinite, maxSpeed.isFinite, maxSpeed > 0 else { return }
        // Non-animated calls may be layout/appearance changes and must still apply.
        if animated, currentSpeedRaw == currentSpeed { return }
        _internalUpdateSpeed(currentSpeed, animated: animated)
    }
    
    /// 内部真正的更新引擎
    private func _internalUpdateSpeed(_ currentSpeed: CGFloat, animated: Bool) {
        currentSpeedRaw = currentSpeed
        let safeSpeed = min(max(currentSpeed, 0), maxSpeed)
        if (unitLabel.text ?? "").contains(RPMUnit) {
            let text = String(format: "%.0f", safeSpeed / (majorTickStep > 0 ? majorTickStep : 1))
            if speedLabel.text != text { speedLabel.text = text }
        } else {
            guard let integer = Int(exactly: safeSpeed.rounded(.towardZero)) else { return }
            let text = "\(integer)"
            if speedLabel.text != text { speedLabel.text = text }
        }
        
        let speedRatio = safeSpeed / maxSpeed
        
        let targetAngle: CGFloat
        if actualIsClockwise {
            targetAngle = actualStartAngle + (speedRatio * totalSweepAngle)
        } else {
            targetAngle = actualStartAngle - (speedRatio * totalSweepAngle)
        }

        let rotationTransform = CGAffineTransform(rotationAngle: targetAngle + .pi / 2)
        
        if animated && !UIAccessibility.isReduceMotionEnabled {
            if needleView.transform != rotationTransform {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                    self.needleView.transform = rotationTransform
                }, completion: nil)
            }
            if progressLayer.strokeEnd != speedRatio { progressLayer.strokeEnd = speedRatio }
        } else {
            // Nonanimated restoration must still finish any running sweep/
            // interpolation at the latest model value.
            needleView.transform = rotationTransform
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.progressLayer.strokeEnd = speedRatio
            CATransaction.commit()
        }
    }

    public func updateEnvironment(altitude: Double?, pressureKpa: Double?) {
        if let alt = altitude, alt.isFinite,
           alt >= Double(Int.min), alt < Double(Int.max) {
            let text = PTDashboardConfig.language(key: "elevation_value", Int(alt))
            if altitudeLabel.text != text { altitudeLabel.text = text }
        }
        if let kpa = pressureKpa, kpa.isFinite, kpa > 0 {
            let hpa = kpa * 10.0
            guard hpa.isFinite else { return }
            let text = PTDashboardConfig.language(key: "hpa_value", hpa)
            if pressureLabel.text != text { pressureLabel.text = text }
        }
    }
    
    /// 播放通电自检扫表动画
    /// - Parameters:
    ///   - duration: 动画总时长 (默认 1.2 秒)
    ///   - completion: 动画结束后的回调
    public func playStartupSweep(duration: TimeInterval = 1.2, completion: (() -> Void)? = nil) {
        // 如果正在动画中，则忽略重复调用
        guard !isStartupAnimating else { return }
        if UIAccessibility.isReduceMotionEnabled || window == nil || !duration.isFinite || duration <= 0 {
            completion?()
            return
        }
        resetDisplayLink?.invalidate()
        resetDisplayLink = nil
        isStartupAnimating = true
        sweepDuration = duration
        sweepCompletion = completion
        sweepStartTime = CACurrentMediaTime()
        
        // 杀掉旧的定时器
        sweepDisplayLink?.invalidate()
        
        // 创建屏幕刷新率绑定的定时器
        sweepDisplayLink = CADisplayLink(target: self, selector: #selector(handleSweepUpdate))
        sweepDisplayLink?.add(to: .main, forMode: .common)
    }
    
    @objc private func handleSweepUpdate() {
        let elapsed = CACurrentMediaTime() - sweepStartTime
        let progress = CGFloat(elapsed / sweepDuration) // 进度：0.0 到 1.0
        
        // 1. 动画结束判断
        if progress >= 1.0 {
            sweepDisplayLink?.invalidate()
            sweepDisplayLink = nil
            isStartupAnimating = false
            
            // 确保指针彻底归零
            _internalUpdateSpeed(0, animated: false)
            
            // Clear before invoking: a callback may start a new sweep.
            let completion = sweepCompletion
            sweepCompletion = nil
            completion?()
            return
        }
        
        // 2. 核心魔法：使用正弦函数 sin(x) 产生 0 -> 1 -> 0 的完美平滑抛物线
        // 当 progress 从 0 走到 1 时，progress * π 就是从 0度 走到 180度
        // sin(0) = 0, sin(90度) = 1, sin(180度) = 0
        let sineProgress = sin(progress * .pi)
        
        // 计算当前应当显示的虚拟速度
        let virtualSpeed = maxSpeed * sineProgress
        
        // 3. 以非动画模式（依赖 60Hz/120Hz 极速刷新）静默更新仪表盘
        // 这会让指针、高亮光条和中间的数字一起飞速滚动！
        _internalUpdateSpeed(virtualSpeed, animated: false)
    }
    
    // MARK: - 断开连接归零动画
    
    /// 触发仪表盘带物理惯性的平滑归零
    public func resetToZeroWithAnimation() {
        // 如果正在播放通电自检动画，或者当前速度已经是 0，则忽略
        if isStartupAnimating || UIAccessibility.isReduceMotionEnabled || window == nil {
            resetForDisconnectedState()
            return
        }
        guard currentSpeedRaw > 0 else { return }
        
        // 记录开始归零时的瞬时速度
        resetStartSpeed = currentSpeedRaw
        resetStartTime = CACurrentMediaTime()
        
        // 清理并启动高刷定时器
        resetDisplayLink?.invalidate()
        resetDisplayLink = CADisplayLink(target: self, selector: #selector(handleResetUpdate))
        resetDisplayLink?.add(to: .main, forMode: .common)
    }

    // EN: Cancel every gauge animation and render a hard zero for a disconnected dashboard.
    // ES: Cancela todas las animaciones del indicador y muestra cero al desconectar el tablero.
    // 中文：仪表盘断开时取消所有动画并立即显示零值。
    public func resetForDisconnectedState() {
        sweepDisplayLink?.invalidate()
        sweepDisplayLink = nil
        sweepCompletion = nil
        isStartupAnimating = false

        resetDisplayLink?.invalidate()
        resetDisplayLink = nil
        resetStartSpeed = 0
        stopRedlineFlashing()
        _internalUpdateSpeed(0, animated: false)
    }
    
    @objc private func handleResetUpdate() {
        let elapsed = CACurrentMediaTime() - resetStartTime
        let progress = CGFloat(elapsed / resetDuration) // 进度：0.0 到 1.0
        
        // 1. 动画结束判断
        if progress >= 1.0 {
            resetDisplayLink?.invalidate()
            resetDisplayLink = nil
            
            // 确保最终精确锁定在 0
            _internalUpdateSpeed(0, animated: false)
            return
        }
        
        // 2. 核心魔法：使用 Ease-Out (缓出) 曲线计算物理惯性
        // 公式：f(t) = 1 - (1 - t)^2，一开始下降快，快到 0 时逐渐变慢
        let easeOutProgress = 1.0 - (1.0 - progress) * (1.0 - progress)
        
        // 3. 计算当前应当显示的递减速度
        let virtualSpeed = resetStartSpeed * (1.0 - easeOutProgress)
        
        // 4. 以非动画模式（依赖高刷）静默更新仪表盘的所有组件！
        _internalUpdateSpeed(virtualSpeed, animated: false)
    }
}

extension PTSpeedometerView {
    
    // MARK: - 动态换挡/红区提示引擎
    
    public func applyShiftLightLogic(currentRpm: Int,
                                     redlineRpm: Int = 8000,
                                     normalColor: UIColor = .systemBlue,
                                     warningColor: UIColor = .systemRed) {
        
        let isInRedline = currentRpm >= redlineRpm
        
        let targetColor = isInRedline ? warningColor : normalColor
        if self.progressColor != targetColor {
            self.progressColor = targetColor
        }
        
        if isInRedline {
            startRedlineFlashing()
        } else {
            stopRedlineFlashing()
        }
    }
    
    private func startRedlineFlashing() {
        guard unitLabel.layer.animation(forKey: "redlineFlash") == nil else { return }
        
        let flash = CABasicAnimation(keyPath: "opacity")
        flash.fromValue = 1.0
        flash.toValue = 0.2
        flash.duration = 0.15
        flash.autoreverses = true
        flash.repeatCount = .infinity
        
        speedLabel.layer.add(flash, forKey: "redlineFlash")
        unitLabel.layer.add(flash, forKey: "redlineFlash")
    }
    
    private func stopRedlineFlashing() {
        speedLabel.layer.removeAnimation(forKey: "redlineFlash")
        unitLabel.layer.removeAnimation(forKey: "redlineFlash")
        speedLabel.alpha = 1.0
        unitLabel.alpha = 1.0
    }
}
