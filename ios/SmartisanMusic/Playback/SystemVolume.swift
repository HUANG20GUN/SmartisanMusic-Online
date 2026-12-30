import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// 系统音量桥：播放页音量条直接控制系统音量，双向同步。
/// - 拖音量条：通过 MPVolumeView 内部的系统滑块改系统音量（不碰 AVPlayer.volume）；
/// - 侧边键 / 控制中心改音量：KVO 监听 AVAudioSession.outputVolume 回写 UI。
@MainActor
final class SystemVolume: NSObject, ObservableObject {
    static let shared = SystemVolume()

    /// 当前系统音量 0...1
    @Published private(set) var value: Float

    private var volumeView: MPVolumeView?
    private var slider: UISlider?
    private var observation: NSKeyValueObservation?

    private override init() {
        value = AVAudioSession.sharedInstance().outputVolume
        super.init()
        observation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let newValue = change.newValue else { return }
            Task { @MainActor in
                guard let self else { return }
                if abs(self.value - newValue) > 0.001 {
                    self.value = newValue
                }
            }
        }
    }

    /// MPVolumeView 只有挂在视图层级里，内部滑块才会驱动系统音量。
    func attachIfNeeded() {
        guard volumeView == nil else { return }
        guard let window = Self.keyWindow() else { return }
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 100, height: 40))
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.showsVolumeSlider = true
        view.showsRouteButton = false
        window.addSubview(view)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        volumeView = view
        slider = Self.findSlider(in: view)
    }

    /// 设置系统音量（0...1）
    func set(_ newValue: Float) {
        let clamped = min(max(newValue, 0), 1)
        value = clamped
        attachIfNeeded()
        if slider == nil, let view = volumeView {
            view.setNeedsLayout()
            view.layoutIfNeeded()
            slider = Self.findSlider(in: view)
        }
        guard let slider else { return }
        slider.value = clamped
        // 内部滑块的 target 在 valueChanged / touchUpInside 上，两个都发一次确保真的落到系统音量
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
    }

    private static func keyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foreground = scenes.first { $0.activationState == .foregroundActive }
        let target = foreground ?? scenes.first
        if let window = target?.windows.first(where: { $0.isKeyWindow }) { return window }
        return target?.windows.first
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for subview in view.subviews {
            if let found = findSlider(in: subview) { return found }
        }
        return nil
    }
}
