// RoutingGraph.swift
//
// Self-contained DFS routing graph for TEDL physical path finding.
// Adapted from SearchApp/Sources/Model — no CoreGraphics / SwiftUI dependency.
//
// Node types mirror the TEDL topology:
//   devicePort       — instrument or relay terminal (e.g. DVM1:HI, SLOT1_K1:no)
//   interfaceConnector — ATE backplane pin (e.g. PP-Q31)
//   uutConnector     — UUT net endpoint (e.g. UUT-CHASSIS, P2B-34)
//   earth            — chassis / ground bus
//
// Edge types:
//   wire    — always-connected physical wire (hops=0)
//   contact — relay / switch contact (hops=1, carries SwitchCmd)

import Foundation

// ---------------------------------------------------------------------------
// MARK: - Constants
// ---------------------------------------------------------------------------

private let c_Inf: Double = 1.0e34

// ---------------------------------------------------------------------------
// MARK: - Node type
// ---------------------------------------------------------------------------

enum RoutingNodeType {
    case devicePort
    case interfaceConnector
    case uutConnector
    case earth
}

// ---------------------------------------------------------------------------
// MARK: - Switch command (embedded in contact edges)
// ---------------------------------------------------------------------------

struct SwitchCmd {
    enum Kind { case modsw, matsw }
    var kind: Kind
    var closeOpenValue: Int   // 1 = close, 0 = open
    var unit: Int
    var slot: Int             // or 'bus' for matsw
    var relay: Int            // or 'channel' for matsw (negative = disconnect for matsw)
    var deviceID: String      // owning device (for path display)
    var fromPort: String
    var toPort: String

    var closeCommand: String {
        switch kind {
        case .modsw: return "call modsw ( 1 , \(unit) , \(slot) , \(relay) )"
        case .matsw: return "call matsw ( 1 , \(unit) , \(slot) , \(relay) )"
        }
    }
    var openCommand: String {
        switch kind {
        case .modsw: return "call modsw ( 0 , \(unit) , \(slot) , \(relay) )"
        case .matsw: return "call matsw ( 0 , \(unit) , \(slot) , -\(relay) )"
        }
    }
}

// ---------------------------------------------------------------------------
// MARK: - Routing vertex
// ---------------------------------------------------------------------------

final class RoutingVertex {
    let name: String          // canonical key, e.g. "DVM1:HI", "PP-Q31", "UUT:P2B-34"
    let nodeType: RoutingNodeType
    var equivalenceClass: Int = 0

    // DFS working state (reset before each search)
    var dfsNum: Int = -1
    var dist: Double = c_Inf
    var jumps: Int = 0
    var prevEdge: RoutingEdge? = nil

    var adj: [RoutingEdge] = []

    init(name: String, nodeType: RoutingNodeType, equivalenceClass: Int = 0) {
        self.name = name
        self.nodeType = nodeType
        self.equivalenceClass = equivalenceClass
    }

    var dfsVisited: Bool { dfsNum >= 0 }

    func insertEdge(_ e: RoutingEdge) {
        if !adj.contains(where: { $0 === e }) { adj.append(e) }
    }
}

// ---------------------------------------------------------------------------
// MARK: - Routing edge
// ---------------------------------------------------------------------------

final class RoutingEdge {
    let name: String
    let source: RoutingVertex
    let dest: RoutingVertex
    let cost: Double
    let hops: Int               // 0 = wire, 1 = switch contact
    var feasible: Bool = true
    weak var other: RoutingEdge?    // reverse half-edge
    var switchCmd: SwitchCmd?       // non-nil for contact edges

    var isHardWired: Bool { hops == 0 }

    init(name: String, source: RoutingVertex, dest: RoutingVertex,
         cost: Double, hops: Int, switchCmd: SwitchCmd? = nil) {
        self.name = name
        self.source = source
        self.dest = dest
        self.cost = cost
        self.hops = hops
        self.switchCmd = switchCmd
    }

    func destination() -> RoutingVertex { dest }
}

// ---------------------------------------------------------------------------
// MARK: - Graph
// ---------------------------------------------------------------------------

final class RoutingGraph {
    var vertices: [RoutingVertex] = []
    var edges: [RoutingEdge] = []

    // Vertex registry — dedup by name
    private var byName: [String: RoutingVertex] = [:]

    @discardableResult
    func vertex(name: String, nodeType: RoutingNodeType,
                equivalenceClass: Int = 0) -> RoutingVertex {
        if let existing = byName[name] { return existing }
        let v = RoutingVertex(name: name, nodeType: nodeType,
                              equivalenceClass: equivalenceClass)
        vertices.append(v)
        byName[name] = v
        return v
    }

    func lookup(_ name: String) -> RoutingVertex? { byName[name] }

    @discardableResult
    func addWire(from src: RoutingVertex, to dst: RoutingVertex,
                 cost: Double = 0.001, name: String? = nil) -> RoutingEdge {
        addEdge(from: src, to: dst, cost: cost, hops: 0, switchCmd: nil,
                name: name ?? "\(src.name)↔\(dst.name)")
    }

    @discardableResult
    func addContact(from src: RoutingVertex, to dst: RoutingVertex,
                    cost: Double = 0.010, cmd: SwitchCmd,
                    name: String? = nil) -> RoutingEdge {
        addEdge(from: src, to: dst, cost: cost, hops: 1, switchCmd: cmd,
                name: name ?? "\(cmd.deviceID):\(cmd.fromPort)↔\(cmd.toPort)")
    }

