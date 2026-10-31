import Foundation

enum TranscriptTextCoreTests {
    static func run() {
        testJSONTranscriptParsing()
        testNonTranscriptJSONFallsBackToUTF8()
        testInvalidTranscriptResponses()
        testHighConfidenceHallucinationsAreSuppressed()
        testPossibleRealSpeechIsPreserved()
        testPostProcessedTranscriptSanitization()
        testHardLineBreaksAreRejoined()
        testUnicodeHyphensAreNormalized()
        testModeSpecificSanitization()
        testInstructionExecutionGuard()
        testHTTPErrorMessages()
    }

    private static func testHTTPErrorMessages() {
        let host = "api.example.com"
        let blocked = TranscriptionHTTPErrorMessage.message(
            status: 403,
            host: host,
            responseBody: #"{"error":{"message":"Access denied. Please check your network settings."}}"#
        )
        TestSupport.expect(blocked.contains("VPN"), "Network block should point at the VPN: \(blocked)")

        let challenge = TranscriptionHTTPErrorMessage.message(
            status: 403,
            host: host,
            responseBody: "<html><title>Attention Required! | Cloudflare</title></html>"
        )
        TestSupport.expect(challenge.contains("VPN"), "Cloudflare challenge should point at the VPN: \(challenge)")

        let scope = TranscriptionHTTPErrorMessage.message(
            status: 403,
            host: host,
            responseBody: #"{"error":{"message":"Synthetic permission error."}}"#
        )
        TestSupport.expect(scope.contains("scopes"), "Other 403s should still blame the key: \(scope)")

        // The toast truncates at 90 characters.
        for status in [400, 401, 403, 404, 413, 429, 500, 418] {
            let message = TranscriptionHTTPErrorMessage.message(status: status, host: "api.groq.com")
            TestSupport.expect(message.count <= 90, "HTTP \(status) message too long for the toast: \(message)")
        }
        TestSupport.expect(blocked.replacingOccurrences(of: host, with: "api.groq.com").count <= 90,
                           "VPN message too long for the toast")
    }

