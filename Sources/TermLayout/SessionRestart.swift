import Foundation

/// 실행 중인 claude·codex 를 끝내고(/exit) 같은 셸에서 같은 대화를 같은 옵션으로 다시 연다.
/// 켜 둔 세션은 저절로 새 버전이 되지 않으므로, 새로 설치된 claude·codex 로 바꿀 때 쓴다.
/// 판단(누구를 다시 시작할지·언제 다음 단계로 갈지)은 여기서, 키 입력·목록 받기는 앱(SessionRestarter)이 한다.
public enum SessionRestart {
    /// 화면 하나의 지금 상태(앱이 목록 줄에서 채운다)
    public struct Candidate: Equatable {
        public enum Activity: Equatable {
            /// 응답을 마치고 쉰다(쉬는 중·완료·오류)
            case resting
            /// 일하는 중이거나 사람 입력을 기다린다(이유: "작업 중" 등)
            case busy(String)
            /// 상태 hook 이 아직 없다
            case unknown
        }

        public var activity: Activity
        /// 지금 세션으로 만든 되살리기 정보(세션 ID·이어받을 옵션)
        public var recipe: PaneRecipe?
        /// 대화 파일이 있는지(한 번도 대화하지 않은 세션은 이어 열 수 없다)
        public var conversationExists: Bool

        public init(activity: Activity, recipe: PaneRecipe?, conversationExists: Bool) {
            self.activity = activity
            self.recipe = recipe
            self.conversationExists = conversationExists
        }
    }

    public enum Decision: Equatable {
        /// 다시 시작한다: 끝난 뒤 셸에 넣을 명령
        case ready(command: String)
        /// 건너뛴다(이유는 사용자에게 보인다)
        case skip(reason: String)
    }

    /// 다시 시작해도 되는가. 일하는 중·입력 대기는 건너뛴다(/exit 가 질문 답이나 대기열 메시지로 들어가지 않게).
    public static func decide(_ candidate: Candidate) -> Decision {
        switch candidate.activity {
        case .busy(let label): return .skip(reason: label)
        case .unknown: return .skip(reason: "상태를 아직 모름")
        case .resting: break
        }
        guard let command = candidate.recipe?.resumeCommand else { return .skip(reason: "이어 열 세션 정보가 없음") }
        guard candidate.conversationExists else { return .skip(reason: "대화가 없어 이어 열 수 없음") }
        return .ready(command: command)
    }

    /// 끝내기 입력 한 번(보내기 전에 기다릴 시간과 바이트)
    public struct Keystroke: Equatable {
        public var delay: TimeInterval
        public var bytes: [UInt8]
    }

    /// 입력창 비우기(Ctrl+U) 횟수. 여러 줄로 쓰다 만 글은 줄마다 한 번씩 필요하다.
    public static let clearPresses = 12

    /// 끝내기 입력: 입력창을 비우고(Ctrl+U) `/exit` 를 친 뒤 Enter.
    /// claude 는 한꺼번에 들어온 글자를 붙여넣기로 받아 `/exit⏎` 를 실행하지 않으므로 하나씩 간격을 두고 보낸다
    /// (2.1.333·codex 0.169 에서 확인: 한 번에 보내면 그대로 남고, 나눠 보내면 끝난다).
    public static let exitKeystrokes: [Keystroke] =
        Array(repeating: Keystroke(delay: 0.06, bytes: [0x15]), count: clearPresses)
        + [Keystroke(delay: 0.2, bytes: Array("/exit".utf8)), Keystroke(delay: 0.35, bytes: [0x0D])]

    /// 끝나기를 기다리는 시간. 넘으면 그대로 두고 실패로 알린다(더 센 방법으로 끄지 않는다).
    public static let exitTimeout: TimeInterval = 20
    /// 다시 연 claude·codex 가 목록에 나타나기를 기다리는 시간. 넘어도 명령은 이미 넣었으므로 끝난 것으로 본다.
    public static let relaunchTimeout: TimeInterval = 60

    public enum Phase: Equatable {
        /// /exit 를 보냈고 프로그램이 끝나기를 기다린다
        case exiting(since: Date)
        /// 셸에 이어 열기 명령을 넣었고 claude·codex 가 다시 뜨기를 기다린다
        case relaunching(since: Date)
    }

    public enum Step: Equatable {
        case wait
        /// 프로그램이 끝났다: 셸에 명령을 넣는다
        case relaunch
        case finished
        case failed(String)
    }

    /// 목록을 받을 때마다 다음 할 일을 정한다.
    /// - programGone: 끝냈던 claude·codex 프로세스가 사라지고 셸만 남았다
    /// - agentBack: 다시 연 claude·codex 가 세션과 짝지어졌다
    public static func step(_ phase: Phase, now: Date, paneAlive: Bool, programGone: Bool, agentBack: Bool) -> Step {
        guard paneAlive else { return .failed("화면이 닫힘") }
        switch phase {
        case .exiting(let since):
            if programGone { return .relaunch }
            return now.timeIntervalSince(since) > exitTimeout ? .failed("끝나지 않음") : .wait
        case .relaunching(let since):
            if agentBack || now.timeIntervalSince(since) > relaunchTimeout { return .finished }
            return .wait
        }
    }
}
