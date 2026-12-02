import Foundation

struct GeoBindingResult {
    let config: [String: Any]
    let didChange: Bool
    let boundTags: Set<String>
    let warnings: [String]
}

/// 把配置中受管的远程 rule-set 绑定到 SingDeck 安装目录下的本地 `.srs` 文件。
struct GeoResourceBinder: GeoBinding {
    private struct ManagedRuleSet {
        let tag: String
        let fileName: String
    }

    private static let managedRuleSets = [
        ManagedRuleSet(tag: "geosite-cn", fileName: "geosite-cn.srs"),
        ManagedRuleSet(
            tag: "geosite-geolocation-!cn",
            fileName: "geosite-geolocation-!cn.srs"
        ),
        ManagedRuleSet(
            tag: "geosite-category-ads-all",
            fileName: "geosite-category-ads-all.srs"
        ),
        ManagedRuleSet(tag: "geoip-cn", fileName: "geoip-cn.srs")
    ]

    private static let managedTags = Set(managedRuleSets.map(\.tag))

    static func referencedManagedTags(in config: [String: Any]) -> Set<String> {
        var tags = Set<String>()
        if let route = config["route"] as? [String: Any],
           let definitions = route["rule_set"] as? [Any] {
            for definition in definitions {
                guard let dictionary = definition as? [String: Any],
                      let tag = dictionary["tag"] as? String,
                      managedTags.contains(tag) else {
                    continue
                }
                tags.insert(tag)
            }
        }

        tags.formUnion(
            ruleSetReferences(in: config["route"] as? [String: Any])
        )
        tags.formUnion(
            ruleSetReferences(in: config["dns"] as? [String: Any])
        )
        return tags.intersection(managedTags)
    }

