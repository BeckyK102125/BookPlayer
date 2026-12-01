//
//  AccountSignInTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
@testable import BookPlayerKit
import XCTest

/// A sign-in commits the server token, the RevenueCat user and the local account together, or
/// none of them: a RevenueCat failure puts back the token that was there before, and a sign-out
/// while the sign-in is on its way wins (BP-20261112-15)
@MainActor
final class AccountSignInTests: XCTestCase {
  private var sut: AccountService!
  private var keychain: KeychainServiceMock!
  private var purchases: PurchasesIdentityStub!

  override func setUp() {
    UserDefaults.sharedDefaults.removeObject(forKey: "rcUserId")
    keychain = KeychainServiceMock()
    purchases = PurchasesIdentityStub()
    makeSUT(response: Empty())
  }

  override func tearDown() {
    UserDefaults.sharedDefaults.removeObject(forKey: "rcUserId")
  }

  private func makeSUT(response: Decodable) {
    sut = AccountService()
    sut.setup(
      dataManager: DataManager(coreDataStack: CoreDataStack(testPath: "/dev/null")),
      client: NetworkClientMock(mockedResponse: response),
      keychain: keychain,
      purchasesIdentity: purchases
    )
  }

  private var passkeyResponse: PasskeyLoginResponse {
    PasskeyLoginResponse(
      email: "reader@example.com",
      token: "new-token",
      externalId: "ext-1",
      revenuecatId: "rc-1",
      hasSubscription: false
    )
  }

  private func storedToken() throws -> String? {
    try keychain.get(.token)
  }

  // MARK: - RevenueCat fails

  func testAFailedAppleSignInKeepsNoTokenAndNoAccount() async throws {
    makeSUT(response: LoginResponse(email: "reader@example.com", token: "new-token", revenuecatId: "rc-1"))
    purchases.failure = URLError(.notConnectedToInternet)

    do {
      _ = try await sut.login(with: "apple-identity-token")
      XCTFail("RevenueCat failed, so the sign-in fails")
    } catch {}

    XCTAssertNil(try storedToken())
    XCTAssertEqual(sut.getAccountId(), nil)
    XCTAssertNil(UserDefaults.sharedDefaults.string(forKey: "rcUserId"))
  }

  func testAFailedPasskeySignInKeepsNoTokenAndNoAccount() async throws {
    purchases.failure = URLError(.notConnectedToInternet)

    do {
      try await sut.handlePasskeyLogin(response: passkeyResponse)
      XCTFail("RevenueCat failed, so the sign-in fails")
    } catch {}

    XCTAssertNil(try storedToken())
    XCTAssertEqual(sut.getAccountId(), nil)
    XCTAssertNil(UserDefaults.sharedDefaults.string(forKey: "rcUserId"))
  }

  /// The watch keeps the token it had: the failed transfer doesn't replace it
  func testAFailedCredentialTransferPutsThePreviousTokenBack() async throws {
    try keychain.set("previous-token", key: .token)
    purchases.failure = URLError(.notConnectedToInternet)

    do {
      _ = try await sut.loginWithTransferredCredentials(
        token: "new-token",
        accountId: "rc-1",
        email: "reader@example.com",
        hasSubscription: true,
        donationMade: false
      )
      XCTFail("RevenueCat failed, so the sign-in fails")
    } catch {}

    XCTAssertEqual(try storedToken(), "previous-token")
    XCTAssertEqual(sut.getAccountId(), nil)
  }

  // MARK: - Success

  func testASignInStoresTheTokenRevenueCatUserAndAccount() async throws {
    purchases.answer = PurchasesSignIn(hasDonated: true, hasActiveSubscription: true)

    try await sut.handlePasskeyLogin(response: passkeyResponse)

    XCTAssertEqual(try storedToken(), "new-token")
    XCTAssertEqual(purchases.loggedIn, ["rc-1"])
    XCTAssertEqual(sut.getAccountId(), "rc-1")
    XCTAssertEqual(sut.getAccount()?.hasSubscription, true)
    XCTAssertEqual(sut.getAccount()?.donationMade, true)
    XCTAssertEqual(UserDefaults.sharedDefaults.string(forKey: "rcUserId"), "rc-1")
  }

  // MARK: - Sign-out during sign-in

  func testASignOutWhileRevenueCatSignsInWins() async throws {
    let gate = AsyncGate()
    purchases.gate = gate

    let signIn = Task { try await sut.handlePasskeyLogin(response: passkeyResponse) }
    await purchases.waitUntilLogInStarts()
    XCTAssertEqual(try storedToken(), "new-token", "the token goes in first, for sync")

    try sut.logout()
    let logOutsBeforeResume = purchases.logOutCount
    await gate.open()

    do {
      try await signIn.value
      XCTFail("The sign-in started before the sign-out")
    } catch {
      XCTAssertEqual(error as? AccountError, .signInInterrupted)
    }

    XCTAssertNil(try storedToken())
    XCTAssertEqual(sut.getAccountId(), nil)
    XCTAssertNil(UserDefaults.sharedDefaults.string(forKey: "rcUserId"))
    XCTAssertEqual(purchases.logOutCount, logOutsBeforeResume + 1, "RevenueCat is signed out again")
  }

  func testASignOutWhileRevenueCatFailsLeavesTheTokenRemoved() async throws {
    try keychain.set("previous-token", key: .token)
    let gate = AsyncGate()
    purchases.gate = gate
    purchases.failure = URLError(.timedOut)

    let signIn = Task { try await sut.handlePasskeyLogin(response: passkeyResponse) }
    await purchases.waitUntilLogInStarts()

    try sut.logout()
    await gate.open()
    _ = try? await signIn.value

    XCTAssertNil(try storedToken(), "the sign-out's removal stands; the old token doesn't come back")
  }
}

/// RevenueCat's user without the SDK: answers, fails, or waits on a gate. Used on the main actor
private final class PurchasesIdentityStub: PurchasesIdentityProviding {
  var answer = PurchasesSignIn(hasDonated: false, hasActiveSubscription: false)
  var failure: Error?
  var gate: AsyncGate?
  private(set) var loggedIn = [String]()
  private(set) var logOutCount = 0
  private var started = false

  func logIn(_ appUserID: String) async throws -> PurchasesSignIn {
    started = true
    await gate?.wait()
    if let failure { throw failure }
    loggedIn.append(appUserID)
    return answer
  }

  func logOut() {
    logOutCount += 1
  }

  func waitUntilLogInStarts() async {
    while !started {
      await Task.yield()
    }
  }
}

/// Holds whoever waits on it until it's opened
private actor AsyncGate {
  private var isOpen = false
  private var waiters = [CheckedContinuation<Void, Never>]()

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func open() {
    isOpen = true
    waiters.forEach { $0.resume() }
    waiters = []
  }
}
