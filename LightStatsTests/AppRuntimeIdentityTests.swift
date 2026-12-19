//
//  AppRuntimeIdentityTests.swift
//  Light Stats Tests
//

import XCTest
@testable import Light_Stats

final class AppRuntimeIdentityTests: XCTestCase {

    func testProductionAndDevelopmentBundleIdentifiersResolveDisjointStorageFolders() {
        XCTAssertFalse(AppRuntimeIdentity.isDevelopment(bundleIdentifier: "cain.com.light-stats"))
        XCTAssertFalse(AppRuntimeIdentity.isDevelopment(bundleIdentifier: nil))
        XCTAssertEqual(
            AppRuntimeIdentity.applicationSupportFolderName(forBundleIdentifier: "cain.com.light-stats"),
            "Light Stats"
        )

        XCTAssertTrue(AppRuntimeIdentity.isDevelopment(bundleIdentifier: "cain.com.light-stats.dev"))
        XCTAssertTrue(AppRuntimeIdentity.isDevelopment(bundleIdentifier: "cain.com.light-stats.dev.FinderMenuExtension"))
        XCTAssertEqual(
            AppRuntimeIdentity.applicationSupportFolderName(forBundleIdentifier: "cain.com.light-stats.dev"),
            "Light Stats Dev"
        )
    }

    func testFinderMenuEndpointsAreCompletelyDisjointBetweenProdAndDev() {
        let prodFromHost = FinderMenuShared.endpoints(forBundleIdentifier: "cain.com.light-stats")
        let prodFromExt = FinderMenuShared.endpoints(forBundleIdentifier: "cain.com.light-stats.FinderMenuExtension")
        let devFromHost = FinderMenuShared.endpoints(forBundleIdentifier: "cain.com.light-stats.dev")
        let devFromExt = FinderMenuShared.endpoints(forBundleIdentifier: "cain.com.light-stats.dev.FinderMenuExtension")

        XCTAssertEqual(prodFromHost, prodFromExt)
        XCTAssertEqual(devFromHost, devFromExt)
        XCTAssertFalse(prodFromHost.isDevelopment)
        XCTAssertTrue(devFromHost.isDevelopment)

        XCTAssertNotEqual(prodFromHost.appGroupID, devFromHost.appGroupID)
        XCTAssertNotEqual(prodFromHost.messagePortName, devFromHost.messagePortName)
        XCTAssertNotEqual(prodFromHost.hostBundleID, devFromHost.hostBundleID)
        XCTAssertNotEqual(prodFromHost.extensionBundleID, devFromHost.extensionBundleID)
        XCTAssertNotEqual(prodFromHost.configChanged, devFromHost.configChanged)
        XCTAssertNotEqual(prodFromHost.deliveryFailed, devFromHost.deliveryFailed)

        XCTAssertTrue(
            prodFromHost.messagePortName.hasPrefix(prodFromHost.appGroupID),
            "Sandboxed FinderSync extensions can only look up Mach ports prefixed by their own App Group"
        )
        XCTAssertTrue(
            devFromHost.messagePortName.hasPrefix(devFromHost.appGroupID),
            "Dev extension Mach port must stay prefixed by the dev App Group"
        )
    }
}
