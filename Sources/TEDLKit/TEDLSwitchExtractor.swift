// TEDLSwitchExtractor.swift
//
// Parses CONNECT_PORT switch definitions from TEDL .mdl / .model files,
// extracting the driver command blocks {…} that ATEModelFileParser strips.
//
// Format in ATS182.mdl:
//
//   DEVICE_MODEL SpstSw VERSION V1.0 $
//       CAPABILITY
//           FUNCTION SWITCH SPST
//               CONNECT_PORT c TO_PORT no
//                   {@modsw<1><1><slot><relay>;}
//               DISCONNECT_COMMAND DEFAULT
//                   {@modsw<0><1><slot><relay>;}
//               $
//       END CAPABILITY $
//   END DEVICE_MODEL SpstSw $
//
// The parameter names <slot> and <relay> come from device instance
// CONTROL_PARAMETER declarations, e.g.:
//
//   DEVICE SLOT1_K1 USING DEVICE_MODEL SpstSw
//       CONTROL_PARAMETER @SpstSw slot VALUE 1
//       CONTROL_PARAMETER @SpstSw relay VALUE 1
//
// Result: for each (deviceID, connectPort, toPort) we get a resolved SwitchCmd.

import Foundation
// ATEModel types are now part of TEDLKit via InstrumentConcepts.swift

// ---------------------------------------------------------------------------
// MARK: - Switch spec per model connection
// ---------------------------------------------------------------------------

/// Describes one CONNECT_PORT → TO_PORT switch relationship within a model.
struct ModelSwitchSpec {
    var modelName: String
    var fromPorts: [String]     // CONNECT_PORT may list multiple: A,B,C,D
    var toPorts: [String]       // TO_PORT may list multiple: 1A,1B,1C,1D
    var closeTemplate: String?  // e.g. "@modsw<1><1><slot><relay>"
    var openTemplate: String?   // e.g. "@modsw<0><1><slot><relay>"
}

// ---------------------------------------------------------------------------
// MARK: - Extractor
// ---------------------------------------------------------------------------

struct TEDLSwitchExtractor {

    // MARK: - Parse model file → [ModelSwitchSpec]

