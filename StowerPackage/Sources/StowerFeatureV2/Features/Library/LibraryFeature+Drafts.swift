import Foundation

extension LibraryFeature {
    public struct InlineTagCreation: Equatable {
        public var itemID: UUID
        public var name: String = ""
        public var colorHex: String = ""

        public init(itemID: UUID, name: String = "", colorHex: String = "") {
            self.itemID = itemID
            self.name = name
            self.colorHex = colorHex
        }
    }

    struct QueuedFileImport: Equatable {
        var kind: LibraryImportPicker
        var stagedURL: URL
    }

    public struct TextImportDraft: Equatable {
        public var title: String
        public var text: String
        public var mode: TextImportMode
        public var titleHint: String?

        public init(
            title: String = "",
            text: String = "",
            mode: TextImportMode = .auto,
            titleHint: String? = nil
        ) {
            self.title = title
            self.text = text
            self.mode = mode
            self.titleHint = titleHint
        }
    }
}
