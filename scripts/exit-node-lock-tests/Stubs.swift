// Stands in for the one app type Models.swift uses from another file
// (DrivetekConnect/Shared/Tunnel/ActivateOnDemandViewModel.swift), so the tests compile
// Models.swift alone.

enum OnDemandSSIDOptionKind: String, Codable, CaseIterable {
    case any
    case only
    case except
}
