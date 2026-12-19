import Foundation

nonisolated enum ProcessIconToken: Sendable, Equatable, Hashable {
    case appBundle(path: String)
    case assetLogo(name: String)
    case monogram(text: String, palette: BrandPalette)
    case systemSymbol(name: String)

    enum BrandPalette: String, Sendable, Equatable, Hashable {
        case node
        case bun
        case deno
        case python
        case golang
        case rust
        case git
        case docker
        case java
        case ruby
    }
}
