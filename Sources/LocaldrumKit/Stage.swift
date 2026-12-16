import Foundation

/// The iPad stage: the Mac sends what's on its screen to the iPad on the music stand (the chart, where playback
/// is, the practice block under way) and takes commands back (play, pause, next block, tempo). JSON messages over
/// a WebSocket on Network.framework, TLS with a pre-shared key from the pairing code (Apple's peer-to-peer
/// pattern), local network only. The page that draws the chart travels too, so chart drawing on the iPad is
/// always the Mac's.
public enum Stage {
    /// Bonjour service type
    public static let service = "_localdrum._tcp"
    /// bumped when messages change meaning; the iPad says when it needs updating
    public static let protocolVersion = 1

    /// Mac → iPad
    public enum Out: Codable, Sendable {
        /// on connecting: who, which protocol
        case hello(Hello)
        /// the drawing page (notation.html and vexflow.js), sent once per connection
        case page(Page)
        /// what's on screen, when it changes
        case screen(Screen)
        /// where playback is: often (the page animates in between)
        case clock(Clock)
    }

    /// iPad → Mac
    public enum In: Codable, Sendable {
        case hello(Hello)
        case command(Command)
    }

    public struct Hello: Codable, Sendable, Hashable {
        public var name: String
        public var app: String
        public var protocolVersion: Int
        public init(name: String, app: String, protocolVersion: Int = Stage.protocolVersion) {
            self.name = name; self.app = app; self.protocolVersion = protocolVersion
        }
    }

    public struct Page: Codable, Sendable {
        public var html: String
        public var vexflow: String
        public init(html: String, vexflow: String) { self.html = html; self.vexflow = vexflow }
    }

    /// The screen, for the music stand: a heading, the notation payload (exactly what the Mac's page draws, JSON),
    /// the practice block under way.
    public struct Screen: Codable, Sendable, Equatable {
        public var title: String
        public var subtitle: String?
        /// `render(…)` argument for notation.html (nil: no chart on screen)
        public var notation: String?
        public var block: Block?
        public var playing: Bool
        /// what the play button does here ("song": the chart player; "session": the guided session)
        public var mode: String
        public init(title: String, subtitle: String? = nil, notation: String? = nil, block: Block? = nil, playing: Bool = false,
                    mode: String = "song") {
            self.title = title; self.subtitle = subtitle; self.notation = notation; self.block = block; self.playing = playing; self.mode = mode
        }
    }

    public struct Block: Codable, Sendable, Equatable {
        public var title: String
        public var index: Int
        public var count: Int
        public var bpm: Double
        public var targetBpm: Double?
        public var remaining: Double
        public var loops: Int
        public var cleanLoops: Int
        public var last: String?
        public var focus: String?
        public init(title: String, index: Int, count: Int, bpm: Double, targetBpm: Double?, remaining: Double, loops: Int,
                    cleanLoops: Int, last: String?, focus: String?) {
            self.title = title; self.index = index; self.count = count; self.bpm = bpm; self.targetBpm = targetBpm
            self.remaining = remaining; self.loops = loops; self.cleanLoops = cleanLoops; self.last = last; self.focus = focus
        }
    }

    /// notation.html's setClock argument
    public struct Clock: Codable, Sendable, Equatable {
        public var pos: Double
        public var playing: Bool
        public var speed: Double
        public var loop: [Double]?
        public var visible: Bool
        public init(pos: Double, playing: Bool, speed: Double, loop: [Double]?, visible: Bool) {
            self.pos = pos; self.playing = playing; self.speed = speed; self.loop = loop; self.visible = visible
        }
    }

    public enum Command: String, Codable, Sendable {
        case toggle, rewind, previousBar, nextBar, faster, slower, nextBlock, endSession
    }

    public static func encode<T: Encodable>(_ v: T) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        return try? e.encode(v)
    }
    public static func decode<T: Decodable>(_ t: T.Type, _ d: Data) -> T? { try? JSONDecoder().decode(t, from: d) }

    /// A pairing code: six digits, shown on the Mac, typed on the iPad. The TLS key is derived from it (see
    /// `StageTLS`); it never travels.
    public static func newCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }
}
