import XCTest
@testable import DoesntSleepCore

final class PolicyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let window: TimeInterval = 30 * 60

    func inputs(armed: Bool = true, minutesAfterArming: Double = 0, lidOpen: Bool = false,
                sessions: [SessionActivity] = [], onAC: Bool = true, battery: Int? = 80,
                thermal: ThermalLevel = .nominal, latched: Bool = false,
                faults: Set<Fault> = [], idleWindow: TimeInterval?? = nil) -> Inputs {
        Inputs(armed: armed, now: t0.addingTimeInterval(minutesAfterArming * 60), idleWindow: idleWindow ?? window,
               batteryFloor: 20, lastUserActivity: armed ? t0 : nil, lidOpen: lidOpen,
               sessions: sessions, onAC: onAC, batteryPercent: battery, thermal: thermal,
               batteryLatched: latched, faults: faults)
    }

    func session(_ state: SessionActivity.State, minutesAfterArming: Double, background: Bool = false,
                 id: String = "a") -> SessionActivity {
        SessionActivity(id: id, state: state, timestamp: t0.addingTimeInterval(minutesAfterArming * 60),
                        hasBackgroundWork: background)
    }

    // MARK: arming and the idle window

    func testDisarmedNeverHolds() {
        let d = Policy.decide(inputs(armed: false, sessions: [session(.busy, minutesAfterArming: 0)]))
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .disarmed)
        XCTAssertEqual(d.status.icon, .sleeping)
    }

    func testArmingAloneOpensTheWindow() { // Q-A
        let d = Policy.decide(inputs(minutesAfterArming: 1))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .holding(.recentActivity(until: t0.addingTimeInterval(window))))
        XCTAssertEqual(d.status.icon, .cupSteaming)
    }

    func testWindowExpiresWithoutActivity() {
        let d = Policy.decide(inputs(minutesAfterArming: 31))
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .waiting)
        XCTAssertEqual(d.status.icon, .cupStill)
    }

    func testBusySessionHoldsPastTheWindow() { // a long command keeps it awake (Q6 constraint)
        let d = Policy.decide(inputs(minutesAfterArming: 300, sessions: [session(.busy, minutesAfterArming: 1)]))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .holding(.claudeWorking(sessions: 1)))
        XCTAssertNil(d.deadline)
    }

    func testIdleSessionStartsTheWindowAtItsTimestamp() {
        let d = Policy.decide(inputs(minutesAfterArming: 50, sessions: [session(.idle, minutesAfterArming: 40)]))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.deadline, t0.addingTimeInterval(70 * 60))
        let later = Policy.decide(inputs(minutesAfterArming: 71, sessions: [session(.idle, minutesAfterArming: 40)]))
        XCTAssertFalse(later.wantSleepDisabled)
    }

    func testBackgroundWorkHoldsAnIdleSession() { // Q7b
        let d = Policy.decide(inputs(minutesAfterArming: 300,
                                     sessions: [session(.idle, minutesAfterArming: 1, background: true)]))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .holding(.claudeWorking(sessions: 1)))
    }

    func testWindowStartsWhenBackgroundWorkEnds() { // Q7b: a 40-min command after the last message
        // Turn ended at minute 1, the command ran until minute 41, then the session went quiet.
        var i = inputs(minutesAfterArming: 45, sessions: [session(.idle, minutesAfterArming: 1)])
        i.lastWorkSeen = t0.addingTimeInterval(41 * 60)
        let d = Policy.decide(i)
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.deadline, t0.addingTimeInterval(71 * 60))
    }

    func testUnattendedLimitCutsForgottenBackgroundWork() { // Q27
        // A dev server left running: last hook at minute 1, limit 2 h.
        var i = inputs(minutesAfterArming: 121.5, sessions: [session(.idle, minutesAfterArming: 1, background: true)])
        i.lastHookActivity = t0.addingTimeInterval(60)
        i.lastWorkSeen = i.now
        i.maxUnattended = 2 * 3600
        let d = Policy.decide(i)
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .limitReached)
        XCTAssertEqual(d.status.icon, .cupStill)

        i.now = t0.addingTimeInterval(60 * 60)            // before the limit: still held
        XCTAssertTrue(Policy.decide(i).wantSleepDisabled)
        i.now = t0.addingTimeInterval(121.5 * 60)
        i.lastHookActivity = t0.addingTimeInterval(100 * 60)  // Claude acted again: held
        XCTAssertTrue(Policy.decide(i).wantSleepDisabled)
        i.lastHookActivity = t0.addingTimeInterval(60)
        i.maxUnattended = nil                              // No limit
        XCTAssertTrue(Policy.decide(i).wantSleepDisabled)
    }

    func testUnattendedLimitCountsFromArmingAndLid() { // Q27: an old hook must not block a fresh arming
        var i = inputs(minutesAfterArming: 5, lidOpen: true)
        i.lastHookActivity = t0.addingTimeInterval(-10 * 3600)
        i.maxUnattended = 3600
        XCTAssertTrue(Policy.decide(i).wantSleepDisabled)
        i.lidOpen = false
        XCTAssertTrue(Policy.decide(i).wantSleepDisabled)  // armed 5 min ago counts as a sign of life
    }

    // MARK: battery and AC settings

    func testNoIdleLimitHoldsWhileArmed() {
        let d = Policy.decide(inputs(minutesAfterArming: 600, idleWindow: .some(nil)))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .holding(.noIdleLimit))
        XCTAssertNil(d.deadline)
        XCTAssertEqual(d.status.icon, .cupSteaming)
    }

    func testNoIdleLimitIsStillCutByMaxUnattended() {
        var i = inputs(minutesAfterArming: 121, idleWindow: .some(nil))
        i.maxUnattended = 2 * 3600
        let d = Policy.decide(i)
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .limitReached)
    }

    func testUnpluggingAppliesTheBatteryWindowAtOnce() {
        let p = PowerProfile(idleMinutesBattery: 30, idleMinutesAC: PowerProfile.noLimit, maxHoursBattery: 2, maxHoursAC: PowerProfile.noLimit)
        func at(onAC: Bool) -> Decision {
            var i = inputs(minutesAfterArming: 180, onAC: onAC, idleWindow: .some(p.idleWindow(onAC: onAC)))
            i.maxUnattended = p.maxUnattended(onAC: onAC)
            return Policy.decide(i)
        }
        XCTAssertTrue(at(onAC: true).wantSleepDisabled)    // 3 h idle, plugged in: still held
        XCTAssertFalse(at(onAC: false).wantSleepDisabled)  // unplugged: 30 min window long over
    }

    func testNoLimitIsOfferedOnACOnly() {
        XCTAssertFalse(PowerProfile.idleChoicesBattery.contains(PowerProfile.noLimit))
        XCTAssertFalse(PowerProfile.maxChoicesBattery.contains(PowerProfile.noLimit))
        XCTAssertTrue(PowerProfile.idleChoicesAC.contains(PowerProfile.noLimit))
        XCTAssertTrue(PowerProfile.maxChoicesAC.contains(PowerProfile.noLimit))
        XCTAssertEqual(PowerProfile.maxChoicesBattery.max(), 24)
    }

    func testStoredValuesAreClampedToTheChoices() {
        // An old "no limit" on battery becomes 24 h; odd values round down to an offered one.
        let p = PowerProfile(idleMinutesBattery: 0, idleMinutesAC: 50, maxHoursBattery: 0, maxHoursAC: 3)
        XCTAssertEqual(p.idleMinutesBattery, 240)
        XCTAssertEqual(p.idleMinutesAC, 45)
        XCTAssertEqual(p.maxHoursBattery, 24)
        XCTAssertEqual(p.maxHoursAC, 2)
        XCTAssertEqual(p.maxUnattended(onAC: false), 24 * 3600)
    }

    func testAnySessionCounts() { // Q7c
        let d = Policy.decide(inputs(minutesAfterArming: 300, sessions: [
            session(.idle, minutesAfterArming: 1, id: "a"),
            session(.busy, minutesAfterArming: 2, id: "b"),
        ]))
        XCTAssertEqual(d.status, .holding(.claudeWorking(sessions: 1)))
    }

    func testOpenLidCountsAsActivity() { // Q9
        let d = Policy.decide(inputs(minutesAfterArming: 300, lidOpen: true))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.deadline, t0.addingTimeInterval(300 * 60 + window))
    }

    // MARK: battery (Q11, Q-B)

    func testLowBatteryReleases() {
        let d = Policy.decide(inputs(sessions: [session(.busy, minutesAfterArming: 0)], onAC: false, battery: 19))
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertTrue(d.batteryLatched)
        XCTAssertEqual(d.status, .problem(.lowBattery(percent: 19)))
        XCTAssertEqual(d.status.icon, .dead)
    }

    func testBatteryHysteresis() {
        let busy = [session(.busy, minutesAfterArming: 0)]
        XCTAssertFalse(Policy.decide(inputs(sessions: busy, onAC: false, battery: 22, latched: true)).wantSleepDisabled)
        XCTAssertTrue(Policy.decide(inputs(sessions: busy, onAC: false, battery: 25, latched: true)).wantSleepDisabled)
        XCTAssertTrue(Policy.decide(inputs(sessions: busy, onAC: false, battery: 22, latched: false)).wantSleepDisabled)
    }

    func testPluggingInClearsTheLatch() {
        let d = Policy.decide(inputs(sessions: [session(.busy, minutesAfterArming: 0)], onAC: true, battery: 10, latched: true))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertFalse(d.batteryLatched)
    }

    func testNoBatteryNeverLatches() {
        let d = Policy.decide(inputs(onAC: false, battery: nil))
        XCTAssertTrue(d.wantSleepDisabled)
    }

    // MARK: heat (Q12)

    func testSeriousHeatReleases() {
        let busy = [session(.busy, minutesAfterArming: 0)]
        XCTAssertEqual(Policy.decide(inputs(sessions: busy, thermal: .serious)).status, .problem(.thermal(.serious)))
        XCTAssertFalse(Policy.decide(inputs(sessions: busy, thermal: .critical)).wantSleepDisabled)
        XCTAssertTrue(Policy.decide(inputs(sessions: busy, thermal: .fair)).wantSleepDisabled)
    }

    // MARK: faults

    func testFaultShowsDeadIconButKeepsTheWish() {
        let d = Policy.decide(inputs(sessions: [session(.busy, minutesAfterArming: 0)],
                                     faults: [.claudeHooksNotDetected, .privilegedCommandFailed]))
        XCTAssertTrue(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .problem(.fault(.privilegedCommandFailed))) // highest priority shown
    }

    func testCrashLoopShowsWhileDisarmed() { // Q-G
        let d = Policy.decide(inputs(armed: false, faults: [.crashLoop]))
        XCTAssertFalse(d.wantSleepDisabled)
        XCTAssertEqual(d.status, .problem(.fault(.crashLoop)))
    }
}

