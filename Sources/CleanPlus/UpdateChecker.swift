import Foundation

/// Decide qual fonte usar para cada app, em ordem de confiabilidade:
/// receita específica → App Store → Sparkle → Electron → catálogo Homebrew.
/// Uma fonte com versão MAIS ANTIGA que a instalada é considerada desatualizada:
/// o app passa para a próxima fonte e nunca diz "Em dia" com base nela.
enum UpdateChecker {
    static func check(_ app: InstalledApp) async -> CheckStatus {
        var errors: [String] = []
        var stale: [AvailableVersion] = []

        func accept(_ v: AvailableVersion?) -> CheckStatus? {
            guard let v else { return nil }
            if v.isOlder { stale.append(v); return nil }
            return v.isNewer ? .updateAvailable(v) : .upToDate(v)
        }

        // Apps compilados no próprio Mac (identificador "local.…", ex.: SmoothScroll, Recorte)
        // não têm versão publicada em lugar nenhum: nunca procurar em catálogos, para não
        // confundir com outro app de mesmo nome.
        if app.bundleID.hasPrefix("local.") {
            return .local("Compilado neste Mac (atualize pelo projeto)")
        }

        if let recipe = RecipeSource.recipe(for: app.bundleID) {
            do {
                switch try await RecipeSource.check(app, recipe: recipe) {
                case .managed(let note): return .managed(note)
                case .version(let v): if let s = accept(v) { return s }
                case nil: break
                }
            } catch { errors.append("Receita falhou") }
        }

        if app.isFromAppStore {
            do {
                switch try await AppStoreSource.latest(for: app) {
                case .version(let v): if let s = accept(v) { return s }
                case .universalApp(let page, let version?):
                    let order = VersionComparator.compare(version, app.shortVersion)
                    let v = AvailableVersion(version: version, source: .appStore,
                                             isNewer: order == .orderedDescending,
                                             downloadURL: nil, pageURL: page,
                                             isOlder: order == .orderedAscending)
                    return v.isNewer ? .updateAvailable(v) : .upToDate(v)
                case .universalApp:
                    return .managed("Atualizado pela App Store (app universal iPhone/Mac)")
                case nil: break
                }
            } catch { errors.append("App Store indisponível") }
        }

        if let feed = app.sparkleFeedURL {
            do {
                if let s = accept(try await SparkleSource.latest(for: app, feed: feed)) { return s }
            } catch { errors.append("Feed Sparkle falhou") }
        }

        if ElectronSource.hasConfig(app) {
            do {
                if let s = accept(try await ElectronSource.latest(for: app)) { return s }
            } catch { errors.append("Manifesto Electron falhou") }
        }

        do {
            if let s = accept(try await HomebrewSource.shared.latest(for: app)) { return s }
        } catch { errors.append("Homebrew indisponível") }

        // A versão instalada é MAIS NOVA que a do catálogo (ex.: Claude e Gemini se
        // atualizam sozinhos antes de o Homebrew acompanhar): está em dia.
        if let v = stale.first { return .upToDate(v) }
        if app.isFromAppStore && errors.isEmpty { return .unknown("Não encontrado na App Store") }
        return .unknown(errors.first ?? "Sem fonte de atualização")
    }
}
