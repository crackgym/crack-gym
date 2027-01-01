import Foundation

/// 서버 widget_feed가 보낸 내용과, 위젯에 적을 글 만들기. 안드로이드의 WidgetFeed.java와 같은 규칙
struct WidgetFeed {
    static let wd = ["월", "화", "수", "목", "금", "토", "일"]
    struct Lesson: Identifiable { let id, who, plan: String; let start, end: Date; let bonus: Bool }
    struct Task { let id, due, title, who: String; let items: [(name: String, sets: Int)] }
    struct Line { let text: String; let late: Bool }

    var member = true, lock = false, at = Date()
    var lessons: [Lesson] = [], tasks: [Task] = [], low: [(who: String, left: Int)] = []
    var pack: (total: Int, used: Int, exp: String, ends: [Date])?

    init?(_ data: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let sch = o["sch"] as? [[String: Any]], let asg = o["asg"] as? [[String: Any]] else { return nil }
        func s(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "" }
        func n(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        func t(_ v: Any?) -> Date { Date(timeIntervalSince1970: ((v as? NSNumber)?.doubleValue ?? 0) / 1000) }
        member = s(o, "role") == "member"; lock = o["lock"] as? Bool ?? false; at = t(o["at"])
        lessons = sch.map { let b = t($0["s"]); return Lesson(id: s($0, "id"), who: s($0, "who"), plan: s($0, "plan"), start: b, end: b.addingTimeInterval(Double(n($0["m"])) * 60), bonus: s($0, "k") == "bonus") }
        tasks = asg.map { Task(id: s($0, "id"), due: s($0, "due"), title: s($0, "title"), who: s($0, "who"), items: ($0["items"] as? [[String: Any]] ?? []).map { (s($0, "n"), n($0["c"])) }) }
        low = (o["low"] as? [[String: Any]] ?? []).map { (s($0, "who"), n($0["left"])) }
        if let p = o["pk"] as? [String: Any] { pack = (n(p["total"]), n(p["used"]), s(p, "exp"), (p["ends"] as? [Any] ?? []).map { t($0) }) }
    }

    // ── 날짜 ──
    static var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }
    static func day(_ d: Date, _ plus: Int = 0) -> Date { cal.date(byAdding: .day, value: plus, to: cal.startOfDay(for: d))! }
    static func iso(_ d: Date) -> String { let c = cal.dateComponents([.year, .month, .day], from: d); return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!) }
    static func weekday(_ d: Date) -> Int { (cal.component(.weekday, from: d) + 5) % 7 }   // 월요일이 0
    static func hm(_ d: Date) -> String { let c = cal.dateComponents([.hour, .minute], from: d); return String(format: "%02d:%02d", c.hour!, c.minute!) }
    static func dom(_ d: Date) -> Int { cal.component(.day, from: d) }
    static func month(_ d: Date) -> Int { cal.component(.month, from: d) }
    static func md(_ d: Date) -> String { "\(month(d)).\(dom(d))" }
    static func md(iso s: String) -> String { let p = s.split(separator: "-").compactMap { Int($0) }; return p.count == 3 ? "\(p[1]).\(p[2])" : s }
    static func dayLabel(_ d: Date, _ now: Date) -> String {
        if iso(d) == iso(now) { return "오늘" }
        if iso(d) == iso(day(now, 1)) { return "내일" }
        return md(d) + " " + wd[weekday(d)]
    }

    // ── 내용 ──
    func on(_ d: Date) -> [Lesson] { let k = Self.iso(d); return lessons.filter { Self.iso($0.start) == k } }
    func next(_ now: Date) -> Lesson? { lessons.first { $0.end > now } }
    func tasksOn(_ d: Date) -> Int { let k = Self.iso(d); return tasks.filter { $0.due == k }.count }
    func name(_ l: Lesson) -> String { member ? (l.bonus ? "보강 · " : "수업 · ") + l.who : l.who + (l.bonus ? " · 보강" : "") }
    /// 좁은 주간 칸에 넣을 이름
    static func shortName(_ who: String) -> String { who.hasSuffix(" 강사") ? String(who.dropLast(3)) : who }
    static func until(_ l: Lesson, _ now: Date) -> String {
        let d = l.start.timeIntervalSince(now)
        if d <= 0 { return "지금 수업 중" }
        if d < 3600 { return "곧 시작해요" }
        if d < 86400 { return "약 \(Int((d / 3600).rounded()))시간 뒤" }
        return "\(cal.dateComponents([.day], from: day(now), to: day(l.start)).day!)일 뒤"
    }
    /// 오늘까지 해야 하는 과제. 회원은 운동마다, 강사는 회원마다 한 줄
    func todo(_ now: Date) -> [Line] {
        let today = Self.iso(now)
        return tasks.filter { $0.due <= today }.flatMap { t -> [Line] in
            let late = t.due < today
            if !member { return [Line(text: t.who + (t.title.isEmpty ? "" : " · " + t.title), late: late)] }
            if t.items.isEmpty { return [Line(text: t.title.isEmpty ? "운동 과제" : t.title, late: late)] }
            return t.items.map { Line(text: $0.name + ($0.sets > 0 ? " \($0.sets)세트" : ""), late: late) }
        }
    }
    func nextTask(_ now: Date) -> Task? { let k = Self.iso(now); return tasks.first { $0.due > k } }
    func onlyTodo(_ now: Date) -> String? { let k = Self.iso(now), l = tasks.filter { $0.due <= k }; return l.count == 1 ? l[0].id : nil }
    /// 진행 중인 수업의 전체와 남은 횟수. 없으면 nil
    func left(_ now: Date) -> (total: Int, left: Int, exp: String)? {
        guard let p = pack, p.exp >= Self.iso(now) else { return nil }
        let l = p.total - min(p.total, p.used + p.ends.filter { $0 <= now }.count)
        return l > 0 ? (p.total, l, p.exp) : nil
    }
    /// 화면이 바뀌는 시각들 (수업 시작·끝, 자정, 30분마다). 그 사이에는 다시 받지 않아도 맞게 보임
    func changes(_ now: Date) -> [Date] {
        let end = now.addingTimeInterval(24 * 3600)
        var s = Set((1...24).map { now.addingTimeInterval(Double($0) * 1800) }); s.insert(Self.day(now, 1))
        for l in lessons { for d in [l.start, l.end] where d > now && d < end { s.insert(d) } }
        return [now] + s.sorted()
    }
}
