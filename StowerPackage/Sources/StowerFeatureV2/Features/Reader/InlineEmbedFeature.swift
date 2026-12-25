import ComposableArchitecture
import Foundation

@Reducer
public struct InlineEmbedFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        public var url: URL

        public init(url: URL) {
            self.url = url
        }
    }

    public enum Action: Equatable {
        case close
    }

    @Dependency(\.dismiss)
    var dismiss

    public var body: some ReducerOf<Self> {
        Reduce { _, action in
            switch action {
            case .close:
                return .run { [dismiss] _ in await dismiss() }
            }
        }
    }
}