    func bind(
        config: [String: Any],
        resources: [GeoResourceSnapshot],
        requiredTags: Set<String>
    ) throws -> GeoBindingResult {
        let referencedTags = Self.referencedManagedTags(in: config)
        let tagsToConsider = referencedTags.union(requiredTags)
        guard !tagsToConsider.isEmpty else {
            return GeoBindingResult(
                config: config,
                didChange: false,
                boundTags: [],
                warnings: []
            )
        }

        let resourcesByTag = Dictionary(
            uniqueKeysWithValues: resources.map { ($0.resource.tag, $0) }
        )
        var result = config
        var didChange = false
        var warnings: [String] = []
        var boundTags = Set<String>()
        var definedTags = Set<String>()
        var conflictingTags = Set<String>()

        var route: [String: Any]
        if let existingRoute = config["route"] {
            guard let dictionary = existingRoute as? [String: Any] else {
                throw GeoResourceError.invalidConfiguration(
                    "route 字段必须是 JSON Object"
                )
            }
            route = dictionary
        } else {
            route = [:]
        }

        var definitions: [Any]
        if let existingDefinitions = route["rule_set"] {
            guard let array = existingDefinitions as? [Any] else {
                throw GeoResourceError.invalidConfiguration(
                    "route.rule_set 必须是数组"
                )
            }
            definitions = array
        } else {
            definitions = []
        }

        for index in definitions.indices {
            guard let definition = definitions[index] as? [String: Any] else {
                continue
            }

            if let tagValues = definition["tag"] as? [String],
               !Self.managedTags.isDisjoint(with: tagValues) {
                let tags = Self.managedTags.intersection(tagValues).sorted()
                for tag in tags {
                    conflictingTags.insert(tag)
                    warnings.append("rule_set「\(tag)」使用了数组 tag，已保留原定义。")
                }
                continue
            }

            guard let tag = definition["tag"] as? String,
                  let managed = Self.managedRuleSets.first(where: { $0.tag == tag }) else {
                continue
            }
            guard definedTags.insert(tag).inserted else {
                conflictingTags.insert(tag)
                warnings.append("rule_set「\(tag)」存在重复定义，已保留原定义。")
                continue
            }
            guard let resource = resourcesByTag[tag], resource.isUsable else {
                if requiredTags.contains(tag) {
                    throw GeoResourceError.resourceMissing(tag)
                }
                warnings.append("rule_set「\(tag)」的本地 Geo 资源缺失，已保留原定义。")
                continue
            }

            let type = definition["type"] as? String
            switch type {
            case "remote":
                var localDefinition = definition
                localDefinition.removeValue(forKey: "url")
                localDefinition.removeValue(forKey: "initial_path")
                localDefinition.removeValue(forKey: "update_interval")
                localDefinition.removeValue(forKey: "http_client")
                localDefinition.removeValue(forKey: "download_detour")
                localDefinition["type"] = "local"
                localDefinition["tag"] = managed.tag
                localDefinition["format"] = "binary"
                localDefinition["path"] = resource.fileURL.path
                definitions[index] = localDefinition
                boundTags.insert(tag)
                didChange = true

            case "local":
                guard let path = definition["path"] as? String else {
                    conflictingTags.insert(tag)
                    warnings.append("rule_set「\(tag)」缺少本地 path，已保留原定义。")
                    continue
                }
                if Self.samePath(path, resource.fileURL.path) {
                    boundTags.insert(tag)
                } else {
                    conflictingTags.insert(tag)
                    warnings.append(
                        "rule_set「\(tag)」已指向其他本地文件「\(path)」，已保留原定义。"
                    )
                }

            case "inline":
                conflictingTags.insert(tag)
                warnings.append("rule_set「\(tag)」使用 inline 定义，已保留原定义。")

            default:
                conflictingTags.insert(tag)
                warnings.append(
                    "rule_set「\(tag)」的 type「\(type ?? "缺失")」不受支持，已保留原定义。"
                )
            }
        }

        let missingTags = tagsToConsider
            .subtracting(definedTags)
            .subtracting(conflictingTags)
        if !missingTags.isEmpty {
            for managed in Self.managedRuleSets where missingTags.contains(managed.tag) {
                guard let resource = resourcesByTag[managed.tag], resource.isUsable else {
                    throw GeoResourceError.resourceMissing(managed.tag)
                }
                definitions.append([
                    "type": "local",
                    "tag": managed.tag,
                    "format": "binary",
                    "path": resource.fileURL.path
                ])
                boundTags.insert(managed.tag)
                didChange = true
            }
        }

        let missingRequired = requiredTags.subtracting(boundTags)
        if !missingRequired.isEmpty {
            let conflicts = missingRequired.intersection(conflictingTags).sorted()
            if !conflicts.isEmpty {
                throw GeoResourceError.ruleSetConflict(
                    tag: conflicts.joined(separator: ", "),
                    reason: "DNS 覆写依赖这些 rule_set，但配置保留了同名非本地定义"
                )
            }
            throw GeoResourceError.requiredRuleSetMissing(missingRequired.sorted())
        }

        if didChange {
            route["rule_set"] = definitions
            result["route"] = route
        }

        return GeoBindingResult(
            config: result,
            didChange: didChange,
            boundTags: boundTags,
            warnings: warnings
        )
    }

    private static func ruleSetReferences(in container: [String: Any]?) -> Set<String> {
        guard let rules = container?["rules"] as? [Any] else {
            return []
        }

        var references = Set<String>()
        for rule in rules {
            guard let dictionary = rule as? [String: Any],
                  let value = dictionary["rule_set"] else {
                continue
            }
            if let tag = value as? String {
                if managedTags.contains(tag) {
                    references.insert(tag)
                }
            } else if let tags = value as? [String] {
                references.formUnion(
                    tags.filter { managedTags.contains($0) }
                )
            }
        }
        return references
    }

    private static func samePath(_ lhs: String, _ rhs: String) -> Bool {
        URL(fileURLWithPath: lhs).standardizedFileURL
            == URL(fileURLWithPath: rhs).standardizedFileURL
    }
}
