import Testing
@testable import ParloKit

@Suite struct SpeechTextTests {
    @Test func dropsMarkersAndKeepsText() {
        let markdown = """
        # Weekend Plan

        - **Saturday**: visit [West Lake](https://example.com)
        - *Sunday*: try `longjing` tea

        > Bring an umbrella.
        """
        #expect(SpeechText.plain(fromMarkdown: markdown) == """
        Weekend Plan

        Saturday: visit West Lake
        Sunday: try longjing tea

        Bring an umbrella.
        """)
    }

    @Test func skipsCodeBlocksImagesAndRules() {
        let markdown = """
        Here is the code:
        ```swift
        print("hi")
        ```
        ![chart](chart.png)
        ---
        Done.
        """
        #expect(SpeechText.plain(fromMarkdown: markdown) == "Here is the code:\n\nDone.")
    }

    @Test func readsTablesAsLists() {
        let markdown = """
        | City | Days |
        |------|:----:|
        | Hangzhou | 2 |
        """
        #expect(SpeechText.plain(fromMarkdown: markdown) == "City, Days\nHangzhou, 2")
    }

    @Test func leavesSnakeCaseAlone() {
        #expect(SpeechText.plain(fromMarkdown: "call get_current_time now") == "call get_current_time now")
    }
}
