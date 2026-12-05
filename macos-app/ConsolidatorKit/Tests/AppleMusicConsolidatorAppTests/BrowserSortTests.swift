// BrowserSortTests.swift
// Apple Music Consolidator
// Copyright (C) 2026 Sergio Farfan <sergio.farfan@gmail.com>. MIT License (see LICENSE).
// Browser list ordering (Sergio, 2026-08-05): the pure display-only sort,
// the model's toggle semantics, and the Cleanup tab's All-playlists section
// (general guarded deletion rows wired to the existing Wave B gate).
// Offline only.

import AppKit
import SwiftUI
import Foundation
import Testing
import ConsolidatorCore
import MusicBridge
@testable import AppleMusicConsolidatorApp

private struct Row: Equatable {
    let name: String
    let n: Int
}

@Suite("Browser sort (pure, display-only)")
struct BrowserSortPureTests {

    private let rows = [Row(name: "A", n: 5), Row(name: "B", n: 2),
                        Row(name: "C", n: 5), Row(name: "D", n: 1)]

    @Test("name ascending is the identity; descending is the exact reversal")
    func nameOrder() {
        #expect(applyBrowserSort(rows, key: .name, ascending: true, count: \.n) == rows)
        #expect(applyBrowserSort(rows, key: .name, ascending: false, count: \.n)
            == rows.reversed())
    }

    @Test("count sorts numerically both directions")
    func countOrder() {
        #expect(applyBrowserSort(rows, key: .count, ascending: true, count: \.n)
            .map(\.name) == ["D", "B", "A", "C"])
        #expect(applyBrowserSort(rows, key: .count, ascending: false, count: \.n)
            .map(\.name) == ["A", "C", "B", "D"])
    }

    @Test("count sort is stable: equal counts keep the incoming (name) order")
    func countStability() {
        let ties = [Row(name: "Z", n: 3), Row(name: "A", n: 3), Row(name: "M", n: 3)]
        #expect(applyBrowserSort(ties, key: .count, ascending: true, count: \.n) == ties)
        #expect(applyBrowserSort(ties, key: .count, ascending: false, count: \.n) == ties)
    }
}

@MainActor
@Suite("Browser sort toggle (model)")
struct BrowserSortModelTests {

    @Test("same key flips direction; a new key selects it ascending")
    func toggleSemantics() throws {
        let harness = try MutationGateHarness(runner: ScriptedRunner(outputs: []))
        defer { harness.cleanUp() }
        let model = harness.model
        #expect(model.browserSortKey == .name)
        #expect(model.browserSortAscending)

        model.toggleBrowserSort(.name)
        #expect(model.browserSortKey == .name)
        #expect(!model.browserSortAscending)

        model.toggleBrowserSort(.count)
        #expect(model.browserSortKey == .count)
        #expect(model.browserSortAscending)

        model.toggleBrowserSort(.count)
        #expect(!model.browserSortAscending)
    }
}

@MainActor
@Suite("Cleanup all-playlists section", .serialized)
struct CleanupAllPlaylistsTests {

    @Test("rows render with per-row delete/rename, zero refusal filtering; click stages the pending direct delete")
    func allPlaylistsRows() async throws {
        // gateListingWire carries a plain singleton (SOLO000000000001), a
        // smart playlist (SMART00000000001), and the contract-excluded
        // pilot PID — direct mutations apply ZERO refusal filtering to any
        // of them (Task 5, Sergio 2026-08-06): the confirm sheet is the
        // only gate now.
        let runner = ScriptedRunner(outputs: [gateListingWire()])
        let harness = try MutationGateHarness(runner: runner)
        defer { harness.cleanUp() }
        let model = harness.model
        model.rescanLibrary()
        await model.scanTask?.value
        #expect(model.loadedListing != nil)

        let fixture = HostedFixture(CleanupTabView(model: model), width: 1200, height: 800)
        defer { fixture.tearDown() }
        #expect(fixture.hosting.frame.height <= 806)

        let plain = try #require(view(
            under: fixture.hosting,
            axIdentifier: WaveBControlID.cleanupDelete("SOLO000000000001")
        ) as? NSButton)
        #expect(plain.isEnabled)
        let box = NSRect(x: 0, y: 0, width: 1200, height: 800)
        #expect(box.contains(plain.convert(plain.bounds, to: fixture.hosting)))

        let smart = try #require(view(
            under: fixture.hosting,
            axIdentifier: WaveBControlID.cleanupDelete("SMART00000000001")
        ) as? NSButton)
        #expect(smart.isEnabled, "direct mutations apply zero refusal filtering")

        let pilot = try #require(view(
            under: fixture.hosting,
            axIdentifier: WaveBControlID.cleanupDelete("E02030832FD20B07")
        ) as? NSButton)
        #expect(pilot.isEnabled, "direct mutations apply zero refusal filtering")

        // Click plumbing: the click stages a pending direct delete
        // confirmation (no audited gate anymore).
        plain.performClick(nil)
        guard case .delete(let targets) = model.pendingDirectAction else {
            Issue.record("the Delete click never reached requestDirectDelete")
            return
        }
        #expect(targets.map(\.persistentId) == ["SOLO000000000001"])
    }

    @Test("sort headers present; clicking Tracks switches the model key")
    func sortHeaderPlumbing() async throws {
        let runner = ScriptedRunner(outputs: [gateListingWire()])
        let harness = try MutationGateHarness(runner: runner)
        defer { harness.cleanUp() }
        let model = harness.model
        model.rescanLibrary()
        await model.scanTask?.value

        let fixture = HostedFixture(CleanupTabView(model: model), width: 1200, height: 800)
        defer { fixture.tearDown() }
        let tracks = try #require(view(
            under: fixture.hosting, axIdentifier: WaveBControlID.sortByCount
        ) as? NSButton)
        tracks.performClick(nil)
        #expect(model.browserSortKey == .count)
        #expect(model.browserSortAscending)
    }

    @Test("cleanup rows are name-sorted and complete: every same-name copy, not scan order")
    func cleanupRowsNameSortedAndComplete() throws {
        // Sergio, 2026-08-06: the Cleanup list fed raw loaded.listings (scan
        // = creation order) into the .name sort, which is a no-op that
        // ASSUMES pre-sorted input — the list looked like it was missing
        // playlists. The rows must come from sections.allPlaylists: every
        // copy, alphabetical.
        let listings = [
            gateFixtureListing(id: 10, name: "Solo List", pid: "S-A", count: 4),
            gateFixtureListing(id: 20, name: "Twin", pid: "T-A", count: 3),
            gateFixtureListing(id: 30, name: "Twin", pid: "T-B", count: 5),
            gateFixtureListing(id: 40, name: "Kdrama", pid: "K-A", count: 7),
        ]
        let loaded = buildPlaylistBrowseSections(from: listings)
        let rows = cleanupRows(
            allPlaylists: loaded.allPlaylists, needle: "",
            key: .name, ascending: true
        )
        #expect(rows.map(\.persistentId) == ["K-A", "S-A", "T-A", "T-B"])
        #expect(rows.count == 4, "every same-name copy is a row")
        // The filter still narrows by name, keeping both copies.
        let twins = cleanupRows(
            allPlaylists: loaded.allPlaylists, needle: "twin",
            key: .name, ascending: true
        )
        #expect(twins.map(\.persistentId) == ["T-A", "T-B"])
    }
}

private func gateFixtureListing(
    id: Double, name: String, pid: String, count: Int
) -> PlaylistListing {
    PlaylistListing(
        playlistId: id, name: name, persistentId: pid,
        trackCount: count, isSmart: false, specialKind: "none"
    )
}
