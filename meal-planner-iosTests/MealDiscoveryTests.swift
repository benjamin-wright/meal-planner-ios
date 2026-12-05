import Foundation
import Testing
@testable import meal_planner_ios

@MainActor
struct MealDiscoveryTests {
    @Test func browsingListsEveryRecipeOnceAndFiltersByNameAndIngredient() throws {
        let fixture = Fixture()
        let soup = fixture.recipe("Carrot soup", ingredients: [fixture.carrot])
        let toast = fixture.recipe("Toast", ingredients: [fixture.bread])
        let discovery = fixture.discovery(recipes: [soup, toast])
        #expect(discovery.candidates(for: .dinner).map(\.name) == ["Carrot soup", "Toast"])
        #expect(discovery.candidates(for: .dinner, filter: .init(search: "  CARROT ")).map(\.id) == [soup.id])
        #expect(discovery.candidates(for: .dinner, filter: .init(ingredientIDs: [fixture.bread.id])).map(\.id) == [toast.id])
        #expect(discovery.candidates(for: .dinner, filter: .init(search: "Carrot", ingredientIDs: [fixture.bread.id])).isEmpty)
    }

    @Test func quickAndDietaryFiltersApplyToRecipes() throws {
        let fixture = Fixture()
        let quick = fixture.recipe("Quick carrots", time: 10, ingredients: [fixture.carrot])
        let slow = fixture.recipe("Slow carrots", time: 90, ingredients: [fixture.carrot])
        let fish = fixture.recipe("Fish", time: 10, ingredients: [fixture.fish])
        let bread = fixture.recipe("Bread", time: 10, ingredients: [fixture.bread])
        let discovery = fixture.discovery(recipes: [quick, slow, fish, bread])
        func ids(_ filter: MealDiscovery.Filter) -> Set<UUID> { Set(discovery.candidates(for: .dinner, filter: filter).map(\.id)) }
        #expect(ids(.init(quick: true)) == [quick.id, fish.id, bread.id])
        #expect(ids(.init(vegetarian: true)) == [quick.id, slow.id, bread.id])
        #expect(ids(.init(pescetarian: true)) == [quick.id, slow.id, fish.id, bread.id])
        #expect(ids(.init(glutenFree: true)) == [quick.id, slow.id, fish.id])
    }

    @Test func recipesUsuallyServedAsSidesStayBrowsableButAreNotSuggestedAsMains() throws {
        let fixture = Fixture()
        let rice = fixture.recipe("Rice", ingredients: [fixture.carrot])
        #expect(fixture.discovery(recipes: [rice]).suggestions(for: .dinner).suggestions.count == 1)
        let usedAsSide = try history("Rice as side", components: [draft(rice, course: .side)])
        let learned = fixture.discovery(recipes: [rice], history: [usedAsSide])
        let candidate = try #require(learned.candidates(for: .dinner).first)
        #expect(candidate.roleNote == "Usually a side at dinner")
        #expect(learned.suggestions(for: .dinner).suggestions.isEmpty)
        #expect(learned.suggestions(for: .lunch).suggestions.count == 1)
    }

    @Test func suggestionsExcludeRecipesAlreadyPlanned() throws {
        let fixture = Fixture()
        let planned = fixture.recipe("Planned", ingredients: [fixture.carrot])
        let other = fixture.recipe("Other", ingredients: [fixture.bread])
        let plan = PlannedMeal(mealType: .dinner, components: [MealComponent(recipe: planned)])
        let discovery = fixture.discovery(recipes: [planned, other], plans: [plan])
        #expect(discovery.suggestions(for: .dinner).suggestions.map(\.candidate.name) == ["Other"])
        let editing = fixture.discovery(recipes: [planned, other], plans: [plan], excluding: plan.id)
        #expect(Set(editing.suggestions(for: .dinner).suggestions.map(\.candidate.name)) == ["Planned", "Other"])
        let draftOnly = fixture.discovery(recipes: [planned, other], current: [draft(planned)])
        #expect(draftOnly.suggestions(for: .dinner).suggestions.map(\.candidate.name) == ["Other"])
    }

