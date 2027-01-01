import SwiftUI

/// 위젯 화면. 색은 앱의 다크·파스텔 모드와 같음. WidgetKit을 쓰지 않아 미리보기 그림(CrackWidgetsPreview)에서도 그대로 그림
enum WidgetKind { case calendar, next, tasks, left }

struct WidgetColors {
    let bg, ink, muted, accent, onAccent, soft, track, warn: Color
    static func hex(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    static let dark = WidgetColors(bg: hex(0x161A1D), ink: hex(0xF2EEE4), muted: hex(0x9A968C), accent: hex(0xD4AF5F), onAccent: hex(0x161A1D), soft: hex(0xD4AF5F).opacity(0.2), track: hex(0x3A3F43), warn: hex(0xF08A76))
    static let pastel = WidgetColors(bg: .white, ink: hex(0x2D2A3A), muted: hex(0x6A657C), accent: hex(0x6A59AE), onAccent: .white, soft: hex(0xF0EBFC), track: hex(0xE6E1F2), warn: hex(0xB3402F))
}

/// 누르면 앱의 그 날짜·일정으로. 미리보기 그림은 Link를 그리지 못해 내용만 그림
struct Tap<V: View>: View {
    let url: URL; @ViewBuilder let content: () -> V
    var body: some View { if widgetPreview { content() } else { Link(destination: url, label: content) } }
}
var widgetPreview = false

struct WidgetScreen: View {
    let kind: WidgetKind, mode: String, feed: WidgetFeed?, signed: Bool, pastel: Bool, now: Date
    var weekTime = false // 주간에 이름 대신 시간
    typealias F = WidgetFeed
    var c: WidgetColors { pastel ? .pastel : .dark }

