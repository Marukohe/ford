import Foundation
import XCTest

@testable import FordKit

final class RuleTests: XCTestCase {
    func testOpenArgumentsUseExplicitOpenAndSeparateValues() {
        let rule = Rule(
            name: "web", host: "list", jump: "admin@bastion:2222",
            mappings: [PortMapping(local: 3000, remote: 3000), PortMapping(local: 8080, remote: 80)],
            socks: [1080], reverseSocks: [1081], bind: "0.0.0.0", retry: 5)
        XCTAssertEqual(rule.openArguments, [
            "open", "list", "3000", "8080:80", "--socks", "1080", "--reverse-socks", "1081",
            "--name", "web", "--jump", "admin@bastion:2222", "--bind", "0.0.0.0", "--retry=5",
        ])
    }

    func testRejectsHostsThatCouldBecomeOptions() {
        for host in ["-oProxyCommand=x", "a b", "user@", "@host", "a@b@c", "host;rm", "", "fe80::1"] {
            XCTAssertThrowsError(try Rule(name: "x", host: host, mappings: [.init(local: 1, remote: 1)]).validate(),
                                 host)
        }
        XCTAssertNoThrow(try Rule(name: "x", host: "user@dev-box.example", mappings: [.init(local: 1, remote: 1)])
            .validate())
    }

    func testValidatesNamesJumpBindAndPorts() {
        let base = Rule(name: "web", host: "devbox", mappings: [.init(local: 3000, remote: 3000)])
        XCTAssertNoThrow(try base.validate())

        var rule = base
        rule.name = "has space"
        XCTAssertThrowsError(try rule.validate())
        rule.name = String(repeating: "a", count: 65)
        XCTAssertThrowsError(try rule.validate())

        rule = base
        rule.jump = "user@-bad"
        XCTAssertThrowsError(try rule.validate())
        rule.jump = "bastion:0"
        XCTAssertThrowsError(try rule.validate())

        rule = base
        rule.bind = "256.0.0.1"
        XCTAssertThrowsError(try rule.validate())
        rule.bind = "01.2.3.4"
        XCTAssertThrowsError(try rule.validate())

        rule = base
        rule.socks = [3000]
        XCTAssertThrowsError(try rule.validate(), "local mapping and SOCKS share a namespace")
        rule.socks = []
        rule.mappings = []
        XCTAssertThrowsError(try rule.validate(), "a rule needs at least one listener")
        rule.reverseSocks = [1081]
        XCTAssertNoThrow(try rule.validate())
        rule.bind = "0.0.0.0"
        XCTAssertThrowsError(try rule.validate(), "bind requires a local listener")
    }

    func testParsesEditorText() throws {
        XCTAssertEqual(try RuleText.mappings("3000, 8080:80"), [.init(local: 3000, remote: 3000),
                                                               .init(local: 8080, remote: 80)])
        XCTAssertEqual(try RuleText.ports(" 1080 1081 "), [1080, 1081])
        let remoteTarget = try RuleText.mappings("15900:192.168.50.20:5900")
        XCTAssertEqual(remoteTarget, [.init(local: 15900, targetHost: "192.168.50.20", remote: 5900)])
        XCTAssertEqual(RuleText.format(remoteTarget), "15900:192.168.50.20:5900")
        for text in ["0", "65536", "a", ":80", "+80", "1:-oProxyCommand=x:2", "1:.a:2", "1:a:b:2", "1:host:0",
                     "1:é:2", "1::2"] {
            XCTAssertThrowsError(try RuleText.mappings(text), text)
        }
    }

