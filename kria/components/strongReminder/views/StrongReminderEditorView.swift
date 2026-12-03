import SwiftUI

private enum StrongReminderSort: String, CaseIterable, Identifiable {
    case manual = "手动", date = "日期", priority = "优先级"
    var id: String { rawValue }
}

struct StrongReminderEditorView: View {
    @ObservedObject var store: StrongReminderStore
    @ObservedObject var detailsSession: StrongReminderDetailsSession
    var onClose: (() -> Void)?
    var onDetailsChanged: (() -> Void)?
    init(store: StrongReminderStore, detailsSession: StrongReminderDetailsSession? = nil,
         onClose: (() -> Void)? = nil, onDetailsChanged: (() -> Void)? = nil) {
        self.store = store
        self.detailsSession = detailsSession ?? StrongReminderDetailsSession(store: store)
        self.onClose = onClose
        self.onDetailsChanged = onDetailsChanged
    }
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(WorkbenchTheme.storageKey) private var theme = WorkbenchTheme.none
    @State private var search = ""
    @State private var showCompleted = false
    @State private var sort: StrongReminderSort = .manual
    @FocusState private var focusedID: UUID?

    private var visibleItems: [StrongReminderItem] {
        let items = store.items.filter {
            (showCompleted || !$0.isCompleted) &&
            (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) ||
             $0.notes.localizedCaseInsensitiveContains(search))
        }
        switch sort {
        case .manual: return items
        case .date:
            return items.sorted { ($0.dueDate() ?? .distantFuture) < ($1.dueDate() ?? .distantFuture) }
        case .priority:
            let priorities = StrongReminderPriority.allCases
            return items.sorted {
                (priorities.firstIndex(of: $0.priority) ?? 0) > (priorities.firstIndex(of: $1.priority) ?? 0)
            }
        }
    }

    var body: some View {
        let inlineDetails = detailsSession.selectedID != nil && detailsSession.usesInlineDetails
        HStack(spacing: 0) {
            listPane
                .frame(width: detailsSession.editorWidth)
                .frame(width: inlineDetails ? 0 : detailsSession.editorWidth, alignment: .leading)
                .clipped()
                .opacity(inlineDetails ? 0 : 1)
                .accessibilityHidden(inlineDetails)
                .allowsHitTesting(!inlineDetails)
            if detailsSession.selectedID != nil {
                StrongReminderDetailsView(item: $detailsSession.draft, entry: detailsSession.entry,
                                          onClose: detailsSession.close)
                    .frame(width: inlineDetails ? detailsSession.editorWidth : StrongReminderDetailsLayout.width)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(StrongReminderStyle.blue.opacity(0.18)).frame(width: 1)
                            .allowsHitTesting(false)
                    }
                    .id(detailsSession.selectedID)
            }
        }
        .overlayPreferenceValue(StrongReminderSourceAnchorsKey.self) { anchors in
            GeometryReader { geometry in
                if !inlineDetails, let id = detailsSession.selectedID,
                   let source = anchors.buttons[StrongReminderSource(id: id, entry: detailsSession.entry)] ??
                                anchors.buttons[StrongReminderSource(id: id, entry: nil)],
                   let list = anchors.list,
                   let y = StrongReminderDetailsLayout.pointerY(source: geometry[source],
                                                                visibleList: geometry[list],
                                                                height: geometry.size.height) {
                    // Draw over the seam, inside the row's trailing padding; never reserve a gap.
                    StrongReminderSourcePointer()
                        .fill(StrongReminderStyle.blue)
                        .frame(width: StrongReminderDetailsLayout.pointerWidth,
                               height: StrongReminderDetailsLayout.pointerHeight)
                        .position(x: detailsSession.editorWidth - StrongReminderDetailsLayout.pointerWidth / 2, y: y)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .background(WorkbenchSurface(theme: theme))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onChange(of: detailsSession.selectedID) { _, id in
            if id != nil { focusedID = nil }
            onDetailsChanged?()
        }
        .onChange(of: detailsSession.selectedID.map { store.item(id: $0) != nil }) { _, exists in
            if exists == false { detailsSession.close() }
        }
    }

    private var listPane: some View {
        VStack(spacing: 0) {
            header
            Divider().padding(.horizontal, 24)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if visibleItems.isEmpty {
                            emptyState.padding(.vertical, 60)
                        }
                        ForEach(visibleItems) { item in
                            StrongReminderRow(item: binding(for: item), focusedID: $focusedID,
                                              onComplete: { store.setCompleted(id: item.id, completed: !item.isCompleted) },
                                              onDelete: { store.delete(id: item.id) },
                                              isShowingDetails: detailsSession.selectedID == item.id,
                                              onDetails: { entry in detailsSession.select(item, entry: entry) })
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .onChange(of: focusedID) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
            }
            .transformAnchorPreference(key: StrongReminderSourceAnchorsKey.self, value: .bounds) { anchors, list in
                anchors.list = list
            }
            .background {
                LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.04 : 0.16),
                                        .white.opacity(colorScheme == .dark ? 0.02 : 0.08)],
                               startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
            }
            .disabled(store.persistenceError != nil)
            Divider().padding(.horizontal, 24)
            HStack {
                Button(action: addReminder) { Label("新提醒事项", systemImage: "plus.circle.fill") }
                    .buttonStyle(.borderedProminent)
                    .tint(StrongReminderStyle.blue)
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(store.persistenceError != nil)
                Spacer()
                Text("列表修改自动保存").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
            if let error = store.persistenceError {
                Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 24).padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1)
                .allowsHitTesting(false)
        }
        .tint(StrongReminderStyle.accent)
        .environment(\.controlActiveState, .active)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                StrongReminderIcon().frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("强力提醒").font(.system(size: 22, weight: .semibold))
                    Text("设置日期与时间，到点弹窗提醒")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(store.pendingCount)")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(StrongReminderStyle.accent)
                Menu {
                    Toggle("显示已完成事项", isOn: $showCompleted)
                    Picker("排序方式", selection: $sort) {
                        ForEach(StrongReminderSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .modifier(StrongReminderControlSurface(size: .icon))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("列表选项")
                .help("列表选项")
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 16))
                    }
                    .buttonStyle(StrongReminderButtonStyle(tone: .neutral, emphasis: .quiet, size: .icon))
                    .help("收起强力提醒侧栏，定时提醒继续运行")
                    .accessibilityLabel("收起强力提醒侧栏")
                    .keyboardShortcut(detailsSession.selectedID == nil ? KeyboardShortcut(.escape, modifiers: []) : nil)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索提醒事项", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(StrongReminderButtonStyle(tone: .neutral, emphasis: .quiet, size: .inline))
                        .help("清除搜索").accessibilityLabel("清除搜索")
                }
            }
            .padding(9).background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("\(store.items.filter(\.isCompleted).count) 项已完成")
                Button(showCompleted ? "隐藏" : "显示") { showCompleted.toggle() }
                    .buttonStyle(StrongReminderButtonStyle(tone: .green, size: .inline, isSelected: showCompleted))
                    .accessibilityLabel(showCompleted ? "隐藏已完成事项" : "显示已完成事项")
                Spacer()
                Label("运行中提醒", systemImage: "bell.badge").help("工作台退出或电脑休眠时不响铃，重新运行后补提醒。")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 18)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: search.isEmpty ? "checklist" : "magnifyingglass")
                .font(.system(size: 44, weight: .light)).foregroundStyle(StrongReminderStyle.accent.opacity(0.45))
            Text(search.isEmpty ? "把重要的事，记在这里" : "没有找到提醒事项")
                .font(.system(size: 17, weight: .medium))
            Text(search.isEmpty ? "添加事项，使用下方日期、时间按钮设置提醒。" : "试试其他关键词。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            if search.isEmpty {
                Button(action: addReminder) { Label("添加提醒事项", systemImage: "plus") }
                    .buttonStyle(.borderedProminent)
                    .tint(StrongReminderStyle.blue)
                    .disabled(store.persistenceError != nil)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func addReminder() {
        search = ""
        let id = store.add()
        DispatchQueue.main.async { focusedID = id }
    }

    private func binding(for item: StrongReminderItem) -> Binding<StrongReminderItem> {
        Binding(get: { store.item(id: item.id) ?? item }, set: { store.update($0) })
    }
}

