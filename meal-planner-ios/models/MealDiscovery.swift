import Foundation

/// Read-only recipe discovery. Recipes are offered as mains; sides come from recent pairings.
/// The editor remains responsible for copying components and saving a plan.
@MainActor
final class MealDiscovery {
    struct Filter: Hashable {
        var search = ""
        var ingredientIDs: Set<UUID> = []
        var quick = false
        var vegetarian = false
        var pescetarian = false
        var glutenFree = false

        var hasActiveFilters: Bool {
            !ingredientIDs.isEmpty || quick || vegetarian || pescetarian || glutenFree
        }

        mutating func clearFilters() {
            ingredientIDs = []
            quick = false
            vegetarian = false
            pescetarian = false
            glutenFree = false
        }
    }

    struct Candidate: Identifiable, Hashable {
        var id: UUID { recipeID }
        let recipeID: UUID
        let name: String
        let servings: Int
        let roleNote: String?
        let ingredientIDs: Set<UUID>
        /// Sum of known component times, not elapsed time when cooking dishes concurrently.
        let estimatedMinutes: Int?
        let isVegetarian: Bool
        let isPescetarian: Bool
        let isGlutenFree: Bool
        let rank: Double

        var component: MealComponentDraft { MealComponentDraft(source: .recipe(recipeID), course: .main) }
        var isQuick: Bool { estimatedMinutes.map { $0 > 0 && $0 <= 15 } == true }
    }

    struct Suggestion: Identifiable {
        var id: UUID { candidate.id }
        let candidate: Candidate
        let title: String
        let detail: String
    }

    struct SuggestionPage {
        let suggestions: [Suggestion]
        let hasMore: Bool
        /// True when this page contains the last available candidates, including an empty pool.
        var exhausted: Bool { !hasMore }
    }

    /// A dish that has recently accompanied a main, with its most recent portion and course.
    struct SideSuggestion: Identifiable {
        var id: String { MealDiscovery.sourceID(component.source) + ":\(component.course.rawValue)" }
        let component: MealComponentDraft
        let name: String
        let count: Int
        let lastUsed: Date
    }

    private struct Observation {
        let components: [MealComponentDraft]
        let date: Date
    }

    private struct RoleEvidence {
        var counts: [CourseType: Double] = [:]
        var total: Double { counts.values.reduce(0, +) }
        var preferred: CourseType {
            CourseType.allCases.max {
                let left = counts[$0, default: 0], right = counts[$1, default: 0]
                return left == right ? priority($0) < priority($1) : left < right
            } ?? .main
        }

        private func priority(_ course: CourseType) -> Int {
            // In a genuine tie, don't reclassify an established main as a side.
            course == .main ? 4 : 3 - course.rawValue
        }
    }

    private struct Metadata {
        var ingredients: Set<UUID> = []
        var dietary: Set<Dietary> = []
        var dietaryKnown = true
        var minutes: Int? = 0
    }

    private let recipes: [UUID: Recipie]
    private let items: [UUID: Item]
    private let units: [UUID: Unit]
    private let history: [MealHistory]
    private let plannedMeals: [PlannedMeal]
    private let excludingPlannedMealID: UUID?
    private let currentComponents: [MealComponentDraft]
    private let ingredientResolver: IngredientResolver

