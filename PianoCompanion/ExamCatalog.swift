import Foundation

struct LessonVideo: Identifiable, Hashable {
    let label: String
    let bvid: String

    var id: String { bvid }
    var url: URL { URL(string: "https://www.bilibili.com/video/\(bvid)/")! }
}

struct ExamEntry: Identifiable {
    enum Group: String, CaseIterable {
        case a = "规定曲目 A 组"
        case b = "规定曲目 B 组"
        case choice = "自选曲目"
    }

    let grade: Int
    let group: Group
    let number: Int
    let title: String
    let referencePage: Int?

    var id: String { "ccm-\(grade)-\(group == .a ? "a" : group == .b ? "b" : "c")\(number)" }
    var credit: String { "中国音乐学院 · \(grade) 级 · \(group.rawValue)" }

    var referenceScore: (url: URL, label: String)? {
        if let referencePage, let url = URL(string: "https://www.qinpu123.com/qiyue/gangqin/\(referencePage).html") {
            return (url, "查看在线图片谱")
        }
        if id == "ccm-1-c3", let url = URL(string: "https://www.tan8.com/yuepu-84692.html") {
            return (url, "查看 2026 版谱页（VIP）")
        }
        return nil
    }

    /// 音乐树钢琴在 B 站的手把手教学。只收录标题或封面能对上这一首的视频。
    var lessonVideos: [LessonVideo] { ExamCatalog.lessonVideos(for: id) }

    static func bundledScore(for id: String, in bundle: Bundle = .main) -> URL? {
        if let url = bundle.url(forResource: id, withExtension: "musicxml", subdirectory: "ExamScores") {
            return url
        }
        return bundle.url(forResource: id, withExtension: "musicxml", subdirectory: "ExamScores/Transcribed")
    }

    func piece(imported: [Piece], in bundle: Bundle = .main) -> Piece? {
        if let local = imported.first(where: { $0.id == id }) { return local }
        guard Self.bundledScore(for: id, in: bundle) != nil else { return nil }
        return Piece(id: id, title: title, credit: credit, level: "\(grade) 级", style: .exam, bpm: nil, measureCount: 0)
    }
}

enum ExamCatalog {
    static let edition = "《钢琴》精品教材 · 2019 版 · 一级～十级"

    // Matches the title order below: A, B, then choice. Values are qinpu123 page IDs.
    private static let referencePages: [[Int?]] = [
        [464551, 464548, 464546, 464542, 464541, 464537, 464535, 464532, nil],
        [464513, 464510, 464508, 464506, 464504, 464500, 464498, 464496, 464494],
        [464468, 464466, 464462, 464461, 464459, 464457, 464455, 464447, 464446],
        [464416, 464414, 464411, 464410, 464408, 464407, 464404, 464402, 464401],
        [464371, 464366, 464364, 464361, 464358, 464356, 464352, 464349, 464348],
        [464317, 598244, 464302, 464300, 464298, 464294, 464290, 464287, 464281],
        [598171, 598170, 598168, 598165, 598164, 598162, 598158, 598159, 598156],
        [598152, 598150, 598146, 598144, 598147, 598140, 598141, 598137, 598135],
        [598131, 598129, 598128, 598124, 598123, 598122, 598118, 598116, 598115],
        [598111, 598110, 598107, 598104, 598105, 598102, 598099, 598098, 598095]
    ]

