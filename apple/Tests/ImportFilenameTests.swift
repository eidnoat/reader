import XCTest
@testable import Reader

final class ImportFilenameTests: XCTestCase {
    func testCapsLongChineseNameInUtf8Bytes() {
        let name = String(repeating: "三体", count: 120) + ".txt"
        let result = sanitizedImportFilename(name)
        XCTAssertLessThanOrEqual(result.utf8.count, maxImportFilenameBytes)
        XCTAssertTrue(result.hasSuffix(".txt"))
        XCTAssertTrue(result.hasPrefix("三体"))
    }

    func testCapsLongAsciiName() {
        let name = String(repeating: "a", count: 300) + ".epub"
        let result = sanitizedImportFilename(name)
        XCTAssertLessThanOrEqual(result.utf8.count, maxImportFilenameBytes)
        XCTAssertTrue(result.hasSuffix(".epub"))
    }

    func testKeepsShortNamesIntact() {
        let name = "三体 第一部：黑暗森林.txt"
        XCTAssertEqual(sanitizedImportFilename(name), name)
    }

    func testReplacesIllegalCharactersAndKeepsExtension() {
        XCTAssertEqual(sanitizedImportFilename("notes:1?2*.pdf"), "notes_1_2_.pdf")
        XCTAssertEqual(sanitizedImportFilename("dir/三体.epub"), "三体.epub")
    }

    func testInfersTxtWhenExtensionMissing() {
        XCTAssertEqual(sanitizedImportFilename("三体"), "三体.txt")
        XCTAssertEqual(sanitizedImportFilename(""), "imported_book.txt")
    }

    func testAssetNamesKeepTheirExtension() {
        XCTAssertEqual(sanitizedAssetImportName(kind: "font", rawName: "思源宋体.ttf"), "思源宋体.ttf")
        XCTAssertEqual(sanitizedAssetImportName(kind: "texture", rawName: "tex:png"), "tex_png.png")
        XCTAssertEqual(sanitizedAssetImportName(kind: "font", rawName: "imported"), "imported.ttf")
        XCTAssertEqual(sanitizedAssetImportName(kind: "font", rawName: ""), "custom.ttf")
        XCTAssertEqual(sanitizedAssetImportName(kind: "texture", rawName: "   "), "custom.png")
    }

    func testAssetNamesAreCappedButKeepExtension() {
        let name = String(repeating: "字体", count: 120) + ".otf"
        let result = sanitizedAssetImportName(kind: "font", rawName: name)
        XCTAssertLessThanOrEqual(result.utf8.count, maxImportFilenameBytes)
        XCTAssertTrue(result.hasSuffix(".otf"))
        XCTAssertTrue(result.hasPrefix("字体"))
    }

    func testNeverSplitsACodePoint() {
        // "é" is 2 UTF-8 bytes: a 5-byte budget must yield 2 characters, not a broken one.
        let result = sanitizedImportFilename(String(repeating: "é", count: 10) + ".pdf", maxBytes: 9)
        XCTAssertEqual(result, "éé.pdf")
        XCTAssertTrue(result.dropLast(".pdf".count).allSatisfy { $0 == "é" })
    }
}
