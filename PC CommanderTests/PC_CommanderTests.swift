//
//  PC_CommanderTests.swift
//  PC CommanderTests
//

import Testing
@testable import PC_Commander

struct PC_CommanderTests {

    @Test(arguments: [
        ("100.64.0.5", "http://100.64.0.5:8765"),
        ("100.64.0.5:9000", "http://100.64.0.5:9000"),
        ("http://100.64.0.5", "http://100.64.0.5:8765"),
        ("https://pc.example.ts.net", "https://pc.example.ts.net"),
        ("https://pc.example.ts.net/", "https://pc.example.ts.net/"),
        ("https://pc.example.ts.net:443", "https://pc.example.ts.net:443"),
        ("https://pc.example.ts.net:8443", "https://pc.example.ts.net:8443"),
        ("https://100.64.0.5", "http://100.64.0.5:8765"),
        ("https://100.64.0.5:443", "http://100.64.0.5:8765"),
        ("https://100.64.0.5:9000", "http://100.64.0.5:9000"),
    ])
    func baseURL(input: String, expected: String) {
        #expect(PCClient.makeBaseURL(from: input)?.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://pc.example.ts.net"])
    func rejectsBadAddress(input: String) {
        #expect(PCClient.makeBaseURL(from: input) == nil)
    }

}
