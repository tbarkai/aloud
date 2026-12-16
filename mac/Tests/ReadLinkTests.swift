import Foundation
import Testing
@testable import AloudCore

private func link(_ string: String) -> ReadLink? {
    ReadLink(URL(string: string)!)
}

// The Claude mod percent-encodes the text, so an `&` in it must not end it.
@Test func encodedTextIsReadAsSent() {
    #expect(link("aloud://read?reader=shown&text=Tom%20%26%20Jerry.%20Next.")?.text == "Tom & Jerry. Next.")
}

@Test(arguments: [
    ("aloud://read?text=Hi&reader=shown", true),
    ("aloud://read?text=Hi&reader=hidden", false),
    ("aloud://read?text=Hi", nil),
    ("aloud://read?text=Hi&reader=minimized", nil),
] as [(String, Bool?)])
func readerParameterChoosesTheWindowOrLeavesItToTheSetting(url: String, showReader: Bool?) {
    #expect(link(url)?.showReader == showReader)
}

@Test(arguments: [
    "aloud://read",
    "aloud://read?text=",
    "aloud://read?text=%20%0A",
])
func linkWithNothingToReadIsRefused(url: String) {
    #expect(link(url) == nil)
}

@Test func linkForAnythingButReadIsRefused() {
    #expect(link("aloud://open?text=Hi") == nil)
}