    static func parseModelSpecs(from text: String) -> [ModelSwitchSpec] {
        var specs: [ModelSwitchSpec] = []
        let lines = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var idx = 0
        var currentModel = ""

        while idx < lines.count {
            let line = lines[idx]
            let upper = line.uppercased()

            if upper.hasPrefix("DEVICE_MODEL") && !upper.hasPrefix("END") {
                let toks = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                currentModel = toks.count > 1 ? toks[1] : ""
                idx += 1
            } else if upper.hasPrefix("END") && upper.contains("DEVICE_MODEL") {
                currentModel = ""
                idx += 1
            } else if upper.hasPrefix("CONNECT_PORT") && !currentModel.isEmpty {
                var spec = ModelSwitchSpec(modelName: currentModel,
                                           fromPorts: [], toPorts: [],
                                           closeTemplate: nil, openTemplate: nil)
                // CONNECT_PORT A,B,C,D  or  CONNECT_PORT c  or  CONNECT_PORT c TO_PORT no
                let toks = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                if toks.count > 1 {
                    spec.fromPorts = toks[1].uppercased()
                        .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                }
                // Check if TO_PORT appears on the same line
                if let toIdx = toks.firstIndex(where: { $0.uppercased() == "TO_PORT" }),
                   toIdx + 1 < toks.count {
                    spec.toPorts = toks[(toIdx + 1)...].joined(separator: ",")
                        .uppercased()
                        .components(separatedBy: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                }
                idx += 1

                // Scan forward for TO_PORT, driver block, DISCONNECT_COMMAND
                var sawToPort = false
                while idx < lines.count {
                    let inner = lines[idx]
                    let upperInner = inner.uppercased()

                    if upperInner.hasPrefix("END") || upperInner.hasPrefix("CAPABILITY") { break }
                    if upperInner.hasPrefix("CONNECT_PORT") || upperInner.hasPrefix("FUNCTION") { break }
                    if upperInner.hasPrefix("DISCONNECT_COMMAND") {
                        // Capture open template from next driver block
                        idx += 1
                        while idx < lines.count {
                            let bl = lines[idx]
                            let upperBl = bl.uppercased()
                            if upperBl.hasPrefix("CONNECT_PORT") || upperBl.hasPrefix("END")
                                || upperBl.hasPrefix("CAPABILITY") || upperBl.hasPrefix("FUNCTION") { break }
                            if bl.contains("{") {
                                spec.openTemplate = extractDriverTemplate(bl)
                            }
                            idx += 1
                        }
                        break
                    }

                    if upperInner.hasPrefix("TO_PORT") && !sawToPort {
                        sawToPort = true
                        let tp = inner.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                        if tp.count > 1 {
                            spec.toPorts = tp[1...].joined(separator: " ")
                                .uppercased()
                                .components(separatedBy: ",")
                                .map { $0.trimmingCharacters(in: .whitespaces) }
                        }
                        idx += 1
                        continue
                    }

                    if inner.contains("{") && !inner.uppercased().hasPrefix("DISCONNECT") {
                        if spec.closeTemplate == nil {
                            spec.closeTemplate = extractDriverTemplate(inner)
                        }
                        idx += 1
                        continue
                    }

                    idx += 1
                }
                if !spec.fromPorts.isEmpty && !spec.toPorts.isEmpty {
                    specs.append(spec)
                }
            } else {
                idx += 1
            }
        }
        return specs
    }

    // MARK: - Extract "@modsw<1><1><slot><relay>" from a driver block line

    private static func extractDriverTemplate(_ line: String) -> String? {
        // Find content between { and }
        guard let open = line.firstIndex(of: "{"),
              let close = line.firstIndex(of: "}"),
              open < close else { return nil }
        let inner = String(line[line.index(after: open)..<close])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ";", with: "")
            .trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? nil : inner
    }

    // MARK: - Resolve a template with CONTROL_PARAMETER values

    /// Substitute `<paramName>` placeholders with values from controlParams dict.
    /// e.g. template="@modsw<1><1><slot><relay>", params=["slot":"1","relay":"5"]
    /// → "@modsw<1><1><1><5>"  → parsed to SwitchCmd
    static func resolveTemplate(_ template: String,
                                 params: [String: String],
                                 deviceID: String,
                                 fromPort: String, toPort: String) -> SwitchCmd? {
        var resolved = template
        // params is already keyed by short name (e.g. "SLOT", "RELAY", "BUS")
        for (shortKey, val) in params {
            resolved = resolved.replacingOccurrences(of: "<\(shortKey)>", with: "<\(val)>",
                                                      options: .caseInsensitive)
        }
        return parseSwitchTemplate(resolved, deviceID: deviceID,
                                    fromPort: fromPort, toPort: toPort)
    }

    /// Parse "@modsw<1><1><3><25>" → SwitchCmd(kind:.modsw, closeOpenValue:1, unit:1, slot:3, relay:25)
    static func parseSwitchTemplate(_ t: String,
                                     deviceID: String,
                                     fromPort: String,
                                     toPort: String) -> SwitchCmd? {
        // Extract all angle-bracket values
        var vals: [String] = []
        var idx = t.startIndex
        while idx < t.endIndex {
            if t[idx] == "<" {
                let start = t.index(after: idx)
                if let end = t[start...].firstIndex(of: ">") {
                    vals.append(String(t[start..<end]))
                    idx = t.index(after: end)
                    continue
                }
            }
            idx = t.index(after: idx)
        }
        guard vals.count >= 4 else { return nil }

        // Check for unresolved placeholders (still contain letters, not pure numbers)
        for v in vals {
            if !v.isEmpty && !v.allSatisfy({ $0.isNumber || $0 == "-" }) {
                return nil  // unresolved template param — skip
            }
        }

        let closeOpen = Int(vals[0]) ?? 1
        let unit      = Int(vals[1]) ?? 1
        let slotOrBus = Int(vals[2]) ?? 0
        let relayChan = Int(vals[3]) ?? 0

        let isMatsw = t.lowercased().hasPrefix("@matsw")
        return SwitchCmd(kind: isMatsw ? .matsw : .modsw,
                         closeOpenValue: closeOpen,
                         unit: unit,
                         slot: slotOrBus,
                         relay: abs(relayChan),
                         deviceID: deviceID,
                         fromPort: fromPort,
                         toPort: toPort)
    }

