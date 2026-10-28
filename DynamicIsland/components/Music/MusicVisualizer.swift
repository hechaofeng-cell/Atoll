/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import Cocoa
import SwiftUI
import Defaults

class AudioSpectrum: NSView {
    private var barLayers: [CAShapeLayer] = []
    private var isPlaying: Bool = true
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupBars()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupBars()
    }

    private func setupBars() {
        let barWidth: CGFloat = 2
        let barCount = Defaults[.visualizerBarCount]
        let spacing: CGFloat = barWidth
        let totalWidth = CGFloat(barCount) * (barWidth + spacing)
        let totalHeight: CGFloat = 14
        frame.size = CGSize(width: totalWidth, height: totalHeight)

        for i in 0 ..< barCount {
            let xPosition = CGFloat(i) * (barWidth + spacing)
            let barLayer = CAShapeLayer()
            barLayer.frame = CGRect(x: xPosition, y: 0, width: barWidth, height: totalHeight)
            barLayer.position = CGPoint(x: xPosition + barWidth / 2, y: totalHeight / 2)
            barLayer.fillColor = NSColor.white.cgColor
            
            let path = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: barWidth, height: totalHeight),
                                    xRadius: barWidth / 2,
                                    yRadius: barWidth / 2)
            barLayer.path = path.cgPath
            
            barLayers.append(barLayer)
            layer?.addSublayer(barLayer)
        }
        resetBars(animated: false)
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAnimating(animated: false)
        } else if isPlaying {
            startAnimating()
        }
    }

    private func startAnimating() {
        guard window != nil else { return }
        for barLayer in barLayers {
            guard barLayer.animation(forKey: "scaleY") == nil else { continue }
            // Let each column finish its own curve instead of replacing an
            // autoreversing animation halfway through every 300 ms.
            let restingScale = barLayer.presentation()?.transform.m22 ?? barLayer.transform.m22
            barLayer.removeAnimation(forKey: "settle")
            let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
            animation.values = [restingScale, CGFloat.random(in: 0.7...1),
                                CGFloat.random(in: 0.25...0.5), CGFloat.random(in: 0.6...0.95),
                                CGFloat.random(in: 0.3...0.6), restingScale]
            animation.keyTimes = [0, 0.2, 0.4, 0.6, 0.8, 1]
            animation.calculationMode = .linear
            animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 5)
            animation.duration = Double.random(in: 1.1...1.8)
            animation.repeatCount = .infinity
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            barLayer.add(animation, forKey: "scaleY")
        }
    }
    
    private func stopAnimating(animated: Bool = true) {
        resetBars(animated: animated)
    }

    private func resetBars(animated: Bool) {
        for barLayer in barLayers {
            let currentScale = barLayer.presentation()?.transform.m22 ?? barLayer.transform.m22
            barLayer.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            barLayer.transform = CATransform3DMakeScale(1, 0.35, 1)
            CATransaction.commit()
            if animated && window != nil {
                let settle = CABasicAnimation(keyPath: "transform.scale.y")
                settle.fromValue = currentScale
                settle.toValue = 0.35
                settle.duration = 0.22
                settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
                barLayer.add(settle, forKey: "settle")
            }
        }
    }
    
    func setPlaying(_ playing: Bool) {
        guard isPlaying != playing else { return }
        isPlaying = playing
        if isPlaying {
            startAnimating()
        } else {
            stopAnimating()
        }
    }
}

struct AudioSpectrumView: NSViewRepresentable {
    @Binding var isPlaying: Bool
    
    func makeNSView(context: Context) -> AudioSpectrum {
        let spectrum = AudioSpectrum()
        spectrum.setPlaying(isPlaying)
        return spectrum
    }
    
    func updateNSView(_ nsView: AudioSpectrum, context: Context) {
        nsView.setPlaying(isPlaying)
    }

    static func dismantleNSView(_ nsView: AudioSpectrum, coordinator: ()) {
        nsView.setPlaying(false)
    }
}

#Preview {
    AudioSpectrumView(isPlaying: .constant(true))
        .frame(width: 16, height: 20)
        .padding()
}