private struct StrongReminderRow: View {
    @Binding var item: StrongReminderItem
    @FocusState.Binding var focusedID: UUID?
    var onComplete: () -> Void
    var onDelete: () -> Void
    var isShowingDetails: Bool
    var onDetails: (StrongReminderScheduleEntry?) -> Void
    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onComplete) {
                Image(systemName: item.isCompleted ? "checkmark" : "circle")
                    .font(.system(size: 17, weight: item.isCompleted ? .semibold : .regular))
            }
            .buttonStyle(StrongReminderButtonStyle(tone: .green, size: .icon, isSelected: item.isCompleted))
            .help(item.isCompleted ? "标记为未完成" : "完成提醒")
            .accessibilityLabel(item.isCompleted ? "标记为未完成" : "完成提醒")

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if item.priority != .none {
                        Text(item.priority.symbol).foregroundStyle(StrongReminderStyle.accent).fontWeight(.bold)
                    }
                    TextField("新提醒事项", text: $item.title, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 14))
                        .focused($focusedID, equals: item.id)
                        .strikethrough(item.isCompleted)
                        .foregroundStyle(item.isCompleted ? .secondary : .primary)
                        .onSubmit { focusedID = nil }
                    if item.isFlagged {
                        Image(systemName: "flag.fill").foregroundStyle(StrongReminderStyle.orange).font(.system(size: 12))
                    }
                }
                if !item.isCompleted || !item.notes.isEmpty {
                    TextField("添加备注", text: $item.notes, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(1...4)
                }
                if !item.isCompleted {
                    scheduleShortcuts
                }
                if item.hasDate {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        HStack(spacing: 5) {
                            Image(systemName: item.snoozedUntil == nil ? "calendar" : "clock.arrow.circlepath")
                            Text(dateLabel)
                            if item.repetition != .never {
                                Image(systemName: "repeat")
                                Text(item.repetition.title)
                            }
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(item.isDue(at: context.date) ? Color.red : StrongReminderStyle.accent)
                    }
                }
            }
            Spacer(minLength: 0)
            Button { onDetails(nil) } label: {
                Image(systemName: "info.circle").font(.system(size: 16))
            }
            .buttonStyle(StrongReminderButtonStyle(size: .icon, isSelected: isShowingDetails))
            .help("编辑提醒详情").accessibilityLabel("编辑提醒详情")
            .anchorPreference(key: StrongReminderSourceAnchorsKey.self, value: .bounds) {
                sourceAnchor($0, entry: nil)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        .background(hovered || focusedID == item.id ? .white.opacity(0.22) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) { Divider().padding(.leading, 40) }
        .onHover { hovered = $0 }
        .contextMenu {
            Button(item.isCompleted ? "标记为未完成" : "标记为已完成", action: onComplete)
            Button("编辑详情") { onDetails(nil) }
            Button(item.isFlagged ? "移除旗标" : "添加旗标") { item.isFlagged.toggle() }
            Divider()
            Button("删除提醒", role: .destructive, action: onDelete)
        }
    }

    private var scheduleShortcuts: some View {
        HStack(spacing: 8) {
            Button {
                onDetails(.date)
            } label: {
                Label(item.hasDate ? dayLabel : "设置日期", systemImage: "calendar")
            }
            .buttonStyle(StrongReminderButtonStyle(size: .compact))
            .accessibilityLabel("设置提醒日期")
            .anchorPreference(key: StrongReminderSourceAnchorsKey.self, value: .bounds) {
                sourceAnchor($0, entry: .date)
            }
            Button {
                onDetails(.time)
            } label: {
                Label(item.hasDate && item.hasTime ? item.date.formatted(.dateTime.hour().minute()) : "设置时间",
                      systemImage: "clock.fill")
            }
            .buttonStyle(StrongReminderButtonStyle(tone: .orange, size: .compact))
            .accessibilityLabel("设置提醒时间")
            .anchorPreference(key: StrongReminderSourceAnchorsKey.self, value: .bounds) {
                sourceAnchor($0, entry: .time)
            }
        }
        .controlSize(.small)
        .padding(.top, 4)
    }

    private func sourceAnchor(_ anchor: Anchor<CGRect>, entry: StrongReminderScheduleEntry?) -> StrongReminderSourceAnchors {
        StrongReminderSourceAnchors(buttons: [StrongReminderSource(id: item.id, entry: entry): anchor])
    }

    private var dayLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(item.date) { return "今天" }
        if calendar.isDateInTomorrow(item.date) { return "明天" }
        return item.date.formatted(.dateTime.year().month().day())
    }

    private var dateLabel: String {
        let date = item.snoozedUntil ?? item.date
        let day = date.formatted(.dateTime.year().month().day())
        if item.hasTime || item.snoozedUntil != nil {
            return day + " " + date.formatted(.dateTime.hour().minute())
        }
        return day
    }
}

private struct StrongReminderSource: Hashable {
    var id: UUID
    var entry: StrongReminderScheduleEntry?
}

private struct StrongReminderSourceAnchors {
    var buttons: [StrongReminderSource: Anchor<CGRect>] = [:]
    var list: Anchor<CGRect>?
}

private struct StrongReminderSourceAnchorsKey: PreferenceKey {
    static var defaultValue: StrongReminderSourceAnchors { StrongReminderSourceAnchors() }
    static func reduce(value: inout StrongReminderSourceAnchors, nextValue: () -> StrongReminderSourceAnchors) {
        let next = nextValue()
        value.buttons.merge(next.buttons, uniquingKeysWith: { _, new in new })
        if let list = next.list { value.list = list }
    }
}

struct StrongReminderSourcePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
