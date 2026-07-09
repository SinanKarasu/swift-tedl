// TEDLWireParser.swift
//
// Parses WIRE statements from TEDL topology files:
//
//   DeviceWires, Slot*_Wires, MATSW.wires, matmuxwires (text), adapter .adapter files
//
// Supported WIRE forms:
//
//   WIRE DEVICE <dev> <port>  TO  INTERFACE_CONNECTOR <pin>  $
//   WIRE DEVICE <dev> <port>  TO  DEVICE <dev2> <port2>      $
//   WIRE DEVICE <dev> <port>  TO  UUT_CONNECTOR <net>        $
//   WIRE INTERFACE_CONNECTOR <pin>  TO  INTERFACE_CONNECTOR <pin2>  $
//   WIRE INTERFACE_CONNECTOR <pin>  TO  EARTH                       $
//   WIRE DEVICE <dev> <port>  TO  EARTH                            $
//
// Multi-TO syntax (one source port wired to several destinations):
//
//   WIRE DEVICE DCPS1 HI TO INTERFACE_CONNECTOR PP-F30
//                        TO INTERFACE_CONNECTOR PP-F31 $
//
// PP-*X pattern: "PP-*Y06" means this pin connects to every lettered
// sub-connector with row Y col 06.  We normalise it to "PP-*Y06"
// as a single bus vertex name (all references to the same pattern share a node).

import Foundation

// ---------------------------------------------------------------------------
// MARK: - Wire endpoint
// ---------------------------------------------------------------------------

enum WireEndpoint: Equatable {
    case devicePort(deviceID: String, portName: String)
    case interfaceConnector(pinID: String)     // may contain "*" wildcard
    case adapterConnector(id: String)          // adapter PCB net or physical pin (e.g. NET_DMM_HI, J4-1)
    case uutConnector(netName: String)
    case earth
}

// ---------------------------------------------------------------------------
// MARK: - Parsed wire statement
// ---------------------------------------------------------------------------

struct WireStatement {
    var from: WireEndpoint
    var tos: [WireEndpoint]    // usually one, occasionally many (multi-TO)
}

// ---------------------------------------------------------------------------
// MARK: - Parser
// ---------------------------------------------------------------------------

struct TEDLWireParser {

    static func parse(url: URL) throws -> [WireStatement] {
        // Try UTF-8, fall back to Latin-1 (some TEDL files have 8-bit chars)
        guard let text = (try? String(contentsOf: url, encoding: .utf8))
                      ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return parse(text: text)
    }

    static func parse(text: String) -> [WireStatement] {
        // Split on '$' statement terminators
        let stmts = text.components(separatedBy: "$")
        var result: [WireStatement] = []

        for raw in stmts {
            // Strip C++ style comments (// ... and /* ... */)
            let stripped = stripComments(raw)
            let upper = stripped.uppercased()
            guard upper.contains("WIRE") else { continue }

            // Find the first "WIRE" keyword
            guard let wireRange = upper.range(of: "WIRE") else { continue }
            let afterWire = String(stripped[wireRange.upperBound...]).trimmingCharacters(in: .whitespaces)

            if let stmt = parseWireBody(afterWire) {
                result.append(stmt)
            }
        }
        return result
    }

    // MARK: - Parse one WIRE body (text after "WIRE" keyword up to "$")

    private static func parseWireBody(_ body: String) -> WireStatement? {
        // Tokenise: split on whitespace, preserving hyphenated names
        let tokens = tokenize(body)
        guard !tokens.isEmpty else { return nil }

        var i = 0

        // Parse source endpoint
        guard let (src, consumed) = parseEndpoint(tokens, at: i) else { return nil }
        i += consumed

        // Consume "TO" separators and collect destination endpoints
        var dests: [WireEndpoint] = []
        while i < tokens.count {
            let tok = tokens[i].uppercased()
            if tok == "TO" { i += 1; continue }
            guard let (dst, c) = parseEndpoint(tokens, at: i) else { break }
            dests.append(dst)
            i += c
        }

        guard !dests.isEmpty else { return nil }
        return WireStatement(from: src, tos: dests)
    }

