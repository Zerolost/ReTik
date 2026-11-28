import XCTest




final class DYRelationsPagingTests: XCTestCase {
    func testFollowersLoadsMoreThanFirstPage() throws { try verifyPaging(kind: "followers") }
    func testFollowingLoadsMoreThanFirstPage() throws { try verifyPaging(kind: "following") }

    private func verifyPaging(kind: String) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        addTeardownBlock { app.terminate() }
        app.launchEnvironment = ["RETIK_RELATIONS_PROBE": kind]
        app.launchArguments = ["-douyin_muted_v1", "YES", "-douyin_autoplay_v1", "NO"]
        app.launch()

        let rows = app.buttons.matching(identifier: "douyin.relations.row")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 40), "列表首屏没加载出来")
        let firstPage = rows.count
        XCTAssertGreaterThan(firstPage, 0, "首屏为空")
        attach(app, "relations-\(kind)-first")


        var last = firstPage
        var grew = false
        for _ in 0..<12 {
            app.swipeUp(velocity: .fast)
            _ = rows.firstMatch.waitForExistence(timeout: 2)

            Thread.sleep(forTimeInterval: 1.5)
            let now = rows.count
            if now > last { grew = true; last = now }
        }
        attach(app, "relations-\(kind)-after")
        XCTAssertTrue(grew, "\(kind) 列表只停留在首屏 \(firstPage) 条，翻页没生效")
        XCTAssertGreaterThan(last, firstPage, "\(kind) 翻页后条数没有增加")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
