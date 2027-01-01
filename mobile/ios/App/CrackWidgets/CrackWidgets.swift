import AppIntents
import SwiftUI
import WidgetKit

// 홈 화면 위젯 네 가지: 캘린더(일간·주간·월간 고르기), 다음 수업, 오늘 과제, 남은 수업. 로그인한 사람(회원·강사)에 따라 내용이 바뀜
struct WidgetConfig {
    static let group = "group.com.crackgym.app"
    static var box: UserDefaults? { UserDefaults(suiteName: group) }
    let url, key, token: String, pastel, weekTime: Bool
    init?() {
        guard let d = Self.box?.dictionary(forKey: "config") as? [String: String], let u = d["url"], let k = d["key"], let t = d["token"] else { return nil }
        url = u; key = k; token = t; pastel = d["theme"] == "pastel"; weekTime = d["week"] == "time"
    }
    static var saved: WidgetFeed? { box?.data(forKey: "feed").flatMap { WidgetFeed($0) } }
    /// 서버에서 새로 받음. 인터넷이 안 되면 가지고 있던 내용을 그대로 씀
    func fetch() async -> WidgetFeed? {
        guard let u = URL(string: url + "/rest/v1/rpc/widget_feed") else { return Self.saved }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8); r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.setValue(key, forHTTPHeaderField: "apikey"); r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["tok": token])
        guard let (data, res) = try? await URLSession.shared.data(for: r), (res as? HTTPURLResponse)?.statusCode == 200 else { return Self.saved }
        guard WidgetConfig()?.token == token else { return nil }   // 받는 사이 로그아웃·계정 바뀜
        if String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "null" { Self.box?.removeObject(forKey: "feed"); Self.box?.removeObject(forKey: "config"); return nil }
        guard let f = WidgetFeed(data) else { return Self.saved }
        Self.box?.set(data, forKey: "feed"); return f
    }
}

struct FeedEntry: TimelineEntry { let date: Date; let feed: WidgetFeed?; let signed, pastel: Bool; var mode = "day" }

func loadTimeline(mode: String = "day") async -> Timeline<FeedEntry> {
    let now = Date(), feed = await WidgetConfig()?.fetch(), cf = WidgetConfig()
    let list = (feed?.changes(now) ?? [now]).map { FeedEntry(date: $0, feed: feed, signed: cf != nil, pastel: cf?.pastel ?? false, mode: mode) }
    return Timeline(entries: list, policy: cf == nil ? .never : .after(now.addingTimeInterval(1800)))
}
/// 위젯 고르는 화면에 보일 예시
func sampleEntry(mode: String = "day") -> FeedEntry {
    let now = Date(), day = WidgetFeed.day(now), ms = { (h: Double) in Int((day.timeIntervalSince1970 + h * 3600) * 1000) }
    let o: [String: Any] = ["role": "member", "at": Int(now.timeIntervalSince1970 * 1000), "low": [],
        "sch": [["id": "1", "s": ms(23), "m": 50, "k": "lesson", "who": "박○○ 강사", "plan": ""], ["id": "2", "s": ms(67), "m": 50, "k": "lesson", "who": "박○○ 강사", "plan": ""]],
        "asg": [["id": "3", "due": WidgetFeed.iso(now), "title": "", "who": "", "items": [["n": "스쿼트", "c": 4], ["n": "런지", "c": 3]]]],
        "pk": ["total": 20, "used": 13, "exp": WidgetFeed.iso(WidgetFeed.day(now, 60)), "ends": []]]
    return FeedEntry(date: now, feed: (try? JSONSerialization.data(withJSONObject: o)).flatMap { WidgetFeed($0) }, signed: true, pastel: WidgetConfig()?.pastel ?? false, mode: mode)
}
func snapshotEntry(_ preview: Bool, mode: String = "day") -> FeedEntry {
    guard !preview, let cf = WidgetConfig(), let f = WidgetConfig.saved else { return sampleEntry(mode: mode) }
    return FeedEntry(date: Date(), feed: f, signed: true, pastel: cf.pastel, mode: mode)
}

struct FeedProvider: TimelineProvider {
    func placeholder(in context: Context) -> FeedEntry { sampleEntry() }
    func getSnapshot(in context: Context, completion: @escaping (FeedEntry) -> Void) { completion(snapshotEntry(context.isPreview)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<FeedEntry>) -> Void) { Task { completion(await loadTimeline()) } }
}

enum CalendarMode: String, AppEnum {
    case day, week, month
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "보기" }
    static var caseDisplayRepresentations: [CalendarMode: DisplayRepresentation] { [.day: "일간", .week: "주간", .month: "월간"] }
}
struct CalendarIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource { "캘린더" }
    static var description: IntentDescription { "일간·주간·월간 중에서 골라요" }
    @Parameter(title: "보기", default: .day) var mode: CalendarMode
}
struct CalendarProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FeedEntry { sampleEntry() }
    func snapshot(for i: CalendarIntent, in context: Context) async -> FeedEntry { snapshotEntry(context.isPreview, mode: i.mode.rawValue) }
    func timeline(for i: CalendarIntent, in context: Context) async -> Timeline<FeedEntry> { await loadTimeline(mode: i.mode.rawValue) }
}

func screen(_ kind: WidgetKind, _ e: FeedEntry) -> some View {
    let s = WidgetScreen(kind: kind, mode: e.mode, feed: e.feed, signed: e.signed, pastel: e.pastel, now: e.date, weekTime: WidgetConfig()?.weekTime ?? false)
    return s.padding(14).widgetURL(s.link).containerBackground(s.c.bg, for: .widget)
}
struct CalendarWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "cal", intent: CalendarIntent.self, provider: CalendarProvider()) { screen(.calendar, $0) }
            .configurationDisplayName("캘린더").description("내 일정을 봐요. 위젯을 길게 눌러 일간·주간·월간을 바꿀 수 있어요.").supportedFamilies([.systemMedium, .systemLarge]).contentMarginsDisabled()
    }
}
struct NextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "next", provider: FeedProvider()) { screen(.next, $0) }
            .configurationDisplayName("다음 수업").description("다음 수업 시간을 봐요.").supportedFamilies([.systemSmall, .systemMedium]).contentMarginsDisabled()
    }
}
struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "tasks", provider: FeedProvider()) { screen(.tasks, $0) }
            .configurationDisplayName("오늘 과제").description("오늘까지 할 과제를 봐요.").supportedFamilies([.systemSmall, .systemMedium, .systemLarge]).contentMarginsDisabled()
    }
}
struct LeftWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "left", provider: FeedProvider()) { screen(.left, $0) }
            .configurationDisplayName("남은 수업").description("남은 수업 횟수를 봐요.").supportedFamilies([.systemSmall, .systemMedium]).contentMarginsDisabled()
    }
}
@main
struct CrackWidgetBundle: WidgetBundle {
    var body: some Widget { CalendarWidget(); NextWidget(); TasksWidget(); LeftWidget() }
}
