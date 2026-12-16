import AppKit
import WebKit

// Run from the repository root on macOS:
// swiftc -parse-as-library Tests/PhotoScoreChecks.swift PianoCompanion/{PhotoScoreRecognizer,Library,ExamCatalog}.swift -o /tmp/photo-check
// /tmp/photo-check
@main @MainActor
final class PhotoScoreChecks: NSObject, WKScriptMessageHandler {
    private var web: WKWebView!

    static func main() {
        precondition(PhotoScoreRecognizer.quarterTempo(in: ["3", "•= 76"]) == 76)
        precondition(PhotoScoreRecognizer.quarterTempo(in: ["♩ = 120–132", "♪ = 96", "76"]) == nil)
        precondition(PhotoScoreRecognizer.quarterTempo(in: ["♩=76", "♩=90"]) == nil)

        _ = NSApplication.shared
        let checks = PhotoScoreChecks()
        let config = WKWebViewConfiguration()
        config.userContentController.add(checks, name: "score")
        checks.web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
        let url = URL(fileURLWithPath: "PianoCompanion/ScoreWeb/score.html").absoluteURL
        checks.web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { fatalError("Score renderer timed out") }
        RunLoop.main.run()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body as! [String: Any]
        switch body["kind"] as? String {
        case "ready":
            web.callAsyncJavaScript("""
            // Offscreen WebKit suspends animation frames.
            window.requestAnimationFrame = f => setTimeout(f, 0);
            const plain = xml.replace("homr", "other");
            if (preparePhotoScore(plain).xml !== plain) throw Error("Changed non-photo score");
            const repeated = xml.replaceAll(/<tie[d]? type="[^"]+"\\/>/g, "");
            if (preparePhotoScore(repeated).xml.includes("<tie ")) throw Error("Tied a reattack");
            const uneven = xml.replace("<duration>4</duration>", "<duration>5</duration>");
            const uncertain = preparePhotoScore(uneven);
            if (uncertain.xml.includes("<beam ") || uncertain.review[0] !== 1) throw Error("Missed uneven voices");
            const marked = new DOMParser().parseFromString(preparePhotoScore(xml).xml, "application/xml");
            const pedals = [...marked.querySelectorAll("direction:has(pedal)")];
            if (pedals.length !== 2 || pedals.some(d => d.nextElementSibling.querySelector("staff")?.textContent !== "2")) {
                throw Error("Lost pedal anchor while separating hands");
            }
            const parse = text => new DOMParser().parseFromString(text, "application/xml");
            const bar = content => xml.slice(0, xml.indexOf("<direction")) + content +
              "<!-- homr-voice: upper --></measure></part></score-partwise>";
            const sixteenth = (voice, x, hint = "") => `<note><pitch><step>D</step><octave>${voice === 1 ? 5 : 4}</octave></pitch>
              <duration>1</duration><voice>${voice}</voice><type>16th</type><stem>${voice === 1 ? "up" : "down"}</stem><staff>1</staff>
              ${voice === 1 ? "<notations><articulations><accent/></articulations></notations>" : ""}
              <!-- imgpos: ${x}, 120 -->${hint}</note>`;
            const bass = "<note><rest/><duration>8</duration><voice>5</voice><type>half</type><staff>2</staff></note>";
            const pulses = Array.from({length:8}, (_,i) => sixteenth(2, 20 + 16*i));
            const sharp = pulses[0].replace("<octave>", "<alter>1</alter><octave>");
            const chromatic = bar(sharp + sharp + pulses[2]).replace("<staves>", "<key><fifths>-2</fifths></key><staves>");
            const signs = [...parse(preparePhotoScore(chromatic).xml).querySelectorAll("accidental")];
            if (signs.map(n => n.textContent).join() !== "sharp,natural") throw Error("Incorrect printed accidentals");
            const mixed = bar(sixteenth(1,20) + pulses.join("") + sixteenth(1,84,"<!-- homr-hand: L.H. -->") + bass);
            const aligned = preparePhotoScore(mixed);
            const voices = parse(aligned.xml);
            if (voices.querySelectorAll("backup").length !== 2 || !voices.querySelector('[id="photo-lh-1-4"]') ||
                voices.querySelectorAll("note > pitch").length !== 10 || aligned.review[0] !== 1) {
              throw Error("Misaligned cross-hand accents");
            }
            const short = pulses.slice(0,7).join("") + "<backup><duration>7</duration></backup>" + bass;
            const counted = short.replace("116, 120 -->", "116, 120 --><!-- homr-heads: 8 -->");
            if (parse(preparePhotoScore(bar(short)).xml).querySelectorAll("pitch").length !== 7 ||
                parse(preparePhotoScore(bar(counted)).xml).querySelectorAll("pitch").length !== 8) {
              throw Error("Repeated-note restoration must require image evidence");
            }
            const joined = xml.replace("</part>", `<measure number="2"><attributes><staves>2</staves>
              <part-symbol>brace</part-symbol></attributes>${bass}</measure></part>`);
            if (!parse(preparePhotoScore(joined).xml).querySelector('measure[number="2"] > print[new-system="yes"]')) {
              throw Error("Lost legacy page break");
            }
            await loadScore(xml, "Check");
            """, arguments: ["xml": Self.sample], in: nil, in: .page) { result in
                if case .failure(let error) = result { fatalError(String(describing: error)) }
            }
        case "loaded":
            let data = Data((body["value"] as! String).utf8)
            let score = try! JSONDecoder().decode(ScoreData.self, from: data)
            let moments = score.moments
            precondition(score.reviewMeasures == [])
            precondition(moments.map(\.time) == [0, 0.375, 0.5, 0.75])
            precondition(moments[0].notes.map(\.pitch).sorted() == [48, 67])
            precondition(moments[0].notes.first(where: { $0.pitch == 48 })?.finger == 5)
            precondition(moments[1].notes.map(\.pitch).sorted() == [60, 64])
            precondition(moments[1].notes.allSatisfy { $0.hand == .right && $0.duration == 0.375 })
            precondition(moments[2].notes.count == 1 && moments[2].notes[0].hand == .left)
            precondition(score.end == 1)
            print("Photo score checks passed")
            exit(0)
        default: fatalError("Unexpected renderer message: \(body)")
        }
    }

