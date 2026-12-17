import Foundation

@main
struct XHSParserCheck {
    static func main() throws {
        let parser = XHSPageParser()

        // 1. State extraction with nested braces, quotes, comments, and undefined replacement
        let nested = #"{"a":{"b":"含}括号与\"转义\"的字符串"},"c":[1,{"d":undefined}]}"#
        let htmlNested = """
        <p>__INITIAL_STATE__ = {"fake":1}</p>
        <script>
        const label = "window.__INITIAL_STATE__ = {\\"fake\\":2}";
        // window.__INITIAL_STATE__ = {"fake":3}
        /* window.__INITIAL_STATE__ = {"fake":4} */
        window.__SETUP_SERVER_STATE__ = \(nested);
        </script>
        """
        let extracted = XHSPageParser.extractStateAssignments(from: htmlNested)
        precondition(extracted == [nested], "State extraction mismatch")
        let replaced = XHSPageParser.replaceUndefinedOutsideStrings(#"{"a":undefined,"b":"undefined 是字符串"}"#)
        precondition(replaced == #"{"a":null,"b":"undefined 是字符串"}"#, "Undefined replacement mismatch")

        // 2. Video note: originVideoKey (原片) ranks strictly above media.stream variants, and cover is not added as extra file
        let noteID = "6aa6276e0000000026008163"
        let videoJSON = """
        {"LAUNCHER_SSR_STORE_PAGE_DATA":{"noteData":{
          "noteId":"\(noteID)","type":"video","title":"原片测试",
          "video":{
            "consumer":{"originVideoKey":"1040g00g31origin/video.mp4"},
            "media":{"stream":{
              "h264":[
                {"masterUrl":"https://sns-video-bd.xhscdn.com/low.mp4","width":480,"height":640,"videoBitrate":800000},
                {"masterUrl":"https://sns-video-bd.xhscdn.com/hd-lowbr.mp4","width":1080,"height":1920,"videoBitrate":2000000}
              ],
              "h265":[
                {"masterUrl":"https://sns-video-bd.xhscdn.com/hd-highbr.mp4","width":1080,"height":1920,"videoBitrate":4500000,"backupUrls":["https://sns-video-hw.xhscdn.com/hd-highbr-bak.mp4"]}
              ]
            }}
          },
          "imageList":[{"fileId":"cover1","width":1080,"height":1920}]
        }}}
        """
        let noteURL = URL(string: "https://www.xiaohongshu.com/explore/\(noteID)?xsec_token=abc")!
        let shortURL = URL(string: "https://xhslink.cn/o/9IQTyyb2aVh")!
        let videoHTML = "<html><script>window.__SETUP_SERVER_STATE__ = \(videoJSON);</script></html>"
        let parsedVideo = try parser.parse(html: videoHTML, finalURL: noteURL, sourceURL: shortURL)
        precondition(parsedVideo.noteID == noteID)
        precondition(parsedVideo.note.title == "原片测试")
        precondition(parsedVideo.note.media.count == 1, "Video note should only emit video item")
        let videoCandidates = parsedVideo.note.media[0].candidates.map(\.url.absoluteString)
        precondition(videoCandidates[0] == "https://sns-video-bd.xhscdn.com/1040g00g31origin/video.mp4")
        precondition(videoCandidates[1] == "https://sns-video-hw.xhscdn.com/1040g00g31origin/video.mp4")
        precondition(videoCandidates[2] == "https://sns-video-al.xhscdn.com/1040g00g31origin/video.mp4")
        precondition(videoCandidates[3] == "https://sns-video-bd.xhscdn.com/hd-highbr.mp4")
        precondition(videoCandidates[4] == "https://sns-video-hw.xhscdn.com/hd-highbr-bak.mp4")
        precondition(videoCandidates[5] == "https://sns-video-bd.xhscdn.com/hd-lowbr.mp4")
        precondition(videoCandidates[6] == "https://sns-video-bd.xhscdn.com/low.mp4")

        // 3. Desktop noteDetailMap image note: fileId inferred from URL and ci.xiaohongshu.com original URL prioritized
        let imageJSON = """
        {"note":{"noteDetailMap":{"\(noteID)":{"note":{
          "noteId":"\(noteID)","type":"normal","title":undefined,
          "imageList":[
            {"urlDefault":"http://sns-webpic-qc.xhscdn.com/202609131343/134268d4/notes_pre_post/1040g3k03251uelqnju0g4ags8fdml4cq6qvaioo!h5_1080jpg","width":2384,"height":3178},
            {"fileId":"same-id","width":100,"height":100,"url":"https://evil.example.com/x.jpg"},
            {"fileId":"same-id","width":100,"height":100}
          ]
        }}}}}
        """
        let imageHTML = "<html><script>window.__INITIAL_STATE__ = \(imageJSON);</script></html>"
        let parsedImages = try parser.parse(html: imageHTML, finalURL: noteURL, sourceURL: noteURL)
        precondition(parsedImages.note.title == "未命名笔记")
        precondition(parsedImages.note.media.count == 2, "Duplicate fileId should be deduplicated")
        precondition(parsedImages.note.media[0].candidates[0].url.absoluteString ==
            "https://ci.xiaohongshu.com/notes_pre_post/1040g3k03251uelqnju0g4ags8fdml4cq6qvaioo?imageView2/2/w/0/format/jpg")
        precondition(parsedImages.note.media[1].candidates.count == 1, "Invalid host should be filtered")

        // 4. XHS Live Photo extracts paired stream video candidates
        let liveJSON = """
        {"note":{"noteDetailMap":{"\(noteID)":{"note":{
          "noteId":"\(noteID)","type":"normal","title":"实况测试",
          "imageList":[
            {"fileId":"live-1","width":1080,"height":1440,"livePhoto":true,
             "stream":{"h264":[
               {"masterUrl":"https://sns-video-bd.xhscdn.com/stream/live1-low.mp4","width":720,"height":960,"videoBitrate":800},
               {"masterUrl":"https://sns-video-bd.xhscdn.com/stream/live1-hi.mp4","backupUrls":["https://sns-video-hw.xhscdn.com/stream/live1-hi.mp4"],"width":1080,"height":1440,"videoBitrate":2400}
             ]}},
            {"fileId":"still-2","width":1080,"height":1440}
          ]
        }}}}}
        """
        let liveParsed = try parser.parse(html: "<script>window.__INITIAL_STATE__=\(liveJSON);</script>",
                                          finalURL: noteURL, sourceURL: noteURL)
        precondition(liveParsed.note.media.count == 2)
        precondition(liveParsed.note.media[0].kind == .image)
        precondition(liveParsed.note.media[0].liveVideoCandidates.count == 3)
        precondition(liveParsed.note.media[0].liveVideoCandidates[0].url.absoluteString ==
            "https://sns-video-bd.xhscdn.com/stream/live1-hi.mp4")
        precondition(liveParsed.note.media[1].liveVideoCandidates.isEmpty)

        // 5. Douyin Live Photo preserves liveVideoCandidates across DOM capture merge
        let dyID = "7312345678901234567"
        let dyURL = URL(string: "https://www.douyin.com/note/\(dyID)")!
        let dyPayload = """
        <script>window._ROUTER_DATA = {"aweme_id":"\(dyID)","desc":"抖音实况","images":[
          {"url_list":["https://p3-pc-sign.douyinpic.com/tos-cn-i-0813/photoA~tplv-dy-aweme.jpeg?x=1"],"width":1080,"height":1440,
           "video":{"width":1080,"height":1440,"play_addr":{"url_list":["https://v26-web.douyinvod.com/live/photoA.mp4"]}}}
        ]};</script>
        <script>window.__INITIAL_STATE__ = {"workID":"\(dyID)","images":[
          {"src":"https://p9-pc-sign.douyinpic.com/tos-cn-i-0813/photoA~tplv-dy-aweme.webp?x=2","width":1080,"height":1440}
        ]};</script>
        """
        let dyParsed = try DouyinPageParser().parse(html: dyPayload, finalURL: dyURL, sourceURL: dyURL)
        precondition(dyParsed.media.count == 1)
        precondition(dyParsed.media[0].kind == .image)
        precondition(dyParsed.media[0].liveVideoCandidates.count == 1)
        precondition(dyParsed.media[0].liveVideoCandidates[0].url.absoluteString ==
            "https://v26-web.douyinvod.com/live/photoA.mp4")

        // 6. LinkParser recognizes xhslink.cn as xiaohongshu
        precondition(LinkParser.platform(for: "https://xhslink.cn/o/9IQTyyb2aVh") == .xiaohongshu)
        precondition(LinkParser.platform(for: "https://www.xiaohongshu.com/explore/\(noteID)") == .xiaohongshu)

        print("XHSPageParser 原片解析、图文原图与动态照片单元测试通过")
    }
}
