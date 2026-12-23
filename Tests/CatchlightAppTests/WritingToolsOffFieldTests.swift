//
//  WritingToolsOffFieldTests.swift
//  CatchlightTests (app module)
//
//  The share note, the two place fields and the app search box never offer Writing Tools,
//  whatever the Settings choice is. Each screen is hosted on screen and the behaviour is
//  read back from the UIKit view that takes the typing.
//
//  The share sheet belongs to the share extension, so `project.yml` compiles its file into
//  this bundle too.
//

import XCTest
import SwiftUI
@testable import Catchlight
import CatchlightCore

@MainActor
final class WritingToolsOffFieldTests: XCTestCase {

    private struct Field {
        let placeholder: String?
        let behaviour: UIWritingToolsBehavior
    }

    /// Every text input on screen once `view` has settled with at least `expected` of them.
    ///
    /// The share sheet builds its note only after loading, so the window has to be one the
    /// app really draws: attached to its scene, with the wait async. Without both, CI has
    /// found no note field on iOS 18.5 and on 26.
    private func fields<V: View>(in view: V, expected: Int) async throws -> [Field] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let host = UIHostingController(rootView: view)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1200)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        func walk(_ view: UIView) -> [Field] {
            var found: [Field] = []
            if let field = view as? UITextField {
                found.append(Field(placeholder: field.placeholder, behaviour: field.writingToolsBehavior))
            } else if let text = view as? UITextView {
                found.append(Field(placeholder: nil, behaviour: text.writingToolsBehavior))
            }
            return found + view.subviews.flatMap(walk)
        }

        let deadline = Date().addingTimeInterval(5)
        var found: [Field] = []
        repeat {
            try await Task.sleep(for: .milliseconds(100))
            host.view.layoutIfNeeded()
            found = walk(host.view)
        } while found.count < expected && Date() < deadline
        return found
    }

    func testShareNote_neverOffersWritingTools() async throws {
        let sheet = ShareSheetView(load: { ["Call the framer back"] },
                                   onSave: { _ in true },
                                   onCancel: {})
        let found = try await fields(in: sheet, expected: 1)

        XCTAssertEqual(found.count, 1, "expected the note field alone")
        XCTAssertEqual(found.first?.behaviour, UIWritingToolsBehavior.none)
    }

    func testPlaceFields_neverOfferWritingTools() async throws {
        // A saved place, so the name field is on screen as well as the search field.
        let place = LocationTrigger(latitude: 51.5, longitude: -0.12, radiusMetres: 150,
                                    triggerOnArrival: true, locationName: "Home")
        let found = try await fields(in: ScrollView { LocationEditor(trigger: .constant(place)) }, expected: 2)

        XCTAssertEqual(found.map(\.placeholder), ["Search a place or address", "e.g. Home"])
        for field in found {
            XCTAssertEqual(field.behaviour, UIWritingToolsBehavior.none, field.placeholder ?? "")
        }
    }

    func testSearchBox_neverOffersWritingTools() {
        let controller = SearchInputController()

        XCTAssertEqual(controller.bar.field.writingToolsBehavior, UIWritingToolsBehavior.none)
    }
}