    static func url(_ s: String) -> URL { URL(string: "crackgym://" + s) ?? URL(string: "crackgym://cal")! }
    static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
    /// 위젯 전체를 눌렀을 때 열 곳
    var link: URL {
        switch kind {
        case .calendar: return Self.url("cal?view=" + mode)
        case .next: return Self.url(feed?.next(now).map { "cal?id=" + Self.q($0.id) } ?? "cal")
        case .tasks: return Self.url(feed?.onlyTodo(now).map { "assign?id=" + Self.q($0) } ?? "assign")
        case .left: return Self.url("left")
        }
    }
    var notice: String? { !signed ? "앱을 열어 로그인하면 여기에 보여요" : feed == nil ? "앱을 한 번 열어 주세요" : feed!.lock ? "앱을 열어 확인해 주세요" : nil }
    var title: String {
        let f = notice == nil ? feed : nil, tr = f.map { !$0.member } ?? false
        switch kind {
        case .next: return "다음 수업"
        case .tasks: let n = f?.todo(now).count ?? 0; return (tr ? "회원 과제" : "오늘 과제") + (n > 0 ? " \(n)개" : "")
        case .left: return tr ? "곧 끝나는 회원" + (f!.low.isEmpty ? "" : " \(f!.low.count)명") : "남은 수업"
        case .calendar:
            let k = F.weekday(now)
            return mode == "week" ? F.md(F.day(now, -k)) + "–" + F.md(F.day(now, 6 - k)) : mode == "month" ? "\(F.month(now))월" : F.md(now) + " " + F.wd[k]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .bold)).foregroundColor(kind == .calendar ? c.ink : c.muted)
                Spacer(minLength: 0)
                if let f = feed, now.timeIntervalSince(f.at) > 7200 { Text(F.md(f.at) + " " + F.hm(f.at) + " 기준").font(.system(size: 10)).foregroundColor(c.muted) } // 오래 새로고침하지 못함
            }.lineLimit(1).minimumScaleFactor(0.8).frame(height: 20)
            if let s = notice { note(s) } else if let f = feed {
                GeometryReader { g in
                    VStack(alignment: .leading, spacing: 0) {
                        switch kind {
                        case .next: next(f, g.size.height)
                        case .tasks: tasks(f, g.size.height)
                        case .left: left(f, g.size.height)
                        case .calendar: if mode == "week" { week(f, g.size.height) } else if mode == "month" { month(f, g.size.height) } else { day(f, Int((g.size.height - 2) / 25)) }
                        }
                    }.frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                }.privacySensitive() // 잠긴 화면에서는 가려질 수 있게
            }
            if notice != nil { Spacer(minLength: 0) }
        }.environment(\.colorScheme, pastel ? .light : .dark)
    }

    // ── 조각 ──
    func note(_ s: String) -> some View { Text(s).font(.system(size: 14)).foregroundColor(c.ink).lineLimit(3).padding(.top, 8) }
    func line(_ s: String, _ color: Color, size: CGFloat = 13) -> some View { Text(s).font(.system(size: size)).foregroundColor(color).lineLimit(1).frame(height: 22) }
    func big(_ s: String) -> some View { Text(s).font(.system(size: 21, weight: .bold)).foregroundColor(c.ink).lineLimit(1).minimumScaleFactor(0.7).frame(height: 32) }
    func chip(_ s: String, _ color: Color) -> some View { Text(s).font(.system(size: 11)).monospacedDigit().foregroundColor(color).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity).frame(height: 17) }

    @ViewBuilder func next(_ f: F, _ h: CGFloat) -> some View {
        if let l = f.next(now) {
            big(F.dayLabel(l.start, now) + " " + F.hm(l.start))
            line(f.name(l), c.ink)
            line(F.until(l, now), l.start <= now ? c.accent : c.muted)
            if !l.plan.isEmpty && h >= 98 { line(l.plan, c.muted) }
        } else { note("잡힌 수업이 없어요") }
    }
    @ViewBuilder func tasks(_ f: F, _ h: CGFloat) -> some View {
        let L = f.todo(now), n = max(1, Int(h / 24)), show = L.count > n ? max(1, n - 1) : L.count
        if L.isEmpty {
            note("오늘 과제가 없어요")
            if let t = f.nextTask(now) { line("다음 과제 " + F.md(iso: t.due), c.muted).padding(.top, 4) }
        }
        ForEach(0..<show, id: \.self) { i in
            HStack(spacing: 6) {
                Circle().stroke(c.accent, lineWidth: 1.2).frame(width: 9, height: 9)
                Text(L[i].text).font(.system(size: 14)).foregroundColor(c.ink).lineLimit(1)
                Spacer(minLength: 0)
                if L[i].late { Text("지남").font(.system(size: 11)).foregroundColor(c.warn) }
            }.padding(.leading, 1).frame(height: 24)
        }
        if show < L.count { line("외 \(L.count - show)개", c.muted) }
    }
    @ViewBuilder func left(_ f: F, _ h: CGFloat) -> some View {
        if !f.member {
            let n = max(1, Int(h / 22)), show = f.low.count > n ? max(1, n - 1) : f.low.count
            if f.low.isEmpty { note("곧 끝나는 회원이 없어요") }
            ForEach(0..<show, id: \.self) { i in line("\(f.low[i].who) · \(f.low[i].left)회 남음", c.ink) }
            if show < f.low.count { line("외 \(f.low.count - show)명", c.muted) }
        } else if let p = f.left(now) {
            big("\(p.left)회 남음")
            GeometryReader { g in
                ZStack(alignment: .leading) { Capsule().fill(c.track); Capsule().fill(c.accent).frame(width: g.size.width * CGFloat(p.left) / CGFloat(max(1, p.total))) }
            }.frame(height: 6).padding(.vertical, 5)
            line("전체 \(p.total)회 · \(F.md(iso: p.exp))까지", c.muted)
        } else { note("진행 중인 수업이 없어요") }
    }
    @ViewBuilder func day(_ f: F, _ rows: Int) -> some View {
        let L = f.on(now), t = f.tasksOn(now), n = max(1, t > 0 ? rows - 1 : rows)
        let from = min(max(0, L.count - n), L.filter { $0.end <= now }.count)   // 칸이 모자라면 끝난 수업부터 뺌
        let rest = L.count - from, show = rest > n ? max(1, n - 1) : rest
        if L.isEmpty {
            note("오늘 일정이 없어요")
            if let x = f.next(now) { line("다음 " + F.dayLabel(x.start, now) + " " + F.hm(x.start) + " " + f.name(x), c.muted).padding(.top, 4) }
        }
        ForEach(L[from..<(from + show)]) { l in
            let done = l.end <= now, live = !done && l.start <= now
            Tap(url: Self.url("cal?id=" + Self.q(l.id))) {
                HStack(spacing: 0) {
                    Text(F.hm(l.start)).font(.system(size: 13)).monospacedDigit().foregroundColor(live ? c.accent : c.muted).frame(width: 46, alignment: .leading)
                    Text(f.name(l) + (live ? " · 지금" : "")).font(.system(size: 14)).strikethrough(done).foregroundColor(live ? c.accent : done ? c.muted : c.ink)
                    Spacer(minLength: 0)
                }.lineLimit(1).frame(height: 25)
            }
        }
        if show < rest { line("외 \(rest - show)개", c.muted) }
        if t > 0 { line("오늘 과제 \(t)개", c.muted) }
    }
    func week(_ f: F, _ h: CGFloat) -> some View {
        let k0 = F.weekday(now), n = max(1, Int((h - 38) / 17))
        return HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { k in
                let d = F.day(now, k - k0), L = f.on(d), show = L.count > n ? n - 1 : L.count
                Tap(url: Self.url("cal?date=" + F.iso(d))) {
                    VStack(spacing: 0) {
                        chip(F.wd[k], k == k0 ? c.ink : c.muted); chip("\(F.dom(d))", k == k0 ? c.ink : c.muted)
                        ForEach(0..<show, id: \.self) { i in chip(weekTime ? F.hm(L[i].start) : F.shortName(L[i].who), L[i].end <= now ? c.muted : c.accent) }
                        if show < L.count { chip(show == 0 ? "\(L.count)개" : "+\(L.count - show)", c.muted) }
                        Spacer(minLength: 0)
                    }.padding(.top, 2).background(RoundedRectangle(cornerRadius: 8).fill(k == k0 ? c.soft : .clear))
                }
            }
        }.padding(.top, 2)
    }
    @ViewBuilder func month(_ f: F, _ h: CGFloat) -> some View {
        let first = F.cal.date(from: F.cal.dateComponents([.year, .month], from: now))!, lead = F.weekday(first)
        let days = F.cal.range(of: .day, in: .month, for: first)!.count, weeks = (lead + days + 6) / 7, list = h >= 260
        let ch = (h - 16 - (list ? 78 : 0)) / CGFloat(weeks), dots = ch >= 24
        HStack(spacing: 0) { ForEach(0..<7, id: \.self) { k in chip(F.wd[k], c.muted).frame(height: 16) } }
        ForEach(0..<weeks, id: \.self) { r in
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { k in
                    let n = r * 7 + k - lead + 1
                    if n < 1 || n > days { Color.clear } else {
                        let d = F.day(first, n - 1), les = !f.on(d).isEmpty, task = f.tasksOn(d) > 0, today = F.iso(d) == F.iso(now)
                        Tap(url: Self.url("cal?date=" + F.iso(d))) {
                            VStack(spacing: 2) { // 낮은 위젯에서는 점 대신 숫자 색으로
                                Text("\(n)").font(.system(size: dots ? 12 : 11, weight: !dots && les ? .bold : .regular)).foregroundColor(!dots && les ? c.accent : today ? c.ink : c.muted)
                                if dots { Circle().fill(les ? c.accent : task ? c.muted : .clear).frame(width: 4, height: 4) }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(RoundedRectangle(cornerRadius: 6).fill(today ? c.soft : .clear))
                        }
                    }
                }
            }.frame(height: ch)
        }
        if list { Spacer(minLength: 0); day(f, 3) }
    }
}
