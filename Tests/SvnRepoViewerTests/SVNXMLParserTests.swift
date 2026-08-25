import XCTest
@testable import SvnRepoViewer

/// 验证 `svn list --xml` 解析逻辑。
///
/// 不依赖真实 svn：直接喂入一份样例 XML，断言节点数量与字段解析正确。
final class SVNXMLParserTests: XCTestCase {

    /// 样例 `svn list --xml` 输出：含一个目录、一个文件（带 size）。
    private let sampleXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <lists>
    <list
       path="https://example.com/repos/myproj">
    <entry
       kind="dir">
    <name>trunk</name>
    <commit
       revision="10">
    <author>alice</author>
    <date>2024-01-15T09:30:00.000000Z</date>
    </commit>
    </entry>
    <entry
       kind="file">
    <name>README.md</name>
    <size>1234</size>
    <commit
       revision="12">
    <author>bob</author>
    <date>2024-02-01T11:45:30.000000Z</date>
    </commit>
    </entry>
    </list>
    </lists>
    """

    func testParseNodeCountAndOrder() throws {
        let nodes = SVNService.parseListXML(data: Data(sampleXML.utf8), subPath: "/")
        XCTAssertEqual(nodes.count, 2, "应解析出 2 个节点")

        XCTAssertEqual(nodes[0].name, "trunk")
        XCTAssertTrue(nodes[0].isDirectory, "trunk 应为目录")
        XCTAssertNil(nodes[0].size, "目录无 size")
        XCTAssertEqual(nodes[0].revision, 10)
        XCTAssertEqual(nodes[0].author, "alice")

        XCTAssertEqual(nodes[1].name, "README.md")
        XCTAssertFalse(nodes[1].isDirectory, "README.md 应为文件")
        XCTAssertEqual(nodes[1].size, 1234)
        XCTAssertEqual(nodes[1].revision, 12)
        XCTAssertEqual(nodes[1].author, "bob")
    }

    func testParsePathIsPrefixedWithSubPath() throws {
        let nodes = SVNService.parseListXML(data: Data(sampleXML.utf8), subPath: "/trunk/src")
        XCTAssertEqual(nodes[0].path, "/trunk/src/trunk", "子路径拼接应保留")
        XCTAssertEqual(nodes[1].path, "/trunk/src/README.md")
    }

    func testParseRootSubPath() throws {
        let nodes = SVNService.parseListXML(data: Data(sampleXML.utf8), subPath: "/")
        XCTAssertEqual(nodes[0].path, "/trunk", "根路径下的节点应以 / 开头")
        XCTAssertEqual(nodes[1].path, "/README.md")
    }

    func testParseDate() throws {
        let nodes = SVNService.parseListXML(data: Data(sampleXML.utf8), subPath: "/")
        // 2024-01-15T09:30:00.000000Z
        let expected = SVNDateParser.parse("2024-01-15T09:30:00.000000Z")
        XCTAssertEqual(nodes[0].date.timeIntervalSince1970,
                       expected.timeIntervalSince1970,
                       accuracy: 1.0)
    }

    func testParseInvalidXMLReturnsEmpty() throws {
        let nodes = SVNService.parseListXML(data: Data("<not-valid".utf8), subPath: "/")
        XCTAssertTrue(nodes.isEmpty, "非法 XML 应返回空数组而非崩溃")
    }
}
