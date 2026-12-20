import Foundation
import Testing
@testable import OwlPolishHelper

@Suite("选区轻改 · 隔离命令行")
struct CodexPolisherTests {
    private typealias Failure = CodexPolisher.Failure

    private func withCLI(
        _ script: String, timeout: Duration = .seconds(10),
        run: (CodexPolisher, URL) async throws -> Void
    ) async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let executable = folder.appendingPathComponent("测试 codex")
        let skill = folder.appendingPathComponent("SKILL.md")
        try ("#!/bin/sh\nset -eu\n" + script).write(to: executable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        try "只改选区，不改数字。".write(to: skill, atomically: true, encoding: .utf8)
        try await run(CodexPolisher(executable: executable, skill: skill, timeout: timeout), folder)
    }

    @Test("选区及文风只走标准输入，工作目录用后清理，忽略命令行日志")
    func isolatedRequest() async throws {
        try await withCLI(#"""
        case "$*" in *保留比喻*|*测试选区*|*只改选区*) exit 1 ;; esac
        for flag in --ephemeral --ignore-user-config --output-schema read-only; do
          case "$*" in *"$flag"*) ;; *) exit 2 ;; esac
        done
        test -f schema.json
        pwd > "$(/usr/bin/dirname "$0")/cwd"
        request=$(/bin/cat)
        for expected in 保留比喻 测试选区 只改选区; do
          case "$request" in *"$expected"*) ;; *) exit 3 ;; esac
        done
        echo ignored
        echo ignored >&2
        echo '{"replacement":" 还留着 3 个。 "}' > reply.json
        """#) { cli, folder in
            let reply = try await cli.polish(selection: "测试选区 \"引号\"\n第二行", preferences: ["保留比喻"])
            #expect(reply == " 还留着 3 个。 ")
            let cwd = try String(contentsOf: folder.appendingPathComponent("cwd"), encoding: .utf8)
                .trimmingCharacters(in: .newlines)
            #expect(!FileManager.default.fileExists(atPath: cwd))
        }
    }

    @Test("空选区、超长文本和缺失技能在启动前停止")
    func preflight() async throws {
        try await withCLI(#"touch "$(/usr/bin/dirname "$0")/started""#) { cli, folder in
            for invalid in [" \n", String(repeating: "🙂", count: 4097)] {
                await #expect(throws: Failure.invalidSelection) {
                    try await cli.polish(selection: invalid, preferences: [])
                }
            }
            await #expect(throws: Failure.invalidPreferences) {
                try await cli.polish(selection: "稿子", preferences: Array(repeating: "示例", count: 13))
            }
            try FileManager.default.removeItem(at: folder.appendingPathComponent("SKILL.md"))
            await #expect(throws: Failure.missingSkill) {
                try await cli.polish(selection: "稿子", preferences: [])
            }
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("started").path))
        }
    }

    @Test("异常输出不能成为替换文本", arguments: ["", "plain text", #"{"replacement":"  "}"#])
    func malformedReply(_ reply: String) async throws {
        try await withCLI("echo '\(reply)' > reply.json") { cli, _ in
            await #expect(throws: Failure.invalidResponse) {
                try await cli.polish(selection: "示例", preferences: [])
            }
        }
    }

    @Test("提前退出时不回显错误流，也不因管道关闭而终止")
    func failed() async throws {
        try await withCLI("echo 诊断信息 >&2; exit 7") { cli, _ in
            await #expect(throws: Failure.failed) {
                try await cli.polish(selection: String(repeating: "选", count: 8192), preferences: [])
            }
        }
    }

    @Test("超时和取消均停止等待")
    func cancellation() async throws {
        try await withCLI("exec /bin/sleep 5", timeout: .milliseconds(300)) { cli, _ in
            await #expect(throws: Failure.timeout) {
                try await cli.polish(selection: "示例", preferences: [])
            }
            let task = Task { try await cli.polish(selection: "示例", preferences: []) }
            try await Task.sleep(for: .milliseconds(40))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }
}