    init(
        recipes: [Recipie], items: [Item], units: [Unit],
        history: [MealHistory], plannedMeals: [PlannedMeal],
        excludingPlannedMealID: UUID? = nil, currentComponents: [MealComponentDraft] = []
    ) {
        self.recipes = Dictionary(recipes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.units = Dictionary(units.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.history = history
        self.plannedMeals = plannedMeals
        self.excludingPlannedMealID = excludingPlannedMealID
        self.currentComponents = currentComponents
        ingredientResolver = IngredientResolver(
            items: Array(self.items.values), units: Array(self.units.values)
        )
    }

    /// Browsing is deliberately inclusive: learning changes the role note, never hides a recipe.
    func candidates(for mealType: MealType, filter: Filter = .init()) -> [Candidate] {
        let evidence = roleEvidence(for: mealType)
        let search = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return recipes.values.compactMap { recipe -> Candidate? in
            guard recipe.serves > 0,
                  search.isEmpty || recipe.name.localizedCaseInsensitiveContains(search),
                  let metadata = metadata(for: [MealComponentDraft(source: .recipe(recipe.id))])
            else { return nil }
            let role = evidence[.recipe(recipe.id)]
            let note = role.flatMap { $0.preferred == .main ? nil : "Usually a \($0.preferred.label.lowercased()) at \(mealType.label.lowercased())" }
            // Unknown recipes retain a neutral prior.
            let mainConfidence = role.map { ($0.counts[.main, default: 0] + 0.5) / ($0.total + 1) } ?? 0.5
            let candidate = Candidate(
                recipeID: recipe.id, name: recipe.name, servings: recipe.serves, roleNote: note,
                ingredientIDs: metadata.ingredients, estimatedMinutes: metadata.minutes,
                isVegetarian: metadata.dietaryKnown && metadata.dietary.isDisjoint(with: [.fish, .meat]),
                isPescetarian: metadata.dietaryKnown && !metadata.dietary.contains(.meat),
                isGlutenFree: metadata.dietaryKnown && !metadata.dietary.contains(.gluten),
                rank: mainConfidence * 20
            )
            return filter.ingredientIDs.isSubset(of: candidate.ingredientIDs)
                && (!filter.quick || candidate.isQuick)
                && (!filter.vegetarian || candidate.isVegetarian)
                && (!filter.pescetarian || candidate.isPescetarian)
                && (!filter.glutenFree || candidate.isGlutenFree) ? candidate : nil
        }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
        }
    }

    /// Pass all previously shown IDs for finite, non-repeating pages. The seed only breaks equal ranks.
    func suggestions(
        for mealType: MealType, filter: Filter = .init(),
        excluding seenIDs: Set<UUID> = [], seed: Int = 0
    ) -> SuggestionPage {
        let evidence = roleEvidence(for: mealType)
        let plans = plannedMeals.filter { $0.id != excludingPlannedMealID }
            .map { $0.orderedComponents.map { MealComponentDraft(component: $0) } } + [currentComponents]
        let plannedSources = Set(plans.flatMap { $0.map(\.source) })
        let plannedIngredients = plans.reduce(into: Set<UUID>()) { result, components in
            // Invalid editor rows don't discard the valid ingredients of the rest of the plan.
            for component in components {
                if let metadata = metadata(for: [component]) { result.formUnion(metadata.ingredients) }
            }
        }
        func preferred(_ left: Candidate, _ right: Candidate) -> Bool {
            if left.rank != right.rank { return left.rank > right.rank }
            let leftTie = Self.tieBreaker(left.id.uuidString, seed: seed)
            let rightTie = Self.tieBreaker(right.id.uuidString, seed: seed)
            return leftTie == rightTie ? left.id.uuidString < right.id.uuidString : leftTie < rightTie
        }
        // Recipes that are normally served as sides stay browsable but aren't proposed as mains.
        var remaining = candidates(for: mealType, filter: filter).filter {
            !seenIDs.contains($0.id) && !plannedSources.contains(.recipe($0.id))
                && (evidence[.recipe($0.id)]?.preferred ?? .main) == .main
        }.sorted(by: preferred)
        var selected: [Suggestion] = []
        func take(_ candidate: Candidate, title: String, detail: String) {
            selected.append(Suggestion(candidate: candidate, title: title, detail: detail))
            remaining.removeAll { $0.id == candidate.id }
        }

        if let quickest = remaining.filter({ $0.estimatedMinutes != nil }).sorted(by: {
            if $0.estimatedMinutes != $1.estimatedMinutes { return $0.estimatedMinutes! < $1.estimatedMinutes! }
            return preferred($0, $1)
        }).first, let minutes = quickest.estimatedMinutes {
            take(quickest, title: "Quickest option", detail: "About \(minutes) min of cooking.")
        }
        if let shared = remaining.filter({ !$0.ingredientIDs.isDisjoint(with: plannedIngredients) }).sorted(by: {
            let left = $0.ingredientIDs.intersection(plannedIngredients).count
            let right = $1.ingredientIDs.intersection(plannedIngredients).count
            return left == right ? preferred($0, $1) : left > right
        }).first {
            let names = shared.ingredientIDs.intersection(plannedIngredients).compactMap { items[$0]?.name }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            take(shared, title: "Shares ingredients", detail: "Uses \(names.prefix(3).joined(separator: ", ")) from your current plan.")
        }
        while selected.count < 3, let next = remaining.first {
            take(next, title: "Not yet in this plan", detail: "A different main for \(mealType.label.lowercased()).")
        }
        return SuggestionPage(suggestions: selected, hasMore: !remaining.isEmpty)
    }

    /// Non-main dishes that have accompanied this recipe, most frequent first, then most recent.
    /// Observations from other meal types count, so a dinner main still learns from a lunch pairing.
    func sideSuggestions(for mainID: UUID, limit: Int = 6) -> [SideSuggestion] {
        let main = DishID.recipe(mainID)
        let alreadyChosen = Set(currentComponents.map(\.source))
        var stats: [String: (component: MealComponentDraft, count: Int, date: Date)] = [:]
        for observation in observations(sameTypeOnly: nil)
        where observation.components.contains(where: { $0.source == main && $0.course == .main }) {
            // One observation counts a dish once, even if it was planned in several portions.
            var counted: Set<String> = []
            for component in observation.components where component.course != .main && component.source != main {
                let key = Self.sourceID(component.source) + ":\(component.course.rawValue)"
                guard counted.insert(key).inserted, !alreadyChosen.contains(component.source),
                      metadata(for: [component]) != nil else { continue }
                var entry = stats[key] ?? (component, 0, .distantPast)
                entry.count += 1
                if observation.date >= entry.date { entry.component = component; entry.date = observation.date }
                stats[key] = entry
            }
        }
        return stats.values.map {
            SideSuggestion(component: MealComponentDraft(copying: $0.component), name: name(of: $0.component.source),
                           count: $0.count, lastUsed: $0.date)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.lastUsed == $1.lastUsed ? $0.id < $1.id : $0.lastUsed > $1.lastUsed
        }.prefix(limit).map { $0 }
    }

    private func name(of source: DishID) -> String {
        switch source {
        case .recipe(let id): return recipes[id]?.name ?? "Missing dish"
        case .readymeal(let id), .ingredient(let id): return items[id]?.name ?? "Missing dish"
        }
    }

    /// History plus active plans; an active plan's remembered snapshot is replaced by the plan itself.
    private func observations(sameTypeOnly mealType: MealType?) -> [Observation] {
        let activeIDs = Set(plannedMeals.map(\.id))
        var result = history.filter {
            (mealType == nil || $0.mealTypeEnum == mealType) && !activeIDs.contains($0.id)
                && $0.id != excludingPlannedMealID
        }.map { Observation(components: $0.draft.components, date: $0.savedAt) }
        let savedDates = Dictionary(history.map { ($0.id, $0.savedAt) }, uniquingKeysWith: { first, _ in first })
        result += plannedMeals.filter {
            (mealType == nil || $0.mealTypeEnum == mealType) && $0.id != excludingPlannedMealID
        }.map { plan in
            Observation(components: plan.orderedComponents.map { MealComponentDraft(component: $0) },
                        date: savedDates[plan.id] ?? .now)
        }
        return result
    }

    private func roleEvidence(for mealType: MealType) -> [DishID: RoleEvidence] {
        var result: [DishID: RoleEvidence] = [:]
        for observation in observations(sameTypeOnly: mealType) where metadata(for: observation.components) != nil {
            // Repeated portions of one dish in the same course are one role observation.
            var counted: Set<String> = []
            for component in observation.components {
                let key = Self.sourceID(component.source) + ":\(component.course.rawValue)"
                guard counted.insert(key).inserted else { continue }
                result[component.source, default: RoleEvidence()].counts[component.course, default: 0] += 1
            }
        }
        return result
    }

    /// Fail closed for unresolved references: a missing side must not turn a meal into a new recipe.
    private func metadata(for components: [MealComponentDraft]) -> Metadata? {
        guard !components.isEmpty else { return nil }
        var result = Metadata()
        for component in components {
            guard component.hasValidPortion else { return nil }
            let minutes: Int?
            switch component.source {
            case .recipe(let id):
                guard let recipe = recipes[id], recipe.serves > 0,
                      let ingredients = try? ingredientResolver.resolve(
                        recipe.ingredients.map(RecipieIngredientDraft.init), overrides: component.ingredientOverrides
                      ) else { return nil }
                result.dietaryKnown = result.dietaryKnown && !ingredients.isEmpty
                for ingredient in ingredients {
                    guard let item = items[ingredient.itemID] else { return nil }
                    result.ingredients.insert(item.id)
                    result.dietary.formUnion(item.dietary)
                }
                minutes = recipe.time > 0 ? recipe.time : nil
            case .readymeal(let id):
                guard let item = items[id], item.kind == ItemKind.readymeal.rawValue,
                      let data = item.readymealData, data.serves > 0 else { return nil }
                result.dietary.formUnion(item.dietary)
                minutes = data.time > 0 ? data.time : nil
            case .ingredient(let id):
                guard let quantity = component.quantity, let unitID = component.unitID,
                      (try? ingredientResolver.resolve(RecipieIngredientDraft(
                        itemID: id, unitID: unitID, quantity: quantity
                      ))) != nil, let item = items[id] else { return nil }
                result.ingredients.insert(id)
                result.dietary.formUnion(item.dietary)
                minutes = nil // Direct portions don't carry a preparation-time estimate.
            }
            if let total = result.minutes, let minutes {
                let addition = total.addingReportingOverflow(minutes)
                result.minutes = addition.overflow ? nil : addition.partialValue
            } else { result.minutes = nil }
        }
        return result
    }

    nonisolated fileprivate static func sourceID(_ source: DishID) -> String {
        switch source {
        case .recipe(let id): return "r:\(id.uuidString)"
        case .readymeal(let id): return "m:\(id.uuidString)"
        case .ingredient(let id): return "i:\(id.uuidString)"
        }
    }

    /// Stable across launches, unlike Swift's intentionally randomized Hasher.
    private static func tieBreaker(_ value: String, seed: Int) -> UInt64 {
        (String(seed) + value).utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
    }
}
