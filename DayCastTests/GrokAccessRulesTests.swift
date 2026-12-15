import XCTest

@testable import DayCast

/// The gate contract from `docs/1.0.5-AI-GATE-SCOPE.md`, as a truth table.
///
/// These rules decide whether a call is billed to us, so they get exhaustive
/// coverage rather than spot checks.
final class GrokAccessRulesTests: XCTestCase {

  // MARK: - Chat request body

  /// The proxy rejects unknown models and any effort other than "none".
  @MainActor
  func testChatSendsCurrentModelWithReasoningOff() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ChatBodyCapture.self]
    let auth = GrokAuthContext(
      baseURL: URL(string: "https://proxy.example/v1")!, authorizationHeader: "Bearer test",
      tier: .pro, transactionJWS: nil)
    let service = GrokAPIService(
      configuration: GrokAPIServiceConfiguration(auth: auth),
      session: URLSession(configuration: config))

    for try await _ in service.streamChat(
      messages: [GrokAPIMessage(role: "user", content: "Rain?")], auth: auth, maxTokens: 32)
    {}

    let body = try XCTUnwrap(ChatBodyCapture.body)
    XCTAssertEqual(body["model"] as? String, "grok-4.3")
    XCTAssertEqual(body["reasoning_effort"] as? String, "none")
    XCTAssertEqual(body["max_tokens"] as? Int, 32)
  }

  // MARK: - canUseGrokAI

  func testFreeUserCannotUseAI() {
    XCTAssertFalse(
      GrokAccessRules.canUseGrokAI(isPro: false, proxyConfigured: true, hasDeveloperKey: false))
  }

  func testProWithDeployedProxyCanUseAI() {
    XCTAssertTrue(
      GrokAccessRules.canUseGrokAI(isPro: true, proxyConfigured: true, hasDeveloperKey: false))
  }

  func testProWithoutDeployedProxyCannotUseAI() {
    // Claiming access with nowhere to send the request would fail every call.
    XCTAssertFalse(
      GrokAccessRules.canUseGrokAI(isPro: true, proxyConfigured: false, hasDeveloperKey: false))
  }

  func testOwnKeyWorksWithoutProOrProxy() {
    // The user pays for their own key, so nothing needs to gate it.
    XCTAssertTrue(
      GrokAccessRules.canUseGrokAI(isPro: false, proxyConfigured: false, hasDeveloperKey: true))
  }

  func testMoreHubDoesNotTellProUsersToAddAKey() {
    let allowed = GrokAccessRules.canUseGrokAI(
      isPro: true, proxyConfigured: true, hasDeveloperKey: false)
    XCTAssertTrue(allowed)
    XCTAssertEqual(
      GrokAccessRules.moreHubGrokSubtitle(canUseAI: allowed),
      "Ask about your weather. Photo check when you want.")
    XCTAssertFalse(
      GrokAccessRules.moreHubGrokSubtitle(canUseAI: allowed)
        .localizedCaseInsensitiveContains("key"))
  }

  func testMoreHubLockedCopyPointsAtProNotSettings() {
    let copy = GrokAccessRules.moreHubGrokSubtitle(canUseAI: false)
    XCTAssertEqual(copy, "Included with DayCast Pro")
    XCTAssertFalse(copy.localizedCaseInsensitiveContains("Settings"))
  }

  func testLockedAlertsSummaryCopyIsNotKeyOnly() {
    let copy = GrokAccessRules.lockedAlertsSummaryCopy
    XCTAssertTrue(copy.contains("DayCast Pro"))
    XCTAssertFalse(copy.localizedCaseInsensitiveContains("xAI key"))
    XCTAssertFalse(copy.localizedCaseInsensitiveContains("Settings"))
  }

  func testLockedAlertsUnlockCTAMatchesSkyCheckEmptyState() {
    XCTAssertEqual(AlertsGrokSummaryCard.unlockCTATitle, "Unlock with Pro")
  }

  func testEmptyStateCopyDoesNotAdvertiseAKey() {
    let copy = GrokAPIKeyEmptyStateView.bodyCopy
    XCTAssertTrue(copy.localizedCaseInsensitiveContains("Pro"))
    XCTAssertTrue(copy.localizedCaseInsensitiveContains("free"))
    XCTAssertFalse(copy.localizedCaseInsensitiveContains("xAI key"))
    XCTAssertFalse(copy.localizedCaseInsensitiveContains("Settings"))
    XCTAssertEqual(GrokAPIKeyEmptyStateView.lockTitle, "Sky Check")
    XCTAssertEqual(GrokAPIKeyEmptyStateView.lockGlyph, "cloud.sun")
    XCTAssertFalse(GrokAPIKeyEmptyStateView.lockGlyph.contains("sparkles"))
  }

  func testMoreTabStaysSelectedOnHubDestinations() {
    XCTAssertTrue(CompactTab.more.isSelected(for: .locations))
    XCTAssertTrue(CompactTab.more.isSelected(for: .settings))
    XCTAssertTrue(CompactTab.more.isSelected(for: .grok))
    XCTAssertFalse(CompactTab.more.isSelected(for: .today))
    XCTAssertNil(CompactTab.more.weatherTab)
  }

  func testCompactPrimaryTabDoesNotCreateASixthPage() {
    XCTAssertEqual(CompactTab.primary(for: .today), .today)
    XCTAssertEqual(CompactTab.primary(for: .forecast), .forecast)
    XCTAssertEqual(CompactTab.primary(for: .radar), .radar)
    XCTAssertEqual(CompactTab.primary(for: .alerts), .alerts)
    XCTAssertEqual(CompactTab.primary(for: .grok), .more)
    XCTAssertEqual(CompactTab.primary(for: .locations), .more)
    XCTAssertEqual(CompactTab.primary(for: .settings), .more)
  }

  // MARK: - Tier resolution

  func testProRoutesThroughTheProxyEvenWithAnOwnKey() {
    // Otherwise the daily counter would stop reflecting the people we meter.
    XCTAssertEqual(
      GrokAccessRules.tier(isPro: true, proxyConfigured: true, hasDeveloperKey: true), .pro)
  }

  func testProFallsBackToOwnKeyWhenTheProxyIsNotDeployed() {
    XCTAssertEqual(
      GrokAccessRules.tier(isPro: true, proxyConfigured: false, hasDeveloperKey: true),
      .developerKey)
  }

  func testFreeUserWithNoKeyHasNoTier() {
    XCTAssertNil(GrokAccessRules.tier(isPro: false, proxyConfigured: true, hasDeveloperKey: false))
  }

  func testTierAgreesWithCanUseGrokAIAcrossEveryCombination() {
    for isPro in [true, false] {
      for proxyConfigured in [true, false] {
        for hasDeveloperKey in [true, false] {
          let allowed = GrokAccessRules.canUseGrokAI(
            isPro: isPro, proxyConfigured: proxyConfigured, hasDeveloperKey: hasDeveloperKey)
          let tier = GrokAccessRules.tier(
            isPro: isPro, proxyConfigured: proxyConfigured, hasDeveloperKey: hasDeveloperKey)

          XCTAssertEqual(
            allowed, tier != nil,
            "isPro=\(isPro) proxy=\(proxyConfigured) key=\(hasDeveloperKey): access and routing disagree"
          )
        }
      }
    }
  }

  // MARK: - Widget + morning brief

  func testWidgetBriefRequiresProEvenWithDeveloperKey() {
    // Monthly or Yearly Pro is enough. A developer key alone only powers the AI text.
    XCTAssertTrue(
      GrokAccessRules.canUseWidgetGrokBrief(
        isPro: true, proxyConfigured: true, hasDeveloperKey: false))
    XCTAssertFalse(
      GrokAccessRules.canUseWidgetGrokBrief(
        isPro: false, proxyConfigured: false, hasDeveloperKey: true))
  }

  func testMorningBriefFollowsTheChatRule() {
    XCTAssertFalse(
      GrokAccessRules.canUseMorningBrief(
        isPro: false, proxyConfigured: true, hasDeveloperKey: false))
    XCTAssertTrue(
      GrokAccessRules.canUseMorningBrief(
        isPro: false, proxyConfigured: false, hasDeveloperKey: true))
  }

  func testPhotoCTAOpensPickerWhenGrokIsAvailable() {
    let gate = SkyCheckPhotoCTAGate.resolve(canUseGrok: true, canUnlockViaPro: false)
    XCTAssertEqual(gate, .openPicker)
    XCTAssertTrue(gate.allowsPicker)
    XCTAssertFalse(gate.isCTADisabled)
  }

  func testPhotoCTAPresentsPaywallWhenLockedAndProCanUnlock() {
    let gate = SkyCheckPhotoCTAGate.resolve(canUseGrok: false, canUnlockViaPro: true)
    XCTAssertEqual(gate, .presentPaywall)
    XCTAssertFalse(gate.allowsPicker)
    XCTAssertFalse(gate.isCTADisabled)
  }

  func testPhotoCTAExplainsWhenProButProxyIsDown() {
    let canUse = GrokAccessRules.canUseGrokAI(
      isPro: true, proxyConfigured: false, hasDeveloperKey: false)
    XCTAssertFalse(canUse)
    let gate = SkyCheckPhotoCTAGate.resolve(canUseGrok: canUse, canUnlockViaPro: false)
    XCTAssertEqual(gate, .explainUnavailable)
    XCTAssertFalse(gate.allowsPicker)
    XCTAssertTrue(gate.isCTADisabled)
    XCTAssertEqual(SkyCheckDeskCopy.photoUnavailableCTA, "Photo check unavailable")
    // Tests build Debug, where the developer key field exists; Release copy omits Settings.
    XCTAssertTrue(
      SkyCheckDeskCopy.photoUnavailableExplanation.localizedCaseInsensitiveContains("Settings"))
    XCTAssertFalse(SkyCheckDeskCopy.photoUnavailableExplanation.isEmpty)
  }

  // MARK: - Production proxy honesty

  func testCommittedProductionProxyURLIncludesV1() {
    XCTAssertEqual(
      DayCastProConfig.productionGrokProxyBaseURL,
      "https://daycast-grok-proxy.stephendev.workers.dev/v1")
    XCTAssertTrue(DayCastProConfig.productionGrokProxyBaseURL.hasSuffix("/v1"))
  }

  func testProxyIsConfiguredWhenDeveloperOverrideIsNil() {
    if DeveloperAPIKey.grokProxyBaseURL == nil {
      XCTAssertEqual(
        DayCastProConfig.grokProxyBaseURL,
        DayCastProConfig.productionGrokProxyBaseURL)
      XCTAssertEqual(
        GrokProxyConfiguration.baseURL?.absoluteString,
        DayCastProConfig.productionGrokProxyBaseURL)
      XCTAssertEqual(
        GrokProxyConfiguration.baseURL?.path, "/v1")
    }
    XCTAssertTrue(GrokProxyConfiguration.isConfigured)
    XCTAssertNotNil(GrokProxyConfiguration.baseURL)
  }

  func testSharedSecretFallsBackToDaycastPro() {
    if DeveloperAPIKey.grokProxySharedSecret == nil {
      XCTAssertEqual(GrokProxyConfiguration.sharedSecret, "daycast-pro")
    } else {
      XCTAssertEqual(
        GrokProxyConfiguration.sharedSecret,
        DeveloperAPIKey.grokProxySharedSecret)
    }
  }

  @MainActor
  func testPaywallCanUnlockGrokViaProWithWiredProxy() {
    XCTAssertTrue(PaywallCoordinator.shared.canUnlockGrokViaPro)
  }

  func testProAIClaimsStayOnPaywallAndSkyCheck() {
    XCTAssertTrue(PaywallFeature.grokAI.subheadline.contains("Sky Check"))
    XCTAssertTrue(PaywallFeature.grokAI.subheadline.contains("Explain Radar"))
    XCTAssertTrue(PaywallView.skyCheckRowDetail.contains("Explain Radar"))
    XCTAssertTrue(GrokAPIKeyEmptyStateView.bodyCopy.contains("Explain Radar"))
    XCTAssertTrue(GrokAPIKeyEmptyStateView.bodyCopy.contains("Sky Check"))
    XCTAssertEqual(AlertsGrokSummaryCard.unlockCTATitle, "Unlock with Pro")
  }

  func testAppBundleVersionIs1019Build177() {
    let bundle = Bundle.main
    XCTAssertEqual(
      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      "1.0.19")
    XCTAssertEqual(
      bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
      "177")
  }
}

private final class ChatBodyCapture: URLProtocol {
  nonisolated(unsafe) static var body: [String: Any]?

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    if let stream = request.httpBodyStream {
      stream.open()
      Self.body = try? JSONSerialization.jsonObject(with: stream) as? [String: Any]
      stream.close()
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data("data: [DONE]\n\n".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