    @discardableResult
    private func addEdge(from src: RoutingVertex, to dst: RoutingVertex,
                         cost: Double, hops: Int, switchCmd: SwitchCmd?,
                         name: String) -> RoutingEdge {
        let fwd = RoutingEdge(name: name, source: src, dest: dst,
                              cost: cost, hops: hops, switchCmd: switchCmd)
        let rev = RoutingEdge(name: name + "_rev", source: dst, dest: src,
                              cost: cost, hops: hops, switchCmd: switchCmd)
        fwd.other = rev
        rev.other = fwd
        src.insertEdge(fwd)
        dst.insertEdge(rev)
        edges.append(fwd)
        return fwd
    }
}

// ---------------------------------------------------------------------------
// MARK: - DFS path search result
// ---------------------------------------------------------------------------

struct RouteResult {
    var edges: [RoutingEdge]    // source→target order
    var found: Bool
}

// ---------------------------------------------------------------------------
// MARK: - DFS search (decision variant — node-acceptance)
// ---------------------------------------------------------------------------

// nonisolated(unsafe) allows mutation from a single-threaded context without
// Swift 6 actor-isolation errors. The routing graph is only accessed from
// the single-threaded ATERunner pipeline.
nonisolated(unsafe) private var G_dfsStamp: Int = 0

private func nodeAllowed(_ v: RoutingVertex, target: RoutingVertex,
                          source: RoutingVertex) -> Bool {
    if v === target || v === source { return true }
    // Don't pass through UUT connector nodes that aren't the target
    if v.nodeType == .uutConnector { return false }
    return true
}

private func dfsDecision(vertex v: RoutingVertex,
                          cost: Double, jumps: Int,
                          maxCost: Double, maxJumps: Int,
                          source: RoutingVertex, target: RoutingVertex) -> (cost: Double, found: Bool) {
    G_dfsStamp += 1
    v.dfsNum = G_dfsStamp
    v.dist   = cost
    v.jumps  = jumps

    if cost >= maxCost { return (maxCost + 1, false) }
    if v === target    { return (cost, true) }

    var best = (cost: maxCost + 0.1, found: false)

    for edge in v.adj {
        let w = edge.destination()

        var tryIt: Bool
        if !w.dfsVisited {
            tryIt = nodeAllowed(w, target: target, source: source)
        } else if w.dist > v.dist + edge.cost {
            tryIt = true
        } else if w.jumps > jumps + edge.hops {
            tryIt = true
        } else {
            tryIt = false
        }
        guard tryIt else { continue }

        if edge.isHardWired {
            let r = dfsDecision(vertex: w, cost: cost + edge.cost,
                                 jumps: jumps, maxCost: maxCost, maxJumps: maxJumps,
                                 source: source, target: target)
            if r.found && r.cost <= best.cost {
                w.prevEdge = edge.other ?? edge
                best = r
            }
        } else {
            guard edge.feasible else { continue }
            let saved = edge.feasible
            edge.feasible = false
            if let rev = edge.other { rev.feasible = false }
            let r = dfsDecision(vertex: w, cost: cost + edge.cost,
                                 jumps: jumps + edge.hops,
                                 maxCost: maxCost, maxJumps: maxJumps,
                                 source: source, target: target)
            if r.found && r.cost <= best.cost {
                w.prevEdge = edge.other ?? edge
                best = r
            }
            edge.feasible = saved
            if let rev = edge.other { rev.feasible = saved }
        }
    }
    return best
}

// ---------------------------------------------------------------------------
// MARK: - Public findRoute wrapper (progressive-relaxation outer loop)
// ---------------------------------------------------------------------------

func findRoute(from start: RoutingVertex,
               to target: RoutingVertex,
               in graph: RoutingGraph) -> RouteResult {
    // Clear DFS state
    G_dfsStamp = 0
    for v in graph.vertices {
        v.dfsNum = -1
        v.dist   = c_Inf
        v.jumps  = 0
        v.prevEdge = nil
    }

    var found = false
    var maxHops = 0
    var maxCost = 0.0

    for _ in 0..<6 {
        maxHops += 2
        maxCost = maxCost == 0.0 ? 0.020 : maxCost * 2.0

        // Re-clear DFS stamps
        G_dfsStamp = 0
        for v in graph.vertices {
            v.dfsNum = -1
            v.dist   = c_Inf
            v.jumps  = 0
            v.prevEdge = nil
        }
        // Reset edge feasibility
        for e in graph.edges {
            e.feasible = true
            e.other?.feasible = true
        }

        let r = dfsDecision(vertex: start, cost: 0, jumps: 0,
                             maxCost: maxCost, maxJumps: maxHops,
                             source: start, target: target)
        if r.found {
            found = true
            break
        }
    }

    guard found else { return RouteResult(edges: [], found: false) }

    // Reconstruct path: walk prevEdge back-pointers from target to start
    var pathEdges: [RoutingEdge] = []
    var cur: RoutingVertex? = target
    var safety = 0
    while let x = cur, x !== start, safety < 200 {
        safety += 1
        guard let e = x.prevEdge else { break }
        // prevEdge is the reverse half-edge stored by DFS; its .other is the forward edge
        pathEdges.append(e.other ?? e)
        cur = e.source === x ? e.dest : e.source
    }
    pathEdges.reverse()

    return RouteResult(edges: pathEdges, found: true)
}
