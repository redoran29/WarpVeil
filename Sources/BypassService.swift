import Foundation

// What goes past the VPN. Sets, so a list edited back to what the tunnel already routes compares equal.
struct Bypass: Equatable {
    var domains: Set<String> = []
    // Paths of app bundles.
    var apps: Set<String> = []

    var isEmpty: Bool { domains.isEmpty && apps.isEmpty }
}

enum BypassService {

    // MARK: - sing-box config injection

    // Goes into the sing-box that holds the TUN in front of xray. A TUN connection arrives as an
    // IP destination and its domain exists only after the sniff action, so the rule has to sit
    // after the first `sniff` — before it, it never matches. Only an unconditional one counts: a
    // sniff limited to an inbound or a protocol may never run for the TUN's connections, or never
    // read their SNI.
    // An app is known by its socket, not by the traffic, so its rule goes first and its connections
    // skip the sniff.
    static func injectSingBox(_ json: String, bypass: Bypass) -> String {
        guard !bypass.isEmpty,
              var root = parseJSON(json) else { return json }

        var outbounds = root["outbounds"] as? [[String: Any]] ?? []
        let hasDirectOutbound = outbounds.contains { ($0["tag"] as? String) == "direct" }
        if !hasDirectOutbound {
            outbounds.append(["type": "direct", "tag": "direct"])
            root["outbounds"] = outbounds
        }

        var route = root["route"] as? [String: Any] ?? [:]
        var rules = route["rules"] as? [[String: Any]] ?? []
        if !bypass.domains.isEmpty {
            let sniffIndex: Int
            if let existing = rules.firstIndex(where: isUnconditionalSniff) {
                sniffIndex = existing
            } else {
                rules.insert(["action": "sniff"], at: 0)
                sniffIndex = 0
            }
            let domainRule: [String: Any] = [
                "action": "route",
                "outbound": "direct",
                "domain_suffix": bypass.domains.sorted()
            ]
            rules.insert(domainRule, at: sniffIndex + 1)
        }
        if !bypass.apps.isEmpty {
            let appRule: [String: Any] = [
                "action": "route",
                "outbound": "direct",
                "process_path_regex": bypass.apps.sorted().map(bundlePattern)
            ]
            rules.insert(appRule, at: 0)
        }
        route["rules"] = rules
        root["route"] = route

        return serializeJSON(root) ?? json
    }

    // Every executable inside the bundle: an app's helpers open connections of their own.
    private static func bundlePattern(_ path: String) -> String {
        "^" + NSRegularExpression.escapedPattern(for: path + "/")
    }

    private static func isUnconditionalSniff(_ rule: [String: Any]) -> Bool {
        (rule["action"] as? String) == "sniff" && Set(rule.keys).isSubset(of: ["type", "action", "timeout"])
    }

    // MARK: - TUN address families

    // The TUN mirrors the host's IP families, whatever the stored config says. With no global
    // IPv6 on the host, an IPv6 address here makes macOS hand out AAAA records and a bypassed
    // destination dials direct over IPv6 into "no route to host". With one, the TUN needs it:
    // sing-tun routes IPv6 into the tunnel only when the TUN has an IPv6 address, and without
    // that IPv6 leaves past the VPN.
    static func fitTunToHost(_ json: String, hostHasIPv6: Bool) -> String {
        guard var root = parseJSON(json),
              var inbounds = root["inbounds"] as? [[String: Any]] else { return json }
        for i in inbounds.indices where (inbounds[i]["type"] as? String) == "tun" {
            // sing-box takes a single string here as well as a list.
            let stored = inbounds[i]["address"] as? [String] ?? (inbounds[i]["address"] as? String).map { [$0] } ?? []
            var addresses = stored.filter { !$0.contains(":") }
            if hostHasIPv6 { addresses.append("fdfe:dcba:9876::1/126") }
            inbounds[i]["address"] = addresses
        }
        root["inbounds"] = inbounds
        return serializeJSON(root) ?? json
    }

    // MARK: - xray server

    // The proxy outbound's address as the subscription wrote it: an IP literal or a name.
    // vless and vmess carry it in `vnext`, trojan, shadowsocks and socks in `servers`.
    static func xrayServerHost(_ json: String) -> String? {
        guard let root = parseJSON(json),
              let outbounds = root["outbounds"] as? [[String: Any]] else { return nil }
        return outbounds.lazy.compactMap(serverAddress).first
    }

    // xray dials its server by name; the wrapper in front of it routes that dial by address.
    // Pinning the name in xray's own DNS to the addresses the app resolved makes both engines
    // use the same ones — xray's own lookup could answer differently (round-robin, a CDN).
    // A name the pin misses goes to xray's localhost DNS client — the system resolver — whose
    // answer the wrapper may not route direct, so the pin is written under every spelling xray may
    // look the name up by: as written, without a trailing dot, lowercased. ForceIP fails a dial
    // whose lookup fails instead of handing the name to the system dialer. With several addresses
    // xray picks one at random; happy eyeballs cannot do better here, because xray's dial enters
    // the TUN, whose stack completes every TCP handshake itself — each address "connects" at once.
    static func pinXrayServer(_ json: String, host: String, addresses: [String]) -> String {
        guard !addresses.isEmpty, var root = parseJSON(json),
              var outbounds = root["outbounds"] as? [[String: Any]],
              let index = outbounds.firstIndex(where: { serverAddress($0) == host }) else { return json }
        var dns = root["dns"] as? [String: Any] ?? [:]
        var hosts = dns["hosts"] as? [String: Any] ?? [:]
        var bare = host
        while bare.hasSuffix(".") { bare.removeLast() }
        for spelling in [host, bare, bare.lowercased()] { hosts[spelling] = addresses }
        dns["hosts"] = hosts
        root["dns"] = dns
        outbounds[index] = settingSockopt(outbounds[index], "domainStrategy", "ForceIP")
        root["outbounds"] = outbounds
        return serializeJSON(root) ?? json
    }

