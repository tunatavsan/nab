import Foundation
import NabCore

/// Reads a video from the browser tab that is already playing it, for the videos YouTube gives only to a viewer it
/// knows, such as members-only and age-restricted ones. Nab holds no account and no cookie. The page's own player
/// already has the video's details, and the page fetches the captions itself, because a captions link answers only
/// with the token the page's player adds (measured 2026-11-17: without it the body is empty; the player sends it
/// within ~0.1 s of captions being switched on, playing or paused, but never before the video itself has started).
struct YouTubePage: Sendable {
    let tab: BrowserTabReader
    /// The wait between two looks at the page for the captions.
    var pause: Duration = .milliseconds(150)
    /// How long the captions may take before the read gives up; the page script's own limit is four seconds.
    var patience: Duration = .seconds(6)
    /// Names one read's answer in the page; a new one for every read.
    var nonce: @Sendable () -> String = { String(UUID().uuidString.prefix(8)) }

    /// The capture of video `id`, which YouTube `refused` to a request without an account. A failure says what to
    /// do first and why second: the session rack and the menu show one line of it, the video's page all of it.
    func capture(id: String, refused: Player.Status) async throws -> Capture {
        guard let job = Script.Job(id: id, nonce: nonce()) else { throw NabError("Not a YouTube video link.") }
        let reason = Self.sentence(refused.reason ?? "YouTube will not play this video (\(refused.status))")
        let answer: String
        switch await tab.run(id, Script.player) {
        case .value(let text): answer = text
        case .noTab: throw NabError("Open it in your browser, then nab it again. YouTube says: \(reason)")
        case .scriptDenied:
            throw NabError(
                "Turn on Allow JavaScript from Apple Events in your browser (Safari Settings › Developer, Chrome View › Developer), then nab it again. YouTube says: \(reason)"
            )
        case .failed: throw NabError("Your browser did not answer. YouTube says: \(reason)")
        }

        let loading = NabError("Still loading in your browser. Nab it again in a moment.")
        guard let player = try? JSONDecoder().decode(Player.self, from: Data(answer.utf8)),
            let status = player.playabilityStatus
        else { throw loading }
        // The address changes before the player does, so a tab can still hold the video it showed a moment ago.
        if let shown = player.videoDetails?.videoId, shown != id { throw loading }
        guard status.status == "OK" else { throw NabError(Self.sentence(status.reason ?? reason)) }
        guard let details = player.videoDetails, details.videoId == id else { throw loading }

        var capture = YouTubeSource.capture(id: id, details: details)
        if let track = YouTubeSource.preferredTrack(in: player), let index = Self.index(of: track, in: player) {
            capture.transcript = YouTubeSource.transcript(track, segments: try await segments(job, track: index))
        }
        return capture
    }