    func testTargetHostReachesFordArgumentsAndSessions() throws {
        let mapping = PortMapping(local: 15900, targetHost: "192.168.50.20", remote: 5900)
        let rule = Rule(name: "vnc", host: "personal", mappings: [mapping])
        XCTAssertNoThrow(try rule.validate())
        XCTAssertTrue(rule.openArguments.contains("15900:192.168.50.20:5900"), "\(rule.openArguments)")
        let json = """
        [{"id":"0123456789abcdef","name":"vnc","host":"personal",
          "mappings":[{"local":15900,"target_host":"192.168.50.20","remote":5900}],"state":"running",
          "created_at":10,"cleanup_complete":false,"forwarding":"unverified","target":"unverified"}]
        """
        let session = try XCTUnwrap(Session.decodeList(Data(json.utf8)).first)
        XCTAssertEqual(session.mappings, [mapping])
        XCTAssertTrue(session.matches(rule))
        let stored = try JSONDecoder().decode(Rule.self, from: JSONEncoder().encode(rule))
        XCTAssertEqual(stored.mappings, [mapping])
        let old = try JSONDecoder().decode(PortMapping.self, from: Data(#"{"local":1,"remote":2}"#.utf8))
        XCTAssertNil(old.targetHost, "rules saved by earlier versions still load")
        var invalid = rule
        invalid.mappings = [PortMapping(local: 1, targetHost: "a b", remote: 2)]
        XCTAssertThrowsError(try invalid.validate())
    }
}

final class SessionTests: XCTestCase {
    func testDecodesListOutputAndMatchesRules() throws {
        let json = """
        [{"schema":1,"id":"0123456789abcdef","name":"web","host":"devbox","mappings":[{"local":8080,"remote":80}],
          "bind":"0.0.0.0","socks":[1080],"state":"running","created_at":10,"updated_at":11,"supervisor_pid":1,
          "ssh_pid":2,"exit_code":null,"exit_signal":null,"error":null,"cleanup_complete":false,
          "forwarding":"unverified","target":"unverified","log_path":"/tmp/x.log"},
         {"schema":1,"id":"ffff","name":"web","host":"devbox","mappings":[{"local":8080,"remote":80}],
          "state":"failed","created_at":5,"updated_at":6,"supervisor_pid":null,"ssh_pid":null,"exit_code":255,
          "exit_signal":null,"error":"ssh exited","cleanup_complete":true,"forwarding":"unverified",
          "target":"unverified","log_path":"/tmp/y.log"}]
        """
        let sessions = try Session.decodeList(Data(json.utf8))
        XCTAssertEqual(sessions.count, 2)
        XCTAssertTrue(sessions[0].isActive)
        XCTAssertTrue(sessions[1].isTerminal)
        XCTAssertEqual(sessions[0].stateDetail, "running (SSH process alive; forwarding unverified)")

        var rule = Rule(name: "web", host: "devbox", mappings: [.init(local: 8080, remote: 80)], socks: [1080],
                        bind: "0.0.0.0")
        XCTAssertEqual(rule.session(in: sessions)?.id, "0123456789abcdef", "active session wins over history")
        XCTAssertTrue(sessions[0].matches(rule))
        rule.bind = nil
        XCTAssertFalse(sessions[0].matches(rule))
        XCTAssertTrue(sessions[1].matches(Rule(name: "web", host: "devbox", mappings: [.init(local: 8080, remote: 80)],
                                               bind: "127.0.0.1")), "default bind equals explicit loopback")
    }
}

final class RuleStoreTests: XCTestCase {
    func testRoundTripsWithPrivatePermissions() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RuleStore(url: directory.appending(path: "ford/rules.json"))
        XCTAssertEqual(try store.load(), [])
        let rules = [Rule(name: "web", host: "devbox", mappings: [.init(local: 3000, remote: 3000)], retry: 10)]
        try store.save(rules)
        XCTAssertEqual(try store.load(), rules)
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
}

/// Exercises the process runner against a stand-in executable so no SSH or ford state is touched.
final class FordCLITests: XCTestCase {
    func testCollectsOutputAndExitStatus() async throws {
        let cli = FordCLI(executable: URL(fileURLWithPath: "/bin/sh"))
        let result = try await cli.run(["-c", "echo out; echo err >&2; exit 3"], timeout: 10)
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(result.stdout, "out\n")
        XCTAssertEqual(result.failureMessage, "err")
    }

    func testTimesOutWithoutClaimingSuccess() async {
        let cli = FordCLI(executable: URL(fileURLWithPath: "/bin/sleep"))
        do {
            _ = try await cli.run(["5"], timeout: 0.2)
            XCTFail("expected timeout")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("outcome is unknown"))
        }
    }
}

/// End-to-end lifecycle through a real ford build and a stand-in `ssh`. Set FORD_TEST_BIN to the ford executable,
/// for example `FORD_TEST_BIN=$PWD/../target/debug/ford swift test`. Skipped otherwise.
final class FordIntegrationTests: XCTestCase {
    func testOpenListCloseThroughRealFord() async throws {
        guard let bin = ProcessInfo.processInfo.environment["FORD_TEST_BIN"] else {
            throw XCTSkip("FORD_TEST_BIN is not set")
        }
        // Short root path: Unix socket paths have a small length limit.
        let root = URL(fileURLWithPath: "/private/tmp/fordbar-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["home", "run", "state", "bin"] {
            try FileManager.default.createDirectory(
                at: root.appending(path: name), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        let ssh = root.appending(path: "bin/ssh")
        try """
        #!/bin/sh
        if [ "$1" = -G ]; then printf 'hostname probe.invalid\\nforkafterauthentication no\\n'; exit 0; fi
        printf 'fake ssh started\\n' >&2
        exec sleep 300
        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)

        let cli = FordCLI(executable: URL(fileURLWithPath: bin), environment: [
            "HOME": root.appending(path: "home").path,
            "XDG_RUNTIME_DIR": root.appending(path: "run").path,
            "XDG_STATE_HOME": root.appending(path: "state").path,
            "PATH": root.appending(path: "bin").path + ":/usr/bin:/bin",
        ])
        let rule = Rule(name: "web", host: "devbox", mappings: [.init(local: 47123, remote: 80)], retry: 3)

        let opened = try await cli.open(rule)
        XCTAssertTrue(opened.succeeded, opened.failureMessage)
        var sessions = try await cli.list()
        var session = try XCTUnwrap(rule.session(in: sessions))
        XCTAssertTrue(session.isActive)
        XCTAssertTrue(session.matches(rule))

        let duplicate = try await cli.open(rule)
        XCTAssertFalse(duplicate.succeeded, "ford rejects an active name conflict")

        let logs = try await cli.logs(id: session.id)
        XCTAssertTrue(logs.stdout.contains("fake ssh started"), logs.stdout)

        let closed = try await cli.close(id: session.id)
        XCTAssertTrue(closed.succeeded, closed.failureMessage)
        sessions = try await cli.list()
        session = try XCTUnwrap(rule.session(in: sessions))
        XCTAssertEqual(session.state, "closed")
        XCTAssertTrue(session.isTerminal)
    }
}

final class SSHConfigTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appending(path: ".ssh/conf.d"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ path: String, _ text: String) throws {
        try text.write(to: home.appending(path: path), atomically: true, encoding: .utf8)
    }

    private func hosts() throws -> [SSHHost] {
        try SSHConfig.hosts(in: SSHConfig.userConfig(home: home), home: home)
    }

    func testListsConcreteAliasesWithDetails() throws {
        try write(".ssh/config", """
        # personal hosts
        Host devbox dev
            HostName 10.0.0.5
            User deploy
            Port 2222
            HostName ignored.example

        host=web-1
          hostname = web1.example.com

        Host *.internal !bastion ?x *
            User nobody
        Host -oProxyCommand=evil "quoted"
        Match host foo
            User matched
        Host bastion
        """)
        let found = try hosts()
        XCTAssertEqual(found.map(\.alias), ["devbox", "dev", "web-1", "quoted", "bastion"])
        XCTAssertEqual(found[0].detail, "deploy@10.0.0.5:2222", "first value wins, as in ssh")
        XCTAssertEqual(found[2].detail, "web1.example.com")
        XCTAssertNil(found[4].detail, "Match settings do not leak into the next Host")
    }

    func testFollowsIncludesRelativeToSSHDirectoryOnce() throws {
        try write(".ssh/config", """
        Include conf.d/*.conf
        Include ~/.ssh/config
        Host main
        Host shared
          User first
        """)
        try write(".ssh/conf.d/a.conf", "Host alpha\n  HostName a.example\nHost shared\n  User from-include\n")
        try write(".ssh/conf.d/b.conf", "Include ../config\nHost beta\n")
        let found = try hosts()
        XCTAssertEqual(found.map(\.alias), ["alpha", "shared", "beta", "main"])
        XCTAssertEqual(found[1].user, "from-include", "the earlier definition is kept")
    }

    func testMissingConfigIsEmpty() throws {
        XCTAssertEqual(try hosts(), [])
    }
}

final class FordBatchIntegrationTests: XCTestCase {
    /// Opens a group through real ford, then closes its active sessions. Requires FORD_TEST_BIN like the test above.
    func testGroupOpenAndCloseThroughRealFord() async throws {
        guard let bin = ProcessInfo.processInfo.environment["FORD_TEST_BIN"] else {
            throw XCTSkip("FORD_TEST_BIN is not set")
        }
        let root = URL(fileURLWithPath: "/private/tmp/fordbat-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["home", "run", "state", "bin"] {
            try FileManager.default.createDirectory(
                at: root.appending(path: name), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        let ssh = root.appending(path: "bin/ssh")
        try """
        #!/bin/sh
        if [ "$1" = -G ]; then printf 'hostname probe.invalid\\nforkafterauthentication no\\n'; exit 0; fi
        exec sleep 300
        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
        let cli = FordCLI(executable: URL(fileURLWithPath: bin), environment: [
            "HOME": root.appending(path: "home").path,
            "XDG_RUNTIME_DIR": root.appending(path: "run").path,
            "XDG_STATE_HOME": root.appending(path: "state").path,
            "PATH": root.appending(path: "bin").path + ":/usr/bin:/bin",
        ])
        let rules = [
            Rule(name: "g1", host: "devbox", mappings: [.init(local: 47131, remote: 1)], group: "work"),
            Rule(name: "g2", host: "devbox", mappings: [.init(local: 47132, remote: 2)], group: "work"),
        ]

        var sessions = try await cli.list()
        for rule in Rule.needingOpen(rules, sessions: sessions) {
            let result = try await cli.open(rule)
            XCTAssertTrue(result.succeeded, result.failureMessage)
        }
        sessions = try await cli.list()
        XCTAssertEqual(Rule.needingOpen(rules, sessions: sessions).count, 0, "a second Open All has nothing to do")
        let active = Rule.activeSessions(of: rules, in: sessions)
        XCTAssertEqual(active.count, 2)

        for session in active {
            let result = try await cli.close(id: session.id)
            XCTAssertTrue(result.succeeded, result.failureMessage)
        }
        sessions = try await cli.list()
        XCTAssertEqual(Rule.activeSessions(of: rules, in: sessions).count, 0)
    }
}

final class RuleGroupTests: XCTestCase {
    private func rule(_ name: String, _ group: String?, port: UInt16) -> Rule {
        Rule(name: name, host: "devbox", mappings: [.init(local: port, remote: port)], group: group)
    }

    func testGroupsSortByNameWithUngroupedLast() {
        let rules = [rule("a", nil, port: 1), rule("b", "work", port: 2), rule("c", "Alpha", port: 3),
                     rule("d", "work", port: 4), rule("e", nil, port: 5)]
        let groups = RuleGroup.grouping(rules)
        XCTAssertEqual(groups.map(\.name), ["Alpha", "work", nil])
        XCTAssertEqual(groups[1].rules.map(\.name), ["b", "d"], "saved order is kept within a group")
        XCTAssertEqual(groups[2].rules.map(\.name), ["a", "e"])
        XCTAssertEqual(RuleGroup.grouping([]).count, 0)
    }

    func testBatchSelectionSkipsActiveSessionsAndTargetsOnlyActiveOnes() throws {
        let json = """
        [{"id":"1","name":"a","host":"devbox","mappings":[{"local":1,"remote":1}],"state":"running","created_at":1,
          "cleanup_complete":false,"forwarding":"unverified","target":"unverified"},
         {"id":"2","name":"b","host":"other","mappings":[{"local":9,"remote":9}],"state":"retrying","created_at":1,
          "cleanup_complete":false,"forwarding":"unverified","target":"unverified"},
         {"id":"3","name":"c","host":"devbox","mappings":[{"local":3,"remote":3}],"state":"failed","created_at":1,
          "cleanup_complete":true,"forwarding":"unverified","target":"unverified"}]
        """
        let sessions = try Session.decodeList(Data(json.utf8))
        let rules = [rule("a", "g", port: 1), rule("b", "g", port: 2), rule("c", "g", port: 3), rule("d", "g", port: 4)]
        XCTAssertEqual(Rule.needingOpen(rules, sessions: sessions).map(\.name), ["c", "d"],
                       "active sessions, even with different settings, are not reopened")
        XCTAssertEqual(Rule.activeSessions(of: rules, in: sessions).map(\.id), ["1", "2"])
    }

    func testGroupValidationAndBackwardCompatibleDecoding() throws {
        var r = rule("web", "Work VPN", port: 3000)
        XCTAssertNoThrow(try r.validate())
        for group in ["", " padded", String(repeating: "x", count: 65), "tab\there"] {
            r.group = group
            XCTAssertThrowsError(try r.validate(), group)
        }
        let old = #"{"id":"7C3B1C3E-4F44-4B7E-9D1F-0B7B2B5B6E11","name":"web","host":"devbox","#
            + #""mappings":[{"local":3000,"remote":3000}],"socks":[],"reverseSocks":[]}"#
        let decoded = try JSONDecoder().decode(Rule.self, from: Data(old.utf8))
        XCTAssertNil(decoded.group, "rules saved before groups still load")
    }
}

/// Binds a Unix domain socket at `path` and returns its descriptor; the caller closes it.
private func bindUnixSocket(_ path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw XCTSkip("cannot create socket") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw XCTSkip("socket path too long") }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: bytes)
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    XCTAssertEqual(result, 0, String(cString: strerror(errno)))
    return fd
}

final class SSHAgentTests: XCTestCase {
    func testEnvironmentOverridesOnlyWhenASocketIsChosen() {
        let base = ["SSH_AUTH_SOCK": "/launchd/Listeners", "HOME": "/Users/x"]
        XCTAssertEqual(SSHAgent.environment(base: base, socket: nil), base)
        XCTAssertEqual(SSHAgent.environment(base: base, socket: ""), base)
        XCTAssertEqual(SSHAgent.environment(base: base, socket: "/s/agent.sock")["SSH_AUTH_SOCK"], "/s/agent.sock")
        XCTAssertEqual(SSHAgent.environment(base: base, socket: "/s/agent.sock")["HOME"], "/Users/x")
        XCTAssertEqual(SSHAgent.expand("~/a/b", home: URL(fileURLWithPath: "/Users/x")), "/Users/x/a/b")
        XCTAssertEqual(SSHAgent.expand("/abs", home: URL(fileURLWithPath: "/Users/x")), "/abs")
    }

    func testDetectsSecretiveOnlyWhenItsSocketExists() throws {
        // Short root: Unix socket paths are limited to 104 bytes on macOS.
        let home = URL(fileURLWithPath: "/private/tmp/fa-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: home) }
        let directory = home.appending(path: "Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appending(path: "socket.ssh").path
        XCTAssertEqual(SSHAgent.detected(home: home), [])

        FileManager.default.createFile(atPath: path, contents: Data())
        XCTAssertFalse(SSHAgent.isSocket(path), "a regular file is not an agent")
        XCTAssertEqual(SSHAgent.detected(home: home), [])
        try FileManager.default.removeItem(atPath: path)

        let fd = try bindUnixSocket(path)
        defer { close(fd) }
        XCTAssertTrue(SSHAgent.isSocket(path))
        XCTAssertEqual(SSHAgent.detected(home: home).map(\.name), ["Secretive"])
        XCTAssertFalse(SSHAgent.isSocket("relative/socket.ssh"))
        XCTAssertEqual(SSHAgent.known(home: home).map(\.name), ["Secretive", "1Password"],
                       "known agents are listed even when not running")
    }

    func testRuleAgentIsOptionalPerRuleAndValidated() throws {
        let base = ["SSH_AUTH_SOCK": "/launchd/Listeners"]
        var plain = Rule(name: "web", host: "devbox", mappings: [.init(local: 3000, remote: 3000)])
        XCTAssertEqual(plain.environment(base: base)["SSH_AUTH_SOCK"], "/launchd/Listeners")
        var secretive = plain
        secretive.name = "db"
        secretive.agent = "/Users/x/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh"
        XCTAssertNoThrow(try secretive.validate())
        XCTAssertEqual(secretive.environment(base: base)["SSH_AUTH_SOCK"], secretive.agent)
        XCTAssertEqual(plain.environment(base: base)["SSH_AUTH_SOCK"], "/launchd/Listeners",
                       "one rule's agent does not affect another")
        XCTAssertFalse(secretive.openArguments.contains { $0.contains("socket") }, "the agent is not an argument")
        for bad in ["relative.sock", "~/agent.sock", "/tmp/a\nb"] {
            plain.agent = bad
            XCTAssertThrowsError(try plain.validate(), bad)
        }
        let old = #"{"id":"7C3B1C3E-4F44-4B7E-9D1F-0B7B2B5B6E11","name":"web","host":"devbox","#
            + #""mappings":[{"local":3000,"remote":3000}],"socks":[],"reverseSocks":[]}"#
        XCTAssertNil(try JSONDecoder().decode(Rule.self, from: Data(old.utf8)).agent)
        let saved = try JSONDecoder().decode(Rule.self, from: JSONEncoder().encode(secretive))
        XCTAssertEqual(saved.agent, secretive.agent)
    }
}

final class SSHHintsTests: XCTestCase {
    func testExplainsBlockedContainerReadsOnly() {
        let blocked = """
            ford: SSH attempt 1 using /usr/bin/ssh
            Load key "/Users/x/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/PublicKeys/ab.pub": \
            Operation not permitted
            user@host: Permission denied (publickey).
            """
        let hints = SSHHints.hints(for: blocked)
        XCTAssertEqual(hints.count, 1)
        XCTAssertTrue(hints[0].contains("PublicKeys/ab.pub"), hints[0])
        XCTAssertTrue(hints[0].contains("IdentityFile"))
        XCTAssertEqual(SSHHints.hints(for: "user@host: Permission denied (publickey)."), [])
        XCTAssertEqual(SSHHints.hints(for: #"Load key "/Users/x/.ssh/id": Operation not permitted"#), [],
                       "only other apps' containers are protected this way")
    }
}

/// The chosen agent must reach ssh through ford's detached supervisor, not just the ford CLI process.
final class AgentIntegrationTests: XCTestCase {
    func testRuleAgentSocketReachesSSH() async throws {
        guard let bin = ProcessInfo.processInfo.environment["FORD_TEST_BIN"] else {
            throw XCTSkip("FORD_TEST_BIN is not set")
        }
        let root = URL(fileURLWithPath: "/private/tmp/fordag-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["home", "run", "state", "bin"] {
            try FileManager.default.createDirectory(
                at: root.appending(path: name), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        let ssh = root.appending(path: "bin/ssh")
        try """
        #!/bin/sh
        if [ "$1" = -G ]; then printf 'hostname probe.invalid\\nforkafterauthentication no\\n'; exit 0; fi
        printf 'agent=%s\\n' "$SSH_AUTH_SOCK" >&2
        exec sleep 300
        """.write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
        let agent = root.appending(path: "agent.sock").path
        let base = [
            "HOME": root.appending(path: "home").path,
            "XDG_RUNTIME_DIR": root.appending(path: "run").path,
            "XDG_STATE_HOME": root.appending(path: "state").path,
            "PATH": root.appending(path: "bin").path + ":/usr/bin:/bin",
            "SSH_AUTH_SOCK": "/launchd/default/Listeners",
        ]
        let rule = Rule(name: "agent", host: "devbox", mappings: [.init(local: 47141, remote: 1)], agent: agent)
        let cli = FordCLI(executable: URL(fileURLWithPath: bin), environment: rule.environment(base: base))

        let opened = try await cli.open(rule)
        XCTAssertTrue(opened.succeeded, opened.failureMessage)
        let sessions = try await cli.list()
        let session = try XCTUnwrap(rule.session(in: sessions))
        var logs = ""
        for _ in 0..<50 where !logs.contains("agent=") {
            logs = try await cli.logs(id: session.id).stdout
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(logs.contains("agent=\(agent)"), logs)
        XCTAssertFalse(logs.contains("/launchd/default/Listeners"))
        let closed = try await cli.close(id: session.id)
        XCTAssertTrue(closed.succeeded, closed.failureMessage)
    }
}

final class AppUpdateTests: XCTestCase {
    private let digest = String(repeating: "ab", count: 32)

    func testParsesTheDiskImageFromReleaseChecksums() throws {
        let manifest = """
            \(digest)  ford-v0.5.2-aarch64-apple-darwin.tar.gz
            \(digest)  ford-v0.5.2-macos-arm64.dmg
            \(digest)  ford-v0.5.2-x86_64-unknown-linux-musl.tar.gz
            """
        let release = try AppUpdater.parse(manifest: manifest)
        XCTAssertEqual(release, AppRelease(version: "0.5.2", diskImage: "ford-v0.5.2-macos-arm64.dmg", sha256: digest))
        XCTAssertEqual(AppUpdater().diskImageURL(release).absoluteString,
                       "https://github.com/Marukohe/ford/releases/download/v0.5.2/ford-v0.5.2-macos-arm64.dmg")

        XCTAssertThrowsError(try AppUpdater.parse(manifest: "\(digest)  ford-v0.5.2-aarch64-apple-darwin.tar.gz"))
        XCTAssertThrowsError(try AppUpdater.parse(manifest: "ABC  ford-v0.5.2-macos-arm64.dmg"))
        XCTAssertThrowsError(try AppUpdater.parse(manifest: "\(digest.uppercased())  ford-v0.5.2-macos-arm64.dmg"))
        XCTAssertThrowsError(try AppUpdater.parse(
            manifest: "\(digest)  ford-v0.5.2-macos-arm64.dmg\n\(digest)  ford-v0.5.3-macos-arm64.dmg"))
        XCTAssertThrowsError(try AppUpdater.parse(manifest: "\(digest)  ford-v0.5-macos-arm64.dmg"))
    }

    func testComparesVersions() {
        XCTAssertTrue(AppUpdater.isNewer("0.5.2", than: "0.5.1"))
        XCTAssertTrue(AppUpdater.isNewer("0.10.0", than: "0.9.9"), "numeric, not lexical")
        XCTAssertTrue(AppUpdater.isNewer("1.0.0", than: "1.0.0-rc.1"))
        XCTAssertFalse(AppUpdater.isNewer("0.5.1", than: "0.5.1"))
        XCTAssertFalse(AppUpdater.isNewer("0.5.0", than: "0.5.1"), "never downgrade")
        XCTAssertFalse(AppUpdater.isNewer("1.0.0-rc.1", than: "1.0.0"))
        XCTAssertFalse(AppUpdater.isNewer("garbage", than: "0.5.1"))
    }

    func testRefusesLocationsItCannotReplace() {
        XCTAssertThrowsError(try AppUpdater.checkInstallLocation(URL(fileURLWithPath: "/usr/local/bin/FordBar")))
        XCTAssertThrowsError(try AppUpdater.checkInstallLocation(
            URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1234/d/ford.app")))
        XCTAssertThrowsError(try AppUpdater.checkInstallLocation(URL(fileURLWithPath: "/System/Applications/ford.app")))
    }
}

/// Installs a real disk image served from file URLs laid out like GitHub releases. Needs hdiutil and FORD_TEST_BIN.
final class AppUpdateIntegrationTests: XCTestCase {
    func testDownloadsVerifiesAndSwapsTheApp() async throws {
        guard let bin = ProcessInfo.processInfo.environment["FORD_TEST_BIN"] else {
            throw XCTSkip("FORD_TEST_BIN is not set")
        }
        let fordVersion = try await Subprocess.run(URL(fileURLWithPath: bin), ["--version"], timeout: 15).stdout
        let version = String(fordVersion.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst("ford ".count))
        let root = URL(fileURLWithPath: "/private/tmp/fordup-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }

        let image = root.appending(path: "image")
        try makeApp(at: image.appending(path: "ford.app"), version: version, ford: URL(fileURLWithPath: bin))
        let name = "ford-v\(version)-macos-arm64.dmg"
        let releases = root.appending(path: "repo/releases")
        let assets = releases.appending(path: "download/v\(version)")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        try await run("hdiutil", ["create", "-quiet", "-fs", "HFS+", "-format", "UDZO", "-volname", "ford",
                                  "-srcfolder", image.path, assets.appending(path: name).path])
        let digest = try AppUpdater.sha256(of: assets.appending(path: name))
        let latest = releases.appending(path: "latest/download")
        try FileManager.default.createDirectory(at: latest, withIntermediateDirectories: true)

        let applications = root.appending(path: "Applications")
        let installed = applications.appending(path: "ford.app")
        try makeApp(at: installed, version: "0.0.1", ford: URL(fileURLWithPath: bin))
        let updater = AppUpdater(repository: root.appending(path: "repo"))

        // A checksum mismatch stops before anything is replaced.
        try "\(String(repeating: "0", count: 64))  \(name)\n"
            .write(to: latest.appending(path: "SHA256SUMS"), atomically: true, encoding: .utf8)
        let bad = try await updater.latest()
        let badWork = root.appending(path: "work-bad")
        try FileManager.default.createDirectory(at: badWork, withIntermediateDirectories: true)
        do {
            _ = try await updater.download(bad, into: badWork)
            XCTFail("a mismatched checksum must be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Checksum mismatch"), error.localizedDescription)
        }
        XCTAssertEqual(try bundleVersion(installed), "0.0.1")

        try "\(digest)  \(name)\n".write(to: latest.appending(path: "SHA256SUMS"), atomically: true, encoding: .utf8)
        let release = try await updater.latest()
        XCTAssertEqual(release.version, version)
        XCTAssertTrue(AppUpdater.isNewer(release.version, than: "0.0.1"))
        let work = root.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let downloaded = try await updater.download(release, into: work)
        try await updater.install(diskImage: downloaded, release: release, replacing: installed, work: work)

        XCTAssertEqual(try bundleVersion(installed), version)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: applications.path), ["ford.app"],
                       "the staged copy and the previous app are removed")
        let mounts = try await run("hdiutil", ["info"])
        XCTAssertFalse(mounts.contains(work.appending(path: "mount").path), "the disk image is detached")

        // An app that is not ford is rejected and the installed app stays.
        try makeApp(at: image.appending(path: "ford.app"), version: version, ford: URL(fileURLWithPath: bin),
                     identifier: "example.other")
        do {
            try await AppUpdater.validate(app: image.appending(path: "ford.app"), version: version)
            XCTFail("another bundle identifier must be rejected")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not ford"), error.localizedDescription)
        }
    }

    private func makeApp(at app: URL, version: String, ford: URL, identifier: String = AppUpdater.bundleIdentifier)
        throws
    {
        try? FileManager.default.removeItem(at: app)
        let macOS = app.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appending(path: "FordBar"))
        try FileManager.default.copyItem(at: ford, to: macOS.appending(path: "ford"))
        let info: NSDictionary = [
            "CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleVersion": version,
            "CFBundleExecutable": "FordBar", "CFBundlePackageType": "APPL",
        ]
        try info.write(to: app.appending(path: "Contents/Info.plist"))
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", macOS.appending(path: "ford").path]
        try sign.run()
        sign.waitUntilExit()
        let bundle = Process()
        bundle.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        bundle.arguments = ["--force", "--sign", "-", app.path]
        try bundle.run()
        bundle.waitUntilExit()
        XCTAssertEqual(bundle.terminationStatus, 0, "ad hoc signing the test app")
    }

    private func bundleVersion(_ app: URL) throws -> String? {
        (NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any])?[
            "CFBundleShortVersionString"] as? String
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) async throws -> String {
        let result = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/\(tool)"), arguments, timeout: 120)
        XCTAssertTrue(result.succeeded, "\(tool): \(result.stderr)")
        return result.stdout
    }
}

final class ContainerAccessTests: XCTestCase {
    func testFindsContainerIdentitiesInRealSSHOutput() async throws {
        let root = URL(fileURLWithPath: "/private/tmp/fordca-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = root.appending(path: "config")
        try """
            Host personal
              HostName 192.0.2.10
              IdentitiesOnly yes
              IdentityFile ~/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/PublicKeys/ab.pub
              IdentityFile "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/work.pub"
              IdentityFile %d/.ssh/id_ed25519
              CertificateFile %d/Library/Containers/com.example.Vault/Data/cert.pub
            """.write(to: config, atomically: true, encoding: .utf8)
        let result = try await Subprocess.run(
            URL(fileURLWithPath: "/usr/bin/ssh"), ["-G", "-F", config.path, "--", "personal"], timeout: 10)
        XCTAssertTrue(result.succeeded, result.stderr)

        let home = FileManager.default.homeDirectoryForCurrentUser
        let files = ContainerAccess.protectedFiles(sshConfig: result.stdout, home: home)
        XCTAssertEqual(files, [
            home.appending(path: "Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/PublicKeys/ab.pub").path,
            home.appending(path: "Library/Group Containers/2BUA8C4S2C.com.1password/t/work.pub").path,
            home.appending(path: "Library/Containers/com.example.Vault/Data/cert.pub").path,
        ], "keys in ~/.ssh are not container files")
        XCTAssertEqual(files.map { ContainerAccess.owner(of: $0, home: home) }, ["Secretive", "1Password",
                                                                                   "com.example.Vault"])
        XCTAssertNil(ContainerAccess.owner(of: home.appending(path: ".ssh/id_ed25519").path, home: home))
    }

    func testJumpHostArgumentsAndCopyCommand() {
        XCTAssertEqual(ContainerAccess.sshConfigArguments(host: "devbox"), ["-G", "--", "devbox"])
        XCTAssertEqual(ContainerAccess.sshConfigArguments(host: "me@bastion:2222", isJump: true),
                       ["-G", "-p", "2222", "--", "me@bastion"])
        XCTAssertEqual(ContainerAccess.copyCommand(for: "/a/it's.pub"), #"cp '/a/it'\''s.pub' ~/.ssh/"#)
    }

    func testPermissionErrorsAreBlockedButMissingFilesAreNot() throws {
        let root = URL(fileURLWithPath: "/private/tmp/fordcr-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let key = root.appending(path: "key.pub")
        try "ssh-ed25519 AAAA test".write(to: key, atomically: true, encoding: .utf8)
        XCTAssertTrue(ContainerAccess.canRead(key.path))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: key.path)
        XCTAssertFalse(ContainerAccess.canRead(key.path), "a file ssh cannot open is reported")
        XCTAssertTrue(ContainerAccess.canRead(root.appending(path: "missing.pub").path), "ssh skips missing files")
        XCTAssertNil(ContainerAccess.permits(root.appending(path: "missing.pub").path),
                     "a missing file says nothing about permission")
    }

    func testFullDiskAccessProbeMatchesTheSystemDatabase() throws {
        let database = "/Library/Application Support/com.apple.TCC/TCC.db"
        try XCTSkipUnless(FileManager.default.fileExists(atPath: database), "no system TCC database")
        // The file is readable by everyone in POSIX terms, so only Full Disk Access decides. The test runner may or
        // may not have it; the probe must give a definite answer either way.
        XCTAssertNotNil(ContainerAccess.hasFullDiskAccess())
    }
}
