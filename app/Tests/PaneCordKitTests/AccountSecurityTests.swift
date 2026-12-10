import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@Test func totpSecretsAreBase32AndGroupedForTyping() throws {
    // RFC 4648 vectors, without padding.
    #expect(TOTPSetup.base32(Array("foobar".utf8)) == "MZXW6YTBOI")
    #expect(TOTPSetup.base32(Array("fooba".utf8)) == "MZXW6YTB")
    let setup = try TOTPSetup.new()
    #expect(setup.secret.count == 16)
    #expect(try TOTPSetup.new().secret != setup.secret)
    #expect(TOTPSetup(secret: "ABCDEFGHIJ").grouped == "ABCD EFGH IJ")
    #expect(TOTPSetup(secret: "ABCD").uri(account: "a b") == "otpauth://totp/Discord:a%20b?secret=ABCD&issuer=Discord")
}

@Test func securityFormsOnlySubmitCompleteInput() {
    var form = SecurityForm()
    form.password = "old password"
    form.newPassword = "a new password"
    form.repeatPassword = "a new passwor"
    #expect(!form.canSubmit(.password, mfa: false, accountName: "me"))
    form.repeatPassword = form.newPassword
    #expect(form.canSubmit(.password, mfa: false, accountName: "me"))
    #expect(!form.canSubmit(.password, mfa: true, accountName: "me"), "a two-factor account needs a code")
    form.code = "123 456"
    #expect(form.canSubmit(.password, mfa: true, accountName: "me"))

    form.email = "nobody"
    #expect(!form.canSubmit(.email, mfa: false, accountName: "me"))
    form.email = "someone@example.com"
    #expect(form.canSubmit(.email, mfa: false, accountName: "me"))

    #expect(!form.canSubmit(.deleteAccount, mfa: false, accountName: "me"), "deleting needs the username typed")
    form.confirmation = "me"
    #expect(form.canSubmit(.deleteAccount, mfa: false, accountName: "me"))
    form.code = ""
    #expect(!form.canSubmit(.disableTOTP, mfa: true, accountName: "me"))
}

@MainActor private func securityModel() async -> (AccountSecurityModel, MockDiscordClient) {
    let client = MockDiscordClient()
    let model = AccountSecurityModel(service: client)
    await model.refresh()
    return (model, client)
}

private func form(password: String = "password") -> SecurityForm {
    var form = SecurityForm()
    form.password = password
    form.newPassword = "a new password"
    form.repeatPassword = "a new password"
    form.email = " new@example.com "
    form.code = "123456"
    return form
}

@MainActor @Test func aRejectedWriteKeepsTheSheetOpenAndRotatesNothing() async {
    let (model, _) = await securityModel()
    var rotated: [String] = []
    model.tokenRotated = { rotated.append($0) }
    model.begin(.password)
    #expect(await model.submit(.password, form: form(password: "wrong")) == false)
    #expect(model.error == LocalizedString.string("security.error.rejected"))
    #expect(rotated.isEmpty)
    model.begin(.password)
    #expect(model.error == nil, "a new sheet starts clean")
}

@MainActor @Test func aPasswordChangeHandsOnTheRotatedToken() async {
    let (model, _) = await securityModel()
    var rotated: [String] = []
    model.tokenRotated = { rotated.append($0) }
    #expect(await model.submit(.password, form: form()))
    #expect(rotated == ["mock-rotated-session-token"])
    #expect(await model.submit(.email, form: form()))
    #expect(model.status?.email == "new@example.com")
}

@MainActor @Test func enablingTwoFactorKeepsTheSheetOpenForTheBackupCodes() async {
    let (model, _) = await securityModel()
    model.begin(.enableTOTP)
    #expect(model.totp != nil)
    #expect(await model.submit(.enableTOTP, form: form()) == false)
    #expect(model.error == nil)
    #expect(model.backupCodes.count == 10)
    #expect(model.mfaEnabled)
    #expect(await model.submit(.disableTOTP, form: form()))
    #expect(!model.mfaEnabled)
}

@MainActor @Test func backupCodesCanBeViewedAndReplaced() async {
    let (model, _) = await securityModel()
    model.begin(.backupCodes)
    #expect(await model.submit(.backupCodes, form: form()) == false)
    let first = model.backupCodes
    #expect(first.count == 10)
    await model.regenerateCodes(password: "password")
    #expect(model.backupCodes != first)
}

@MainActor @Test func removingTheAccountTellsTheSession() async {
    let (model, _) = await securityModel()
    var removed = false
    model.accountRemoved = { removed = true }
    #expect(await model.submit(.disableAccount, form: form(password: "wrong")) == false)
    #expect(!removed)
    #expect(await model.submit(.deleteAccount, form: form()))
    #expect(removed)
}

@MainActor @Test func aMissingServiceSaysSoInsteadOfSpinning() async {
    let model = AccountSecurityModel(service: nil)
    await model.refresh()
    #expect(model.load == .failed(LocalizedString.string("security.unavailable")))
    #expect(await model.submit(.password, form: form()) == false)
}
