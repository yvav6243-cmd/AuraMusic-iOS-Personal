import AVFoundation
import Foundation
import UIKit

// MARK: - Hyundai / Car Bluetooth & Apple CarPlay Route Models

public struct CarAudioRouteDescriptor: Equatable, Sendable {
    public let portTypeRaw: String
    public let portName: String
    public let uid: String

    public init(portTypeRaw: String, portName: String, uid: String = "") {
        self.portTypeRaw = portTypeRaw
        self.portName = portName
        self.uid = uid
    }

    public init(portDescription: AVAudioSessionPortDescription) {
        self.portTypeRaw = portDescription.portType.rawValue
        self.portName = portDescription.portName
        self.uid = portDescription.uid
    }
}

public enum CarConnectionKind: String, Equatable, Sendable {
    case none
    case carPlay
    case hyundaiBluetooth
    case carBluetooth
    case bluetoothAudio
}

public struct CarRouteClassification: Equatable, Sendable {
    public let isCarConnected: Bool
    public let kind: CarConnectionKind
    public let displayName: String?

    public init(isCarConnected: Bool, kind: CarConnectionKind, displayName: String?) {
        self.isCarConnected = isCarConnected
        self.kind = kind
        self.displayName = displayName
    }
}

// MARK: - Car & Hyundai Bluetooth Connection Monitor

@MainActor
public final class CarAudioConnectionMonitor: ObservableObject {
    public static let shared = CarAudioConnectionMonitor()

    internal enum DefaultsKey {
        static let autoLaunchCarModeOnCarBluetooth = "aura.car.autoLaunchCarMode.v1"
        static let autoResumeOnCarBluetooth = "aura.car.autoResume.v1"
        static let keepScreenAwakeInCarMode = "aura.car.keepScreenAwake.v1"
        static let treatAnyBluetoothAsCar = "aura.car.treatAnyBluetoothAsCar.v1"
        static let customCarDeviceNames = "aura.car.customDeviceNames.v1"
    }

    nonisolated private static let hyundaiGroupKeywords: [String] = [
        "hyundai", "elantra", "sonata", "tucson", "santa fe", "santafe",
        "creta", "solaris", "palisade", "kona", "ioniq", "accent",
        "venue", "bayon", "staria", "veloster", "avante", "grandeur",
        "azera", "i20", "i30", "i40", "genesis", "kia", "bluelink", "ccnc"
    ]

    nonisolated private static let genericCarKeywords: [String] = [
        "car", "auto", "handsfree", "hands-free", "carplay", "my car",
        "bt audio", "car kit", "multimedia", "headunit", "head unit",
        "uconnect", "mmi", "mbux", "idrive", "toyota", "honda", "bmw",
        "audi", "mercedes", "volkswagen", "vw", "ford", "nissan", "mazda",
        "lexus", "subaru", "skoda", "renault", "peugeot", "chevrolet",
        "geely", "chery", "haval", "changan"
    ]

    nonisolated private static let bluetoothPortTypes: Set<String> = [
        AVAudioSession.Port.bluetoothA2DP.rawValue,
        AVAudioSession.Port.bluetoothHFP.rawValue,
        AVAudioSession.Port.bluetoothLE.rawValue
    ]

    @Published public private(set) var isCarConnected: Bool = false
    @Published public private(set) var isCarPlayConnected: Bool = false
    @Published public private(set) var connectionKind: CarConnectionKind = .none
    @Published public private(set) var connectedDeviceName: String? = nil
    @Published public private(set) var activeBluetoothDeviceName: String? = nil
    @Published public var isCarModePresented: Bool = false
    @Published public var showCarConnectedBanner: Bool = false

