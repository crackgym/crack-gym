// 위젯 글·화면 시험 (Mac에서만). 앱에는 들어가지 않음
// swiftc CrackWidgets/WidgetFeed.swift CrackWidgets/WidgetViews.swift CrackWidgetsPreview/main.swift -o /tmp/pv && /tmp/pv 그림폴더
import AppKit
import SwiftUI

widgetPreview = true
NSTimeZone.default = TimeZone(identifier: "Asia/Seoul")!
func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { WidgetFeed.cal.date(from: DateComponents(year: 2027, month: 1, day: d, hour: h, minute: m))! }
func ms(_ d: Date) -> Int { Int(d.timeIntervalSince1970 * 1000) }
let now = at(6, 11, 20), dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
func les(_ id: String, _ s: Date, _ who: String, _ k: String = "lesson", _ plan: String = "") -> [String: Any] { ["id": id, "s": ms(s), "m": 50, "k": k, "who": who, "plan": plan] }
func asg(_ id: String, _ due: String, _ who: String, _ items: [String]) -> [String: Any] { ["id": id, "due": due, "title": "하체", "who": who, "items": items.map { ["n": $0, "c": 3] as [String: Any] }] }
func feed(_ o: [String: Any]) -> WidgetFeed { var x: [String: Any] = ["role": "member", "at": ms(now), "lock": false, "sch": [], "asg": [], "pk": NSNull(), "low": []]; x.merge(o) { $1 }; return WidgetFeed(try! JSONSerialization.data(withJSONObject: x))! }
let member = feed(["sch": [les("a", at(4, 19), "박지훈 강사"), les("b", at(7, 19), "박지훈 강사", "lesson", "스쿼트, 런지, 데드리프트"), les("c", at(9, 10), "박지훈 강사", "bonus"), les("d", at(18, 19), "박지훈 강사")],
    "asg": [asg("h0", "2027-01-05", "", ["플랭크"]), asg("h1", "2027-01-06", "", ["스쿼트", "런지", "힙 쓰러스트"]), asg("h2", "2027-01-20", "", ["버피"])],
    "pk": ["total": 20, "used": 12, "exp": "2027-03-12", "ends": [ms(at(6, 11)), ms(at(7, 19, 50))]]])
var S: [[String: Any]] = []
let names = ["김민수", "이서연", "최유진", "정하늘", "한도윤", "오지우"], hours = [9, 11, 14, 16, 19, 20]
for d in 1...30 { for i in 0..<6 where ((d + i) % 3 == 0 || d == 6) && d % 7 != 3 { S.append(les("s\(d)\(i)", at(d, hours[i]), names[i], i == 3 ? "bonus" : "lesson", i == 1 ? "벤치프레스" : "")) } }
let trainer = feed(["role": "trainer", "sch": S, "asg": [asg("h1", "2027-01-05", "김민수", []), asg("h2", "2027-01-06", "이서연", [])], "low": [["who": "최유진", "left": 1], ["who": "정하늘", "left": 2]]])

var bad = 0
func ok(_ c: Bool, _ m: String) { print(c ? "✓" : "✗", m); if !c { bad += 1 } }
ok(WidgetFeed.dayLabel(at(7, 19), now) == "내일" && WidgetFeed.until(member.next(now)!, now) == "1일 뒤" && WidgetFeed.until(trainer.next(now)!, now) == "지금 수업 중", "다음 수업 글")
ok(member.todo(now).map { $0.text } == ["플랭크 3세트", "스쿼트 3세트", "런지 3세트", "힙 쓰러스트 3세트"] && member.todo(now)[0].late, "오늘 과제")
ok(member.left(now)! == (20, 7, "2027-03-12") && member.left(at(8, 0))!.left == 6 && member.left(at(31, 0).addingTimeInterval(86400 * 60)) == nil, "남은 횟수가 시간에 맞게 줄어듦")
ok(trainer.todo(now).map { $0.text } == ["김민수 · 하체", "이서연 · 하체"] && trainer.changes(now).contains(at(6, 11, 50)) && trainer.changes(now).contains(at(7, 0)), "강사 과제, 바뀌는 시각")
ok(WidgetFeed(Data("null".utf8)) == nil, "빈 답")

@MainActor func shot(_ name: String, _ k: WidgetKind, _ f: WidgetFeed?, _ w: CGFloat, _ h: CGFloat, mode: String = "day", pastel: Bool = false, signed: Bool = true, time: Bool = false) {
    let s = WidgetScreen(kind: k, mode: mode, feed: f, signed: signed, pastel: pastel, now: now, weekTime: time)
    let r = ImageRenderer(content: s.padding(14).frame(width: w, height: h).background(s.c.bg).clipShape(RoundedRectangle(cornerRadius: 22))); r.scale = 2
    guard let t = r.nsImage?.tiffRepresentation, let b = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) else { ok(false, name); return }
    try! b.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
}
MainActor.assumeIsolated {
    let a: CGFloat = 158, W: CGFloat = 338, H: CGFloat = 354
    shot("m-next", .next, member, a, a); shot("m-tasks", .tasks, member, a, a); shot("m-left", .left, member, a, a)
    shot("m-day", .calendar, member, W, a); shot("m-month", .calendar, member, W, H, mode: "month", pastel: true); shot("m-week", .calendar, member, W, a, mode: "week")
    shot("t-next", .next, trainer, a, a, pastel: true); shot("t-tasks", .tasks, trainer, a, a, pastel: true); shot("t-left", .left, trainer, a, a, pastel: true)
    shot("t-day", .calendar, trainer, W, a); shot("t-day-big", .calendar, trainer, W, H); shot("t-week", .calendar, trainer, W, a, mode: "week", pastel: true); shot("t-week-big", .calendar, trainer, W, H, mode: "week"); shot("t-week-time", .calendar, trainer, W, a, mode: "week", time: true)
    shot("t-month", .calendar, trainer, W, a, mode: "month"); shot("t-month-big", .calendar, trainer, W, H, mode: "month")
    shot("x-out", .next, nil, a, a, signed: false); shot("x-small", .next, member, 141, 141)
}
exit(bad == 0 ? 0 : 1)
