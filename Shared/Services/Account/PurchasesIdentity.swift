//
//  PurchasesIdentity.swift
//  BookPlayer
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

import Foundation
import RevenueCat

/// What a RevenueCat sign-in tells the account: whether the customer ever donated (bought a
/// non-subscription) and whether a subscription is active
public struct PurchasesSignIn: Equatable, Sendable {
  public let hasDonated: Bool
  public let hasActiveSubscription: Bool

  public init(hasDonated: Bool, hasActiveSubscription: Bool) {
    self.hasDonated = hasDonated
    self.hasActiveSubscription = hasActiveSubscription
  }
}

/// RevenueCat's user, behind a seam so a test can make its sign-in fail or wait without the SDK
public protocol PurchasesIdentityProviding {
  func logIn(_ appUserID: String) async throws -> PurchasesSignIn
  func logOut()
}

/// The app's RevenueCat user
public struct RevenueCatIdentity: PurchasesIdentityProviding {
  public init() {}

  public func logIn(_ appUserID: String) async throws -> PurchasesSignIn {
    let (customerInfo, _) = try await Purchases.shared.logIn(appUserID)
    return PurchasesSignIn(
      hasDonated: !customerInfo.nonSubscriptions.isEmpty,
      hasActiveSubscription: !customerInfo.activeSubscriptions.isEmpty
    )
  }

  public func logOut() {
    Purchases.shared.logOut { _, _ in }
  }
}
