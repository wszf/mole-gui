import Foundation

public enum DeletionBehavior: String, Sendable, Equatable {
    case permanent
    case trash
    case systemMaintenance

    public var badgeTitle: String {
        switch self {
        case .permanent: return "永久删除（不进废纸篓）"
        case .trash: return "移至废纸篓（可恢复）"
        case .systemMaintenance: return "系统维护（刷新缓存与服务，不删除个人文档）"
        }
    }

    public var isPermanent: Bool {
        self == .permanent
    }
}

public struct DestructiveConfirmationRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let title: String
    public let subtitle: String
    public let commandDisplay: String
    public let arguments: [String]
    public let estimatedBytes: Int64?
    public let estimatedDisplay: String
    public let categories: [String]
    public let deletionBehavior: DeletionBehavior
    public let confirmButtonLabel: String
    public let warningNote: String?
    public let adminAuthorizedCount: Int
    public let largestItemsPreview: [String]
    public let cautionItemCount: Int
    public let allowPermanentModeToggle: Bool
    public let permanentModeConfirmLabel: String?
    public let permanentModeCommandDisplay: String?
    public let permanentModeWarningNote: String?

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        commandDisplay: String,
        arguments: [String],
        estimatedBytes: Int64?,
        estimatedDisplay: String,
        categories: [String],
        deletionBehavior: DeletionBehavior,
        confirmButtonLabel: String,
        warningNote: String? = nil,
        adminAuthorizedCount: Int = 0,
        largestItemsPreview: [String] = [],
        cautionItemCount: Int = 0,
        allowPermanentModeToggle: Bool = false,
        permanentModeConfirmLabel: String? = nil,
        permanentModeCommandDisplay: String? = nil,
        permanentModeWarningNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.commandDisplay = commandDisplay
        self.arguments = arguments
        self.estimatedBytes = estimatedBytes
        self.estimatedDisplay = estimatedDisplay
        self.categories = categories
        self.deletionBehavior = deletionBehavior
        self.confirmButtonLabel = confirmButtonLabel
        self.warningNote = warningNote
        self.adminAuthorizedCount = max(0, adminAuthorizedCount)
        self.largestItemsPreview = largestItemsPreview
        self.cautionItemCount = max(0, cautionItemCount)
        self.allowPermanentModeToggle = allowPermanentModeToggle
        self.permanentModeConfirmLabel = permanentModeConfirmLabel
        self.permanentModeCommandDisplay = permanentModeCommandDisplay
        self.permanentModeWarningNote = permanentModeWarningNote
    }

    public var adminAuthorizationNotice: String? {
        guard adminAuthorizedCount > 0 else { return nil }
        return "其中 \(adminAuthorizedCount) 项需要管理员授权，确认后系统会弹出密码输入框（MoleGUI 不会读取或保存你的密码）。"
    }
}
