import GRDB
import XCTest
@testable import PixelPet

final class PixelPetSmokeTests: XCTestCase {
    func testGRDBCanSearchAnInMemoryFTS5Table() throws {
        let database = try DatabaseQueue()
        try database.write { connection in
            try connection.execute(sql: "CREATE VIRTUAL TABLE smoke USING fts5(body)")
            try connection.execute(
                sql: "INSERT INTO smoke (body) VALUES (?)",
                arguments: ["PixelPet"]
            )
            let match = try String.fetchOne(
                connection,
                sql: "SELECT body FROM smoke WHERE smoke MATCH ?",
                arguments: ["pixelpet"]
            )
            XCTAssertEqual(match, "PixelPet")
        }
    }
}
