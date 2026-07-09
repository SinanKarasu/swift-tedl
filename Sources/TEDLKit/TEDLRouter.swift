// TEDLRouter.swift
//
// High-level routing: given an instrument port and a UUT net name,
// find the path through the TEDL graph and emit switch commands.
//
// Mirrors the behaviour of C++ Atlas626Interpreter Search.cc / ResourceContextBASE.cc:
//
//   CONNECT:
//     // From (SNS)DVM1-LO...<SLOT18_K25:no[o/o]SLOT18_K25:c>...UUT:UUT-CHASSIS
//     call modsw ( 1 , 1 , 18 , 25 )
//
//   DISCONNECT:
//     // Disconnecting UUT:UUT-CHASSIS...(SNS)DVM1-LO
//     call modsw ( 0 , 1 , 18 , 25 )

import Foundation

// ---------------------------------------------------------------------------
// MARK: - CNX (connection specification) parsed from VERIFY / APPLY body
// ---------------------------------------------------------------------------

/// One logical connection from an instrument to a UUT net.
struct CnxSpec {
    var role: String          // "HI", "LO", "REF_HI", "REF_LO", "CNX", "A", "N", "VIA", etc.
    var instrumentID: String  // physical device id, e.g. "DVM1"
    var instrumentPort: String // port name matching the role, e.g. "HI", "LO", "REF_HI"
    var uutNet: String        // UUT connector net, e.g. "UUT-CHASSIS", or "EARTH"
}

// ---------------------------------------------------------------------------
// MARK: - Router
// ---------------------------------------------------------------------------

struct TEDLRouter {

    let graph: RoutingGraph

    // MARK: - Connect path

    /// Find and activate the path from instrument port to UUT net.
    /// Prints `// From ...` and `call modsw(...)` lines.
    /// Returns the list of switch commands activated (for later disconnect).
    @discardableResult
    func connect(instrumentID: String, instrumentPort: String,
                 uutNet: String, role: String) -> [SwitchCmd] {
        let instrVertexName = TEDLGraphBuilder.vertexName(deviceID: instrumentID, port: instrumentPort)
        let uutVertexName   = uutVertexName(for: uutNet)

        guard let startV  = graph.lookup(instrVertexName),
              let targetV = graph.lookup(uutVertexName) else {
            // No route possible — nodes not in graph
            return []
        }

        let result = findRoute(from: startV, to: targetV, in: graph)
        guard result.found else { return [] }

        // ── Collect switch commands ──────────────────────────────────────────
        var cmds: [SwitchCmd] = []
        for edge in result.edges where !edge.isHardWired {
            if let cmd = edge.switchCmd { cmds.append(cmd) }
        }

        // ── Print path description ──────────────────────────────────────────
        // Format: // From (role)DEV-PORT...<K:from[o/o]K:to>...UUT:NET
        let pathDesc = formatPath(instrID: instrumentID, instrPort: instrumentPort,
                                   role: role, uutNet: pinID(from: uutNet), edges: result.edges)
        for line in pathDesc.components(separatedBy: "\n") { print(line) }

        // ── Emit switch close commands (after the From line) ─────────────────
        for cmd in cmds { print(cmd.closeCommand) }

        return cmds
    }

    // MARK: - Disconnect path

    func disconnect(instrumentID: String, instrumentPort: String,
                    uutNet: String, activatedCmds: [SwitchCmd]) {
        guard !activatedCmds.isEmpty else { return }

        print("// Disconnecting UUT:\(pinID(from: uutNet))...(\(instrumentID)):\(instrumentPort)")
        // Emit open commands in reverse order
        for cmd in activatedCmds.reversed() {
            print(cmd.openCommand)
        }
    }

    // MARK: - UUT vertex name resolution

    private func uutVertexName(for net: String) -> String {
        let pid = pinID(from: net)
        if pid == "EARTH" { return "EARTH" }
        return "UUT:\(pid)"
    }

    /// Extract the physical pin identifier from a UUT net name that may include
    /// a human-readable description after a space: "P2B-34 CHASSIS" → "P2B-34".
    private func pinID(from net: String) -> String {
        (net.uppercased().components(separatedBy: .whitespaces).first ?? net).uppercased()
    }

    // MARK: - Path description formatter

    private func formatPath(instrID: String, instrPort: String, role: String,
                             uutNet: String, edges: [RoutingEdge]) -> String {
        // Build the <K:from[o/o]K:to> segments for switch contacts
        var segments: [String] = []
        for edge in edges where !edge.isHardWired {
            if let cmd = edge.switchCmd {
                let seg = "<\(cmd.deviceID):\(cmd.fromPort)[o/o]\(cmd.deviceID):\(cmd.toPort)>"
                segments.append(seg)
            }
        }

        let instrLabel = "(\(role))\(instrID)-\(instrPort)"

        if segments.isEmpty {
            return "// From \(instrLabel)...UUT:\(uutNet)"
        }

        // C++ wraps long paths at ~80 chars with continuation
        var line = "// From \(instrLabel)..."
        var lines: [String] = []
        var first = true
        for seg in segments {
            if first {
                line += seg
                first = false
            } else {
                if line.count + seg.count + 3 > 78 {
                    lines.append(line)
                    line = "// ...\(seg)"
                } else {
                    line += "...\(seg)"
                }
            }
        }
        line += "...UUT:\(uutNet)"
        lines.append(line)
        return lines.joined(separator: "\n")
    }
}

