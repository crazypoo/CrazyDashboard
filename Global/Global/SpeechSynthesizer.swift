//
//  SpeechSynthesizer.swift
//  CrazyDashboard
//
//  Created by 邓杰豪 on 23/7/2026.
//

import Foundation
import AVFoundation
import UIKit
import PooTools
import PToolsLogging
import AVFAudio

final class SpeechSynthesizer: NSObject, AVSpeechSynthesizerDelegate {
    public static let Shared = SpeechSynthesizer()
    
    private var speechSynthesizer: AVSpeechSynthesizer!
    
    private override init(){
        super.init()
        
        buildSpeechSynthesizer()
    }
    
    public func speak(_ aString: String) {
                
        let aUtterance = AVSpeechUtterance(string: aString)
        aUtterance.voice = AVSpeechSynthesisVoice(language: PTDashboardConfig.shared.lauguageModels.first(where: { $0.isSelected })?.voiceValue ?? "zh-CN")
                
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .word)
        }
        
        speechSynthesizer.speak(aUtterance)
    }
    
    public func isSpeaking() -> Bool {
        return speechSynthesizer.isSpeaking
    }
    
    public func stopSpeak() {
        speechSynthesizer.stopSpeaking(at: .immediate)
    }
    
    private func buildSpeechSynthesizer() {
        
        //简单配置一个AVAudioSession以便可以在后台播放声音，更多细节参考AVFoundation官方文档
        let session = AVAudioSession.sharedInstance()
        
        do {
            try session.setCategory(AVAudioSession.Category.playback, options: AVAudioSession.CategoryOptions.duckOthers)
        } catch {
            // Preserve the original fallback and session options. Do not
            // describe successful Void results as errors or log raw errors.
            PTLogger.warning("speech.audio_session.configuration_failed", category: .media)
        }
        
        speechSynthesizer = AVSpeechSynthesizer()
        speechSynthesizer.delegate = self
    }
}
