// What the scanner has to know of a language, as a table. A language that a table can't do
// decently isn't here, and its files stay plain: Markdown, Perl and Groovy for example.
import Foundation

struct CodeLanguage {
    struct Comment {
        let start: [UInt8]
        // nil: it runs to the end of the line.
        let end: [UInt8]?
        var isNested = false
        // Only after a space or at the start of a line, as "#" in a shell.
        var afterSpace = false
        var startsLine = false
        // #[ starts an attribute in PHP, and #{ is code in a Ruby string.
        var notBefore: UInt8?
    }

    struct Quote {
        let start: [UInt8]
        let end: [UInt8]
        var escape: UInt8? = UInt8(ascii: "\\")
        var manyLines = false
        // What starts code inside the string, such as "${".
        var inside: [UInt8]?
        // Two of its ends in a row are one in the text.
        var isDoubled = false
        // The apostrophe of "don't" in JSX starts no string.
        var notAfterWord = false
        // One character, as 'a' in Rust.
        var isCharacter = false
    }

    enum Form {
        case code, yaml, markup
    }

    var form = Form.code
    var comments: [Comment] = []
    // The longest start first.
    var strings: [Quote] = [] {
        didSet { note(strings.map(\.start)) }
    }
    var keywords: Set<String> = []
    // Words that are a keyword only before a name, a string or a bracket.
    var names: Set<String> = []
    var types: Set<String> = []
    var hasCapitalTypes = false
    // A word that starts with one of these is a keyword, such as #if and @media.
    var sigils: [UInt8] = []
    // What a word can hold besides letters, digits, "_" and "$".
    var inWords: [UInt8] = []
    var ignoresCase = false
    var isShell = false
    var hasRegex = false
    // JSX has text between its tags.
    var hasTags = false
    var hasQuotedKeys = false
    var hasQuotesInNumbers = false
    var heredoc: [UInt8]?
    // PHP sits between these.
    var codeStart: [UInt8]?
    var codeEnd: [UInt8]?
    // The bytes that can start a comment, a string, a heredoc or a regular expression.
    private(set) var starts = [Bool](repeating: false, count: 256)

    func scan(_ bytes: [UInt8]) -> [CodeMark] {
        switch form {
        case .code:
            var scanner = CodeScanner(self, bytes)
            return scanner.run()
        case .yaml: return YAMLScanner.scan(bytes)
        case .markup: return MarkupScanner.scan(bytes)
        }
    }

    private mutating func note(_ texts: [[UInt8]]) {
        for text in texts { starts[Int(text[0])] = true }
    }

    private init(
        _ comments: [Comment], _ strings: [Quote], _ keywords: String = "", names: String = "",
        types: String = "", capitals: Bool = false, sigils: String = "",
        _ more: (inout CodeLanguage) -> Void = { _ in }
    ) {
        func words(_ text: String) -> Set<String> {
            Set(text.split(separator: " ").map(String.init))
        }
        self.comments = comments
        self.strings = strings
        self.keywords = words(keywords)
        self.names = words(names)
        self.types = words(types)
        hasCapitalTypes = capitals
        self.sigils = Array(sigils.utf8)
        more(&self)
        note(comments.map(\.start) + self.strings.map(\.start))
        note([heredoc, codeEnd].compactMap { $0 } + (hasRegex ? [Array("/".utf8)] : []))
    }
}

// MARK: - The language of a file

extension CodeLanguage {
    // start: the first bytes, for a script with no ending in its name.
    static func of(_ path: String, start: Data) -> CodeLanguage? {
        let name = (path.split(separator: "/").last ?? "").lowercased()
        if let whole = byName[name] { return whole }
        if let dot = name.lastIndex(of: "."), dot > name.startIndex {
            return byEnding[String(name[name.index(after: dot)...])]
        }
        let line = String(decoding: start.prefix { $0 != .newline }, as: UTF8.self)
        guard line.hasPrefix("#!") else { return nil }
        let runner = line.split { " /".contains($0) }.last { !$0.hasPrefix("-") } ?? ""
        if runner.hasPrefix("python") { return python }
        return switch runner {
        case "sh", "bash", "zsh", "dash", "ksh": shell
        case "node", "deno", "bun": javaScript
        case "ruby": ruby
        case "php": php
        default: nil
        }
    }

