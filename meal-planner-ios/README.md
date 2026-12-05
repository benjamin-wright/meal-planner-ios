# Meal Planner

## Dishes and portions in meals

Planned meals contain components referencing recipes, ready meals, or
ingredients served directly. Each component owns its course, so the same soup
can be a starter in one meal and a main in another. Breakfast, lunch, and dinner
belong to the meal; recipe yield and cooking time, and ready-meal servings and
reheating time, belong to the catalogue entry.

**Add dish** opens a searchable catalogue with a course picker and a
Recipes/Items switch. The course starts at Main. Recipes is selected initially and
includes recipes and ready meals; Items contains ingredients. Selecting an ingredient opens a quantity
and unit editor **per person**. For example, a light lunch can include half an
apple, while a hiking lunch can include two apples. Open the dish menu and choose
**Edit Portion** to change its quantity or unit.

Dishes appear in Starter, Main, Side, Dessert order, with a course tag on each row.
The dish menu lets you change its course or delete it; planned recipes also offer
**Substitute Ingredients**. Dishes keep their relative order within each course.
There is no separate reordering mode, and changes are saved with the meal.

**Replace Dish** in a planned meal opens the catalogue with that dish's course
selected. Recipe rows show time and yield, with a separate read-only preview of
ingredients and method. Previewing a planned combination scales quantities to
the planner's serving count and includes its substitutions.

Components belong to the meal, so the ingredient catalogue needs no serving
defaults. Shopping-list generation scales ingredient
portions by planned servings and combines them with the same ingredients used
in recipes.

This alpha schema uses a fresh named `MealPlanner` store and starts with sample
data. There is no migration from the previous database.

On first launch after the name-casing update, the current store lowercases saved
category, item, recipe, meal and unit names, plus meal-history and shopping-list
names. The migration runs once per database and keeps record IDs, relationships,
and any existing duplicates. Recipe summaries, instructions, ingredient source
text, planner notes, and unit magnitude labels and symbols keep their casing.
Recipe names are also lowercased on every subsequent recipe save.

Count, grams and litres are permanent base units. They cannot be changed or
deleted; custom units remain editable. Existing stores adopt unchanged sample
units and add any missing bases without changing custom units or their references.
New quantities and ready-meal shopping entries use the base count unit. If a
preferred custom weight or volume unit changes dimension, settings fall back to
the corresponding base unit.

## Planning dinners

Each day keeps its own row and day badge. Drag a dinner's meal name onto another
day. Dropping onto an empty day moves the dinner and leaves its
old day empty; dropping onto an occupied day swaps the two dinners. Other days
keep their meals.

Open the dinner's ellipsis menu and choose **Edit** to change its details.
The menu also offers **Delete** and the same movement actions under
**Move to…**, with **Move to** or **Swap with** labels for each destination.
Moves, swaps and deletions are saved immediately.

## Choosing recipes and remembering plans

There are no saved meals: a meal is a main recipe plus any sides, and the app
learns pairings from what you plan. **Find a recipe** in the planner offers three routes:

- **By name** searches recipes in A–Z order. The meal-type picker can browse
  another type without changing the destination planner slot or its servings.
- **By ingredient** uses searchable ingredient tags. Every selected ingredient
  must occur in the recipe. Optional 15-minute, vegetarian, pescatarian, and
  gluten-free filters apply, including recipe-level substitutions.
- **Suggest** offers up to three distinct mains, explaining the quickest
  option, shared ingredients, or a recipe not in the current plan. A suggested
  main must not already appear among the plan's dishes, including the current
  unsaved draft, and recipes usually served as sides are not proposed as mains.
  **Show more** visits the remaining recipes. Ingredient and dietary filters
  are shared with the ingredient route and remain visible; name search is independent.

Choosing a recipe opens **Add sides**. It lists dishes that have recently been
served with that recipe as a main, most frequent first and then most recent, with
their last-used course and portion. Tap suggestions to include them, **Browse all
recipes** to add something else, or **Skip sides**. New recipes can be created from the
picker and are then offered as the main.

