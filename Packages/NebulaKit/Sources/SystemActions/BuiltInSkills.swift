#if os(iOS)
import ActionRegistry
import AgentCore
import AgentMemory
import AgentPlanner
import BrowserAgent
import Foundation
import ShortcutBridge
import VisionEngine

/// The skills that ship with the app. Each manifest is the upper limit of what its tools may do;
/// the registry refuses a skill whose code asks for more.
@MainActor
public enum BuiltInSkills {
    public static let calendar = SkillManifest(
        id: "calendar", version: 1,
        tools: [
            ToolID.calendarList, ToolID.calendarCreate, ToolID.calendarUpdate, ToolID.remindersList, ToolID.remindersCreate, ToolID.remindersUpdate,
            ToolID.remindersComplete,
        ], permissions: [.calendars, .reminders], maximumRisk: .reversible, usesNetwork: false)
    public static let people = SkillManifest(
        id: "people", version: 1, tools: [ToolID.contactsSearch, ToolID.messageCompose, ToolID.mailCompose, ToolID.phoneCall], permissions: [.contacts],
        maximumRisk: .externalCommunication, usesNetwork: false)
    public static let web = SkillManifest(
        id: "web", version: 1, tools: [ToolID.webSearch, ToolID.webOpen, ToolID.webExtract, ToolID.webFillForm, ToolID.webSubmitForm],
        permissions: [.network], maximumRisk: .sensitive, usesNetwork: true)
    public static let documents = SkillManifest(
        id: "documents", version: 1, tools: [ToolID.documentExtract, ToolID.reportSave, ToolID.filesList, ToolID.filesDelete], permissions: [],
        maximumRisk: .sensitive, usesNetwork: false)
    public static let knowledge = SkillManifest(
        id: "knowledge", version: 1,
        tools: [ToolID.textAnalyze, ToolID.textTranslate, ToolID.imageAnalyze, ToolID.imageCompare, ToolID.memorySearch], permissions: [],
        maximumRisk: .readOnly, usesNetwork: false)
    public static let device = SkillManifest(
        id: "device", version: 1, tools: [ToolID.clipboardRead, ToolID.clipboardWrite, ToolID.mapsNavigate, ToolID.appOpen, ToolID.shortcutsRun],
        permissions: [.clipboard], maximumRisk: .sensitive, usesNetwork: false)

    public struct Services {
        public let presenter: any ActionPresenting
        public let browser: BrowserWorkspace
        public let shortcuts: ShortcutBridge
        public let vision: VisionEngine
        public let generator: any TextGenerating
        public let memory: MemoryStore
        public let folder: ReportFolder

        public init(
            presenter: any ActionPresenting, browser: BrowserWorkspace, shortcuts: ShortcutBridge, vision: VisionEngine,
            generator: any TextGenerating, memory: MemoryStore, folder: ReportFolder
        ) {
            self.presenter = presenter
            self.browser = browser
            self.shortcuts = shortcuts
            self.vision = vision
            self.generator = generator
            self.memory = memory
            self.folder = folder
        }
    }

    public static func register(in registry: ToolRegistry, _ services: Services) async throws {
        let skills = [
            NativeSkill(manifest: calendar, tools: CalendarTools.make()),
            NativeSkill(manifest: people, tools: PeopleTools.make(presenter: services.presenter)),
            NativeSkill(manifest: web, tools: WebTools.make(browser: services.browser)),
            NativeSkill(
                manifest: documents, tools: DocumentTools.make(reader: DocumentReader(vision: services.vision), folder: services.folder)),
            NativeSkill(
                manifest: knowledge, tools: LanguageTools.make(generator: services.generator, vision: services.vision, memory: services.memory)),
            NativeSkill(manifest: device, tools: DeviceTools.make(presenter: services.presenter, shortcuts: services.shortcuts)),
        ]
        for skill in skills { try await registry.register(skill) }
    }
}
#endif
