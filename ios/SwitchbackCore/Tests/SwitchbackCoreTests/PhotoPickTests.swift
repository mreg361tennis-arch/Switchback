import XCTest
@testable import SwitchbackCore

final class PhotoPickTests: XCTestCase {
    let island: Set<String> = ["island", "walnut", "canyon"]

    func testSpeciesShotIsKeptOut() {
        // the photo shown on Island Trail on Dec 22, 2026
        XCTAssertNil(PhotoPick.score(title: "File:Rusavskia elegans 263872241.jpg", categories: "", description: "", names: island))
        XCTAssertNil(PhotoPick.score(title: "File:IMG_1234.jpg", categories: "Lichens of Arizona|Walnut Canyon National Monument",
                                     description: "", names: island))
    }

    func testTrailPhotoPasses() {
        XCTAssertNotNil(PhotoPick.score(title: "File:Island Trail, Walnut Canyon.jpg", categories: "", description: "", names: island))
        XCTAssertNotNil(PhotoPick.score(title: "File:DSC_0042.JPG", categories: "Walnut Canyon National Monument|Cliff dwellings",
                                        description: "", names: island))
    }

    func testNoEvidenceMeansNoPhoto() {
        XCTAssertNil(PhotoPick.score(title: "File:DSC_0042.jpg", categories: "", description: "", names: island))
        XCTAssertNil(PhotoPick.score(title: "File:Island trail sign.svg", categories: "", description: "", names: island))
    }

    func testNameBeatsLandscapeOnly() {
        let a = PhotoPick.score(title: "File:Soldier Pass view.jpg", categories: "", description: "", names: ["soldier"])!
        let b = PhotoPick.score(title: "File:Red rock view.jpg", categories: "", description: "", names: ["soldier"])!
        XCTAssertGreaterThan(a, b)
    }
}