    private static func testJSONTranscriptParsing() {
        let data = jsonData(["text": "Synthetic transcript."])
        TestSupport.expectEqual(
            try? TranscriptionResponseParser.parse(data),
            "Synthetic transcript."
        )

        let emptyData = jsonData(["text": ""])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(emptyData), "")
    }

    private static func testNonTranscriptJSONFallsBackToUTF8() {
        let data = Data("{\n  \"synthetic\": \"fallback\"\n}".utf8)
        TestSupport.expectEqual(
            try? TranscriptionResponseParser.parse(data),
            "{   \"synthetic\": \"fallback\" }"
        )
    }

    private static func testInvalidTranscriptResponses() {
        expectInvalidResponse(Data())
        expectInvalidResponse(Data(" \n\t ".utf8))
        expectInvalidResponse(Data("{malformed synthetic JSON".utf8))
        expectInvalidResponse(Data([0xFF, 0xFE]))
    }

    private static func testHighConfidenceHallucinationsAreSuppressed() {
        let atThreshold = jsonData([
            "text": "Thank you.",
            "segments": [["no_speech_prob": 0.1]]
        ])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(atThreshold), "")

        let normalizedPhrase = jsonData([
            "text": "  THANK YOU FOR WATCHING!!!  ",
            "segments": [["no_speech_prob": 0.9]]
        ])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(normalizedPhrase), "")
    }

    private static func testPossibleRealSpeechIsPreserved() {
        let lowProbability = jsonData([
            "text": "Thank you.",
            "segments": [["no_speech_prob": 0.099]]
        ])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(lowProbability), "Thank you.")

        let missingMetadata = jsonData(["text": "Thank you."])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(missingMetadata), "Thank you.")

        let missingProbability = jsonData([
            "text": "Thank you.",
            "segments": [["synthetic": true]]
        ])
        TestSupport.expectEqual(try? TranscriptionResponseParser.parse(missingProbability), "Thank you.")

        let unrelatedSpeech = jsonData([
            "text": "Synthetic project update.",
            "segments": [["no_speech_prob": 0.95]]
        ])
        TestSupport.expectEqual(
            try? TranscriptionResponseParser.parse(unrelatedSpeech),
            "Synthetic project update."
        )
    }

    private static func testPostProcessedTranscriptSanitization() {
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.postProcessedTranscript("  \"Synthetic output.\" \n"),
            "Synthetic output."
        )
        TestSupport.expectEqual(TranscriptOutputSanitizer.postProcessedTranscript("EMPTY"), "")
        TestSupport.expectEqual(TranscriptOutputSanitizer.postProcessedTranscript("\"EMPTY\""), "")
        TestSupport.expectEqual(TranscriptOutputSanitizer.postProcessedTranscript("empty"), "empty")
        TestSupport.expectEqual(TranscriptOutputSanitizer.postProcessedTranscript("  \n "), "")
    }

    /// A sentence per line inside a paragraph is rejoined; the blank line
    /// between paragraphs and the plain line breaks of a list are kept.
    private static func testHardLineBreaksAreRejoined() {
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.postProcessedTranscript(
                "Première phrase.  \nDeuxième phrase.  \nTroisième ?\n\nNouvelle idée.  \nSuite. "
            ),
            "Première phrase. Deuxième phrase. Troisième ?\n\nNouvelle idée. Suite."
        )
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.postProcessedTranscript(
                "Il faut acheter :\n- une fourchette\n- un couteau"
            ),
            "Il faut acheter :\n- une fourchette\n- un couteau"
        )
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.postProcessedTranscript("Fin du paragraphe.  \n\nSuivant."),
            "Fin du paragraphe.\n\nSuivant."
        )
    }

    /// Unicode hyphens become the typed hyphen; real dashes stay.
    private static func testUnicodeHyphensAreNormalized() {
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.postProcessedTranscript(
                "Peut\u{2011}être, c'est\u{2010}à\u{2011}dire – une pause — puis la suite."
            ),
            "Peut-être, c'est-à-dire – une pause — puis la suite."
        )
    }

    private static func testModeSpecificSanitization() {
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.verbatimTranslation("  \"EMPTY\"  "),
            "EMPTY"
        )
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.verbatimTranslation(" \"Literal synthetic text.\" "),
            "Literal synthetic text."
        )
        TestSupport.expectEqual(
            TranscriptOutputSanitizer.commandModeTranscript("  \"Keep command quotes\" \n"),
            "\"Keep command quotes\""
        )
    }

    private static func testInstructionExecutionGuard() {
        TestSupport.expect(
            TranscriptOutputSanitizer.appearsToHaveExecutedInstruction(
                rawTranscript: "Write an email asking Alex for the synthetic report.",
                cleanedTranscript: "Sure, here's a draft: Hello Alex, please send the report.",
                outputLanguage: ""
            ),
            "Assistant-style execution should be rejected"
        )
        TestSupport.expect(
            TranscriptOutputSanitizer.appearsToHaveExecutedInstruction(
                rawTranscript: "Write a haiku about synthetic rain.",
                cleanedTranscript: "Soft drizzle taps windows.",
                outputLanguage: ""
            ),
            "Low-overlap instruction execution should be rejected"
        )
        TestSupport.expect(
            !TranscriptOutputSanitizer.appearsToHaveExecutedInstruction(
                rawTranscript: "Write an email asking Alex for the synthetic report.",
                cleanedTranscript: "Write an email asking Alex for the synthetic report.",
                outputLanguage: ""
            ),
            "Faithful cleanup should preserve instruction wording"
        )
        TestSupport.expect(
            !TranscriptOutputSanitizer.appearsToHaveExecutedInstruction(
                rawTranscript: "The synthetic launch is Friday.",
                cleanedTranscript: "Sure, the synthetic launch is Friday.",
                outputLanguage: ""
            ),
            "Ordinary speech without an instruction marker should not trigger the guard"
        )
        TestSupport.expect(
            !TranscriptOutputSanitizer.appearsToHaveExecutedInstruction(
                rawTranscript: "Translate the synthetic update.",
                cleanedTranscript: "Aggiornamento sintetico.",
                outputLanguage: "Italian"
            ),
            "Explicit translation output should bypass the instruction guard"
        )
    }

    private static func jsonData(_ object: [String: Any]) -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            fatalError("Synthetic JSON fixture should be serializable")
        }
        return data
    }

    private static func expectInvalidResponse(
        _ data: Data,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        do {
            _ = try TranscriptionResponseParser.parse(data)
            TestSupport.expect(false, "Expected invalid response error", file: file, line: line)
        } catch let error as TranscriptionResponseParsingError {
            TestSupport.expectEqual(error, .invalidResponse, file: file, line: line)
        } catch {
            TestSupport.expect(
                false,
                "Expected TranscriptionResponseParsingError, got \(error)",
                file: file,
                line: line
            )
        }
    }
}
