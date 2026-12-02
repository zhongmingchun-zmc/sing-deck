protocol GeoBinding: Sendable {
    func bind(
        config: [String: Any],
        resources: [GeoResourceSnapshot],
        requiredTags: Set<String>
    ) throws -> GeoBindingResult
}