    private static let byName: [String: CodeLanguage] = [
        "gemfile": ruby, "rakefile": ruby, "podfile": ruby, "fastfile": ruby, "brewfile": ruby,
        ".bashrc": shell, ".zshrc": shell, ".envrc": shell, "package.resolved": json,
        ".prettierrc": json, ".babelrc": json,
    ]

    private static let byEnding: [String: CodeLanguage] = {
        let all: [(String, CodeLanguage)] = [
            ("swift", swift), ("ts mts cts", javaScript), ("tsx js jsx mjs cjs", jsx),
            ("py pyi", python),
            ("go", go), ("rs", rust), ("java", java), ("kt kts", kotlin),
            ("c h cc cpp cxx hpp hh hxx m mm", c), ("cs", cSharp), ("php", php),
            ("rb rake gemspec podspec", ruby), ("sql", sql), ("sh bash zsh", shell),
            ("yml yaml", yaml), ("json jsonc json5 webmanifest xcstrings", json),
            ("html htm xml svg plist storyboard xib csproj xaml", markup),
            ("css", css(lines: false)), ("scss less", css(lines: true)),
            ("tf tfvars hcl", terraform),
        ]
        var byEnding: [String: CodeLanguage] = [:]
        for (endings, language) in all {
            for ending in endings.split(separator: " ") { byEnding[String(ending)] = language }
        }
        return byEnding
    }()
}

// MARK: - The tables

extension CodeLanguage.Comment {
    static func line(_ start: String, afterSpace: Bool = false, notBefore: UInt8? = nil) -> Self {
        Self(start: Array(start.utf8), end: nil, afterSpace: afterSpace, notBefore: notBefore)
    }

    static func block(_ start: String, _ end: String, isNested: Bool = false) -> Self {
        Self(start: Array(start.utf8), end: Array(end.utf8), isNested: isNested)
    }
}

extension CodeLanguage.Quote {
    // On one line, with "\" before what doesn't end it.
    static func line(_ start: String, _ end: String? = nil, inside: String? = nil) -> Self {
        Self(
            start: Array(start.utf8), end: Array((end ?? start).utf8),
            inside: inside.map { Array($0.utf8) })
    }

    static func lines(_ start: String, _ end: String? = nil, inside: String? = nil) -> Self {
        var quote = line(start, end, inside: inside)
        quote.manyLines = true
        return quote
    }

    // Nothing in it is special.
    static func raw(_ start: String, _ end: String? = nil, lines: Bool = true) -> Self {
        var quote = line(start, end)
        (quote.escape, quote.manyLines) = (nil, lines)
        return quote
    }

    func with(_ change: (inout Self) -> Void) -> Self {
        var quote = self
        change(&quote)
        return quote
    }
}

extension CodeLanguage {
    private static let slashes: [Comment] = [.line("//"), .block("/*", "*/")]
    private static let nested: [Comment] = [.line("//"), .block("/*", "*/", isNested: true)]

    private static let swift = CodeLanguage(
        nested,
        [
            .raw("#\"\"\"", "\"\"\"#"), .raw("##\"", "\"##", lines: false),
            .raw("#\"", "\"#", lines: false), .lines("\"\"\"", inside: "\\("),
            .line("\"", inside: "\\("),
        ],
        """
        as associatedtype async await break case catch class continue default defer deinit do \
        else enum extension fallthrough false fileprivate for func guard if import in init inout \
        internal is let mutating nil nonisolated operator package precedencegroup private \
        protocol public repeat rethrows return self static struct subscript super switch throw \
        throws true try typealias var weak where while
        """,
        names: """
            actor any borrowing consuming convenience didSet dynamic final get indirect isolated \
            lazy nonmutating open optional override required sending set some unowned willSet
            """, types: "Self", capitals: true, sigils: "@#")

