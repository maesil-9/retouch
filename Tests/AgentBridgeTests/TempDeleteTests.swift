import Foundation
import Testing
@testable import AgentBridge

/// 항상 묻기의 rm: 임시 폴더 안만 지우면 묻지 않는다
@Suite struct TempDeleteTests {
    let list = AskList(patterns: ["Bash(rm:*)"])
    /// 진짜로 있는 임시 폴더 (/tmp 아래). 명령 안의 @를 이 폴더의 w로 바꾼다
    let base: String
    var w: String { base + "/w" }

    init() throws {
        base = "/tmp/retouch-td-\(UUID().uuidString)"
        let fm = FileManager.default
        try fm.createDirectory(atPath: base + "/w/sub", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: base + "/w/gen", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: base + "/w/link", withDestinationPath: "/usr")
    }

    func cleanUp() { try? FileManager.default.removeItem(atPath: base) }

    func asks(_ cmd: String, cwd: String? = "/w/proj") -> Bool {
        let json = JSONValue.object([JSONMember("command", .string(cmd.replacingOccurrences(of: "@", with: w)))]).serialized()
        return list.match(toolName: "Bash", toolInputJSON: json, cwd: cwd?.replacingOccurrences(of: "@", with: w)) != nil
    }

    @Test func deletingOnlyInsideTempIsNotAsked() {
        defer { cleanUp() }
        for cmd in ["rm -f @/x.txt", "rm -rf @/sub @/gen", "/bin/rm -f @/x", "rm -f @/*.o", "rm -rf \"@/my dir\"",
                    "rm -f -- @/-x", "rm -rf @", "rm -f @/sub/", "rm -f @/link",
                    "cd @ && rm -f a b && ls", "cd @ && rm -f ./_x.mjs 2>/dev/null; echo ok",
                    "cd @ && cd ./sub && rm x", "cd @/sub && cd .. && rm -rf sub",
                    "x=$(mktemp -d) && rm -rf @/sub", "(rm -f @/a) && ls", "echo $(rm -f @/a)",
                    "if true; then rm -f @/a; fi", "rm -f @/a | cat", "rm -f @/a &&\n  rm -f @/b", "time rm -f @/a",
                    "{ rm -f @/a; }", "docker run --rm x && rm -f @/a", "git commit -m 'x' && rm -f @/a"] {
            #expect(!asks(cmd), "\(cmd)")
        }
        // 작업 폴더가 임시 폴더 안이면 상대 경로도
        #expect(!asks("rm -f gen/a.js", cwd: "@"))
        #expect(!asks("rm -rf build", cwd: "@"))
        #expect(!asks("rm -rf *", cwd: "@"))
        // 명령마다 작업 폴더를 주는 에이전트
        let json = JSONValue.object([JSONMember("command", .string("rm -rf build")), JSONMember("workdir", .string(w))]).serialized()
        #expect(list.match(toolName: "Bash", toolInputJSON: json, cwd: "/w/proj") == nil)
    }

    @Test func theCommandThatPromptedThis() {
        defer { cleanUp() }
        let cmd = #"cd @ && rm -f _drb.mjs && head -3 gen/_measure.mjs && "#
            + #"sed -i '' "s#^import { chromium } from 'playwright';#$(head -1 gen/_measure.mjs | sed 's/[&#]/\\\\&/g')#" gen/_drb.mjs"#
            + #" && head -2 gen/_drb.mjs && node gen/_drb.mjs $PWD/preview8/Confirm5.html"#
        #expect(!asks(cmd))
        // 같은 명령이라도 임시 폴더 밖에서 돌면 묻는다
        #expect(asks(cmd.replacingOccurrences(of: "cd @", with: "cd /w")))
    }

