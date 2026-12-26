import Testing
import VocalDeskCore

@Suite("LyricsParser & Teleprompter")
struct LyricsTests {
    @Test func parsesPlainTextLines() {
        let parsed = LyricsParser.parse("第一句歌词\n\n  第二句歌词  \r\n第三句歌词")
        #expect(parsed.lines.count == 3)
        #expect(parsed.lines[0].text == "第一句歌词")
        #expect(parsed.lines[1].text == "第二句歌词")
        #expect(parsed.lines[2].timestampSec == nil)
    }

    @Test func parsesQQMusicLRCWithMultiTimestampsAndInlineTags() {
        let lrc = """
        [ti:晴天]
        [ar:周杰伦]
        [offset:500]
        [00:12.50]故事的小黄花(12500,300)
        [00:18.00][01:02.25]从出生那年就飘着<00:19.10>
        """
        let parsed = LyricsParser.parse(lrc)
        #expect(parsed.offsetSec == 0.5)
        #expect(parsed.lines.count == 3)
        #expect(parsed.lines[0].text == "故事的小黄花")
        #expect(parsed.lines[0].timestampSec == 12.5)
        #expect(parsed.lines[1].text == "从出生那年就飘着")
        #expect(parsed.lines[1].timestampSec == 18.0)
        #expect(parsed.lines[2].text == "从出生那年就飘着")
        #expect(parsed.lines[2].timestampSec == 62.25)
    }

    @Test func timestampLineIndexFollowsPlaybackAndOffset() {
        var doc = LyricsDocument()
        doc.applyRawText("[00:05.00]第一句\n[00:10.00]第二句\n[00:15.00]第三句")
        #expect(doc.timestampLineIndex(at: 0.0) == 0)
        #expect(doc.timestampLineIndex(at: 10.2) == 1)
        #expect(doc.timestampLineIndex(at: 16.0) == 2)
        doc.timeOffsetSec = -6.0
        #expect(doc.timestampLineIndex(at: 12.0) == 0)
    }

    @Test func estimatedDurationScalesWithCharacterCount() {
        var doc = LyricsDocument(secondsPerLine: 4.0)
        doc.applyRawText("爱着你\n故事的小黄花从出生那年\n故事的小黄花从出生那年就一直随风轻轻飘着啊")
        let shortDur = doc.estimatedDuration(forLineAt: 0)
        let midDur = doc.estimatedDuration(forLineAt: 1)
        let longDur = doc.estimatedDuration(forLineAt: 2)
        #expect(shortDur < midDur)
        #expect(midDur < longDur)
        #expect(shortDur >= 1.2)
    }
}