    private static let javaScript = CodeLanguage(
        slashes,
        [
            .lines("`", inside: "${"), .line("\""),
            Quote.line("'").with { $0.notAfterWord = true },
        ],
        """
        async await break case catch class const continue debugger default delete do else enum \
        export extends false finally for function if import in instanceof let new null return \
        super static switch this throw true try typeof undefined var void while with yield
        """,
        names: """
            abstract as asserts declare from get implements infer interface is keyof namespace of \
            override private protected public readonly satisfies set type unique
            """, types: "any bigint boolean never number object string symbol unknown",
        capitals: true, sigils: "@"
    ) { $0.hasRegex = true }

    private static let jsx: CodeLanguage = {
        var language = javaScript
        language.hasTags = true
        return language
    }()

    private static let python = CodeLanguage(
        [.line("#")], [.lines("\"\"\""), .lines("'''"), .line("\""), .line("'")],
        """
        and as assert async await break class continue def del elif else except False finally for \
        from global if import in is lambda None nonlocal not or pass raise return True try while \
        with yield
        """, names: "case match type",
        types: "bool bytes dict float frozenset int list object set str tuple", capitals: true,
        sigils: "@")

    private static let go = CodeLanguage(
        slashes, [.raw("`"), .line("\""), .line("'")],
        """
        break case chan const continue default defer else fallthrough false for func go goto if \
        import interface iota map nil package range return select struct switch true type var
        """,
        types: """
            any bool byte complex128 complex64 error float32 float64 int int16 int32 int64 int8 \
            rune string uint uint16 uint32 uint64 uint8 uintptr
            """)

    private static let rust = CodeLanguage(
        nested,
        [
            .raw("r##\"", "\"##"), .raw("r#\"", "\"#"), .raw("r\"", "\""), .lines("\""),
            Quote.line("'").with { $0.isCharacter = true },
        ],
        """
        as async await break const continue crate dyn else enum extern false fn for if impl in \
        let loop match mod move mut pub ref return self static struct super trait true type \
        unsafe use where while
        """, names: "macro_rules union",
        types: """
            Self bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize
            """, capitals: true)

    private static let java = CodeLanguage(
        slashes, [.lines("\"\"\""), .line("\""), .line("'")],
        """
        abstract assert break case catch class const continue default do else enum extends false \
        final finally for if implements import instanceof interface native new null package \
        private protected public return static super switch synchronized this throw throws \
        transient true try void volatile while
        """, names: "non-sealed permits record sealed var yield",
        types: "boolean byte char double float int long short", capitals: true, sigils: "@")

    private static let kotlin = CodeLanguage(
        nested,
        [
            Quote.lines("\"\"\"", inside: "${").with { $0.escape = nil },
            .line("\"", inside: "${"), .line("'"),
        ],
        """
        as break catch class constructor continue do else false for fun if import in interface is \
        null object package private protected public return super this throw true try typealias \
        val var when while
        """,
        names: """
            abstract actual annotation by companion const crossinline data enum expect external \
            final finally get infix init inline inner internal lateinit noinline open operator \
            out override reified sealed set suspend tailrec vararg where
            """, capitals: true, sigils: "@")

    // C, C++ and Objective-C.
    private static let c = CodeLanguage(
        slashes, [.raw("R\"(", ")\""), .line("\""), .line("'")],
        """
        auto break case catch class const constexpr const_cast continue co_await co_return \
        co_yield decltype default delete do dynamic_cast else enum explicit extern false for \
        friend goto if inline mutable namespace new nil noexcept nullptr operator private \
        protected public register reinterpret_cast restrict return self sizeof static \
        static_assert static_cast struct super switch template this throw true try typedef \
        typename union using virtual volatile while NULL YES NO
        """, names: "concept final override requires",
        types: """
            bool char double float int int16_t int32_t int64_t int8_t long short signed size_t \
            ssize_t uint16_t uint32_t uint64_t uint8_t unsigned void BOOL id
            """, sigils: "#@"
    ) { $0.hasQuotesInNumbers = true }

