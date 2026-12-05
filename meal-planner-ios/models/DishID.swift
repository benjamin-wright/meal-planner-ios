//
//  DishID.swift
//  meal-planner-ios
//
//  Created by Benjamin Wright on 26/07/2026.
//

import Foundation

enum DishID: Identifiable, Hashable {
    case recipe(UUID)
    case readymeal(UUID)
    case ingredient(UUID)

    var id: UUID {
        switch self {
        case .recipe(let id), .readymeal(let id), .ingredient(let id):
            return id
        }
    }
}
