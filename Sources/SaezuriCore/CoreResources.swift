import Foundation

extension Bundle {
    static let saezuriCore = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("Saezuri_SaezuriCore.bundle")) }
        ?? .module
}
