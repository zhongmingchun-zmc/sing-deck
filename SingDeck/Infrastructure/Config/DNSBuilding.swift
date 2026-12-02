protocol DNSBuilding: Sendable {
    func build(
        config: [String: Any],
        settings: DNSOverrideSettings,
        boundRuleSetTags: Set<String>
    ) throws -> DNSBuildResult
}
