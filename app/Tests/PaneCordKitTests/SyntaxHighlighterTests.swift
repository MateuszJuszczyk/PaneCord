import Testing
@testable import PaneCordKit

struct SyntaxHighlighterTests {
    private func kinds(_ code: String, _ lang: String) -> [(SyntaxHighlighter.Kind, String)] {
        SyntaxHighlighter.spans(code, language: lang).map { ($0.kind, $0.text) }
    }
    private func has(_ code: String, _ lang: String, _ kind: SyntaxHighlighter.Kind, _ text: String) -> Bool {
        SyntaxHighlighter.spans(code, language: lang).contains { $0.kind == kind && $0.text == text }
    }

    @Test func everyLanguageRoundTripsTheExactText() {
        let sample = "let x = 1 // c\n\"str\\\" /* a */ 'q' `t` \"\"\"tri\nple\"\"\" #fff $v ${w} @attr <a href=\"x\">&amp;</a> -- sql\n+add\n-del\n@@ h @@ 0x1F 3.14 'life fn 日本語 é"
        for lang in ["swift", "rust", "js", "ts", "py", "json", "sh", "bash", "c", "cpp", "go", "java", "kotlin", "kt", "css", "html", "sql", "yaml", "yml", "diff"] {
            let joined = SyntaxHighlighter.spans(sample, language: lang).map(\.text).joined()
            #expect(joined == sample, "\(lang) must not alter the text")
        }
    }

    @Test func classifiesTheCommonTokens() {
        #expect(has("let x = 42", "swift", .keyword, "let"))
        #expect(has("let x = 42", "swift", .number, "42"))
        #expect(has("// note\nfoo", "swift", .comment, "// note"))
        #expect(has("let s = \"a\\\"b\"", "swift", .string, "\"a\\\"b\""))
        #expect(has("struct Foo {}", "swift", .type, "Foo"))
        #expect(has("def f(): pass  # hi", "python", .comment, "# hi"))
        #expect(has("echo $HOME", "bash", .meta, "$HOME"))
        #expect(has("SELECT id FROM t", "sql", .keyword, "SELECT"))
        #expect(has("{\"a\": true}", "json", .meta, "\"a\""))
        #expect(has("{\"a\": true}", "json", .keyword, "true"))
        #expect(has("name: x\nok: true", "yaml", .meta, "name"))
        #expect(has("a { color: #ff0000; }", "css", .number, "#ff0000"))
        #expect(has("<div class=\"a\">", "html", .keyword, "<div"))
        #expect(has("<div class=\"a\">", "html", .string, "\"a\""))
    }

    @Test func aliasesAndCaseAreHandled() {
        #expect(has("fn main() {}", "RS", .keyword, "fn"))
        #expect(has("const a = 1", "tsx", .keyword, "const"))
        #expect(has("select 1", "SQL", .keyword, "select"))
    }

    @Test func diffLinesAreColouredWholesale() {
        let spans = kinds("@@ -1 +1 @@\n-old\n+new\n ctx", "diff")
        #expect(spans.contains { $0.0 == .removed && $0.1 == "-old\n" })
        #expect(spans.contains { $0.0 == .added && $0.1 == "+new\n" })
        #expect(spans.contains { $0.0 == .keyword })
    }

    @Test func rustLifetimesAreNotStrings() {
        #expect(!has("fn f<'a>(x: &'a str) {}", "rust", .string, "'a>(x: &'a str) {}"))
        #expect(has("let c = 'x';", "rust", .string, "'x'"))
    }

    @Test func unterminatedConstructsStayWithinTheInput() {
        for code in ["/* never closed", "\"no end", "\"\"\"open", "<!-- x", "<a href=\"x"] {
            for lang in ["swift", "html", "python", "css"] {
                #expect(SyntaxHighlighter.spans(code, language: lang).map(\.text).joined() == code)
            }
        }
    }

    @Test func unknownLanguagesAndHugeInputStayPlain() {
        #expect(kinds("let x", "brainfuck").count == 1)
        #expect(kinds("let x", "").first?.0 == .plain)
        let huge = String(repeating: "let x = 1\n", count: 3_000)
        #expect(huge.count > SyntaxHighlighter.maximumCharacters)
        #expect(SyntaxHighlighter.spans(huge, language: "swift") == [.init(kind: .plain, text: huge)])
        #expect(SyntaxHighlighter.spans("", language: "swift").isEmpty)
    }

    @Test func attributedTextKeepsTheCharacters() {
        let code = "let x = \"a\" // c"
        #expect(String(SyntaxHighlighter.attributed(code, language: "swift").characters) == code)
        #expect(String(SyntaxHighlighter.attributed(code, language: "swift").characters) == code) // cached path
    }
}