    @Published public var autoLaunchCarModeOnCarBluetooth: Bool = true {
        didSet { persistSettingsIfReady() }
    }
    @Published public var autoResumeOnCarBluetooth: Bool = false {
        didSet { persistSettingsIfReady() }
    }
    @Published public var keepScreenAwakeInCarMode: Bool = true {
        didSet { persistSettingsIfReady() }
    }
    @Published public var treatAnyBluetoothAsCar: Bool = false {
        didSet {
            persistSettingsIfReady()
            if !isRestoringSettings {
                reEvaluateLastKnownRoute()
            }
        }
    }
    @Published public var customCarDeviceNames: Set<String> = [] {
        didSet {
            persistSettingsIfReady()
            if !isRestoringSettings {
                reEvaluateLastKnownRoute()
            }
        }
    }

    private let defaults: UserDefaults
    private var isRestoringSettings: Bool = false
    private var wasAutoPresentedCarMode: Bool = false
    private var lastKnownOutputs: [CarAudioRouteDescriptor] = []
    private var routeObserverToken: NSObjectProtocol?

    internal init(userDefaults: UserDefaults = .standard, observeSystemRouteChanges: Bool = true) {
        self.defaults = userDefaults
        restoreSettings(from: userDefaults)
        if observeSystemRouteChanges {
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(CarAudioRouteDescriptor.init(portDescription:))
            lastKnownOutputs = outputs
            let classification = Self.classifyRoute(
                outputs: outputs,
                customCarDeviceNames: customCarDeviceNames,
                treatAnyBluetoothAsCar: treatAnyBluetoothAsCar
            )
            self.activeBluetoothDeviceName = Self.firstBluetoothDeviceName(in: outputs)
            self.isCarConnected = classification.isCarConnected
            self.connectionKind = classification.kind
            self.connectedDeviceName = classification.displayName
            if classification.kind == .carPlay {
                self.isCarPlayConnected = true
            }
        }
    }

