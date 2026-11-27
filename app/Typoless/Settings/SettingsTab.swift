import SwiftUI

/** One page of settings, and how it appears in the window's toolbar. */
enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case models
    case languages
    case corrections
    case quickFix
    case apps
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .models: return "Models"
        case .languages: return "Languages"
        case .corrections: return "Corrections"
        case .quickFix: return "Quick Fix"
        case .apps: return "Apps"
        case .about: return "About"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .models: return "cpu"
        case .languages: return "globe"
        case .corrections: return "checkmark.circle"
        case .quickFix: return "bolt"
        case .apps: return "square.grid.2x2"
        case .about: return "info.circle"
        }
    }

    /**
     One width for every page.

     Sizing each page to its own content made the window jump about as the
     toolbar was clicked, which reads as the app losing its place rather than as
     a tidy fit. Height still follows the page, since that never moves under the
     pointer.
     */
    var width: CGFloat { SettingsSurface<EmptyView>.width }

    @MainActor @ViewBuilder
    func view(model: AppModel) -> some View {
        switch self {
        case .general: GeneralSettingsView(preferences: model.preferences, updates: model.updates)
        case .models: ModelSettingsView(model: model)
        case .languages: LanguageSettingsView(preferences: model.preferences)
        case .corrections:
            CorrectionSettingsView(
                preferences: model.preferences,
                history: model.history,
                unknownWords: model.unknownWords
            )
        case .quickFix: QuickFixSettingsView(model: model)
        case .apps: AppSettingsView(preferences: model.preferences)
        case .about: AboutSettingsView(model: model)
        }
    }
}
