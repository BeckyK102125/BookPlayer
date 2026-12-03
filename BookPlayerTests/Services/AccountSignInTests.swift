//
//  AccountSignInTests.swift
//  BookPlayerTests
//
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
@testable import BookPlayerKit
import Synchronization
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
    passkeyResponse(token: "new-token", revenueCatId: "rc-1")
  }

  private func passkeyResponse(token: String, revenueCatId: String) -> PasskeyLoginResponse {
    PasskeyLoginResponse(
      email: "reader@example.com",
      token: token,
      externalId: "ext-\(revenueCatId)",
      revenuecatId: revenueCatId,
      hasSubscription: false
    )
  }

  /// Lets a sign-in that doesn't have to wait run as far as it can
  private func letOthersRun() async {
    for _ in 0..<50 { await Task.yield() }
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

  /// The finished sign-in turn kept in `signInTurn` must not keep the service alive (6291fb07).
  /// XCTest rather than Swift Testing: it needs this file's private stubs.
  func testAFinishedSignInDoesNotKeepTheServiceAlive() async throws {
    try await sut.handlePasskeyLogin(response: passkeyResponse)
    await letOthersRun() // the wrapper turn kept in signInTurn finishes after the sign-in returns

    weak var released = sut
    sut = nil

    XCTAssertNil(released, "a finished sign-in turn still holds the AccountService")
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

  // MARK: - Sign-ins take turns (SR12-01)

  /// Sign-in A is slow, the user signs out and signs in again as B: A's late answer leaves B alone
  func testALateSignInFromBeforeASignOutDoesNotUndoTheNextSignIn() async throws {
    let gate = AsyncGate()
    purchases.setGate(gate, for: "rc-1")

    let signInA = Task { try await sut.handlePasskeyLogin(response: passkeyResponse) }
    await purchases.waitUntilLogInStarts()
    try sut.logout()

    let signInB = Task {
      try await sut.handlePasskeyLogin(response: passkeyResponse(token: "token-b", revenueCatId: "rc-2"))
    }
    await letOthersRun()
    await gate.open()

    _ = try? await signInA.value
    try await signInB.value

    XCTAssertEqual(try storedToken(), "token-b")
    XCTAssertEqual(purchases.loggedIn.last, "rc-2")
    XCTAssertEqual(purchases.lastCall, .logIn("rc-2"), "nothing signs RevenueCat out after B")
    XCTAssertEqual(sut.getAccountId(), "rc-2")
    XCTAssertEqual(UserDefaults.sharedDefaults.string(forKey: "rcUserId"), "rc-2")
  }

  /// Two sign-ins at once (Apple and a watch transfer): the first failing doesn't put the token
  /// from before both back over the second one's
  func testAFailedSignInDoesNotRestoreAnOldTokenOverANewerSignIn() async throws {
    try keychain.set("previous-token", key: .token)
    let gate = AsyncGate()
    purchases.setGate(gate, for: "rc-1")
    purchases.setFailure(URLError(.timedOut), for: "rc-1")

    let signInA = Task { try await sut.handlePasskeyLogin(response: passkeyResponse) }
    await purchases.waitUntilLogInStarts()

    let signInB = Task {
      try await sut.handlePasskeyLogin(response: passkeyResponse(token: "token-b", revenueCatId: "rc-2"))
    }
    await letOthersRun()
    await gate.open()

    _ = try? await signInA.value
    try await signInB.value

    XCTAssertEqual(try storedToken(), "token-b")
    XCTAssertEqual(sut.getAccountId(), "rc-2")
  }
}

/// RevenueCat's user without the SDK: answers, fails, or waits on a gate. The test sets it up and
/// reads it on the main actor while `logIn` runs off it, so all of its state is behind one Mutex
private final class PurchasesIdentityStub: PurchasesIdentityProviding, Sendable {
  private struct State {
    var answer = PurchasesSignIn(hasDonated: false, hasActiveSubscription: false)
    var failure: (any Error)?
    var gate: AsyncGate?
    var gates = [String: AsyncGate]()
    var failures = [String: any Error]()
    var loggedIn = [String]()
    var logOutCount = 0
    var lastCall: Call?
    var started = false
  }

  enum Call: Equatable {
    case logIn(String)
    case logOut
  }

  private let state = Mutex(State())

  var answer: PurchasesSignIn {
    get { state.withLock { $0.answer } }
    set { state.withLock { $0.answer = newValue } }
  }
  var failure: (any Error)? {
    get { state.withLock { $0.failure } }
    set { state.withLock { $0.failure = newValue } }
  }
  var gate: AsyncGate? {
    get { state.withLock { $0.gate } }
    set { state.withLock { $0.gate = newValue } }
  }
  var loggedIn: [String] { state.withLock { $0.loggedIn } }
  var logOutCount: Int { state.withLock { $0.logOutCount } }
  /// The last call that finished
  var lastCall: Call? { state.withLock { $0.lastCall } }

  /// A gate or failure for one user only; others use `gate` and `failure`
  func setGate(_ gate: AsyncGate, for appUserID: String) {
    state.withLock { $0.gates[appUserID] = gate }
  }
  func setFailure(_ failure: any Error, for appUserID: String) {
    state.withLock { $0.failures[appUserID] = failure }
  }

  func logIn(_ appUserID: String) async throws -> PurchasesSignIn {
    let gate = state.withLock { state in
      state.started = true
      return state.gates[appUserID] ?? state.gate
    }
    await gate?.wait()
    return try state.withLock { state in
      if let failure = state.failures[appUserID] ?? state.failure { throw failure }
      state.loggedIn.append(appUserID)
      state.lastCall = .logIn(appUserID)
      return state.answer
    }
  }

  func logOut() {
    state.withLock { state in
      state.logOutCount += 1
      state.lastCall = .logOut
    }
  }

  func waitUntilLogInStarts() async {
    while !state.withLock({ $0.started }) {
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
