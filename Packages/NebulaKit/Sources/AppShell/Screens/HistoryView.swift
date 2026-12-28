#if os(iOS)
import AgentCore
import AgentMemory
import DesignSystem
import SwiftUI

struct HistoryView: View {
    private enum Section: Hashable { case tasks, conversations, workflows }
    @Environment(AppModel.self) private var app
    @Environment(\.strings) private var t
    @State private var section = Section.tasks

    var body: some View {
        NavigationStack {
            Group {
                switch section {
                case .tasks: tasks
                case .conversations: conversations
                case .workflows: WorkflowsView()
                }
            }
            .safeAreaInset(edge: .top) {
                Picker(t("tab.tasks"), selection: $section) {
                    Text(t("history.tasks")).tag(Section.tasks)
                    Text(t("history.conversations")).tag(Section.conversations)
                    Text(t("history.workflows")).tag(Section.workflows)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Space.l)
                .padding(.bottom, Space.s)
            }
            .nebulaBackground()
            .navigationTitle(t("tab.tasks"))
        }
    }

    @ViewBuilder private var tasks: some View {
        if app.session.tasks.isEmpty {
            ScrollView { EmptyNote(symbol: "checklist", title: t("history.tasks.empty"), message: t("history.tasks.empty.text")) }
        } else {
            List {
                ForEach(app.session.tasks) { task in
                    TaskRow(task: task)
                        .swipeActions { Button(t("delete"), role: .destructive) { Task { await app.session.deleteTask(task.id) } } }
                }
                .plainRow()
            }
            .plainList()
        }
    }

    @ViewBuilder private var conversations: some View {
        if app.session.history.isEmpty {
            ScrollView { EmptyNote(symbol: "bubble.left.and.text.bubble.right", title: t("history.conversations.empty"), message: t("history.conversations.empty.text")) }
        } else {
            List {
                ForEach(app.session.history) { conversation in
                    Button {
                        app.session.open(conversation)
                        app.selectedTab = .agent
                    } label: {
                        Card(padding: Space.m) {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Text(conversation.title).font(.nebulaCallout).foregroundStyle(Palette.ink).lineLimit(4)
                                Text(conversation.updatedAt.formatted(.relative(presentation: .named).locale(t.locale))).font(.nebulaCaption).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                    .swipeActions { Button(t("delete"), role: .destructive) { Task { await app.session.deleteConversation(conversation.id) } } }
                }
                .plainRow()
            }
            .plainList()
        }
    }
}

extension View {
    func plainRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 5, leading: Space.l, bottom: 5, trailing: Space.l))
    }

    func plainList() -> some View { listStyle(.plain).scrollContentBackground(.hidden) }
}
#endif