    // Grades 1–6 follow ISBN 9787515356921; grades 7–10 follow ISBN 9787515357195.
    private static let titles = [
        [["练习曲", "德国舞曲", "沂蒙山小调"], ["练习曲", "F 大调小步舞曲", "在花园里"], ["行板（选自《惊愕交响曲》）", "猫主题（选自《彼得与狼》）", "新疆舞曲"]],
        [["练习曲", "谐谑曲", "渴望春天"], ["铃之歌", "小步舞曲", "天真烂漫"], ["吉格舞曲", "士兵进行曲", "爵士小练习"]],
        [["练习曲", "京剧小段", "快活的猎人"], ["练习曲", "咏叹调", "F 大调小奏鸣曲"], ["假日的时光", "野玫瑰", "滑稽的舞蹈"]],
        [["练习曲", "萨拉班德", "紫竹调"], ["练习曲", "d 小调小前奏曲", "圆舞曲"], ["F 大调旋律", "巴姆巴姆将军", "小风车"]],
        [["练习曲", "二部创意曲", "西班牙舞曲"], ["练习曲", "三部创意曲", "河边巧遇"], ["小圆舞曲", "游行进行曲", "第一号塞北舞曲：社火"]],
        [["练习曲", "三部创意曲", "持续的行板"], ["练习曲", "布列舞曲", "蝴蝶"], ["小夜曲", "恰空", "太阳雨"]],
        [["练习曲", "吉格", "G 大调奏鸣曲"], ["练习曲", "吉格舞曲（选自《法国组曲》）", "降 E 大调奏鸣曲"], ["小谐谑曲", "民歌主题回旋曲", "小奏鸣曲（第一乐章）"]],
        [["练习曲", "库朗特", "情歌"], ["练习曲", "D 大调奏鸣曲（第一乐章）", "探戈"], ["回旋曲", "晚钟", "山火"]],
        [["练习曲", "八月——收获", "奏鸣曲《热情》（第二乐章）"], ["练习曲", "g 小调赋格", "降 B 大调奏鸣曲（第三乐章）"], ["老牧羊人之舞", "新雨后", "C 大调奏鸣曲"]],
        [["第一钢琴协奏曲（第二乐章）", "夜莺在歌唱", "空中楼阁（巴西探戈）"], ["萨拉班德", "幽默曲", "练习曲"], ["糖果仙子之舞", "天鹅", "第二钢琴协奏曲（第二乐章）"]]
    ]

    static let entries = titles.enumerated().flatMap { grade, groups in
        zip(ExamEntry.Group.allCases, groups).enumerated().flatMap { groupIndex, selection in
            let (group, titles) = selection
            return titles.enumerated().map { index, title in
                let page = referencePages[grade][groupIndex * 3 + index]
                return ExamEntry(grade: grade + 1, group: group, number: index + 1, title: title, referencePage: page)
            }
        }
    }

    static func lessonVideos(for id: String) -> [LessonVideo] {
        lessonVideoCatalog[id] ?? []
    }