    // Two beats with interleaved voices. Only the upper note of a syncopated
    // dyad has a tie; the final eighth is a real reattack.
    private static let sample = """
    <score-partwise version="4.0">
    <identification><encoding><software>homr</software></encoding></identification>
    <part-list><score-part id="P1"><part-name>Piano</part-name></score-part></part-list>
    <part id="P1"><measure number="1">
    <attributes><divisions>4</divisions><time><beats>2</beats><beat-type>4</beat-type></time><staves>2</staves>
    <clef number="1"><sign>G</sign><line>2</line></clef><clef number="2"><sign>F</sign><line>4</line></clef></attributes>
    <direction placement="below"><direction-type><pedal type="start" line="yes"/></direction-type><staff>2</staff></direction>
    <note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><type>quarter</type><voice>5</voice><staff>2</staff><notations><technical><fingering placement="below">5</fingering></technical></notations><!-- homr-voice: lower --></note>
    <backup><duration>4</duration></backup>
    <note><pitch><step>G</step><octave>4</octave></pitch><duration>3</duration><type>eighth</type><dot/><voice>1</voice><staff>1</staff></note>
    <note><pitch><step>E</step><octave>4</octave></pitch><duration>1</duration><tie type="start"/><type>16th</type><voice>1</voice><staff>1</staff><notations><tied type="start"/></notations></note>
    <note><chord/><pitch><step>C</step><octave>4</octave></pitch><duration>1</duration><type>16th</type><voice>1</voice><staff>1</staff></note>
    <note><pitch><step>E</step><octave>4</octave></pitch><duration>2</duration><tie type="stop"/><type>eighth</type><voice>1</voice><staff>1</staff><notations><tied type="stop"/></notations></note>
    <note><chord/><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration><type>eighth</type><voice>1</voice><staff>1</staff></note>
    <backup><duration>2</duration></backup>
    <direction placement="below"><direction-type><pedal type="stop" line="yes"/></direction-type><staff>2</staff></direction>
    <note><pitch><step>C</step><octave>3</octave></pitch><duration>4</duration><type>quarter</type><voice>5</voice><staff>2</staff></note>
    <backup><duration>2</duration></backup>
    <note><pitch><step>C</step><octave>4</octave></pitch><duration>2</duration><type>eighth</type><voice>1</voice><staff>1</staff></note>
    </measure></part></score-partwise>
    """
}