Cooking time is the sum of recorded component times, not an estimate of parallel
preparation. A missing time or direct ingredient portion prevents a meal from
matching the 15-minute filter. Dietary filtering uses the catalogue's ingredient
labels; an empty recipe does not count as confirmed vegetarian or gluten-free.
Pescatarian includes fish and vegetarian choices but excludes meat in any dish,
including sides and substitutions. Selecting Vegetarian or Pescatarian switches
between those diets; the time and gluten-free filters can be combined with either.
The dish picker also offers Pescatarian for recipes and ready meals.

Confirming a recipe and its sides fills the editor. Dishes and courses can be adjusted before
**Add** or **Save** commits the plan. Selection, previews, and cancelled drafts
do not create history. Saving automatically records one `MealHistory` snapshot
per planned meal, preserving its recipe/item references, courses, portions,
servings, and ingredient substitutions. Editing updates the same snapshot;
identical saves do not change its date. Planning it on another occasion creates
another observation. These are planning choices, not evidence of cooking or liking.

History survives **Clear Plan**. Explicitly deleting an individual planned meal
retracts that occurrence; the full Settings reset removes history too. Existing
active plans are backfilled when the app opens. The history model is added to
the existing named store without resetting it, and its snapshots have no cascade
relationships to catalogue models. Past sides whose recipe or item no longer
exists are omitted from suggestions.

Suggestions learn recipe roles separately for breakfast, lunch, and dinner from
history and current plans, which are not counted twice. A recipe that has
mostly been a side remains browsable but is not proposed as a main. Side
pairings use all meal types.

Entries created with **Add** inside a picker are selected automatically after
saving, returning to the form that opened the picker. This also works for nested
creation, such as a category created while adding an item. New ingredient dishes
open their per-person quantity and unit editor before being added to the meal.

## Test plans and UI fixtures

Domain rules live outside views and persistence adapters. `IngredientResolver` owns
ingredient and substitution validity; `IngredientDependencies` owns their reference
policy. `UnitDefinition` handles unit calculation and formatting as plain values.
`ShoppingListCalculator` consumes a value snapshot and produces entries, while
`ShoppingListStore` loads and saves them. `ShoppingListCompletion` owns delayed
removal and undo, with a controllable clock for tests.

Each picker or staged editor has its own `FlowRouter.Session`, including its return
destination and completion. Planned extras and direct shopping entries share
`CatalogEntryDraft` and `CatalogEntryFields`, while their screens choose where to
save. The planned-meal editor uses `MealComponentsForm` for its details, dish list and save actions.

The shared scheme has three explicit test plans:

- **Deterministic** (default): domain and SwiftData tests, plus functional UI journeys.
- **Platform Integration**: live Vision OCR and Foundation Models checks. Model checks
  require Apple Intelligence and report as skipped when it is unavailable.
- **Launch Diagnostics**: launch screenshots and launch performance measurements.

The default plan keeps full deterministic verification in one pass. Select a
specific suite for focused iterations. Platform Integration and Launch Diagnostics
remain separate because they require platform services or measure startup.

Each UI test receives its own temporary on-disk store. Relaunches within that test
reuse the same store, so they still verify persistence. The standard fixture is the
sample catalogue and plan. A stale-shopping-list
fixture verifies regeneration by replacing an old entry with the current plan's entries.
Fixture selection is confined to Debug app composition. Views, stores, timers and gestures
run normally; cancellation and deadline combinations are tested with the domain clock,
while the UI checks automatic removal and Undo without racing the removal deadline.

Use `MealPlannerUITestCase.launchInPortrait` (or `launch` when testing UI configurations)
to preserve this isolation. Do not use the Settings Reset action as general test setup.
Keep combinatorial rules in domain tests and persistence contracts in real SwiftData
tests. Group related UI checks into journeys that share an app launch and setup, with
named `XCTContext` activities marking their stages. Keep separate journeys when they
need a different fixture or launch configuration; keep relaunches that verify persistence.
The domain target uses one test runner rather than creating parallel simulator clones.
Run parameterized suites as a whole when using Xcode automation: selecting individual
methods can retain a single argument selection and omit the rest of the matrix.