    deinit {
        if let token = routeObserverToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Pure Route Classification

    nonisolated public static func classifyRoute(
        outputs: [CarAudioRouteDescriptor],
        customCarDeviceNames: Set<String> = [],
        treatAnyBluetoothAsCar: Bool = false
    ) -> CarRouteClassification {
        if let carPlayPort = outputs.first(where: { $0.portTypeRaw == AVAudioSession.Port.carAudio.rawValue }) {
            let name = carPlayPort.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            return CarRouteClassification(
                isCarConnected: true,
                kind: .carPlay,
                displayName: name.isEmpty ? "CarPlay" : name
            )
        }

        let normalizedCustomNames = Set(
            customCarDeviceNames
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )

        var firstBluetoothName: String? = nil
        var matchedGenericCarName: String? = nil

        for output in outputs where bluetoothPortTypes.contains(output.portTypeRaw) {
            let rawName = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawName.isEmpty ? "Bluetooth Audio" : rawName
            let lower = rawName.lowercased()

            if firstBluetoothName == nil {
                firstBluetoothName = displayName
            }

            if matchesAnyKeyword(lower, keywords: hyundaiGroupKeywords) {
                return CarRouteClassification(
                    isCarConnected: true,
                    kind: .hyundaiBluetooth,
                    displayName: displayName
                )
            }

            if matchedGenericCarName == nil {
                if !lower.isEmpty && normalizedCustomNames.contains(lower) {
                    matchedGenericCarName = displayName
                } else if matchesGenericCarKeyword(lower) {
                    matchedGenericCarName = displayName
                }
            }
        }

        if let carName = matchedGenericCarName {
            return CarRouteClassification(
                isCarConnected: true,
                kind: .carBluetooth,
                displayName: carName
            )
        }

        if treatAnyBluetoothAsCar, let btName = firstBluetoothName {
            return CarRouteClassification(
                isCarConnected: true,
                kind: .carBluetooth,
                displayName: btName
            )
        }

        if let btName = firstBluetoothName {
            return CarRouteClassification(
                isCarConnected: false,
                kind: .bluetoothAudio,
                displayName: btName
            )
        }

        return CarRouteClassification(
            isCarConnected: false,
            kind: .none,
            displayName: nil
        )
    }

    nonisolated private static func matchesAnyKeyword(_ lowerText: String, keywords: [String]) -> Bool {
        guard !lowerText.isEmpty else { return false }
        return keywords.contains { lowerText.contains($0) }
    }

    nonisolated private static func matchesGenericCarKeyword(_ lowerText: String) -> Bool {
        guard !lowerText.isEmpty else { return false }
        for keyword in genericCarKeywords {
            if keyword == "car" || keyword == "vw" || keyword == "auto" {
                let words = lowerText.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                if words.contains(keyword) {
                    return true
                }
            } else if lowerText.contains(keyword) {
                return true
            }
        }
        return false
    }

    nonisolated private static func firstBluetoothDeviceName(in outputs: [CarAudioRouteDescriptor]) -> String? {
        for output in outputs where bluetoothPortTypes.contains(output.portTypeRaw) {
            let trimmed = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    // MARK: - Settings Persistence

    internal func restoreSettings(from defaults: UserDefaults) {
        isRestoringSettings = true
        defer { isRestoringSettings = false }

        if let val = defaults.object(forKey: DefaultsKey.autoLaunchCarModeOnCarBluetooth) as? Bool {
            self.autoLaunchCarModeOnCarBluetooth = val
        } else {
            self.autoLaunchCarModeOnCarBluetooth = true
        }
        if let val = defaults.object(forKey: DefaultsKey.autoResumeOnCarBluetooth) as? Bool {
            self.autoResumeOnCarBluetooth = val
        } else {
            self.autoResumeOnCarBluetooth = false
        }
        if let val = defaults.object(forKey: DefaultsKey.keepScreenAwakeInCarMode) as? Bool {
            self.keepScreenAwakeInCarMode = val
        } else {
            self.keepScreenAwakeInCarMode = true
        }
        if let val = defaults.object(forKey: DefaultsKey.treatAnyBluetoothAsCar) as? Bool {
            self.treatAnyBluetoothAsCar = val
        } else {
            self.treatAnyBluetoothAsCar = false
        }
        if let savedNames = defaults.stringArray(forKey: DefaultsKey.customCarDeviceNames) {
            self.customCarDeviceNames = Set(savedNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        } else {
            self.customCarDeviceNames = []
        }
    }

    internal func persistSettings(to defaults: UserDefaults) {
        defaults.set(autoLaunchCarModeOnCarBluetooth, forKey: DefaultsKey.autoLaunchCarModeOnCarBluetooth)
        defaults.set(autoResumeOnCarBluetooth, forKey: DefaultsKey.autoResumeOnCarBluetooth)
        defaults.set(keepScreenAwakeInCarMode, forKey: DefaultsKey.keepScreenAwakeInCarMode)
        defaults.set(treatAnyBluetoothAsCar, forKey: DefaultsKey.treatAnyBluetoothAsCar)
        defaults.set(Array(customCarDeviceNames).sorted(), forKey: DefaultsKey.customCarDeviceNames)
    }

    private func persistSettingsIfReady() {
        guard !isRestoringSettings else { return }
        persistSettings(to: defaults)
    }

    // MARK: - User Actions & State Transitions

    public func openCarModeManually() {
        wasAutoPresentedCarMode = false
        showCarConnectedBanner = false
        isCarModePresented = true
    }

    public func dismissCarMode() {
        wasAutoPresentedCarMode = false
        isCarModePresented = false
    }

    public func dismissCarBanner() {
        showCarConnectedBanner = false
    }

    public func isDeviceRememberedAsCar(_ deviceName: String) -> Bool {
        let normalized = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return false }
        return customCarDeviceNames.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }
    }

    public func rememberCurrentBluetoothDeviceAsCar(_ deviceName: String? = nil) {
        let candidate = (deviceName ?? activeBluetoothDeviceName)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !candidate.isEmpty else { return }
        customCarDeviceNames.insert(candidate)
        reEvaluateLastKnownRoute()
    }

    public func removeRememberedCarDevice(_ deviceName: String) {
        let normalized = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        customCarDeviceNames = customCarDeviceNames.filter {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalized
        }
        reEvaluateLastKnownRoute()
    }

    public func setCarPlayConnected(_ connected: Bool, notifyPlayerEngine: Bool = true) {
        let wasCarConnected = isCarConnected
        isCarPlayConnected = connected
        if connected {
            isCarConnected = true
            connectionKind = .carPlay
            connectedDeviceName = "Apple CarPlay"
            showCarConnectedBanner = false
            if !wasCarConnected && notifyPlayerEngine {
                UniversalAudioPlayerEngine.shared.handleCarBluetoothConnected(
                    deviceName: "Apple CarPlay",
                    shouldAutoResume: autoResumeOnCarBluetooth
                )
            }
        } else {
            evaluateAudioRoute(
                outputs: lastKnownOutputs,
                reason: .oldDeviceUnavailable,
                notifyPlayerEngine: notifyPlayerEngine
            )
        }
    }

    public func refreshFromCurrentAudioRoute(reason: AVAudioSession.RouteChangeReason = .unknown) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(CarAudioRouteDescriptor.init(portDescription:))
        evaluateAudioRoute(outputs: outputs, reason: reason)
    }

    private func reEvaluateLastKnownRoute() {
        evaluateAudioRoute(outputs: lastKnownOutputs, reason: .unknown, notifyPlayerEngine: false)
    }

    public func evaluateAudioRoute(
        outputs: [CarAudioRouteDescriptor],
        reason: AVAudioSession.RouteChangeReason = .newDeviceAvailable,
        isAppActive: Bool? = nil,
        notifyPlayerEngine: Bool = true
    ) {
        let resolvedAppActive = isAppActive ?? (UIApplication.shared.applicationState == .active)
        lastKnownOutputs = outputs
        let wasCarConnected = isCarConnected
        let classification = Self.classifyRoute(
            outputs: outputs,
            customCarDeviceNames: customCarDeviceNames,
            treatAnyBluetoothAsCar: treatAnyBluetoothAsCar
        )

        activeBluetoothDeviceName = Self.firstBluetoothDeviceName(in: outputs)

        let effectiveCarConnected: Bool
        let effectiveKind: CarConnectionKind
        let effectiveName: String?

        if isCarPlayConnected {
            effectiveCarConnected = true
            effectiveKind = .carPlay
            effectiveName = classification.kind == .carPlay ? (classification.displayName ?? "Apple CarPlay") : "Apple CarPlay"
        } else {
            effectiveCarConnected = classification.isCarConnected
            effectiveKind = classification.kind
            effectiveName = classification.displayName
        }

        isCarConnected = effectiveCarConnected
        connectionKind = effectiveKind
        connectedDeviceName = effectiveName

        let didConnectCar = (!wasCarConnected && effectiveCarConnected)
        let didDisconnectCar = (wasCarConnected && !effectiveCarConnected)

        if didConnectCar {
            if notifyPlayerEngine {
                UniversalAudioPlayerEngine.shared.handleCarBluetoothConnected(
                    deviceName: effectiveName,
                    shouldAutoResume: autoResumeOnCarBluetooth
                )
            }
            if autoLaunchCarModeOnCarBluetooth && resolvedAppActive && !isCarPlayConnected {
                wasAutoPresentedCarMode = true
                isCarModePresented = true
                showCarConnectedBanner = false
            } else if !isCarPlayConnected && !isCarModePresented {
                showCarConnectedBanner = true
            }
        } else if didDisconnectCar {
            showCarConnectedBanner = false
            if wasAutoPresentedCarMode {
                isCarModePresented = false
                wasAutoPresentedCarMode = false
            }
        }
    }

    // MARK: - Testing Helpers

    internal func resetTransientStateForTesting() {
        isCarConnected = false
        isCarPlayConnected = false
        connectionKind = .none
        connectedDeviceName = nil
        activeBluetoothDeviceName = nil
        isCarModePresented = false
        showCarConnectedBanner = false
        wasAutoPresentedCarMode = false
        lastKnownOutputs = []
    }
}