    @Test func sharedIngredientExplanationUsesEffectiveUnsavedIngredients() throws {
        let fixture = Fixture()
        let planned = fixture.recipe("Fish plan", time: 40, ingredients: [fixture.fish])
        let quick = fixture.recipe("Quick bread", time: 5, ingredients: [fixture.bread])
        let shared = fixture.recipe("Carrot meal", time: 20, ingredients: [fixture.carrot])
        var changed = draft(planned)
        changed.ingredientOverrides = [RecipeIngredientOverride(ingredient: RecipieIngredientDraft(
            id: planned.ingredients[0].id, itemID: fixture.carrot.id, unitID: fixture.count.id, quantity: 1
        ))]
        let discovery = fixture.discovery(recipes: [planned, quick, shared], current: [changed])
        let suggestions = discovery.suggestions(for: .dinner).suggestions
        let recommendation = try #require(suggestions.first { $0.title == "Shares ingredients" })
        #expect(recommendation.candidate.name == shared.name)
        #expect(recommendation.detail.contains(fixture.carrot.name))
        #expect(!recommendation.detail.contains(fixture.fish.name))
    }

    @Test func paginationIsFiniteDistinctDeterministicAndKeepsFilters() throws {
        let fixture = Fixture()
        let recipes = (0..<7).map { fixture.recipe("Meal \($0)", time: 12, ingredients: [fixture.carrot]) }
        let meat = fixture.recipe("Fish meal", time: 10, ingredients: [fixture.fish])
        let discovery = fixture.discovery(recipes: recipes + [meat])
        let filter = MealDiscovery.Filter(quick: true, vegetarian: true)
        let first = discovery.suggestions(for: .dinner, filter: filter, seed: 12)
        let repeated = discovery.suggestions(for: .dinner, filter: filter, seed: 12)
        #expect(first.suggestions.map(\.id) == repeated.suggestions.map(\.id))
        #expect(first.suggestions.count == 3)
        #expect(first.hasMore)
        var seen = Set(first.suggestions.map(\.id))
        let second = discovery.suggestions(for: .dinner, filter: filter, excluding: seen, seed: 13)
        #expect(second.suggestions.count == 3)
        #expect(seen.isDisjoint(with: second.suggestions.map(\.id)))
        seen.formUnion(second.suggestions.map(\.id))
        let last = discovery.suggestions(for: .dinner, filter: filter, excluding: seen)
        #expect(last.suggestions.count == 1)
        #expect(last.exhausted)
        seen.formUnion(last.suggestions.map(\.id))
        #expect(seen.count == 7)
        #expect(discovery.suggestions(for: .dinner, filter: filter, excluding: seen).suggestions.isEmpty)
    }

    @Test func tinyCollectionsDoNotInventThreeDinners() {
        let fixture = Fixture()
        #expect(fixture.discovery(recipes: []).suggestions(for: .dinner).exhausted)
        let recipe = fixture.recipe("Rice", ingredients: [fixture.carrot])
        let page = fixture.discovery(recipes: [recipe]).suggestions(for: .dinner)
        #expect(page.suggestions.count == 1)
        #expect(page.exhausted)
    }

    @Test func sidesAreRankedByFrequentThenRecentPairing() throws {
        let fixture = Fixture()
        let stew = fixture.recipe("Stew", ingredients: [fixture.carrot])
        let rice = fixture.recipe("Rice", ingredients: [fixture.carrot])
        let bread = fixture.recipe("Bread", ingredients: [fixture.bread])
        let peas = fixture.recipe("Peas", ingredients: [fixture.carrot])
        let now = Date.now
        let past = [
            try history("a", components: [draft(stew), draft(rice, course: .side)], savedAt: now - 300),
            try history("b", components: [draft(stew), draft(rice, course: .side), draft(bread, course: .side)], savedAt: now - 200),
            try history("c", components: [draft(stew), draft(peas, course: .side)], savedAt: now - 100),
            try history("d", components: [draft(bread), draft(peas, course: .side)], savedAt: now),
        ]
        let sides = fixture.discovery(recipes: [stew, rice, bread, peas], history: past).sideSuggestions(for: stew.id)
        #expect(sides.map(\.name) == ["Rice", "Peas", "Bread"])
        #expect(sides.map(\.count) == [2, 1, 1])
        #expect(sides.allSatisfy { $0.component.course == .side })
    }