// ---------------------------------------------------------------------------
// MARK: - CNX spec parser (parses the CNX body from VERIFY/APPLY statements)
// ---------------------------------------------------------------------------

struct CnxParser {

    /// Parse CNX body into (role → UUT net name) pairs.
    /// Examples:
    ///   "HI 'HI-PIN' LO 'LO-PIN'"     → [(HI, HI-PIN), (LO, LO-PIN)]
    ///   "HI P2B-34 LO UUT-CHASSIS"     → [(HI, P2B-34), (LO, UUT-CHASSIS)]
    ///   "HI LO"  (no UUT pin)          → []   (just port roles, no net)
    ///   "CNX"                          → []
    static func parse(body: String, env: [String: String] = [:]) -> [(role: String, net: String)] {
        // Extract text after "CNX" keyword
        let upper = body.uppercased()
        guard let cnxRange = upper.range(of: "CNX") else { return [] }
        var cnxBody = String(body[cnxRange.upperBound...]).trimmingCharacters(in: .whitespaces)

        // Stop at REF keyword or end
        if let refRange = cnxBody.uppercased().range(of: "REF ") {
            cnxBody = String(cnxBody[cnxBody.startIndex..<refRange.lowerBound])
        }

        return parseRolePairs(from: cnxBody, env: env)
    }

    /// Parse REF pairs if present
    static func parseRef(body: String, env: [String: String] = [:]) -> [(role: String, net: String)] {
        let upper = body.uppercased()
        guard let refRange = upper.range(of: "REF ") else { return [] }
        let refBody = String(body[refRange.upperBound...])
        return parseRolePairs(from: refBody, env: env)
    }

    // MARK: - Internals

    private static func parseRolePairs(from text: String,
                                        env: [String: String]) -> [(role: String, net: String)] {
        var result: [(role: String, net: String)] = []
        let tokens = tokenize(text)
        var i = 0

        let portRoles = ["HI", "LO", "REF_HI", "REF_LO", "A", "B", "C", "D", "N",
                         "VIA", "CNX", "REF", "EARTH"]

        while i < tokens.count {
            let role = tokens[i].uppercased()
            guard portRoles.contains(role) else { i += 1; continue }

            // Look ahead: next non-role token is the UUT net name
            if i + 1 < tokens.count {
                let next = tokens[i + 1].uppercased()
                if !portRoles.contains(next) {
                    // Resolve variable reference (e.g. 'HI-PIN')
                    let net = env[next] ?? next
                    result.append((role: role, net: net))
                    i += 2
                    continue
                }
            }
            // Role without explicit net — skip
            i += 1
        }
        return result
    }

    static func tokenize(_ text: String) -> [String] {
        // Split on whitespace, strip quotes and commas
        text.components(separatedBy: .whitespaces)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "',\t\r\n")) }
            .filter { !$0.isEmpty }
    }
}

// ---------------------------------------------------------------------------
// MARK: - Instrument port mapping (role → physical port name on device)
// ---------------------------------------------------------------------------

struct InstrumentPortMap {

    /// Map a logical role (HI, LO, REF_HI, REF_LO, A, N, VIA, …) to
    /// the physical port name used in DeviceWires / TEDL graph.
    static func physicalPort(role: String, for deviceID: String) -> String {
        let r = role.uppercased()
        let d = deviceID.uppercased()

        // DVM port names: HI, LO, REF_HI, REF_LO
        if d.hasPrefix("DVM") || d.hasPrefix("DCV") {
            switch r {
            case "HI":      return "HI"
            case "LO":      return "LO"
            case "REF_HI":  return "REF_HI"
            case "REF_LO":  return "REF_LO"
            default:        return r
            }
        }
        // DC power supply: HI, LO
        if d.hasPrefix("DCPS") || d.hasPrefix("DCV") || d.hasPrefix("ACPS") {
            switch r {
            case "HI":      return "HI"
            case "LO":      return "LO"
            default:        return r
            }
        }
        // Oscilloscope: VIA, HI
        if d.hasPrefix("OSC") {
            switch r {
            case "VIA":     return "VIA"
            case "HI":      return "HI"
            default:        return r
            }
        }
        // Counter: A_INPUT, B_INPUT
        if d.hasPrefix("CTR") {
            switch r {
            case "A":   return "A_INPUT"
            case "B":   return "B_INPUT"
            case "N":   return "COM"
            default:    return r
            }
        }
        // Generic device: use role directly
        return r
    }
}