    /// Asks the page to fetch one caption track, then looks until the page has it. The page answers under the job's
    /// own name and only while its player holds the job's video, so a look that lands in another tab, or in a page
    /// that has moved on, finds nothing instead of another read's lines.
    private func segments(_ job: Script.Job, track: Int) async throws -> [Segment] {
        let lost = NabError("Your browser did not hand over the captions. Nab it again in a moment.")
        guard await tab.run(job.id, Script.captions(job, track: track)) == .value(Script.started) else { throw lost }
        let deadline = ContinuousClock.now + patience
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: pause)
            switch await tab.run(job.id, Script.poll(job)) {
            case .value(Script.running): continue
            case .value(let json):
                let data = Data(json.utf8)
                if let failure = (try? JSONDecoder().decode(Failure.self, from: data))?.error {
                    guard failure == "idle" else { throw lost }
                    throw NabError(
                        "Let it play in your browser, then nab it again. Nab reads this video there, and it has not started."
                    )
                }
                guard let segments = try? TimedText.segments(from: data) else { throw lost }
                return segments
            default: throw lost
            }
        }
        throw lost
    }

    private struct Failure: Decodable { let error: String? }

    /// The page lists the tracks in the player's order without their links, so a track is found by what names it.
    static func index(of track: Player.Track, in player: Player) -> Int? {
        player.captions?.playerCaptionsTracklistRenderer?.captionTracks?.firstIndex {
            $0.languageCode == track.languageCode && $0.kind == track.kind && $0.name?.text == track.name?.text
        }
    }

    private static func sentence(_ text: String) -> String {
        guard let last = text.last, !".!?".contains(last) else { return text }
        return text + "."
    }

    /// The scripts Nab runs in the video's page. They are written with single quotes and no backslash so they can
    /// sit inside an AppleScript string (`BrowserTabScript`), and they take nothing from outside but a checked video
    /// id, a name made of letters and digits, and a track number.
    enum Script {
        static let started = "started"
        static let running = "running"

        /// One caption read: the video it is for, and the name its answer waits under in the page.
        struct Job: Equatable, Sendable {
            let id: String
            let key: String

            /// Nil unless `id` is a video id and `nonce` is letters and digits, so both can sit in a script.
            init?(id: String, nonce: String) {
                guard YouTubeID.isValid(id), !nonce.isEmpty,
                    nonce.utf8.allSatisfy({ ($0 | 0x20 >= 0x61 && $0 | 0x20 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) })
                else { return nil }
                self.id = id
                key = "__nab_\(id)_\(nonce)"
            }
        }

        /// Returns, as JSON, the parts of the player's own answer that `Player` reads: whether this viewer may play
        /// the video, its details, and the caption tracks without their links. `{}` while the player has nothing.
        static let player = """
            (function(){var p=document.getElementById('movie_player');\
            var r=p&&p.getPlayerResponse&&p.getPlayerResponse();if(!r)return JSON.stringify({});\
            var s=r.playabilityStatus||{};var d=r.videoDetails||{};var l=(r.captions||{}\
            ).playerCaptionsTracklistRenderer||{};var f=((r.streamingData||{}\
            ).adaptiveFormats||[]).filter(function(x){return x.audioTrack}).map(function(x){return{audioTrack:{\
            id:x.audioTrack.id,audioIsDefault:x.audioTrack.audioIsDefault}}});return JSON.stringify({\
            playabilityStatus:{status:s.status||'',reason:s.reason},videoDetails:d.title?{videoId:d.videoId,\
            title:d.title,lengthSeconds:d.lengthSeconds,channelId:d.channelId,\
            shortDescription:d.shortDescription,author:d.author,viewCount:d.viewCount,keywords:d.keywords,\
            thumbnail:d.thumbnail}:undefined,captions:{playerCaptionsTracklistRenderer:{\
            captionTracks:(l.captionTracks||[]).map(function(t){return{baseUrl:'',languageCode:t.languageCode,\
            kind:t.kind,name:t.name}}),audioTracks:l.audioTracks,\
            defaultAudioTrackIndex:l.defaultAudioTrackIndex}},streamingData:{adaptiveFormats:f}})})()
            """

        /// Starts fetching caption track `index` in the page and returns `started` at once; `poll` collects the
        /// answer, which waits under the job's name. The page watches its own requests for the player's captions
        /// request, which carries the token, and fetches the wanted track with the same token. When the player has
        /// made no such request, captions are switched on for a moment to make it (off and on again when they
        /// already were on), then left as they were found. One read runs in a page at a time, and the page keeps
        /// nothing of it: the answer goes when it is collected, or twenty seconds later.
        ///
        /// The answer is the track's lines as `{events}`, or `{error}`: `idle` when the player made no captions
        /// request in four seconds (the video has not started, or an ad is playing); `page` when the player holds
        /// another video or has no such track; `busy` while an earlier read is still running; `fetch` when the
        /// captions did not arrive.
        static func captions(_ job: Job, track index: Int) -> String {
            """
            (function(){var K='\(job.key)',B='__nabBusy',held=false;var done=function(v){window[K]=JSON.stringify(v);\
            setTimeout(function(){delete window[K]},20000)};window[K]='';try{if(window[B]&&Date.now()-window[B]<5000){\
            done({error:'busy'});return 'started'}var p=document.getElementById('movie_player');\
            var r=p.getPlayerResponse();var id='\(job.id)';\
            var track=r.captions.playerCaptionsTracklistRenderer.captionTracks[\(max(0, index))];\
            if(r.videoDetails.videoId!==id||!track||!track.baseUrl){done({error:'page'});return 'started'}\
            window[B]=Date.now();held=true;var skip={lang:1,tlang:1,kind:1,name:1,fmt:1,variant:1};var over=false,\
            nudged=false,tried=0,seen={};var wasOn=p.isSubtitlesOn();var end=function(v){if(over)return;over=true;\
            delete window[B];try{watch.disconnect();if(nudged&&!wasOn&&p.isSubtitlesOn())p.toggleSubtitles()}catch(e){}\
            done(v)};var nudge=function(){if(over||nudged)return;nudged=true;try{if(wasOn)p.toggleSubtitles();\
            p.toggleSubtitlesOn()}catch(e){end({error:'page'})}};var read=function(from){if(over||seen[from])return;\
            seen[from]=1;tried++;try{var to=new URL(track.baseUrl,location.href);\
            new URL(from).searchParams.forEach(function(v,k){\
            if(!skip[k]&&!to.searchParams.has(k))to.searchParams.set(k,v)});to.searchParams.set('fmt','json3');\
            var u=to.toString();seen[u]=1;fetch(u,{credentials:'include'}).then(function(x){return x.text()}\
            ).then(function(t){if(!t)return nudge();var e=(JSON.parse(t).events||[]).filter(function(e){return e.segs}\
            ).map(function(e){return{tStartMs:e.tStartMs,dDurationMs:e.dDurationMs,segs:[{utf8:e.segs.map(function(s){\
            return s.utf8||''}).join('')}]}});end({events:e})}).catch(function(){end({error:'fetch'})})}catch(e){end({\
            error:'page'})}};var watch=new PerformanceObserver(function(list){list.getEntries().forEach(function(e){\
            var n=e.name;if(n.indexOf('/api/timedtext')>=0&&n.indexOf('v='+id)>=0&&n.indexOf('pot=')>=0)read(n)})});\
            watch.observe({type:'resource',buffered:true});setTimeout(function(){if(!tried)nudge()},250);\
            setTimeout(function(){end({error:tried?'fetch':'idle'})},4000)}catch(e){if(held)delete window[B];done({\
            error:'page'})}return 'started'})()
            """
        }

        /// `running` until the job's captions script has finished, then its answer, once.
        static func poll(_ job: Job) -> String {
            """
            (function(){var v=window['\(job.key)'];if(!v)return 'running';delete window['\(job.key)'];return v})()
            """
        }
    }
}