    // 音乐树钢琴（space.bilibili.com/698620295）。多讲按讲解顺序排列。
    private static let lessonVideoCatalog: [String: [LessonVideo]] = [
        "ccm-1-a1": [
            LessonVideo(label: "第 1 讲", bvid: "BV1zg411V72A"),
            LessonVideo(label: "第 2 讲", bvid: "BV1wb4y1m7Zr"),
            LessonVideo(label: "第一段（新讲）", bvid: "BV1TUP1ekE6Y")
        ],
        "ccm-1-a2": [
            LessonVideo(label: "第 1 讲", bvid: "BV1EU4y1A7jB"),
            LessonVideo(label: "第 2 讲", bvid: "BV1e64y187eh"),
            LessonVideo(label: "新版《德国圆舞曲》", bvid: "BV1PSAZeiEGz")
        ],
        "ccm-1-a3": [
            LessonVideo(label: "讲解", bvid: "BV1534y1U7r6"),
            LessonVideo(label: "新讲", bvid: "BV1dpAGe4EJe")
        ],
        "ccm-1-b3": [
            LessonVideo(label: "第 1 讲", bvid: "BV1yYJ46PEud")
        ],
        "ccm-2-a1": [
            LessonVideo(label: "教学视频", bvid: "BV1Yv411G784")
        ],
        "ccm-2-a2": [
            LessonVideo(label: "讲解", bvid: "BV1pR4y1H7ZX"),
            LessonVideo(label: "双手合练", bvid: "BV1Mf4y1g7sX")
        ],
        "ccm-2-a3": [
            LessonVideo(label: "第 1 讲", bvid: "BV19R4y1E7hn"),
            LessonVideo(label: "第 2 讲", bvid: "BV1aq4y1d7Ci")
        ],
        "ccm-2-b1": [
            LessonVideo(label: "教学视频", bvid: "BV1vL4y1B71q")
        ],
        "ccm-2-b2": [
            LessonVideo(label: "第 1 讲", bvid: "BV1mq4y1976H"),
            LessonVideo(label: "第 2 讲", bvid: "BV1u44y14722")
        ],
        "ccm-2-b3": [
            LessonVideo(label: "第 1 讲", bvid: "BV1nU4y1F7YY"),
            LessonVideo(label: "第 2 讲", bvid: "BV1x34y1m7o8")
        ],
        "ccm-2-c1": [
            LessonVideo(label: "教学视频", bvid: "BV18b4y1h7Hk")
        ],
        "ccm-2-c2": [
            LessonVideo(label: "第 1 讲", bvid: "BV1zL411G7rb"),
            LessonVideo(label: "第 2 讲", bvid: "BV1pL4y1B7eJ")
        ],
        "ccm-2-c3": [
            LessonVideo(label: "双手合练", bvid: "BV1eq4y1573k")
        ],
        "ccm-3-a3": [
            LessonVideo(label: "教学视频", bvid: "BV1hY411W7mu")
        ],
        "ccm-3-b2": [
            LessonVideo(label: "双手第一段", bvid: "BV1GY411t7ZE"),
            LessonVideo(label: "第二段", bvid: "BV1734y127q8")
        ],
        "ccm-3-b3": [
            LessonVideo(label: "第 1 讲", bvid: "BV1JP4y1N7y7"),
            LessonVideo(label: "第 2 讲", bvid: "BV1GP4y1w77U")
        ],
        "ccm-3-c1": [
            LessonVideo(label: "第 1 讲", bvid: "BV1qr4y167JD"),
            LessonVideo(label: "第 2 讲", bvid: "BV1PL4y1G7u2"),
            LessonVideo(label: "第 3 讲", bvid: "BV1hS4y1k7Di")
        ],
        "ccm-4-a1": [
            LessonVideo(label: "第 1 讲", bvid: "BV13S4y1e7FY"),
            LessonVideo(label: "第 2 讲", bvid: "BV1mB4y127Vs")
        ],
        "ccm-4-a2": [
            LessonVideo(label: "讲解", bvid: "BV1TG4y1h7tv"),
            LessonVideo(label: "第 2 讲", bvid: "BV19m4y1c7jj"),
            LessonVideo(label: "练习要领", bvid: "BV1Zz4y1W71v")
        ],
        "ccm-4-a3": [
            LessonVideo(label: "教学视频", bvid: "BV1qK411S7Mf")
        ],
        "ccm-4-b1": [
            LessonVideo(label: "第 1 讲", bvid: "BV1aW4y1775q"),
            LessonVideo(label: "第 2 讲", bvid: "BV1FK411m7fp")
        ],
        "ccm-4-b2": [
            LessonVideo(label: "第 1 讲", bvid: "BV17P411g7pF"),
            LessonVideo(label: "第 2 讲", bvid: "BV1dJ4m1Y7m3")
        ],
        "ccm-4-c1": [
            LessonVideo(label: "第 1 讲", bvid: "BV1Ydtv6fEBQ")
        ],
        "ccm-4-c3": [
            LessonVideo(label: "第 30 小节起", bvid: "BV16Tjy6PEtQ")
        ],
        "ccm-6-a2": [
            LessonVideo(label: "讲解", bvid: "BV14z4y1L7Vs"),
            LessonVideo(label: "新讲", bvid: "BV1xWD1BwEZJ")
        ],
        "ccm-6-b3": [
            LessonVideo(label: "教学视频", bvid: "BV1xy4y1A73j")
        ],
        "ccm-6-c1": [
            LessonVideo(label: "第 7–12 小节", bvid: "BV1kw41187UY")
        ]
    ]
}