    // MARK: - Build switch specs for all device instances

    /// For every device instance that has a matching model, build the set of SwitchCmd pairs
    /// (close + open) for each CONNECT_PORT → TO_PORT pair.
    static func buildSwitchCmds(
        modelSpecs: [ModelSwitchSpec],
        instances: [String: DeviceInstanceSpec]
    ) -> [(deviceID: String, fromPort: String, toPort: String,
           close: SwitchCmd, open: SwitchCmd)] {

        // Index model specs by model name
        var byModel: [String: [ModelSwitchSpec]] = [:]
        for s in modelSpecs { byModel[s.modelName.uppercased(), default: []].append(s) }

        var result: [(deviceID: String, fromPort: String, toPort: String,
                      close: SwitchCmd, open: SwitchCmd)] = []

        for (deviceID, instance) in instances {
            let modelName = instance.modelName.uppercased()
            guard let specs = byModel[modelName] else { continue }

            // Build a flat param dict keyed by the parameter's short name.
            // controlParams keys are like "@SpstSw slot" → shortKey = "slot"
            // or "@SpstSw relay" → shortKey = "relay"
            var params: [String: String] = [:]
            for (key, val) in instance.controlParams {
                // key is typically "@ModelPrefix paramName" — last word is the param name
                let shortKey = (key.components(separatedBy: .whitespaces).last ?? key).uppercased()
                params[shortKey] = val
            }

            for spec in specs {
                guard let closeTemplate = spec.closeTemplate else { continue }
                let openTemplate = spec.openTemplate ?? closeTemplate
                    .replacingOccurrences(of: "<1>", with: "<0>") // fallback

                // DistributionRelay has multiple from/to ports (4-wire)
                // SpstSw has single from (c) and single to (no)
                // We generate one switch cmd per (fromPort, toPort) pairing
                for fp in spec.fromPorts {
                    for tp in spec.toPorts {
                        let closeCmd = resolveTemplate(closeTemplate, params: params,
                                                       deviceID: deviceID,
                                                       fromPort: fp, toPort: tp)
                        let openCmd  = resolveTemplate(openTemplate, params: params,
                                                        deviceID: deviceID,
                                                        fromPort: fp, toPort: tp)
                        if let cc = closeCmd, let oc = openCmd {
                            result.append((deviceID: deviceID, fromPort: fp.uppercased(),
                                           toPort: tp.uppercased(),
                                           close: cc, open: oc))
                        }
                    }
                }
            }
        }
        return result
    }

    // MARK: - Parse all model files

    static func parseAllModelSpecs(ateDir: URL) -> [ModelSwitchSpec] {
        var specs: [ModelSwitchSpec] = []
        let fm = FileManager.default

        // Main .mdl file
        if let contents = try? fm.contentsOfDirectory(at: ateDir,
                                                       includingPropertiesForKeys: nil) {
            for url in contents where url.pathExtension.lowercased() == "mdl"
                                  || url.pathExtension.lowercased() == "model" {
                if let text = try? String(contentsOf: url, encoding: .utf8) {
                    specs.append(contentsOf: parseModelSpecs(from: text))
                }
            }
        }
        return specs
    }
}