final class SessionFileTests: XCTestCase {
    func testParse() {
        let f = SessionFile.parse(Data(#"{"state":"busy","ts":1794755375,"pid":1166}"#.utf8))
        XCTAssertEqual(f, SessionFile(state: .busy, ts: 1794755375, pid: 1166))
        XCTAssertNil(SessionFile.parse(Data(#"{"state":"weird","ts":1,"pid":5}"#.utf8)))
        XCTAssertNil(SessionFile.parse(Data(#"{"state":"idle","ts":1,"pid":1}"#.utf8)))
    }

    func testSessionIDs() {
        XCTAssertTrue(SessionFile.isValidID("be80dceb-fc0f-43f4-9de0-2f159be7ecf0"))
        XCTAssertFalse(SessionFile.isValidID("../../etc"))
        XCTAssertFalse(SessionFile.isValidID(""))
    }
}

final class PixelArtTests: XCTestCase {
    func testEveryIconFitsTheGrid() {
        for kind in [IconKind.cupSteaming, .cupStill, .sleeping, .dead] {
            let px = PixelArt.pixels(kind)
            XCTAssertFalse(px.isEmpty)
            for p in px.keys {
                XCTAssertTrue((0..<PixelArt.gridSize).contains(p.x) && (0..<PixelArt.gridSize).contains(p.y), "\(kind) \(p)")
            }
        }
    }

    func testUpdateBadgeFitsEveryStateWithoutCoveringIt() { // Q32
        for kind in [IconKind.cupSteaming, .cupStill, .sleeping, .dead] {
            let plain = PixelArt.pixels(kind), badged = PixelArt.pixels(kind, updateBadge: true)
            let added = badged.filter { plain[$0.key] == nil }
            XCTAssertEqual(added.count, 6, "\(kind)")                       // the whole arrow is visible
            XCTAssertTrue(added.values.allSatisfy { $0 == .update })
            for (p, ink) in plain { XCTAssertEqual(badged[p], ink, "\(kind) \(p)") } // nothing hidden
        }
    }

    func testLargeArtworkMatchesTheSmallOne() { // Q33
        let side = PixelArt.largeGridSize
        for kind in [IconKind.cupSteaming, .cupStill, .sleeping, .dead] {
            let plain = PixelArt.largePixels(kind), badged = PixelArt.largePixels(kind, updateBadge: true)
            XCTAssertTrue(badged.keys.allSatisfy { (0..<side).contains($0.x) && (0..<side).contains($0.y) }, "\(kind)")
            XCTAssertEqual(Set(plain.values), Set(PixelArt.pixels(kind).values), "\(kind)")   // same elements
            for (p, ink) in plain { XCTAssertEqual(badged[p], ink, "\(kind) \(p)") }          // badge hides nothing
            XCTAssertEqual(badged.count - plain.count, 12, "\(kind)")
        }
    }

    func testArmedIdleMugIsOnTheFloorAndWatched() {
        let a = PixelArt.pixels(.cupSteaming), b = PixelArt.pixels(.cupStill)
        XCTAssertEqual(a.values.filter { $0 == .steam }.count, 3)
        XCTAssertFalse(b.values.contains(.steam))
        XCTAssertEqual(b[PixelArt.Pixel(x: 13, y: 12)], .cup)            // mug down on the floor
        XCTAssertEqual(b[PixelArt.Pixel(x: 4, y: 7)], .eye)              // eyes lowered toward it
        XCTAssertEqual(b[PixelArt.Pixel(x: 9, y: 7)], .eye)
        XCTAssertNil(b[PixelArt.Pixel(x: 13, y: 7)])                      // hands empty
    }
}

final class ReleaseTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertTrue(Release.isNewer("0.1.1", than: "0.1.0"))
        XCTAssertTrue(Release.isNewer("v0.10.0", than: "0.9.9"))
        XCTAssertTrue(Release.isNewer("1.0", than: "0.9.9"))
        XCTAssertFalse(Release.isNewer("0.1.0", than: "0.1"))
        XCTAssertFalse(Release.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(Release.isNewer("0.2.0-beta", than: "0.1.0"))   // not a plain version: ignored
    }

    func testPicksNewestPublishedZipFromThisRepository() {
        let base = Release.downloadPrefix
        let json = """
        [
          {"tag_name": "v0.3.0", "draft": true,  "assets": [{"name": "a.zip", "browser_download_url": "\(base)v0.3.0/a.zip"}]},
          {"tag_name": "v0.2.1", "draft": false, "assets": [{"name": "a.zip", "browser_download_url": "https://evil.example/a.zip"}]},
          {"tag_name": "v0.2.0", "draft": false, "assets": [{"name": "notes.txt", "browser_download_url": "\(base)v0.2.0/notes.txt"},
                                                           {"name": "a.zip", "browser_download_url": "\(base)v0.2.0/a.zip"}]},
          {"tag_name": "v0.1.5", "draft": false, "assets": [{"name": "a.zip", "browser_download_url": "\(base)v0.1.5/a.zip"}]}
        ]
        """.data(using: .utf8)!
        let found = Release.newest(in: json, current: "0.1.0")
        XCTAssertEqual(found?.version, "0.2.0")
        XCTAssertEqual(found?.zipURL.absoluteString, "\(base)v0.2.0/a.zip")
        XCTAssertNil(Release.newest(in: json, current: "0.2.0"))
        XCTAssertNil(Release.newest(in: Data("garbage".utf8), current: "0.1.0"))
    }
}
