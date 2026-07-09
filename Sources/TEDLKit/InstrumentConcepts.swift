/// InstrumentConcepts.swift — ATEModel
///
/// Pure value types for the *concepts* found in an ATE description.
/// These are TEDL-language-independent: a JSON loader, a TEDL/ANTLR parser,
/// or a hand-written builder all produce the same types.
/// No downstream consumer (ResourceManager, Atlas interpreter) is imported here.

import Foundation

// ---------------------------------------------------------------------------
// MARK: - Function direction
// ---------------------------------------------------------------------------

/// The direction of a FUNCTION block from the instrument's point of view.
public enum FunctionDirection: String, Codable, Hashable, Sendable {
    case source       // FUNCTION SOURCE — instrument drives the signal
    case measure      // FUNCTION SENSOR/MEASURE — instrument reads the signal
    case monitor      // FUNCTION EVENT_MONITOR — instrument watches for events
    case load         // FUNCTION LOAD — instrument sinks current
    case stimResp     // FUNCTION STIM_RESP — bidirectional (e.g. digital I/O)
    case stim         // FUNCTION STIM
    case resp         // FUNCTION RESP
    case timer        // FUNCTION TIMER
    case switchConn   // FUNCTION SWITCH — relay/matrix
    case bus          // FUNCTION BUS_PROTOCOL
    case unknown
}

// ---------------------------------------------------------------------------
// MARK: - Signal characteristic (one row inside a SIG_CHAR block)
// ---------------------------------------------------------------------------

/// One row of a SIG_CHAR block, e.g.:
///   `VOLTAGE RANGE -16.383 V TO 16.383 V +/- 0.001 %`
///   `CURRENT LIMIT MAX RANGE 0.0 A TO 2.5 A`
public struct SignalCharSpec: Codable, Hashable, Sendable {
    /// Characteristic name: "VOLTAGE", "CURRENT", "FREQUENCY", "RESISTANCE" …
    public var name: String

    /// Lower bound of the declared range (from RANGE x TO y).
    public var rangeMin: Double?

    /// Upper bound of the declared range.
    public var rangeMax: Double?

    /// SI unit string extracted from the dimension: "V", "A", "HZ", "OHM" …
    public var unit: String?

    /// Accuracy as a percentage (+/- n %).
    public var accuracyPercent: Double?

    /// True when the keyword LIMIT MAX appears (upper-bound-only constraint).
    public var isLimitMax: Bool

    /// True when the keyword LIMIT MIN appears (lower-bound-only constraint).
    public var isLimitMin: Bool

    public init(
        name:            String,
        rangeMin:        Double? = nil,
        rangeMax:        Double? = nil,
        unit:            String? = nil,
        accuracyPercent: Double? = nil,
        isLimitMax:      Bool   = false,
        isLimitMin:      Bool   = false
    ) {
        self.name            = name.uppercased()
        self.rangeMin        = rangeMin
        self.rangeMax        = rangeMax
        self.unit            = unit?.uppercased()
        self.accuracyPercent = accuracyPercent
        self.isLimitMax      = isLimitMax
        self.isLimitMin      = isLimitMin
    }
}

// ---------------------------------------------------------------------------
// MARK: - SIG_CHAR block
// ---------------------------------------------------------------------------

/// One SIG_CHAR block within a FUNCTION statement.
/// Contains a list of signal characteristics plus the port list (AT HI LO …)
/// and the optional CONTROL SETUP template.
public struct SigCharSpec: Codable, Hashable, Sendable {
    /// The individual characteristic rows.
    public var characteristics: [SignalCharSpec]

    /// Port names listed after AT: ["HI", "LO"], ["HI", "LO", "GUARD"] …
    public var ports: [String]

    /// Raw SETUP control template string (verbatim from the CONTROL block).
    public var controlSetup: String?

    public init(
        characteristics: [SignalCharSpec] = [],
        ports:           [String]         = [],
        controlSetup:    String?          = nil
    ) {
        self.characteristics = characteristics
        self.ports           = ports.map { $0.uppercased() }
        self.controlSetup    = controlSetup
    }
}

// ---------------------------------------------------------------------------
// MARK: - FUNCTION block
// ---------------------------------------------------------------------------

/// One FUNCTION statement within a CAPABILITY block.
public struct FunctionSpec: Codable, Hashable, Sendable {
    /// SOURCE / SENSOR (measure) / EVENT_MONITOR / LOAD / …
    public var direction: FunctionDirection

    /// The NOUN value: "DC", "AC", "RESISTANCE", "FREQUENCY" …
    public var noun: String

    /// Any additional noun modifiers that appear alongside the noun.
    public var nounModifiers: [String]

    /// All SIG_CHAR blocks that belong to this function.
    public var sigChars: [SigCharSpec]

    public init(
        direction:     FunctionDirection = .unknown,
        noun:          String            = "",
        nounModifiers: [String]          = [],
        sigChars:      [SigCharSpec]     = []
    ) {
        self.direction     = direction
        self.noun          = noun.uppercased()
        self.nounModifiers = nounModifiers.map { $0.uppercased() }
        self.sigChars      = sigChars
    }
}

// ---------------------------------------------------------------------------
// MARK: - CAPABILITY block
// ---------------------------------------------------------------------------

