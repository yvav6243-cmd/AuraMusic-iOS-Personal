import SwiftData
import SwiftUI

@main
public struct AuraMusicApp: App {
    private let persistence = PersistenceController.shared

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootAppleMusicTabView()
                .modelContainer(persistence.container)
                .tint(AuraTheme.accentPink)
        }
    }
}

public enum AppleMusicRootTab: String, CaseIterable, Identifiable {
    case home = "Home"
    case browse = "New"
    case radio = "Radio"
    case library = "Library"
    case search = "Search"

    public var id: String { rawValue }

    public var systemSymbolName: String {
        switch self {
        case .home: return "house.fill"
        case .browse: return "square.grid.2x2.fill"
        case .radio: return "dot.radiowaves.left.and.right"
        case .library: return "play.square.stack.fill"
        case .search: return "magnifyingglass"
        }
    }
}

public struct RootAppleMusicTabView: View {
    @State private var selectedTab: AppleMusicRootTab = .home
    @ObservedObject private var carMonitor: CarAudioConnectionMonitor = .shared

    public init() {}

    public var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                ListenNowTabView()
                    .tabItem {
                        Label(AppleMusicRootTab.home.rawValue, systemImage: AppleMusicRootTab.home.systemSymbolName)
                    }
                    .tag(AppleMusicRootTab.home)

                BrowseTabView()
                    .tabItem {
                        Label(AppleMusicRootTab.browse.rawValue, systemImage: AppleMusicRootTab.browse.systemSymbolName)
                    }
                    .tag(AppleMusicRootTab.browse)

                RadioTabView()
                    .tabItem {
                        Label(AppleMusicRootTab.radio.rawValue, systemImage: AppleMusicRootTab.radio.systemSymbolName)
                    }
                    .tag(AppleMusicRootTab.radio)

                LibraryTabView()
                    .tabItem {
                        Label(AppleMusicRootTab.library.rawValue, systemImage: AppleMusicRootTab.library.systemSymbolName)
                    }
                    .tag(AppleMusicRootTab.library)

                UnifiedSearchView()
                    .tabItem {
                        Label(AppleMusicRootTab.search.rawValue, systemImage: AppleMusicRootTab.search.systemSymbolName)
                    }
                    .tag(AppleMusicRootTab.search)
            }
            .tint(AuraTheme.accentPink)

            AppleMusicPlayerOverlayView()

            if carMonitor.showCarConnectedBanner && !carMonitor.isCarModePresented {
                VStack {
                    carConnectedBanner
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(50)
            }
        }
        .animation(AuraTheme.springSnappy, value: carMonitor.showCarConnectedBanner)
        .fullScreenCover(isPresented: $carMonitor.isCarModePresented) {
            AppleMusicCarModeView()
        }
        .onAppear {
            carMonitor.refreshFromCurrentAudioRoute()
        }
    }

    private var carConnectedBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "car.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text(carMonitor.connectedDeviceName ?? "Автомобиль подключён")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("Открыть режим авто как в Apple Music")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("Открыть") {
                carMonitor.openCarModeManually()
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(AuraTheme.accentPink))

            Button {
                carMonitor.dismissCarBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(6)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.10, green: 0.10, blue: 0.14).opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }
}
