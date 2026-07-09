// TEDLGraphBuilder.swift
//
// Builds the routing graph from:
//   1. WIRE statements (wire edges between device ports, interface connectors, UUT pins)
//   2. Switch specs (contact edges — relay/switch closures)
//
// Vertex naming conventions:
//   device port      : "<DEVICEID>:<PORTNAME>"         e.g. "DVM1:HI", "SLOT1_K1:C"
//   interface connector: "IC:<PINID>"                  e.g. "IC:PP-Q31", "IC:PP-*Y06"
//   UUT connector    : "UUT:<NETNAME>"                 e.g. "UUT:UUT-CHASSIS", "UUT:P2B-34"
//   earth            : "EARTH"

import Foundation
// ATEModel types (DeviceInstanceSpec etc.) are now part of TEDLKit via InstrumentConcepts.swift

// ---------------------------------------------------------------------------
// MARK: - Graph builder
// ---------------------------------------------------------------------------

struct TEDLGraphBuilder {

    static func build(
        wires: [WireStatement],
        switchCmds: [(deviceID: String, fromPort: String, toPort: String,
                      close: SwitchCmd, open: SwitchCmd)]
    ) -> RoutingGraph {
        let graph = RoutingGraph()

        // ── 1. Add all wire edges ──────────────────────────────────────────

        for wire in wires {
            let srcVertex = vertex(for: wire.from, graph: graph)
            for dest in wire.tos {
                let dstVertex = vertex(for: dest, graph: graph)
                // Avoid duplicate edges (same two nodes already connected)
                if !srcVertex.adj.contains(where: { $0.dest === dstVertex }) {
                    graph.addWire(from: srcVertex, to: dstVertex)
                }
            }
        }

        // ── 2. Add switch contact edges ────────────────────────────────────

        for sw in switchCmds {
            // Port names: fromPort (e.g. "C", "A,B,C,D") and toPort (e.g. "NO", "1A")
            let fromName = vertexName(deviceID: sw.deviceID, port: sw.fromPort)
            let toName   = vertexName(deviceID: sw.deviceID, port: sw.toPort)

            // Ensure vertices exist (they should already if wire files were loaded)
            let fromV = graph.lookup(fromName)
                ?? graph.vertex(name: fromName, nodeType: .devicePort)
            let toV   = graph.lookup(toName)
                ?? graph.vertex(name: toName, nodeType: .devicePort)

            // Add contact edge with close command
            if !fromV.adj.contains(where: { $0.dest === toV && !$0.isHardWired }) {
                graph.addContact(from: fromV, to: toV, cmd: sw.close)
            }
        }

        // ── 3. Assign equivalence classes ─────────────────────────────────
        // Use connected-component flood fill on wire edges only.
        // All nodes reachable without closing any switch share the same class.

        var classCounter = 0
        for v in graph.vertices where v.equivalenceClass == 0 {
            classCounter += 1
            var queue: [RoutingVertex] = [v]
            v.equivalenceClass = classCounter
            var head = 0
            while head < queue.count {
                let cur = queue[head]; head += 1
                for e in cur.adj where e.isHardWired {
                    let w = e.dest
                    if w.equivalenceClass == 0 {
                        w.equivalenceClass = classCounter
                        queue.append(w)
                    }
                }
            }
        }

        return graph
    }

    // MARK: - Vertex factory

    static func vertex(for ep: WireEndpoint, graph: RoutingGraph) -> RoutingVertex {
        switch ep {
        case .devicePort(let dev, let port):
            let name = vertexName(deviceID: dev, port: port)
            return graph.lookup(name) ?? graph.vertex(name: name, nodeType: .devicePort)

        case .interfaceConnector(let pin):
            let name = "IC:\(pin)"
            return graph.lookup(name) ?? graph.vertex(name: name, nodeType: .interfaceConnector)

        case .adapterConnector(let id):
            // Adapter PCB nets (NET_DMM_HI, J4-1, etc.) are just wire-junction nodes.
            // Treat them as interfaceConnector type so DFS can traverse through them freely.
            let name = "AC:\(id)"
            return graph.lookup(name) ?? graph.vertex(name: name, nodeType: .interfaceConnector)

        case .uutConnector(let net):
            let name = "UUT:\(net)"
            return graph.lookup(name) ?? graph.vertex(name: name, nodeType: .uutConnector)

        case .earth:
            return graph.lookup("EARTH") ?? graph.vertex(name: "EARTH", nodeType: .earth)
        }
    }

    static func vertexName(deviceID: String, port: String) -> String {
        "\(deviceID.uppercased()):\(port.uppercased())"
    }
}

// ---------------------------------------------------------------------------
// MARK: - ATEConfig convenience — resolve adapter URLs
// ---------------------------------------------------------------------------

extension TEDLGraphBuilder {

    /// Build a routing graph from everything in an ATE model directory + adapter files.
    static func build(ateDir: URL, adapterURLs: [URL],
                      instances: [String: DeviceInstanceSpec]) -> RoutingGraph {
        // 1. Parse all wire files
        var wires = TEDLWireParser.loadAllWires(ateDir: ateDir)
        wires += TEDLWireParser.loadAdapterWires(urls: adapterURLs)

        // 2. Parse switch specs from .mdl / .model files
        let modelSpecs = TEDLSwitchExtractor.parseAllModelSpecs(ateDir: ateDir)

        // 3. Build switch commands for all device instances
        let switchCmds = TEDLSwitchExtractor.buildSwitchCmds(
            modelSpecs: modelSpecs, instances: instances)

        // 4. Build graph
        return build(wires: wires, switchCmds: switchCmds)
    }
}
