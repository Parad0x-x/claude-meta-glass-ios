import CMGCore
import Testing

struct CameraSetupTests {
    /// Switched on, the toolkit runs, and Meta AI knows the app.
    private func registered() -> CameraSetup {
        var setup = CameraSetup(isOn: true)
        setup.registrationChanged(isRegistered: true)
        return setup
    }

    private func ready() -> CameraSetup {
        var setup = registered()
        setup.checkAnswered(setup.beginCheck(), isAllowed: true)
        return setup
    }

    @Test func theStepsUseTheNamesOfTheGateway() {
        #expect(CameraProblem.Step.off.rawValue == "off")
        #expect(CameraProblem.Step.setup.rawValue == "setup")
        #expect(CameraProblem.Step.registration.rawValue == "registration")
        #expect(CameraProblem.Step.permission.rawValue == "permission")
    }

    @Test func theFirstMissingStepIsTheProblem() {
        #expect(CameraSetup(isOn: false).problem == CameraProblem(step: .off))
        var setup = CameraSetup(isOn: true)
        #expect(setup.problem == CameraProblem(step: .registration))
        setup.toolkitStarted(error: "Configuration error")
        #expect(setup.problem == CameraProblem(step: .setup, detail: "Configuration error"))
        setup.toolkitStarted(error: nil)
        #expect(setup.problem == CameraProblem(step: .registration))
        setup.registrationChanged(isRegistered: true)
        #expect(setup.problem == CameraProblem(step: .permission))
        setup.checkAnswered(setup.beginCheck(), isAllowed: true)
        #expect(setup.problem == nil)
    }

    @Test func aFailedCheckSaysWhyUntilThereIsAnAnswer() {
        var setup = registered()
        setup.checkFailed(setup.beginCheck(), error: "noDevice")
        #expect(setup.problem == CameraProblem(step: .permission, detail: "noDevice"))
        setup.checkAnswered(setup.beginCheck(), isAllowed: false)
        #expect(setup.problem == CameraProblem(step: .permission))
    }

    @Test func aFailedCheckDoesNotTakeThePermissionAway() {
        var setup = ready()
        setup.checkFailed(setup.beginCheck(), error: "noDevice")
        #expect(setup.problem == nil)
        setup.checkAnswered(setup.beginCheck(), isAllowed: false)
        #expect(setup.problem == CameraProblem(step: .permission))
    }

    @Test func anAnswerCountsWhenANewerCheckFails() {
        var setup = registered()
        let first = setup.beginCheck()
        setup.checkFailed(setup.beginCheck(), error: "requestInProgress")
        setup.checkAnswered(first, isAllowed: true)
        #expect(setup.problem == nil)
    }

    @Test func onlyAMissingAnswerNeedsAnotherCheck() {
        var setup = registered()
        #expect(!setup.needsAnotherCheck)
        let older = setup.beginCheck()
        setup.checkFailed(setup.beginCheck(), error: "noDevice")
        #expect(setup.needsAnotherCheck)
        var off = setup
        off.turn(on: false)
        #expect(!off.needsAnotherCheck)
        off.turn(on: true)
        #expect(!off.needsAnotherCheck)
        var unknown = setup
        unknown.registrationChanged(isRegistered: false)
        #expect(!unknown.needsAnotherCheck)
        for isAllowed in [true, false] {
            var answered = setup
            answered.checkAnswered(answered.beginCheck(), isAllowed: isAllowed)
            answered.checkFailed(older, error: "noDevice")
            #expect(!answered.needsAnotherCheck)
        }
        var allowed = ready()
        allowed.checkFailed(allowed.beginCheck(), error: "noDevice")
        #expect(!allowed.needsAnotherCheck)
    }

    @Test func anOlderCheckDoesNotReplaceANewerAnswer() {
        var setup = registered()
        let first = setup.beginCheck()
        let second = setup.beginCheck()
        let third = setup.beginCheck()
        setup.checkAnswered(third, isAllowed: false)
        setup.checkAnswered(first, isAllowed: true)
        setup.checkFailed(second, error: "noDevice")
        #expect(setup.problem == CameraProblem(step: .permission))
    }

    @Test func theSwitchForgetsEverythingAlsoARunningCheck() {
        var setup = ready()
        let running = setup.beginCheck()
        setup.turn(on: false)
        #expect(setup.problem == CameraProblem(step: .off))
        setup.turn(on: true)
        setup.registrationChanged(isRegistered: true)
        setup.checkAnswered(running, isAllowed: true)
        #expect(setup.problem == CameraProblem(step: .permission))
    }

    @Test func aLostRegistrationTakesThePermissionAway() {
        var setup = ready()
        let running = setup.beginCheck()
        setup.registrationChanged(isRegistered: false)
        #expect(setup.problem == CameraProblem(step: .registration))
        setup.registrationChanged(isRegistered: true)
        setup.checkAnswered(running, isAllowed: true)
        #expect(setup.problem == CameraProblem(step: .permission))
    }

    @Test func aRegistrationThatEndsInSilenceIsSaid() throws {
        var setup = CameraSetup(isOn: true)
        setup.registrationChanged(isRegistered: false)
        #expect(setup.problem?.detail == nil)
        setup.registrationChanged(isRegistered: false, isRunning: true)
        #expect(setup.problem?.detail == nil)
        setup.registrationChanged(isRegistered: false)
        let problem = try #require(setup.problem)
        #expect(problem.step == .registration)
        #expect(problem.detail == "Meta AI ended the registration and gave no reason.")
        setup.registrationChanged(isRegistered: true)
        #expect(setup.problem?.detail == nil)
    }

    @Test func theErrorOfTheToolkitSaysMoreThanTheSilence() {
        var setup = CameraSetup(isOn: true)
        setup.registrationChanged(isRegistered: false, isRunning: true)
        setup.stepFailed(error: "unauthorized")
        setup.registrationChanged(isRegistered: false)
        #expect(setup.problem == CameraProblem(step: .registration, detail: "unauthorized"))
        setup.stepStarted()
        #expect(setup.problem == CameraProblem(step: .registration))
    }

    @Test func theErrorOfAStepGoesAwayWhenTheCameraIsAllowed() {
        var setup = registered()
        setup.stepFailed(error: "requestTimeout")
        setup.checkFailed(setup.beginCheck(), error: "noDevice")
        #expect(setup.problem == CameraProblem(step: .permission, detail: "requestTimeout"))
        setup.checkAnswered(setup.beginCheck(), isAllowed: true)
        setup.permissionRefused()
        #expect(setup.problem == CameraProblem(step: .permission))
    }
}