    @Test func sidesIgnoreTheMainOtherMainsAndAlreadyChosenDishes() throws {
        let fixture = Fixture()
        let stew = fixture.recipe("Stew", ingredients: [fixture.carrot])
        let rice = fixture.recipe("Rice", ingredients: [fixture.carrot])
        let curry = fixture.recipe("Curry", ingredients: [fixture.carrot])
        let past = [try history("a", components: [draft(stew), draft(curry), draft(rice, course: .side)])]
        let none = fixture.discovery(recipes: [stew, rice, curry])
        #expect(none.sideSuggestions(for: stew.id).isEmpty)
        let discovery = fixture.discovery(recipes: [stew, rice, curry], history: past)
        #expect(discovery.sideSuggestions(for: stew.id).map(\.name) == ["Rice"])
        #expect(discovery.sideSuggestions(for: rice.id).isEmpty)
        let chosen = fixture.discovery(recipes: [stew, rice, curry], history: past, current: [draft(rice, course: .side)])
        #expect(chosen.sideSuggestions(for: stew.id).isEmpty)
    }

    @Test func sidesUseActivePlansOnceAndSkipUnresolvedDishes() throws {
        let fixture = Fixture()
        let stew = fixture.recipe("Stew", ingredients: [fixture.carrot])
        let rice = fixture.recipe("Rice", ingredients: [fixture.carrot])
        let gone = fixture.recipe("Gone", ingredients: [fixture.carrot])
        let plan = PlannedMeal(mealType: .lunch, components: [
            MealComponent(recipe: stew), MealComponent(recipe: rice, course: .side),
        ])
        // The plan's own history snapshot must not double-count it.
        let snapshot = try history("plan", id: plan.id, type: .lunch, components: [draft(stew), draft(rice, course: .side)])
        let unresolved = try history("old", components: [draft(stew), draft(gone, course: .side)])
        let discovery = fixture.discovery(recipes: [stew, rice], history: [snapshot, unresolved], plans: [plan])
        let sides = discovery.sideSuggestions(for: stew.id)
        #expect(sides.map(\.name) == ["Rice"])
        #expect(sides.first?.count == 1)
        #expect(fixture.discovery(recipes: [stew, rice], history: [snapshot, unresolved], plans: [plan],
                                  excluding: plan.id).sideSuggestions(for: stew.id).isEmpty)
    }

    private func draft(_ recipe: Recipie, course: CourseType = .main) -> MealComponentDraft {
        MealComponentDraft(source: .recipe(recipe.id), course: course)
    }

    private func history(_ name: String, id: UUID = UUID(), type: MealType = .dinner,
                         components: [MealComponentDraft], savedAt: Date = .now) throws -> MealHistory {
        try MealHistory(id: id, name: name, mealType: type, components: components, savedAt: savedAt)
    }

    @MainActor private final class Fixture {
        let category = meal_planner_ios.Category(name: "Food", order: 0)
        let count = meal_planner_ios.Unit(name: "count", type: .count, magnitudes: [])
        lazy var carrot = Item(name: "Carrot", category: category, kind: .ingredient)
        lazy var bread = Item(name: "Bread", category: category, kind: .ingredient, dietary: [.gluten])
        lazy var fish = Item(name: "Fish", category: category, kind: .ingredient, dietary: [.fish])

        func recipe(_ name: String, time: Int = 20, ingredients: [Item]) -> Recipie {
            Recipie(name: name, serves: 2, time: time,
                    ingredients: ingredients.map { RecipieIngredient(item: $0, unit: count, quantity: 1) })
        }

        func discovery(recipes: [Recipie], history: [MealHistory] = [],
                       plans: [PlannedMeal] = [], excluding: UUID? = nil,
                       current: [MealComponentDraft] = [], extraItems: [Item] = []) -> MealDiscovery {
            MealDiscovery(recipes: recipes, items: [carrot, bread, fish] + extraItems, units: [count],
                          history: history, plannedMeals: plans,
                          excludingPlannedMealID: excluding, currentComponents: current)
        }
    }
}
