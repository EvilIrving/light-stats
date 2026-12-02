//
//  BackgroundSceneRouter.swift
//  Light Stats
//

import AppKit
import SwiftUI

struct BackgroundSceneRouter: View {
    let sceneID: BackgroundSceneID
    let appearance: ThemeAppearanceConfiguration
    let cornerRadius: CGFloat
    let configuresWindow: Bool
    let fallbackMaterial: NSVisualEffectView.Material
    /// 宿主窗口是否可见。动态场景在隐藏时停摆，见 `SceneAnimationPolicy` 与 `OpticalSceneLayer`。
    var isVisible: Bool = true

    @ViewBuilder
    var body: some View {
        switch (sceneID, appearance) {
        case (.systemGlass, _):
            SystemGlassScene(
                cornerRadius: cornerRadius,
                fallbackMaterial: fallbackMaterial,
                configuresWindow: configuresWindow
            )
        case let (.sunGold, .film(configuration)):
            OpticalSceneView(
                spec: .sunGold,
                grainEnabled: configuration.grainEnabled,
                lightFlow: configuration.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case let (.bar, .bar(configuration)):
            OpticalSceneView(
                spec: .bar,
                grainEnabled: configuration.grainEnabled,
                lightFlow: configuration.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case let (.inkNight, .noir(configuration)):
            OpticalSceneView(
                spec: .inkNight,
                grainEnabled: configuration.grainEnabled,
                lightFlow: configuration.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case (.sunGold, _):
            OpticalSceneView(
                spec: .sunGold,
                grainEnabled: FilmThemeAppearanceConfiguration.defaults.grainEnabled,
                lightFlow: FilmThemeAppearanceConfiguration.defaults.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case (.bar, _):
            OpticalSceneView(
                spec: .bar,
                grainEnabled: BarThemeAppearanceConfiguration.defaults.grainEnabled,
                lightFlow: BarThemeAppearanceConfiguration.defaults.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case (.inkNight, _):
            OpticalSceneView(
                spec: .inkNight,
                grainEnabled: NoirThemeAppearanceConfiguration.defaults.grainEnabled,
                lightFlow: NoirThemeAppearanceConfiguration.defaults.lightFlow,
                cornerRadius: cornerRadius,
                isVisible: isVisible
            )
        case (.technicalPaper, _):
            TechnicalPaperScene()
        }
    }
}