    // A capital is as often a method or a property here, so only the short types have a colour.
    private static let cSharp = CodeLanguage(
        slashes,
        ["$@\"", "@$\"", "@\""].map { start in
            Quote.raw(start, "\"").with { $0.isDoubled = true }
        } + [.raw("\"\"\""), .line("\""), .line("'")],
        """
        abstract as async await base break case catch checked class const continue default \
        delegate do else enum event explicit extern false finally fixed for foreach get init set \
        goto if implicit in interface internal is lock namespace new null operator out override \
        params private protected public readonly ref return sealed sizeof stackalloc static \
        struct switch this throw true try typeof unchecked unsafe using var virtual volatile \
        while
        """, names: "partial record required when where with yield",
        types: """
            bool byte char decimal double dynamic float int long nint nuint object sbyte short \
            string uint ulong ushort void
            """, sigils: "#")

    private static let php = CodeLanguage(
        slashes + [.line("#", notBefore: UInt8(ascii: "["))], [.lines("\""), .lines("'")],
        """
        abstract and as break case catch class clone const continue declare default do echo else \
        elseif empty enddeclare endfor endforeach endif endswitch endwhile enum exit extends \
        false final finally fn for foreach function global goto if implements include \
        include_once instanceof insteadof interface isset match namespace new null or print \
        private protected public readonly require require_once return static switch throw trait \
        true try unset use var while xor yield
        """, types: "array bool callable float int iterable mixed never object self string void",
        capitals: true
    ) {
        $0.heredoc = Array("<<<".utf8)
        ($0.codeStart, $0.codeEnd) = (Array("<?".utf8), Array("?>".utf8))
    }

    private static let ruby = CodeLanguage(
        [
            .line("#", notBefore: UInt8(ascii: "{")),
            Comment(start: Array("=begin".utf8), end: Array("\n=end".utf8), startsLine: true),
        ], [.line("\"", inside: "#{"), .line("'"), .line("`")],
        """
        alias and begin break case class def defined? do else elsif end ensure false for if in \
        module next nil not or private protected public redo require require_relative rescue \
        retry return self super then true undef unless until when while yield attr_accessor \
        attr_reader attr_writer
        """, names: "extend include prepend raise", capitals: true
    ) {
        $0.hasRegex = true
        $0.heredoc = Array("<<".utf8)
    }

    private static let sql = CodeLanguage(
        [.line("--"), .block("/*", "*/")],
        [Quote.raw("'").with { $0.isDoubled = true }, .raw("\"", lines: false)],
        """
        add all alter and as asc begin between by cascade case cast check coalesce column commit \
        constraint create cross database default delete desc distinct drop else end except exists \
        explain false for foreign from full function grant group having if in index inner insert \
        intersect into is join key left like limit materialized not null of offset on or order \
        outer over partition primary procedure references replace return language returning \
        returns revoke right rollback select set table then to transaction trigger true truncate \
        union unique update using values view when where with
        """,
        types: """
            bigint bigserial boolean bytea char date decimal double float int integer json jsonb \
            numeric real serial smallint text time timestamp timestamptz uuid varchar
            """
    ) { $0.ignoresCase = true }

    private static let shell = CodeLanguage(
        [.line("#", afterSpace: true)],
        [.lines("$'", "'"), .lines("\"", inside: "$("), .raw("'")],
        """
        break case continue declare do done elif else esac eval exec exit export fi for function \
        if in local readonly return set shift source then trap unset until while
        """
    ) {
        $0.isShell = true
        $0.inWords = Array("-".utf8)
        $0.heredoc = Array("<<".utf8)
    }

    private static let json = CodeLanguage(slashes, [.line("\"")], "false null true") {
        $0.hasQuotedKeys = true
    }

    // Lines: SCSS and Less have comments to the end of a line.
    private static func css(lines: Bool) -> CodeLanguage {
        CodeLanguage(
            lines ? slashes : [.block("/*", "*/")], [.line("\""), .line("'")], sigils: "@"
        ) { $0.inWords = Array("-%".utf8) }
    }

    private static let terraform = CodeLanguage(
        [.line("#")] + slashes, [.line("\"", inside: "${")], "false for if in null true",
        names: """
            backend check data dynamic import lifecycle locals module moved output provider \
            provisioner removed resource terraform variable
            """, types: "any bool list map number object set string tuple"
    ) {
        $0.heredoc = Array("<<".utf8)
        $0.inWords = Array("-".utf8)
    }

    private static let yaml = CodeLanguage([], []) { $0.form = .yaml }
    private static let markup = CodeLanguage([], []) { $0.form = .markup }
}
