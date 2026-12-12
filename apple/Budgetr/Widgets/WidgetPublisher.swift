import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Hands the current summary to the widgets: writes the payload into the
/// shared App Group and asks WidgetKit to redraw. Nothing leaves the device.
enum WidgetPublisher {
    /// Publishes `summary`, or clears the widgets back to "open the app" when
    /// there is none (unpaired, signed out). Never throws: a widget that can't
    /// be fed must not break a sync.
    static func publish(_ summary: Summary?) {
        #if os(iOS)
        guard let defaults = WidgetShare.defaults else { return }
        if let summary, let data = try? JSONEncoder().encode(WidgetPayloadBuilder.make(summary)) {
            // Skip the reload when nothing a widget shows has changed: iOS
            // budgets timeline reloads.
            if defaults.data(forKey: WidgetShare.key) == data { return }
            defaults.set(data, forKey: WidgetShare.key)
        } else {
            if defaults.object(forKey: WidgetShare.key) == nil { return }
            defaults.removeObject(forKey: WidgetShare.key)
        }
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