/// One CAPABILITY block within a DEVICE_MODEL.
/// The capability type name ("DC_Power_Supply", "DMM", "AC_Source" …) is
/// an opaque string — CapabilityClassifier maps it to an InstrumentRole.
public struct CapabilitySpec: Codable, Hashable, Sendable {
    /// Raw capability type name from the TEDL file.
    public var capabilityType: String

    /// All FUNCTION statements that belong to this capability.
    public var functions: [FunctionSpec]

    public init(capabilityType: String, functions: [FunctionSpec] = []) {
        self.capabilityType = capabilityType
        self.functions      = functions
    }
}

// ---------------------------------------------------------------------------
// MARK: - DEVICE_MODEL
// ---------------------------------------------------------------------------

/// Complete DEVICE_MODEL definition parsed from a .model (or .mdl) file.
public struct DeviceModelSpec: Codable, Hashable, Sendable {
    public var modelName:     String
    public var version:       String?
    public var capabilities:  [CapabilitySpec]

    public init(
        modelName:    String,
        version:      String?           = nil,
        capabilities: [CapabilitySpec]  = []
    ) {
        self.modelName    = modelName
        self.version      = version
        self.capabilities = capabilities
    }
}

// ---------------------------------------------------------------------------
// MARK: - Device instance
// ---------------------------------------------------------------------------

/// One physical device instantiation from the ATE's Devices file:
///   `DEVICE DVM1 USING DEVICE_MODEL HP_3456_DMM CONTROL_PARAMETER *unit VALUE 1 $`
public struct DeviceInstanceSpec: Codable, Hashable, Sendable {
    /// Physical device ID within the ATE: "DVM1", "DCV1", "CTR1" …
    public var deviceID: String

    /// The device model name: "HP_3456_DMM", "HP_6130_DCPS" …
    public var modelName: String

    /// Raw CONTROL_PARAMETER values keyed by parameter name.
    /// e.g. ["*unit": "1", "@HP_6130_DCPS": "..."]
    public var controlParams: [String: String]

    public init(
        deviceID:      String,
        modelName:     String,
        controlParams: [String: String] = [:]
    ) {
        self.deviceID      = deviceID
        self.modelName     = modelName
        self.controlParams = controlParams
    }
}

// ---------------------------------------------------------------------------
// MARK: - Alias records
// ---------------------------------------------------------------------------

/// Maps an Atlas logical device name to a physical ATE device ID.
///   `DEVICE 'DC-SUPPLY-1' = DCV1`  →  alias="DC-SUPPLY-1", deviceID="DCV1"
public struct DeviceAlias: Codable, Hashable, Sendable {
    public var alias:    String   // Atlas logical name
    public var deviceID: String   // physical device in the ATE

    public init(alias: String, deviceID: String) {
        self.alias    = alias
        self.deviceID = deviceID
    }
}

/// Maps an Atlas logical event-monitor name to a physical device + port.
///   `EVENT MONITOR 'TRIGGER-1' = CTR1 CTR1_A_INPUT`
public struct EventMonitorAlias: Codable, Hashable, Sendable {
    public var alias:    String
    public var deviceID: String
    public var port:     String

    public init(alias: String, deviceID: String, port: String) {
        self.alias    = alias
        self.deviceID = deviceID
        self.port     = port
    }
}

// ---------------------------------------------------------------------------
// MARK: - ATE context (assembled from .cf + TEDL files)
// ---------------------------------------------------------------------------

/// The complete resolved description of an ATE configuration.
/// Produced by parsing a .cf file plus its referenced TEDL model files.
/// Consumed by the ResourceManager bridge — never by TEDL parsers.
public struct ATEContext: Codable, Sendable {
    /// All DEVICE_MODEL specs found in the model files, keyed by model name.
    public var deviceModels: [String: DeviceModelSpec]

    /// All physical device instances from the Devices file, keyed by deviceID.
    public var deviceInstances: [String: DeviceInstanceSpec]

    /// Atlas logical name → physical device (from the .cf DEVICE lines).
    public var deviceAliases: [DeviceAlias]

    /// Atlas logical name → physical event-monitor device + port.
    public var eventMonitorAliases: [EventMonitorAlias]

    public init(
        deviceModels:        [String: DeviceModelSpec]    = [:],
        deviceInstances:     [String: DeviceInstanceSpec] = [:],
        deviceAliases:       [DeviceAlias]                = [],
        eventMonitorAliases: [EventMonitorAlias]          = []
    ) {
        self.deviceModels        = deviceModels
        self.deviceInstances     = deviceInstances
        self.deviceAliases       = deviceAliases
        self.eventMonitorAliases = eventMonitorAliases
    }

    // MARK: - Convenience

    /// Resolves an Atlas logical device name → DeviceInstanceSpec.
    public func instance(forAlias alias: String) -> DeviceInstanceSpec? {
        guard let deviceID = deviceAliases.first(where: { $0.alias == alias })?.deviceID
        else { return nil }
        return deviceInstances[deviceID]
    }

    /// Resolves a deviceID → DeviceModelSpec.
    public func model(forDevice deviceID: String) -> DeviceModelSpec? {
        guard let modelName = deviceInstances[deviceID]?.modelName
        else { return nil }
        return deviceModels[modelName]
    }
}