    // MARK: - Endpoint parser

    private static func parseEndpoint(_ tokens: [String], at i: Int) -> (WireEndpoint, Int)? {
        guard i < tokens.count else { return nil }
        let kw = tokens[i].uppercased()

        switch kw {
        case "DEVICE":
            guard i + 2 < tokens.count else { return nil }
            let deviceID = tokens[i + 1].uppercased()
            let portName = tokens[i + 2].uppercased()
            return (.devicePort(deviceID: deviceID, portName: portName), 3)

        case "INTERFACE_CONNECTOR":
            guard i + 1 < tokens.count else { return nil }
            let pin = tokens[i + 1].uppercased()
            return (.interfaceConnector(pinID: pin), 2)

        case "ADAPTER_CONNECTOR":
            guard i + 1 < tokens.count else { return nil }
            let id = tokens[i + 1].uppercased()
            return (.adapterConnector(id: id), 2)

        case "UUT_CONNECTOR":
            guard i + 1 < tokens.count else { return nil }
            // UUT connector names may contain spaces; take only the first token
            let net = tokens[i + 1].uppercased()
            return (.uutConnector(netName: net), 2)

        case "EARTH":
            return (.earth, 1)

        default:
            return nil
        }
    }

    // MARK: - Tokenizer

    private static func tokenize(_ text: String) -> [String] {
        // Split on whitespace, removing empty tokens
        // Preserve hyphenated identifiers and dotted names as single tokens
        text.components(separatedBy: .whitespaces)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",;\t\r\n")) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Strip comments

    static func stripComments(_ text: String) -> String {
        var result = ""
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "/" && text.index(after: i) < text.endIndex {
                let next = text.index(after: i)
                if text[next] == "/" {
                    // Line comment: skip to end of line
                    while i < text.endIndex && text[i] != "\n" { i = text.index(after: i) }
                    continue
                } else if text[next] == "*" {
                    // Block comment: skip to */
                    i = text.index(after: i) // skip /
                    i = text.index(after: i) // skip *
                    while i < text.endIndex {
                        if text[i] == "*" {
                            let ni = text.index(after: i)
                            if ni < text.endIndex && text[ni] == "/" {
                                i = text.index(after: ni)
                                break
                            }
                        }
                        i = text.index(after: i)
                    }
                    continue
                }
            }
            result.append(text[i])
            i = text.index(after: i)
        }
        return result
    }
}

// ---------------------------------------------------------------------------
// MARK: - Load all wire files from an ATE directory
// ---------------------------------------------------------------------------

extension TEDLWireParser {

    /// Parse all wire files in the ATE model directory (DeviceWires, Slot*_Wires, MATSW.wires, etc.)
    static func loadAllWires(ateDir: URL) -> [WireStatement] {
        var all: [WireStatement] = []
        let fm = FileManager.default

        // Fixed-name files
        let fixedNames = ["DeviceWires", "MATSW.wires", "DtuPowerWires"]
        for name in fixedNames {
            let url = ateDir.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path),
               let parsed = try? parse(url: url) {
                all.append(contentsOf: parsed)
            }
        }

        // Slot*_Wires files (Slot1_Wires … Slot22_Wires)
        if let contents = try? fm.contentsOfDirectory(at: ateDir,
                                                       includingPropertiesForKeys: nil) {
            let slotWires = contents.filter {
                let n = $0.lastPathComponent
                return n.hasPrefix("Slot") && n.hasSuffix("_Wires")
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }

            for url in slotWires {
                if let parsed = try? parse(url: url) {
                    all.append(contentsOf: parsed)
                }
            }
        }

        return all
    }

    /// Parse adapter wire files (may contain both DEVICE declarations and WIRE statements)
    static func loadAdapterWires(urls: [URL]) -> [WireStatement] {
        var all: [WireStatement] = []
        for url in urls {
            if let parsed = try? parse(url: url) {
                all.append(contentsOf: parsed)
            }
        }
        return all
    }
}
