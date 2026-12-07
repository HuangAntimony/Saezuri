import Foundation

extension Bundle {
    static let saezuriApp = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("Saezuri_SaezuriApp.bundle")) }
        ?? .module
}
