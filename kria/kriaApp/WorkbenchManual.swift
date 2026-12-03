import AppKit
import SwiftUI

@MainActor
enum WorkbenchManualWindow {
    private static let controller: NSWindowController = {
        let window = NSWindow(contentViewController: NSHostingController(rootView: WorkbenchManualView()))
        window.title = "Kria \(WorkbenchManualView.title)"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 680, height: 440)
        window.setContentSize(NSSize(width: 840, height: 600))
        window.center()
        return NSWindowController(window: window)
    }()

    @discardableResult
    static func show() -> NSWindow? {
        guard let window = controller.window else { return nil }
        if window.isMiniaturized { window.deminiaturize(nil) }
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        return window
    }
}

struct WorkbenchManualView: View {
    static let title = "操作手册"

    @AppStorage(WorkbenchTheme.storageKey) private var theme = WorkbenchTheme.none
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var selectedChapter = WorkbenchManualChapter.ID.start
    @FocusState private var searchFocused: Bool

    private var accent: Color { WorkbenchAccent.customs.color(in: colorScheme) }

    var body: some View {
        let chapters = WorkbenchManualChapter.matching(query)
        let activeChapter = chapters.first(where: { $0.id == selectedChapter }) ?? chapters.first
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar(chapters, activeID: activeChapter?.id)
                Divider()
                if let activeChapter {
                    article(activeChapter).id(activeChapter.id)
                } else {
                    ContentUnavailableView("没有匹配的章节", systemImage: "magnifyingglass",
                                           description: Text("试试“证书”“Pretty”“响铃”或“桌宠”。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 680, minHeight: 440)
        .background(WorkbenchSurface(theme: theme))
        .tint(accent)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "book.closed")
                .font(.title2.weight(.semibold))
                .foregroundStyle(accent)
                .frame(width: 42, height: 42)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(Self.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("Kria 工作台 · 快速上手与常见问题")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
    }

    private func sidebar(_ chapters: [WorkbenchManualChapter], activeID: WorkbenchManualChapter.ID?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("搜索手册", text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("搜索操作手册")
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索")
                    .help("清除搜索")
                }
            }
            .padding(8)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            Text("目录").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(chapters) { chapter in
                        let isSelected = chapter.id == activeID
                        Button { selectedChapter = chapter.id } label: {
                            Label(chapter.title, systemImage: chapter.symbol)
                                .font(.callout.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? accent : .primary)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(isSelected ? accent.opacity(0.13) : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 196)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    private func article(_ chapter: WorkbenchManualChapter) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(chapter.title, systemImage: chapter.symbol)
                        .font(.title.bold()).foregroundStyle(accent)
                        .accessibilityAddTraits(.isHeader)
                    Text(chapter.summary).foregroundStyle(.secondary)
                }
                ForEach(chapter.sections) { section in
                    VStack(alignment: .leading, spacing: 9) {
                        Text(section.title).font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(Array(section.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            Text(paragraph).font(.system(size: 14)).lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: 690, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

struct WorkbenchManualChapter: Identifiable {
    enum ID { case start, batch, customs, randomClock, strongReminder, appearance, troubleshooting }

    struct Section: Identifiable {
        let title: String
        let paragraphs: [String]
        var id: String { title }

        init(_ title: String, _ paragraphs: [String]) {
            self.title = title
            self.paragraphs = paragraphs
        }
    }

    let id: ID
    let title: String
    let symbol: String
    let summary: String
    let sections: [Section]

    static func matching(_ query: String) -> [Self] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return chapters }
        return chapters.filter { chapter in
            let text = ([chapter.title, chapter.summary] + chapter.sections.flatMap { [$0.title] + $0.paragraphs })
                .joined(separator: "\n")
            return terms.allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    static let chapters: [Self] = [
        .init(id: .start, title: "快速上手", symbol: "rectangle.grid.1x2",
              summary: "从工作台选择工具。用左侧目录按章节阅读，也可以直接搜索按钮名或遇到的问题。", sections: [
            .init("我该用哪个工具？", [
                "批量访问：主动发送一个 HTTP 请求，或按指定频率重复发送；适合验证接口与对比响应。",
                "抓包代理（海关）：观察浏览器或测试设备实际发出的请求，查看请求、响应及 Header 改写结果。",
                "随机闹钟：每隔一段随机时间提醒休息；强力提醒：为具体事项设置日期、时间或重复计划。"
            ]),
            .init("工作台、工具与调色盘", [
                "从对应卡片打开工具。批量访问和抓包代理各有独立窗口和 Dock 图标；两个提醒工具由工作台运行。",
                "右上角展开调色盘：黄色区块选背景，紫色区块显示或隐藏桌宠，绿色书本区块打开操作手册。"
            ])
        ]),
        .init(id: .batch, title: "批量访问", symbol: "bolt", summary: "导入或新建请求，先发送一次确认结果，再按需要批量执行。", sections: [
            .init("1. 创建与编辑请求", [
                "在工作台点击「打开工作区」。选择「导入 cURL」，粘贴一条请求并点击「导入请求」；也可以从顶栏点「新建请求」，或在空白页点「新建空白请求」。导入不会发出请求。",
                "在中间编辑方法、URL、Params、Headers 或 Body；右侧 cURL 会双向同步。可在左侧搜索请求，右键复制或删除；点击编辑区顶部名称可以重命名。",
                "cURL 只支持单条 HTTP/HTTPS 请求，不执行脚本，不支持把本地文件作为请求正文或表单附件。"
            ]),
            .init("2. 发送一次或批量执行", [
                "点「发送一次」检查结果。需要重复发送时，在地址栏下方设置每秒次数、时长和调度方式，再点「执行批量」。「脉冲」在每秒起始时调度；「每秒内随机」把请求分散到该秒内。",
                "单批最多计划 10,000 次；耗时较长时实际发送速率可能低于配置值。只向获授权的环境发请求，尤其留意可能反复写入或扣费的接口。「停止」不会撤销服务端已执行的操作。"
            ]),
            .init("3. 阅读和保留响应", [
                "在响应区查看状态、耗时、Body、Headers 或「批量记录」。点一条记录可回看该次响应；Pretty 用于阅读有效 JSON，Raw 显示未格式化内容。",
                "每次执行替换上一轮记录，已有结果时会提示确认。请求配置保存在本机，响应不随应用退出保存；请先复制要保留的内容，分享前移除 Cookie、令牌等敏感信息。"
            ])
        ]),
        .init(id: .customs, title: "抓包代理（海关）", symbol: "network", summary: "在你有权限的设备、网络和域名上，查看经过代理的调试流量。", sections: [
            .init("1. 启动代理并接入设备", [
                "在工作台点击「打开抓包」，再点「启动代理」。手动将客户端的 HTTP/HTTPS 代理指向底部所示地址和端口；工作台不会替你设置网络。",
                "本机使用 127.0.0.1。手机与 Mac 连接同一受信任网络，并确保「允许局域网设备连接」已开启（修改前先停止代理，修改后重启）。手机填写底部显示的 Mac 局域网地址和代理端口，不要填 127.0.0.1 或证书分享端口。"
            ]),
            .init("2. 查找请求与检查改写", [
                "左侧「结构视图」按域名、路径分组；右侧上方的「序列视图」按捕获顺序显示。选中请求后在「序列视图」下方看详情。没有结果时检查是否暂停录制，或试试「清除全部筛选」。",
                "从顶栏打开「改写规则」，编辑并「保存并应用」，再确认「改写」开关已开启；规则只影响后续请求。选中完整且成功结束的 HTTP 请求，可复制原始或改写后的 cURL。"
            ]),
            .init("3. HTTPS 与收尾", [
                "只看到 CONNECT 通常意味着还没有看到解密后的 HTTP 请求。点海关顶栏「连接指南」，按设备查看解密范围、CA 指纹与证书信任步骤。iPhone 安装描述文件和开启完全信任是两步。",
                "「暂停录制」不会停止转发或改写。结束后先恢复设备原来的代理设置，再停止服务和临时公钥分享；不再调试时按指南撤销不需要的证书信任。抓包记录仅存在内存，规则和配置会保留。"
            ])
        ]),
        .init(id: .randomClock, title: "随机闹钟", symbol: "alarm", summary: "在一个时间区间内随机提醒，适合间隔休息或活动。", sections: [
            .init("设置和开启", [
                "在卡片中填写最短与最长间隔，两者均为 1–120 分钟的整数，最短不能大于最长。默认 3–5 分钟。点「开启闹钟」后，可以看到下次提醒时间。",
                "运行时修改间隔，点「应用」或按回车。从下一轮开始使用新区间，已经排定的提醒不变。"
            ]),
            .init("处理提醒与停止", [
                "收到「休息一下」弹窗后，可点「关闭并开始下一轮」，也可以等 10 秒自动关闭。两种方式都会开始下一轮。",
                "点「关闭闹钟」会取消等待并结束正在显示的随机提醒。启用状态和间隔不会保留到下次启动，退出工作台后不再提醒。"
            ])
        ]),
        .init(id: .strongReminder, title: "强力提醒", symbol: "bell.badge", summary: "为具体事项安排到期时间；通知置顶显示，不会自动消失。", sections: [
            .init("1. 添加事项与日期", [
                "从卡片点「查看提醒」，再点「新提醒事项」或按 ⌘⇧N。填入标题，从该事项的「编辑提醒详情」设置备注、优先级或旗标。",
                "打开「在指定日期提醒」。没有另选时间时，当天 09:00 提醒；需要精确时刻时再打开「在指定时间提醒」。选好后点「保存并收起」。仅记事项时可以不设日期。"
            ]),
            .init("2. 重复与响铃", [
                "在日期设置的「重复」中选每天、每周、每月或每年。标记当前事项完成后，才会生成下一次待办。",
                "打开「持续响铃」后，到期弹窗会响铃，直到完成或延后。可以「稍后 5 分钟」或「标记已完成」；红叉会将全部到期事项延后 5 分钟，不是删除。"
            ]),
            .init("3. 管理已完成和错过的提醒", [
                "列表支持搜索。要查看历史，打开「列表选项」里的「显示已完成事项」；也可以右键删除不需要的事项。",
                "事项保存在本机。收起面板不影响提醒，但退出工作台或 Mac 休眠时不会响铃，恢复运行后会补提醒仍未处理的到期事项。"
            ])
        ]),
        .init(id: .appearance, title: "主题与桌宠", symbol: "paintpalette", summary: "调色盘控制工作台背景和桌宠，不改变工具设置。", sections: [
            .init("更换背景主题", [
                "展开右上角调色盘，点左侧黄色区块；从色条选一个颜色，或点最左侧「恢复默认背景」。选择会保存，强力提醒编辑面板也会跟随。"
            ]),
            .init("桌宠的鼠标操作", [
                "点调色盘右侧紫色区块显示或隐藏桌宠。单击桌宠身体可重播动画，双击唤醒工作台，按住身体拖动可移动位置。",
                "右键桌宠可切换皮肤、隐藏或退出工作台。透明区域会把点击交给后面的窗口；要操作桌宠请点击身体。"
            ])
        ]),
        .init(id: .troubleshooting, title: "常见问题", symbol: "questionmark.circle", summary: "从最常见的原因开始排查，避免重复发送或误改网络设置。", sections: [
            .init("为什么发不了请求？", [
                "看批量执行栏下方的错误提示，或点顶栏「显示 cURL」检查 URL、引号和参数。无效草稿会保留上次有效预览，但不会发送。如果超时，先确认目标地址、网络和服务是否可达。"
            ]),
            .init("为什么没抓到数据，或者手机突然不能联网？", [
                "检查代理已启动、正在录制、客户端确实使用了代理，且未被搜索或筛选隐藏。只有 CONNECT 时请查「连接指南」里的 HTTPS 解密与证书信任说明。",
                "如果停止代理后设备不能联网，检查设备是否仍指向已停止的代理，并恢复之前的网络设置。"
            ]),
            .init("为什么没有弹出提醒？", [
                "随机闹钟：确认卡片已开启，注意下次提醒时间。强力提醒：确认事项未完成、已设置日期，且未被延后。两者都需要工作台进程在运行。"
            ]),
            .init("为什么工具窗口打不开？", [
                "如果提示缺少组件，请重新安装完整的 Kria 工作台应用，不要单独移动包内的工具。工具已打开时，可通过各自的 Dock 图标切回。"
            ])
        ])
    ]
}
