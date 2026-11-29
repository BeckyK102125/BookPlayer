//
//  HardcoverAPIStub.swift
//  BookPlayerTests
//
//  Created by gianni.carlo on 18/10/26.
//  Copyright © 2026 BookPlayer LLC. All rights reserved.
//

@testable import BookPlayer
@testable import BookPlayerKit
import XCTest


/// Drives `HardcoverService` against `HardcoverAPIStub`, signed in with an API key and with the
/// account already known, so no `me` lookup is made
class HardcoverAPITestCase: XCTestCase {
  var sut: HardcoverService!
  var libraryService: LibraryServiceProtocolMock!

  private let defaults = UserDefaults.sharedDefaults
  private var savedDefaults: [String: Any?] = [:]
  private let defaultsKeys = [
    Constants.UserDefaults.hardcoverUserId,
    Constants.UserDefaults.hardcoverUsername,
    Constants.UserDefaults.hardcoverAutoAddWantToRead,
  ]

  override func setUp() {
    for key in defaultsKeys {
      savedDefaults[key] = defaults.object(forKey: key)
      defaults.removeObject(forKey: key)
    }
    HardcoverAPIStub.reset()

    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [HardcoverAPIStub.self]
    libraryService = makeLibraryService()
    sut = HardcoverService()
    sut.setup(
      libraryService: libraryService,
      syncService: SyncServiceProtocolMock(),
      keychain: KeychainServiceMock(),
      graphQLSession: URLSession(configuration: configuration)
    )
    sut.authorization = "hc_pat_abc123"
    defaults.set("42", forKey: Constants.UserDefaults.hardcoverUserId)
  }

  override func tearDown() {
    for key in defaultsKeys {
      if let value = savedDefaults[key] ?? nil {
        defaults.set(value, forKey: key)
      } else {
        defaults.removeObject(forKey: key)
      }
    }
  }

  /// The library the service is set up with: a subclass can return its own mock
  func makeLibraryService() -> LibraryServiceProtocolMock {
    LibraryServiceProtocolMock()
  }

  func makeItem() -> SimpleLibraryItem {
    SimpleLibraryItem(
      title: "Book",
      details: "Author",
      speed: 1,
      currentTime: 0,
      duration: 100,
      percentCompleted: 0,
      isFinished: false,
      relativePath: "book.m4b",
      remoteURL: nil,
      artworkURL: nil,
      orderRank: 0,
      parentFolder: nil,
      originalFileName: "book.m4b",
      lastPlayDate: nil,
      type: .book,
      uuid: "UUID"
    )
  }
}

/// Hardcover's GraphQL API, answering each operation (`query ReadInProgress`, `mutation
/// InsertUserBook`, …) with the body set for it, and recording the variables of every request.
/// An operation without an answer gets a GraphQL error. A delay holds back the answers to the
/// requests it matches, so a test can have one request still on its way while another is made
final class HardcoverAPIStub: URLProtocol {
  private static let lock = NSLock()
  private static var answers = [String: String]()
  private static var requests = [(operation: String, variables: [String: Any])]()
  private static var delays = [(operation: String, seconds: TimeInterval, matches: ([String: Any]) -> Bool)]()

  static func reset() {
    lock.withLock {
      answers = [:]
      requests = []
      delays = []
    }
  }

  /// Answers `operation` `seconds` late when its variables match
  static func delay(
    _ operation: String,
    by seconds: TimeInterval,
    when matches: @escaping ([String: Any]) -> Bool
  ) {
    lock.withLock { delays.append((operation, seconds, matches)) }
  }

  static func answer(_ operation: String, with body: String) {
    lock.withLock { answers[operation] = body }
  }

  static func variables(of operation: String) -> [[String: Any]] {
    lock.withLock { requests.filter { $0.operation == operation }.map(\.variables) }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let payload = (try? JSONSerialization.jsonObject(with: bodyData())) as? [String: Any]
    let query = payload?["query"] as? String ?? ""
    let operation = Self.operationName(in: query)

    let variables = payload?["variables"] as? [String: Any] ?? [:]

    let (answer, delay) = Self.lock.withLock {
      Self.requests.append((operation, variables))
      let delay = Self.delays.first { $0.operation == operation && $0.matches(variables) }?.seconds
      return (Self.answers[operation], delay ?? 0)
    }
    let body = answer ?? #"{"errors":[{"message":"not stubbed"}]}"#

    guard delay > 0 else {
      deliver(body)
      return
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
      deliver(body)
    }
  }

  private func deliver(_ body: String) {
    let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  /// The name after `query` or `mutation`
  private static func operationName(in query: String) -> String {
    let words = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
    guard let keyword = words.firstIndex(where: { $0 == "query" || $0 == "mutation" }),
      words.index(after: keyword) < words.endIndex
    else { return "" }

    return String(words[words.index(after: keyword)])
  }

  /// URLSession hands a protocol the body as a stream
  private func bodyData() -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }

    stream.open()
    defer { stream.close() }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { break }
      data.append(buffer, count: count)
    }
    return data
  }
}