    @Test func anythingOutsideOrUnknownIsStillAsked() {
        defer { cleanUp() }
        for cmd in [
            "rm a.txt", "rm -rf build", "rm -rf /tmp", "rm -rf /tmp/", "rm -rf /private/tmp", "rm -rf /tmp/*",
            "rm -rf @/../../Users/x", "rm -rf @/sub ~/x", "rm -rf ~/tmp/x", "rm -rf @/sub $HOME/y", "rm -rf \"$T\"/x",
            "rm -rf @/sub && rm -rf /w/proj/y", "rm -rf @/{a,..}", "rm -rf @/*/x", "rm -f", "rm @/a -rf",
            "rm -rf /tmp/^w", "rm -f @/nothere/x",
            // cd가 실패했거나 건너뛰었을 수 있다
            "cd @; rm -rf y", "cd @ || exit 1; rm y", "false || cd @ && rm y", "cd @ && true || rm y",
            "cd @ & rm y", "cd @ | rm y", "(cd @ && rm -f a) && rm -f b", "cd lib && rm x", "cd && rm x",
            "cd $D && rm x", "pushd @ && rm x", "! cd @ && rm -rf build",
            // 셸이 작업 폴더를 다르게 옮길 수 있다
            "builtin cd @ && rm -rf build", "command cd @ && rm -rf build", "chdir @ && rm -rf build",
            "cd -P @/link/.. && rm -rf share", "cd @/link/.. && rm -rf share",
            "for i in 1 2; do rm -rf @/a; cd ~/p; done", "while true; do rm -f @/a; done",
            "function cd { builtin cd ~/p; }; cd @ && rm -rf build", "trap 'cd ~/p' DEBUG; rm -rf @/a",
            // 다른 명령을 거치거나 이름만 나온다
            "sudo rm -rf @/sub", "find @ | xargs rm", "echo rm @/sub", "git rm -r @/sub", "command rm @/a",
            "bash -c 'rm -rf @/sub'", "trap 'rm -f @/a' EXIT", "rm -f @/a # rm all",
            "\\rm -f @/a && git rm -r src", "\\rm -f @/a", "'rm' -f @/a", "rm -f @/a; find . -name x -exec rm {} +",
            "rm -f @/a; {rm,-rf,~/x}", "rm -f @/a; $'\\x72m' -rf ~/x", "rm -f @/a; $RM -rf ~/x", "rm -f =git",
            // 링크를 따라가거나 같은 명령에서 만든다
            "rm -rf @/link/", "rm -rf @/link/bin", "rm -rf @/*/", "cd @/link && rm -rf bin",
            "cd @ && ln -s ~ h && rm -rf h/", "ln -sf /etc @/e; rm -rf @/e/x", "cp -R ~/p @/copy && rm -rf @/copy/linked/",
            // 프로젝트의 것을 임시 폴더로 옮겨 와서 지운다
            "mv build @/old && rm -rf @/old", "mv node_modules @/nm && rm -rf @/nm &", "rsync -a --remove-source-files x/ @/x && rm -rf @/x",
            // 셸이 대입이나 명령을 다르게 읽는다
            "X=' -rf ~/x '; rm -f @/a; rm$X=1", "echo ${ cd ~/p; } && rm -rf build", "echo ${| cd ~/p; } && rm -rf build",
            "PATH=@/bin rm -f @/a",
            // 끝까지 읽지 못하거나 셸과 다르게 읽을 수 있다
            "cat <<EOF\nrm -f @/a\nEOF", "rm -f @/a \"unclosed", "diff <(rm -f @/a) x",
            "rm -rf @/a \u{0B} build", "# note\rcd @ &&\nrm -rf build", "git rm -r src;\r\nrm -f @/a",
            "echo \"\u{301} && cd @ && echo \"\u{301} && rm -rf build",
            #"echo ${x:-"}"}" && cd @ && echo "${y:-"}"} && rm -rf build"#,
        ] {
            #expect(asks(cmd), "\(cmd)")
        }
        #expect(asks("rm -f x", cwd: nil))
        #expect(asks("rm -rf build", cwd: "@/link"))
        #expect(asks("rm -rf build", cwd: "@/../w"))
        // 작업 폴더가 임시 폴더 자체면 그 전체를 지우는 것은 묻는다
        #expect(asks("rm -rf *", cwd: "/tmp"))
        #expect(asks("rm -rf .", cwd: "/tmp"))
        #expect(!asks("rm -rf \(base.split(separator: "/").last!)", cwd: "/tmp"))
    }

    @Test func volumesMountedInsideTempAreNotTempFiles() throws {
        defer { cleanUp() }
        let real = try #require(TempDelete.realPath(w))
        let places = TempDelete.Places(roots: TempDelete.defaultRoots, mounts: [[], TempDelete.segments(real + "/sub")])
        #expect(!TempDelete.onlyTemp("rm -rf \(w)/sub", name: "rm", cwd: nil, places: places))
        #expect(!TempDelete.onlyTemp("rm -rf \(w)/sub/x", name: "rm", cwd: nil, places: places))
        #expect(!TempDelete.onlyTemp("rm -rf \(w)", name: "rm", cwd: nil, places: places))
        #expect(!TempDelete.onlyTemp("rm -rf \(w)/*", name: "rm", cwd: nil, places: places))
        #expect(TempDelete.onlyTemp("rm -rf \(w)/gen", name: "rm", cwd: nil, places: places))
        // 이 맥의 마운트 지점을 읽는다 (/는 늘 있다)
        #expect(TempDelete.mountPoints().contains([]))
    }

    @Test func otherRulesAndOtherDeleteCommandsStillWork() {
        defer { cleanUp() }
        let both = AskList(patterns: ["Bash(rm:*)", "Bash(git push:*)"])
        let json = JSONValue.object([JSONMember("command", .string("rm -f \(w)/x && git push"))]).serialized()
        #expect(both.match(toolName: "Bash", toolInputJSON: json, cwd: "/w") == "Bash(git push:*)")
        let more = AskList(patterns: ["Bash(rmdir:*)", "Bash(rm -rf:*)"])
        func m(_ c: String) -> String? {
            let j = JSONValue.object([JSONMember("command", .string(c.replacingOccurrences(of: "@", with: w)))]).serialized()
            return more.match(toolName: "Bash", toolInputJSON: j, cwd: "/w")
        }
        #expect(m("rmdir @/sub") == nil)
        #expect(m("rmdir -p @/sub") == "Bash(rmdir:*)")
        #expect(m("rmdir build") == "Bash(rmdir:*)")
        #expect(m("rm -rf @/sub") == nil)
        #expect(m("rm -rf x") == "Bash(rm -rf:*)")
        // 묻지 않는 쪽으로만 바뀐다: Bash 전체를 묻는 규칙은 그대로
        #expect(AskList(patterns: ["Bash"]).match(toolName: "Bash", toolInputJSON: json, cwd: "/w") == "Bash")
    }

    @Test func countsEveryMention() {
        defer { cleanUp() }
        #expect(AllowList.mentionCount("rm a && rm b; /bin/rm c", "rm") == 3)
        #expect(AllowList.mentionCount("farm rmx --rm", "rm") == 0)
        // \rm도 rm이다 (전에는 \rm -rf ~가 항상 묻기를 빠져나갔다)
        #expect(AllowList.mentionCount("\\rm -rf ~/x", "rm") == 1)
        #expect(AllowList.mentions("x && rm y", "rm"))
    }
}