    // A proxy can dial through a sibling named in `sockopt.dialerProxy` — a freedom outbound that
    // fragments its packets, say. A freedom sibling dials the server's own address, which the
    // wrapper routes direct, so it comes along; a proxy sibling would dial an address the wrapper
    // knows nothing about, so it is left out and the dial fails loudly.
    static func xrayDialers(of outbound: [String: Any], in outbounds: [[String: Any]]) -> [[String: Any]] {
        let sockopt = (outbound["streamSettings"] as? [String: Any])?["sockopt"] as? [String: Any]
        guard let tag = sockopt?["dialerProxy"] as? String else { return [] }
        return outbounds.filter { ($0["protocol"] as? String) == "freedom" && ($0["tag"] as? String) == tag }
    }

    // xray keeps an outbound's dial options in `streamSettings.sockopt`, which a config may not
    // have yet.
    static func settingSockopt(_ outbound: [String: Any], _ key: String, _ value: Any?) -> [String: Any] {
        var outbound = outbound
        var streamSettings = outbound["streamSettings"] as? [String: Any] ?? [:]
        var sockopt = streamSettings["sockopt"] as? [String: Any] ?? [:]
        sockopt[key] = value
        streamSettings["sockopt"] = sockopt
        outbound["streamSettings"] = streamSettings
        return outbound
    }

    private static func serverAddress(_ outbound: [String: Any]) -> String? {
        serverEndpoint(outbound)?["address"] as? String
    }

    // The entry holding the server's address and port; the Servers list reads it too, so a row
    // and the wrapper's rule never disagree about where a server is.
    static func serverEndpoint(_ outbound: [String: Any]) -> [String: Any]? {
        guard let settings = outbound["settings"] as? [String: Any] else { return nil }
        // xray also takes the server flat in `settings`: `address`, `port`.
        if settings["address"] is String { return settings }
        return (settings["vnext"] as? [[String: Any]])?.first
            ?? (settings["servers"] as? [[String: Any]])?.first
    }

    // getaddrinfo blocks, so callers run it off the main actor. AI_ADDRCONFIG drops the
    // families the host has no address for — what every app's own lookup gets.
    static func resolveAddresses(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var node: UnsafeMutablePointer<addrinfo>? = first
        while let info = node {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            // A scoped (link-local) address, `fe80::1%en0`, is no server and no ip_cidr.
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen,
                           &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(cString: buffer)
                if !address.contains("%"), !addresses.contains(address) { addresses.append(address) }
            }
            node = info.pointee.ai_next
        }
        return addresses
    }

    // MARK: - Root safety

    // The top-level sections a root sing-box may get; ProcessManager.configPolicy refuses the rest.
    static let configSections = ["log", "dns", "ntp", "inbounds", "outbounds", "endpoints", "route", "experimental"]

    // MARK: - Domain input

    // Accepts a bare domain or a pasted URL and returns the entry as stored and as handed to
    // `domain_suffix`, in the form a sniffed SNI takes: lowercase ASCII (punycode for IDN), no
    // scheme, port, path, wildcard or trailing dot. A whole TLD keeps its dot (`.ru`) and has to
    // be typed with it: a bare word from pasted text, or a typo like `youtubecom`, would
    // otherwise route a whole zone past the VPN. nil for anything that is not a DNS name — IP
    // literals included, which `domain_suffix` cannot match.
    static func normalizeDomain(_ input: String) -> String? {
        var trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        // Stripped before parsing: IDNA rejects a host that starts with a dot.
        var namesZone = trimmed.hasPrefix(".") || trimmed.hasPrefix("*.")
        if trimmed.hasPrefix("*.") { trimmed.removeFirst(2) }
        while trimmed.hasPrefix(".") { trimmed.removeFirst() }
        // One wildcard only: a second one is a typo, and stripping it too would widen it to a zone.
        guard !trimmed.isEmpty, !trimmed.hasPrefix("*") else { return nil }
        let url = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var host = URLComponents(string: url)?.encodedHost?.lowercased() else { return nil }
        if host.hasPrefix("*.") {
            host.removeFirst(2)
            namesZone = true
        }
        while host.hasSuffix(".") { host.removeLast() }
        guard isDomainName(host) else { return nil }
        if host.contains(".") { return host }
        return namesZone ? "." + host : nil
    }

    // Splits pasted text on whitespace and commas; the tokens that do not normalize come back
    // so the caller can leave them in the field. A URL with commas in its path leaves its tail
    // there too — visible, where a smarter split lost or invented domains silently.
    static func parseDomains(_ text: String) -> (domains: [String], rejected: [String]) {
        var domains: [String] = []
        var rejected: [String] = []
        var seen = Set<String>()
        for token in tokens(in: text) {
            guard let domain = normalizeDomain(token) else {
                rejected.append(token)
                continue
            }
            if seen.insert(domain).inserted { domains.append(domain) }
        }
        return (domains, rejected)
    }

    private static func tokens(in text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))
        return text.components(separatedBy: separators).filter { !$0.isEmpty }
    }

    private static func isDomainName(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.count <= 253, let last = labels.last, last.count >= 2,
              !last.allSatisfy(\.isNumber) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.count)
                && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    // MARK: - JSON helpers

    private static func parseJSON(_ string: String) -> [String: Any]? {
        guard let data = string.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    private static func serializeJSON(_ dict: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted]),
              let str = String(data: data, encoding: .utf8)
        else { return nil }
        return str
    }
}
