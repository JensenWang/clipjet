import CryptoKit
import Foundation

/// Classifies captured clipboard payloads, parses color notations, computes deterministic
/// content hashes for O(1) deduplication, and produces compact preview snippets.
public enum ContentClassifier {
    private static let urlPrefixes = ["http://", "https://", "ftp://", "mailto:", "file://"]

    // Weighted code-syntax indicators; prose rarely accumulates multiple structural hits.
    private static let strongCodeMarkers: [(pattern: String, weight: Int)] = [
        ("func ", 3),
        ("struct ", 2),
        ("protocol ", 2),
        ("extension ", 2),
        ("guard let ", 3),
        ("if let ", 2),
        ("async func", 3),
        ("async function", 3),
        ("export default", 3),
        ("export function", 3),
        ("export const", 3),
        ("console.log(", 3),
        ("println!(", 3),
        ("fmt.print", 3),
        ("printf(", 3),
        ("import foundation", 3),
        ("import swiftui", 3),
        ("import appkit", 3),
        ("import {", 3),
        ("module.exports", 3),
        ("package main", 3),
        ("def ", 2),
        ("fn ", 2),
        ("impl ", 2),
        ("const ", 2),
        ("let ", 2),
        ("var ", 2),
        ("=>", 2),
        ("->", 2),
        ("::", 2),
        ("===", 2),
        ("!==", 2),
        ("&&", 1),
        ("||", 1),
        ("```", 3),
        ("sudo ", 2),
        ("curl -", 3),
        ("git ", 2),
        ("docker ", 2),
        ("swift build", 3),
        ("swift test", 3),
        ("npm run", 3),
        ("public class ", 3),
        ("public enum ", 3),
        ("public interface ", 3),
        ("public static ", 3),
        ("private static ", 3),
        ("data class ", 3),
        ("sealed class ", 3),
        ("override fun ", 3),
        ("override func ", 3),
        ("system.out.print", 3)
    ]

    private static let sqlRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\b(select\s+.+\s+from|insert\s+into\s+\S+|update\s+\S+\s+set\s+|delete\s+from\s+\S+|create\s+(table|index|view|database)\s+|alter\s+table\s+|drop\s+(table|index|view)\s+|with\s+\w+\s+as\s*\()"#,
        options: [.dotMatchesLineSeparators]
    )

    private static let xmlTagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?s)^\s*(<\?xml|<!doctype\s|<([a-zA-Z][\w:-]*)(\s[^>]*)?>.*?</\2>\s*$|<([a-zA-Z][\w:-]*)(\s[^>]*)?/>\s*$)"#,
        options: [.caseInsensitive]
    )

    private static let assignmentRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:public|private|internal|fileprivate|static|final|export|async|const|let|var|val)?\s*[a-zA-Z_][\w]*\s*(?::\s*[\w<>\[\],\s?]+)?\s*=\s*[^=]"#,
        options: []
    )

    private static let colorFunctionRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)^(rgba?|hsla?)\(\s*([^)]+?)\s*\)$"#,
        options: []
    )

    // Matches Markdown table divider rows like `| --- | :---: | ---: |`.
    private static let markdownTableSeparatorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)+\|?\s*$"#,
        options: []
    )

    private static let markdownHeadingRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^#{1,6}\s+\S"#,
        options: []
    )

    private static let markdownTaskRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*[-*+]\s+\[[ xX]\]\s+\S"#,
        options: []
    )

    private static let markdownLinkRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[[^\]\n]+\]\((?:https?://|/)[^)\s]+\)"#,
        options: []
    )

    // Matches semantic HTML formatting/structure tags, ignoring Electron/Chromium plain-text wrapper tags (span/div/pre/meta/style).
    private static let meaningfulHTMLTagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)<(?:b|strong|i|em|u|s|del|strike|img|table|thead|tbody|tr|td|th|h[1-6]|ul|ol|li|blockquote|sup|sub|mark)\b|<a\b[^>]*\bhref\s*="#,
        options: []
    )

    // Common CLI binaries that indicate a shell command when paired with flags, paths, subcommands, or chaining.
    private static let shellLeadingCommands: Set<String> = [
        "cp", "mv", "rm", "ls", "cd", "cat", "head", "tail", "echo", "printf",
        "export", "source", "chmod", "chown", "mkdir", "rmdir", "touch", "ln",
        "find", "grep", "rg", "ag", "sed", "awk", "cut", "sort", "uniq", "xargs", "jq",
        "open", "which", "ps", "pgrep", "pkill", "kill", "killall", "lsof", "netstat",
        "ping", "dig", "ssh", "scp", "rsync", "tar", "unzip", "zip",
        "curl", "wget", "sudo", "brew", "pip", "pip3", "python", "python3",
        "node", "npm", "pnpm", "yarn", "npx", "deno", "bun", "cargo", "rustc",
        "javac", "mvnd", "mvn", "gradle", "swift", "swiftc", "xcode-select",
        "codesign", "tccutil", "defaults", "launchctl", "osascript",
        "sqlite3", "psql", "mysql", "redis-cli", "kubectl", "helm", "terraform",
        "docker", "docker-compose", "git", "gh", "env",
        "powershell", "powershell.exe", "pwsh", "cmd.exe", "bash", "zsh", "sh"
    ]

    // Subcommand-heavy dev CLIs that strongly signal shell syntax even without flags or absolute paths.
    private static let shellStrongSubcommandCLIs: Set<String> = [
        "git", "docker", "docker-compose", "kubectl", "helm", "terraform",
        "brew", "npm", "pnpm", "yarn", "npx", "cargo", "mvnd", "mvn",
        "swift", "swiftc", "codesign", "tccutil", "defaults", "launchctl", "osascript",
        "ssh", "scp", "rsync", "curl", "wget", "sqlite3", "psql", "mysql"
    ]

    private static let shellFlagOrPathRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:\s--?[a-zA-Z][\w-]*|(?:\s|^)(?:/[a-zA-Z0-9._-]+)+|(?:\s|^)(?:~/|\./|\.\./)\S+|\s&&\s|\s\|\|\s|\s\|\s|\s2>&1|>/dev/null|\$\()"#,
        options: []
    )

    // Matches Java/Kotlin/Swift/JS constructor, method, or enum-constant invocation headers such as `IOTDA_CONFIG_GROUP(` or `new HttpRequest(`.
    private static let invocationHeaderRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:(?:public|private|protected|internal|static|final|override|return|await|throw|yield|val|var|let|const)\s+)*(?:new\s+)?(?:[A-Za-z_][A-Za-z0-9_]*\.)*[A-Za-z_][A-Za-z0-9_]*(?:<[A-Za-z0-9_?,.\s]+>)?\("#,
        options: []
    )

    private static let screamingSnakeCallRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:(?:public|private|protected|static|final)\s+)?[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+\("#,
        options: []
    )

    private static let memberAccessRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*\b"#,
        options: []
    )

    private static let javaConstantMemberRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b[A-Z][a-zA-Z0-9]*\.[A-Z][A-Z0-9_]{2,}\b"#,
        options: []
    )

    private static let namedArgRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|[(,\n])\s*[a-zA-Z_][a-zA-Z0-9_]*\s*(?::|=)\s*[^\s=]"#,
        options: []
    )

    private static let chainedCallRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\)\s*\n?\s*\.[A-Za-z_][A-Za-z0-9_]*\("#,
        options: []
    )

    private static let nestedCallRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:[(,:\s=])[A-Za-z_][A-Za-z0-9_.]*\("#,
        options: []
    )

    private static let codeLiteralTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:\b(?:true|false|null|nil|undefined)\b|(?::|=|,|\()\s*\.[a-z][A-Za-z0-9_]*\b|(?::|=|,|\()\s*-?\d+(?:\.\d+)?[LlFfDd]?\s*(?:,|\)|$))"#,
        options: []
    )

    // Language-detection regexes compiled once to keep card rendering and classification fast.
    private static let fencedBlockHeaderRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^```([A-Za-z0-9_+-]*)[ \t]*$"#,
        options: []
    )

    private static let swiftImportRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*import\s+(?:Foundation|SwiftUI|AppKit|UIKit|Combine|CoreGraphics|XCTest|CoreData|SwiftData|Observation|OSLog|CryptoKit|UniformTypeIdentifiers|ImageIO)\b"#,
        options: []
    )

    private static let swiftKeywordRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:\bguard\s+(?:let|var)\b|\bfileprivate\b|@(?:MainActor|Published|State|Binding|ObservedObject|Environment|Observable|Sendable|escaping|objc|available)\b)"#,
        options: []
    )

    private static let swiftFuncRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bfunc\s+[a-zA-Z_]\w*\s*(?:<[^>]+>)?\([^)]*(?::\s*[^)]+\)|\)\s*(?:async\s+)?(?:throws\s+)?->)"#,
        options: []
    )

    private static let swiftTypeDeclRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:protocol|extension)\s+[A-Z]\w*|\b(?:struct|enum)\s+[A-Z]\w*\s*:\s*[A-Za-z0-9_.,\s]+\s*\{"#,
        options: []
    )

    private static let swiftIfLetRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bif\s+(?:let|var)\s+[a-zA-Z_]\w*\s*(?:=|,|\{)"#,
        options: []
    )

    private static let swiftTypeAnnotationRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #":\s*(?:String|Int|Double|Float|Bool|CGFloat|NSColor|NSImage|NSString|URL|Data|Date|UUID)\b"#,
        options: []
    )

    private static let swiftInitRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\binit\??\s*\([^)]*\)\s*(?:throws\s*)?\{"#,
        options: []
    )

    private static let swiftInterpolationRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\\\([^)\n]+\)"#,
        options: []
    )

    private static let javaTypeDeclRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:public|protected|private)\s+(?:abstract\s+|final\s+|static\s+)*(?:class|interface|enum|record)\s+[A-Z]\w*"#,
        options: []
    )

    private static let javaStaticMemberRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:public|private|protected)\s+static\s+(?:final\s+)?(?:void|[A-Z]\w*(?:<[^>]+>)?|int|long|boolean|double|float|byte|short|char)\s+"#,
        options: []
    )

    private static let javaPackageImportRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:package\s+[a-z][a-z0-9_]*(?:\.[a-z][a-z0-9_]*)+;|import\s+(?:static\s+)?[a-z][a-z0-9_]*(?:\.[a-zA-Z0-9_*]+)+;)"#,
        options: []
    )

    private static let javaSystemOutRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bSystem\.(?:out|err)\.print"#,
        options: []
    )

    private static let javaAnnotationRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"@(?:Override|Nullable|NonNull|NotNull|Deprecated|SuppressWarnings|Autowired|Service|Component|Repository|RestController|Controller|Bean|Configuration|Data|Builder|Getter|Setter|Slf4j|Test|FunctionalInterface|Transactional|Value)\b"#,
        options: []
    )

    private static let javaStdTypeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:ArrayList|HashMap|LinkedHashMap|ConcurrentHashMap|HashSet|Collectors|CompletableFuture|StringBuilder|RuntimeException|IllegalArgumentException|BigDecimal|LocalDateTime|TimeUnit|LinkedBlockingQueue|ThreadPoolExecutor)\b|\bthrows\s+[A-Z]\w*"#,
        options: []
    )

    private static let javaNewObjectRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bnew\s+(?!(?:Date|Map|Set|WeakMap|WeakSet|RegExp|Promise|Error|TypeError|URL|URLSearchParams|Array|Object|Function|FormData|Headers|Request|Response)\b)[A-Z]\w*\s*(?:<[^>]*>)?\("#,
        options: []
    )

    private static let rustMacroOrAttrRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:println!|eprintln!|format!|panic!|assert_eq!|assert!|vec!|macro_rules!|todo!|unimplemented!)|#!?\[(?:derive|allow|cfg|test|inline|must_use)"#,
        options: []
    )

    private static let rustStrongKeywordRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\blet\s+mut\s+\w+|\bpub\s+(?:fn|struct|enum|trait|mod|use|type|const)\b|\bimpl(?:<[^>]+>)?\s+[A-Z]\w*|(?m)^\s*use\s+[a-z_]\w*::"#,
        options: []
    )

    private static let rustFnRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bfn\s+[a-z_]\w*\s*(?:<[^>]+>)?\([^)]*\)\s*(?:->|\{)"#,
        options: []
    )

    private static let rustTypeTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"&mut\s+\w+|&str\b|&self\b|\b(?:usize|isize|u8|u16|u32|u64|i8|i16|i32|i64|f32|f64)\b|[A-Za-z_]\w*::[A-Za-z_]\w*"#,
        options: []
    )

    private static let goPackageOrImportRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:package\s+[a-z][a-z0-9_]*\s*$|import\s*\(\s*$|import\s+"[^"]+"\s*$)"#,
        options: []
    )

    private static let goStrongSyntaxRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bfunc\s*\([^)]+\)\s*[A-Za-z_]\w*\s*\(|\bfmt\.(?:Print|Println|Printf|Sprint|Sprintf|Errorf|Fprint)|\bif\s+err\s*!=\s*nil\b|\btype\s+[A-Za-z_]\w*\s+(?:struct|interface)\s*\{"#,
        options: []
    )

    private static let goFuncRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bfunc\s+[A-Za-z_]\w*\s*\([^):]*\)\s*(?:\([^)]+\)|[*\[\]A-Za-z0-9_.]+)?\s*\{"#,
        options: []
    )

    private static let goMiscRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #":=|\bdefer\s+[A-Za-z_]|\bgo\s+func\s*\(|\bmake\s*\(\s*(?:map\[|\[\]|chan\b)|\bchan\s+\w+"#,
        options: []
    )

    private static let pythonDefOrImportRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:(?:async\s+)?def\s+[a-zA-Z_]\w*\s*\([^)]*\)\s*(?:->\s*[^:\n]+)?\s*:|from\s+[a-zA-Z_][\w.]*\s+import\s+|if\s+__name__\s*==\s*["']__main__["']\s*:)"#,
        options: []
    )

    private static let pythonBlockRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:class\s+[A-Z]\w*(?:\([^)]*\))?\s*:|elif\s+.+:|except(?:\s+[A-Za-z_][\w.,\s()]*(?:\s+as\s+\w+)?)?\s*:|with\s+.+\s+as\s+[a-zA-Z_]\w*\s*:|for\s+[a-zA-Z_][\w,\s]*\s+in\s+.+:)"#,
        options: []
    )

    private static let pythonStdImportRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*import\s+(?:os|sys|re|json|math|time|datetime|pathlib|typing|dataclasses|collections|itertools|functools|asyncio|subprocess|logging|unittest|pytest|numpy|pandas|requests|torch|flask|fastapi)\b(?!.*;)"#,
        options: []
    )

    private static let pythonLiteralRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:None|True|False)\b|\blambda\s+[^:\n]+:"#,
        options: []
    )

    private static let jsConsoleOrModuleRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\bconsole\.(?:log|error|warn|info|debug|table)\s*\(|\bexport\s+(?:default|async\s+function|function|const|let|var|class)\b|\bmodule\.exports\b|(?m)^\s*import\s+(?:type\s+)?(?:\{[^}]+\}|[\w*]+(?:\s+as\s+\w+)?)\s+from\s+["']|\brequire\s*\(\s*["']"#,
        options: []
    )

    private static let jsFunctionRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\b(?:async\s+)?function\s*[a-zA-Z_$]?[\w$]*\s*\("#,
        options: []
    )

    private static let jsSyntaxRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:===|!==|\bundefined\b|\bconst\s+[a-zA-Z_$][\w$]*\s*(?::[^=]+)?=|\b(?:document|window|localStorage)\.\w+|\bprocess\.env\b|\bPromise\.\w+|\bfetch\s*\()"#,
        options: []
    )

    private static let jsTemplateInterpRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"`[^`]*\$\{[^}]+\}[^`]*`"#,
        options: []
    )

    private static let tsDeclRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:(?:export\s+)?type\s+[A-Z]\w*(?:<[^>]+>)?\s*=|import\s+type\s+|(?:export\s+)?interface\s+[A-Z]\w*(?:<[^>]+>)?\s*(?:extends\s+[\w,\s<>]+)?\s*\{)"#,
        options: []
    )

    private static let tsAnnotationRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:\b(?:const|let|var)\s+[a-zA-Z_$][\w$]*\s*:\s*(?:string|number|boolean|any|unknown|never|void|bigint|symbol|Record<|Array<|Promise<|Partial<|Required<|Readonly<|Pick<|Omit<)|(?:\(|,)\s*(?:readonly\s+)?[a-zA-Z_$][\w$]*\??\s*:\s*(?:string|number|boolean|any|unknown|never|void|Record<|Array<|Promise<)|\)\s*:\s*(?:Promise<|void|string|number|boolean|never|unknown|any)\s*(?:\{|=>)|\bas\s+(?:const|string|number|boolean|unknown|any)\b|\bkeyof\s+)"#,
        options: []
    )

    private static let shellControlFlowRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?m)^\s*(?:if\s+\[\[?\s+.+\]\]?;?\s*(?:then\b|$)|for\s+[a-zA-Z_]\w*\s+in\s+.+;\s*do\b|case\s+.+\s+in\b)"#,
        options: []
    )

    private static let yamlKeyLineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\s*)([A-Za-z0-9_.-]+|"[^"\n]+"|'[^'\n]+')\s*:(?:\s+(.*)|\s*)$"#,
        options: []
    )

    private static let yamlSequenceLineRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(\s*)-\s+(.*)$"#,
        options: []
    )

    private static let yamlScalarHintRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:true|false|null|~|-?\d+(?:\.\d+)?|\[.*\]|\{.*\}|"[^"]*"|'[^']*'|\S+/\S+|\d+\.\d+(?:\.\d+)?|[|>])$"#,
        options: [.caseInsensitive]
    )

    private static let jsExportFollowers: Set<String> = [
        "default", "const", "let", "var", "function", "async", "class", "interface", "type", "enum", "*", "{"
    ]

    private static let swiftOpenFollowers: Set<String> = [
        "class", "func", "var", "let", "override", "final", "static", "private", "public"
    ]

    /// Classifies a captured payload into a semantic type, preview string, optional color, and normalized text.
    /// - Parameter payload: Raw pasteboard or programmatic payload.
    /// - Returns: Tuple of semantic type, compact preview, parsed color (when `.color`), and normalized text.
    public static func classify(
        payload: CapturedPayload
    ) -> (type: ClipboardItemType, preview: String, color: ColorInfo?, normalizedText: String?) {
        let rawText = payload.plainText
        let trimmedText = rawText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasFiles = !payload.filePaths.isEmpty
        let hasImage = (payload.imageData?.isEmpty == false)
        let hasRich = (payload.rtfData?.isEmpty == false) || (payload.htmlData?.isEmpty == false)

        if let forced = payload.forcedType {
            return classifyForced(
                forced,
                rawText: rawText,
                trimmedText: trimmedText,
                payload: payload,
                hasFiles: hasFiles,
                hasImage: hasImage
            )
        }

        if hasFiles {
            let joined = payload.filePaths.joined(separator: "\n")
            return (.file, makePreview(from: filePreviewText(from: payload.filePaths)), nil, joined)
        }

        // Treat image-only payloads as images; keep rich/text payloads classified by text when present.
        if hasImage && trimmedText.isEmpty {
            let ext = payload.imageExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).uppercased()
            let label = ext.isEmpty ? "Image" : "\(ext) Image"
            return (.image, label, nil, nil)
        }

        if !trimmedText.isEmpty {
            if !trimmedText.contains("\n"), let color = parseColor(trimmedText) {
                return (.color, trimmedText, color, trimmedText)
            }
            if isURL(trimmedText) {
                return (.link, makePreview(from: trimmedText), nil, trimmedText)
            }
            if looksLikeMarkdownTable(trimmedText) || looksLikeCode(trimmedText) {
                return (.code, makePreview(from: rawText ?? trimmedText), nil, rawText ?? trimmedText)
            }
            if looksLikeMarkdown(trimmedText) {
                return (.text, makePreview(from: rawText ?? trimmedText), nil, rawText ?? trimmedText)
            }
            if isMeaningfulRichContent(payload: payload) {
                return (.richText, makePreview(from: rawText ?? trimmedText), nil, rawText ?? trimmedText)
            }
            return (.text, makePreview(from: rawText ?? trimmedText), nil, rawText ?? trimmedText)
        }

        if hasRich {
            let fallback = payload.rtfData?.isEmpty == false ? "Rich Text" : "HTML Content"
            return (.richText, fallback, nil, nil)
        }

        return (.text, "", nil, rawText)
    }

    /// Parses `#RGB`, `#RGBA`, `#RRGGBB`, `#RRGGBBAA`, `rgb(...)`, `rgba(...)`, `hsl(...)`, and `hsla(...)`.
    /// - Parameter raw: Candidate color string.
    /// - Returns: Normalized `ColorInfo` when valid; otherwise `nil`.
    public static func parseColor(_ raw: String) -> ColorInfo? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }

        if trimmed.hasPrefix("#") {
            return parseHexColor(trimmed)
        }

        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = colorFunctionRegex?.firstMatch(in: trimmed, options: [], range: range),
              let fnRange = Range(match.range(at: 1), in: trimmed),
              let argsRange = Range(match.range(at: 2), in: trimmed) else {
            return nil
        }

        let functionName = trimmed[fnRange].lowercased()
        let argsString = String(trimmed[argsRange])
        let components = splitColorComponents(argsString)

        switch functionName {
        case "rgb", "rgba":
            guard components.count == 3 || components.count == 4 else { return nil }
            guard let r = parseRGBChannel(components[0]),
                  let g = parseRGBChannel(components[1]),
                  let b = parseRGBChannel(components[2]) else { return nil }
            let alpha: Double
            if components.count == 4 {
                guard let parsedAlpha = parseAlphaChannel(components[3]) else { return nil }
                alpha = parsedAlpha
            } else {
                alpha = 1.0
            }
            return ColorInfo(red: r, green: g, blue: b, alpha: alpha)

        case "hsl", "hsla":
            guard components.count == 3 || components.count == 4 else { return nil }
            guard let h = parseHue(components[0]),
                  let s = parsePercentage(components[1]),
                  let l = parsePercentage(components[2]) else { return nil }
            let alpha: Double
            if components.count == 4 {
                guard let parsedAlpha = parseAlphaChannel(components[3]) else { return nil }
                alpha = parsedAlpha
            } else {
                alpha = 1.0
            }
            let rgb = hslToRGB(hue: h, saturation: s, lightness: l)
            return ColorInfo(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)

        default:
            return nil
        }
    }

    /// Computes a lowercase hexadecimal SHA-256 digest of raw bytes.
    /// - Parameter data: Input byte buffer.
    /// - Returns: 64-character hex digest string.
    public static func sha256Hex(data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes a lowercase hexadecimal SHA-256 digest of a UTF-8 string.
    /// - Parameter string: Input text.
    /// - Returns: 64-character hex digest string.
    public static func sha256Hex(string: String) -> String {
        sha256Hex(data: Data(string.utf8))
    }

    /// Computes a deterministic SHA-256 hash across the normalized type and payload bytes for O(1) deduplication.
    /// - Parameters:
    ///   - payload: Captured clipboard payload.
    ///   - type: Classified semantic item type.
    /// - Returns: 64-character hex digest string.
    public static func contentHash(for payload: CapturedPayload, type: ClipboardItemType) -> String {
        var hasher = SHA256()

        func updateLengthPrefixed(_ bytes: Data) {
            var count = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &count) { hasher.update(bufferPointer: $0) }
            hasher.update(data: bytes)
        }

        updateLengthPrefixed(Data(type.rawValue.utf8))

        switch type {
        case .file:
            for path in payload.filePaths {
                updateLengthPrefixed(Data(path.utf8))
            }
        case .image:
            if let imageData = payload.imageData {
                updateLengthPrefixed(imageData)
            }
        case .link, .color:
            let normalized = (payload.plainText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            updateLengthPrefixed(Data(normalized.utf8))
        case .richText:
            updateLengthPrefixed(Data((payload.plainText ?? "").utf8))
            if let rtfData = payload.rtfData {
                updateLengthPrefixed(Data("rtf".utf8))
                updateLengthPrefixed(rtfData)
            }
            if let htmlData = payload.htmlData {
                updateLengthPrefixed(Data("html".utf8))
                updateLengthPrefixed(htmlData)
            }
        case .text, .code:
            updateLengthPrefixed(Data((payload.plainText ?? "").utf8))
        }

        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Builds a compact preview snippet while preserving meaningful line breaks and collapsing runaway blank lines.
    /// - Parameters:
    ///   - text: Raw input text.
    ///   - maxCharacters: Maximum number of characters to retain (excluding trailing ellipsis when truncated).
    /// - Returns: Cleaned preview string.
    public static func makePreview(from text: String, maxCharacters: Int = 400) -> String {
        guard maxCharacters > 0 else { return "" }

        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmed = unified.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var outputLines: [String] = []
        outputLines.reserveCapacity(16)
        var consecutiveBlankLines = 0
        var totalLength = 0

        for line in trimmed.split(separator: "\n", omittingEmptySubsequences: false) {
            let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
            if isBlank {
                consecutiveBlankLines += 1
                // Keep at most one empty line between paragraphs or code blocks.
                if consecutiveBlankLines > 1 {
                    continue
                }
                outputLines.append("")
                totalLength += 1
            } else {
                consecutiveBlankLines = 0
                let cleanedLine = line.trimmingTrailingWhitespace()
                outputLines.append(cleanedLine)
                totalLength += cleanedLine.count + 1
            }

            if totalLength > maxCharacters + 32 {
                break
            }
        }

        let joined = outputLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard joined.count > maxCharacters else {
            return joined
        }
        let endIndex = joined.index(joined.startIndex, offsetBy: maxCharacters)
        return String(joined[..<endIndex]).trimmingTrailingWhitespace() + "…"
    }

    /// Extracts a lowercase host/domain name from a URL string, stripping a leading `www.` prefix when present.
    /// - Parameter urlString: Raw URL text.
    /// - Returns: Normalized domain name or `nil` if the URL has no host.
    public static func domain(from urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") {
            return String(host.dropFirst(4))
        }
        return host
    }

    /// Detects general Markdown prose and tables so callers can badge or render Markdown without mislabeling it as rich text.
    /// - Parameter text: Candidate text payload.
    /// - Returns: `true` when the text carries clear Markdown structure (tables, tasks, headings, links, emphasis, or lists).
    public static func looksLikeMarkdown(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if looksLikeMarkdownTable(trimmed) {
            return true
        }

        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if markdownTaskRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            return true
        }
        var signals = 0
        if markdownHeadingRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            signals += 2
        }
        if markdownLinkRegex?.firstMatch(in: trimmed, options: [], range: range) != nil {
            signals += 2
        }
        if trimmed.contains("**") {
            signals += 1
        }
        if trimmed.contains("`") {
            signals += 1
        }
        let bulletLines = trimmed.split(whereSeparator: { $0.isNewline }).filter { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("> ")
        }.count
        if bulletLines >= 2 {
            signals += 2
        }
        return signals >= 2
    }

    /// Infers a short uppercase language tag for code, markup, query, or configuration snippets.
    /// - Parameter text: Raw text payload to inspect.
    /// - Returns: One of `"SQL"`, `"JAVA"`, `"SWIFT"`, `"TS"`, `"JS"`, `"PYTHON"`, `"GO"`, `"RUST"`, `"SHELL"`,
    ///   `"JSON"`, `"XML"`, `"YAML"`, or `"MD"`, or `nil` when the text is prose or ambiguous.
    public static func detectCodeLanguage(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Resolve explicit shebang interpreters and standalone fenced code blocks first.
        if trimmed.hasPrefix("#!/"), let shebangLang = detectShebangLanguage(trimmed) {
            return shebangLang
        }
        if let fenced = extractStandaloneFencedBlock(trimmed) {
            if let explicit = fenced.languageTag {
                return explicit
            }
            if !fenced.body.isEmpty {
                return detectCodeLanguage(fenced.body)
            }
        } else if containsEmbeddedFencedMarkdown(trimmed) {
            return "MD"
        }

        // Unambiguous structured data and markup formats take precedence over keyword heuristics.
        if isValidJSON(trimmed) {
            return "JSON"
        }

        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if xmlTagRegex?.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
            return "XML"
        }
        if looksLikeMarkdownTable(trimmed) {
            return "MD"
        }

        // Strip quoted string contents before testing SQL so host-language code holding a SQL string is not mislabeled.
        let outsideQuotes = stripQuotedStrings(trimmed)
        let outsideRange = NSRange(outsideQuotes.startIndex..<outsideQuotes.endIndex, in: outsideQuotes)
        if sqlRegex?.firstMatch(in: outsideQuotes, options: [], range: outsideRange) != nil {
            return "SQL"
        }

        // Score general-purpose programming languages using high-specificity syntax signals.
        if let language = detectProgrammingLanguage(trimmed: trimmed, outsideQuotes: outsideQuotes) {
            return language
        }

        if looksLikeShellCommand(trimmed)
            || shellControlFlowRegex?.firstMatch(in: trimmed, options: [], range: fullRange) != nil {
            return "SHELL"
        }

        if looksLikeYAML(trimmed) {
            return "YAML"
        }

        if looksLikeMarkdown(trimmed) {
            return "MD"
        }

        return nil
    }

    // MARK: - Private Classification Helpers

    private static func classifyForced(
        _ forced: ClipboardItemType,
        rawText: String?,
        trimmedText: String,
        payload: CapturedPayload,
        hasFiles: Bool,
        hasImage: Bool
    ) -> (type: ClipboardItemType, preview: String, color: ColorInfo?, normalizedText: String?) {
        switch forced {
        case .file:
            let joined = hasFiles ? payload.filePaths.joined(separator: "\n") : (rawText ?? "")
            let previewSource = hasFiles ? filePreviewText(from: payload.filePaths) : trimmedText
            return (.file, makePreview(from: previewSource), nil, joined.isEmpty ? nil : joined)
        case .image:
            let ext = payload.imageExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).uppercased()
            let fallback = ext.isEmpty ? "Image" : "\(ext) Image"
            let preview = trimmedText.isEmpty ? fallback : makePreview(from: trimmedText)
            return (.image, preview, nil, hasImage && trimmedText.isEmpty ? nil : rawText)
        case .color:
            let color = parseColor(trimmedText)
            return (.color, makePreview(from: trimmedText), color, trimmedText.isEmpty ? nil : trimmedText)
        case .link:
            return (.link, makePreview(from: trimmedText), nil, trimmedText.isEmpty ? nil : trimmedText)
        case .code:
            return (.code, makePreview(from: rawText ?? trimmedText), nil, rawText)
        case .richText:
            let fallback = payload.rtfData?.isEmpty == false ? "Rich Text" : "HTML Content"
            let preview = trimmedText.isEmpty ? fallback : makePreview(from: rawText ?? trimmedText)
            return (.richText, preview, nil, rawText)
        case .text:
            return (.text, makePreview(from: rawText ?? trimmedText), nil, rawText)
        }
    }

    private static func filePreviewText(from paths: [String]) -> String {
        let names = paths.prefix(4).map { URL(fileURLWithPath: $0).lastPathComponent }
        if paths.count > 4 {
            return (names + ["… (+\(paths.count - 4) more)"]).joined(separator: "\n")
        }
        return names.joined(separator: "\n")
    }

    private static func isURL(_ text: String) -> Bool {
        guard !text.isEmpty,
              !text.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            return false
        }
        let lower = text.lowercased()
        guard urlPrefixes.contains(where: { lower.hasPrefix($0) }) else {
            return false
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
            return false
        }
        switch scheme {
        case "http", "https", "ftp":
            return url.host?.isEmpty == false
        case "mailto":
            let remainder = String(text.dropFirst("mailto:".count))
            return remainder.contains("@") && remainder.count >= 3
        case "file":
            return !url.path.isEmpty
        default:
            return false
        }
    }

    private static func looksLikeCode(_ text: String) -> Bool {
        if text.hasPrefix("#!/") || looksLikeShellCommand(text) {
            return true
        }

        // Valid JSON objects or arrays are unambiguous code payloads.
        if isValidJSON(text) {
            return true
        }

        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        if xmlTagRegex?.firstMatch(in: text, options: [], range: nsRange) != nil {
            return true
        }

        if sqlRegex?.firstMatch(in: text, options: [], range: nsRange) != nil {
            return true
        }

        if looksLikeInvocationOrConstructorCode(text) {
            return true
        }

        let lower = text.lowercased()
        var score = 0
        for marker in strongCodeMarkers where lower.contains(marker.pattern) {
            score += marker.weight
            if score >= 3 {
                return true
            }
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let semicolonLines = lines.filter { $0.trimmingTrailingWhitespace().hasSuffix(";") }.count
        let braceOpenCount = text.filter { $0 == "{" }.count
        let braceCloseCount = text.filter { $0 == "}" }.count
        let hasBalancedBraces = braceOpenCount > 0 && braceOpenCount == braceCloseCount
        let commentLines = lines.filter {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("//") || t.hasPrefix("/*") || t.hasPrefix("*/")
        }.count

        if hasBalancedBraces {
            score += 2
        }
        if semicolonLines >= 2 || (semicolonLines == 1 && (hasBalancedBraces || text.contains("="))) {
            score += 2
        }
        if commentLines >= 1 {
            score += 1
        }
        if assignmentRegex?.firstMatch(in: text, options: [], range: nsRange) != nil {
            score += 1
        }

        // Indented multi-line blocks with colons/braces suggest Python, Go, or JS code.
        let indentedLines = lines.filter { $0.hasPrefix("    ") || $0.hasPrefix("\t") }.count
        if lines.count >= 3 && indentedLines >= 1 && (text.contains("(") || text.contains(":") || text.contains(";")) {
            score += 1
        }

        return score >= 3
    }

    /// Detects shell commands including piped/chained commands, flags, absolute/home paths, and dev CLIs,
    /// while avoiding false positives on natural prose such as `"open the door"`.
    private static func looksLikeShellCommand(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: { $0.isNewline })
        for rawLine in lines.prefix(6) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("$ ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !line.isEmpty { return true }
            }

            let segments = line.components(separatedBy: "&&")
                .flatMap { $0.components(separatedBy: "||") }
            for rawSegment in segments {
                var tokens = rawSegment.trimmingCharacters(in: .whitespaces)
                    .split(whereSeparator: { $0.isWhitespace })
                    .map(String.init)
                // Skip leading inline environment assignments like `JAVA_HOME=/path cmd`.
                while let first = tokens.first, first.contains("="), !first.hasPrefix("-"), !first.hasPrefix("/") {
                    tokens.removeFirst()
                }
                guard let cmd = tokens.first?.lowercased(), shellLeadingCommands.contains(cmd) else {
                    continue
                }
                // Avoid misclassifying JS/TS `export ...` and Swift `open class/func` declarations as shell commands.
                if let second = tokens.dropFirst().first?.lowercased() {
                    if cmd == "export", (jsExportFollowers.contains(second) || second.hasPrefix("{")) {
                        continue
                    }
                    if cmd == "open", swiftOpenFollowers.contains(second) {
                        continue
                    }
                }
                if shellStrongSubcommandCLIs.contains(cmd) && tokens.count >= 2 {
                    return true
                }
                let segmentString = tokens.joined(separator: " ")
                let range = NSRange(segmentString.startIndex..<segmentString.endIndex, in: segmentString)
                if shellFlagOrPathRegex?.firstMatch(in: segmentString, options: [], range: range) != nil {
                    return true
                }
                if line.contains(" && ") || line.contains(" || ") || line.contains(" | ") || line.contains("2>&1") {
                    return true
                }
            }
        }
        return false
    }

    /// Detects Markdown pipe tables (e.g. copied from Obsidian or docs) so they render in monospace without HTML mislabeling.
    private static func looksLikeMarkdownTable(_ text: String) -> Bool {
        guard text.contains("|"), text.contains("-") else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return markdownTableSeparatorRegex?.firstMatch(in: text, options: [], range: range) != nil
    }

    /// Validates whether `text` is a syntactically valid JSON object (`{...}`) or array (`[...]`).
    /// - Parameter text: Trimmed candidate string.
    /// - Returns: `true` when `JSONSerialization` parses `text` as a dictionary or array.
    private static func isValidJSON(_ text: String) -> Bool {
        guard (text.hasPrefix("{") && text.hasSuffix("}")) || (text.hasPrefix("[") && text.hasSuffix("]")),
              text.count >= 2,
              let data = text.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []) else {
            return false
        }
        return parsed is [String: Any] || parsed is [Any]
    }

    /// Detects Java/Kotlin/Swift/JS multi-line or structured enum-constant, constructor, and method invocation snippets
    /// while rejecting prose sentences that happen to include parenthesized clauses.
    /// - Parameter text: Raw or trimmed text payload.
    /// - Returns: `true` when balanced invocation syntax and non-prose code arguments reach the code threshold.
    private static func looksLikeInvocationOrConstructorCode(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("("), trimmed.contains(")") else { return false }

        let meaningfulLines = extractMeaningfulCodeLines(trimmed)
        guard let firstLine = meaningfulLines.first, let lastLine = meaningfulLines.last else {
            return false
        }

        let firstRange = NSRange(firstLine.startIndex..<firstLine.endIndex, in: firstLine)
        guard invocationHeaderRegex?.firstMatch(in: firstLine, options: [], range: firstRange) != nil else {
            return false
        }

        // A genuine invocation/constructor snippet closes with a call or trailing block delimiter.
        let cleanedLast = stripTrailingLineComment(lastLine).trimmingCharacters(in: .whitespaces)
        guard cleanedLast.hasSuffix(")")
            || cleanedLast.hasSuffix("),")
            || cleanedLast.hasSuffix(");")
            || cleanedLast.hasSuffix("}")
            || cleanedLast.hasSuffix("},")
            || cleanedLast.hasSuffix("};") else {
            return false
        }

        let joinedCode = meaningfulLines.joined(separator: "\n")
        guard let scan = scanInvocationStructure(joinedCode), scan.balancedParentheses else {
            return false
        }

        // Reject prose wrapped in parentheses such as `Note(\nfirst item,\nsecond item)`.
        if scan.topLevelArguments.contains(where: { looksLikeNaturalLanguagePhrase($0) }) {
            return false
        }

        var score = 0
        let outsideRange = NSRange(scan.outsideQuotesText.startIndex..<scan.outsideQuotesText.endIndex, in: scan.outsideQuotesText)

        let spansMultipleLines = scan.firstCloseLineIndex > scan.firstOpenLineIndex
        if spansMultipleLines && (scan.topLevelCommaCount >= 1 || meaningfulLines.count >= 3) {
            score += 2
            if scan.topLevelCommaCount >= 2 {
                score += 1
            }
        }
        if scan.stringLiteralCount >= 1 {
            score += 1
            if scan.stringLiteralCount >= 2 {
                score += 1
            }
        }
        if memberAccessRegex?.firstMatch(in: scan.outsideQuotesText, options: [], range: outsideRange) != nil {
            score += 2
        }
        if namedArgRegex?.firstMatch(in: scan.outsideQuotesText, options: [], range: outsideRange) != nil {
            score += 2
        }
        if screamingSnakeCallRegex?.firstMatch(in: firstLine, options: [], range: firstRange) != nil {
            score += 2
        }
        if chainedCallRegex?.firstMatch(in: scan.outsideQuotesText, options: [], range: outsideRange) != nil {
            score += 2
        }
        if firstLine.hasPrefix("new ") {
            score += 2
        }
        if nestedCallRegex?.firstMatch(in: scan.outsideQuotesText, options: [], range: outsideRange) != nil
            || codeLiteralTokenRegex?.firstMatch(in: scan.outsideQuotesText, options: [], range: outsideRange) != nil {
            score += 1
        }

        return score >= 3
    }

    /// Aggregated structural metrics produced by a single lexical pass over an invocation snippet.
    private struct InvocationScanResult {
        let balancedParentheses: Bool
        let firstOpenLineIndex: Int
        let firstCloseLineIndex: Int
        let topLevelCommaCount: Int
        let topLevelArguments: [String]
        let outsideQuotesText: String
        let stringLiteralCount: Int
    }

    /// Scans parentheses balance, top-level call arguments, and non-quoted code tokens in a single pass.
    /// - Parameter text: Invocation snippet starting at the first meaningful code line.
    /// - Returns: Parsed structure metrics, or `nil` if parentheses are unbalanced or a double-quoted string is unclosed.
    private static func scanInvocationStructure(_ text: String) -> InvocationScanResult? {
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false
        var parenDepth = 0
        var braceDepth = 0
        var bracketDepth = 0
        var lineIndex = 0

        var firstOpenLineIndex: Int?
        var firstCloseLineIndex: Int?
        var capturingFirstCallArgs = false
        var topLevelCommaCount = 0
        var currentArg = ""
        var topLevelArguments: [String] = []
        var outsideQuotes = ""
        outsideQuotes.reserveCapacity(text.count)
        var stringLiteralCount = 0

        for ch in text {
            if ch == "\n" {
                lineIndex += 1
            }

            if inDoubleQuote || inSingleQuote {
                if escaped {
                    escaped = false
                    if capturingFirstCallArgs { currentArg.append(ch) }
                    continue
                }
                if ch == "\\" {
                    escaped = true
                    if capturingFirstCallArgs { currentArg.append(ch) }
                    continue
                }
                if inDoubleQuote && ch == "\"" {
                    inDoubleQuote = false
                    stringLiteralCount += 1
                    outsideQuotes.append("\"\"")
                    if capturingFirstCallArgs { currentArg.append("\"") }
                    continue
                }
                if inSingleQuote && ch == "'" {
                    inSingleQuote = false
                    stringLiteralCount += 1
                    outsideQuotes.append("''")
                    if capturingFirstCallArgs { currentArg.append("'") }
                    continue
                }
                if capturingFirstCallArgs { currentArg.append(ch) }
                continue
            }

            if ch == "\"" {
                inDoubleQuote = true
                if capturingFirstCallArgs { currentArg.append(ch) }
                continue
            }
            if ch == "'" {
                inSingleQuote = true
                if capturingFirstCallArgs { currentArg.append(ch) }
                continue
            }

            outsideQuotes.append(ch)

            switch ch {
            case "(":
                parenDepth += 1
                if firstOpenLineIndex == nil {
                    firstOpenLineIndex = lineIndex
                    capturingFirstCallArgs = true
                } else if capturingFirstCallArgs {
                    currentArg.append(ch)
                }
            case ")":
                parenDepth -= 1
                if parenDepth < 0 {
                    return nil
                }
                if parenDepth == 0 && capturingFirstCallArgs {
                    firstCloseLineIndex = lineIndex
                    capturingFirstCallArgs = false
                    let trimmedArg = currentArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedArg.isEmpty {
                        topLevelArguments.append(trimmedArg)
                    }
                    currentArg = ""
                } else if capturingFirstCallArgs {
                    currentArg.append(ch)
                }
            case "{":
                braceDepth += 1
                if capturingFirstCallArgs { currentArg.append(ch) }
            case "}":
                braceDepth = max(0, braceDepth - 1)
                if capturingFirstCallArgs { currentArg.append(ch) }
            case "[":
                bracketDepth += 1
                if capturingFirstCallArgs { currentArg.append(ch) }
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
                if capturingFirstCallArgs { currentArg.append(ch) }
            case ",":
                if capturingFirstCallArgs && parenDepth == 1 && braceDepth == 0 && bracketDepth == 0 {
                    topLevelCommaCount += 1
                    let trimmedArg = currentArg.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedArg.isEmpty {
                        topLevelArguments.append(trimmedArg)
                    }
                    currentArg = ""
                } else if capturingFirstCallArgs {
                    currentArg.append(ch)
                }
            default:
                if capturingFirstCallArgs {
                    currentArg.append(ch)
                }
            }
        }

        guard let openLine = firstOpenLineIndex,
              let closeLine = firstCloseLineIndex,
              !inDoubleQuote else {
            return nil
        }

        return InvocationScanResult(
            balancedParentheses: parenDepth == 0,
            firstOpenLineIndex: openLine,
            firstCloseLineIndex: closeLine,
            topLevelCommaCount: topLevelCommaCount,
            topLevelArguments: topLevelArguments,
            outsideQuotesText: outsideQuotes,
            stringLiteralCount: stringLiteralCount
        )
    }

    /// Returns non-empty trimmed lines after skipping leading comments and annotations (`//`, `/*`, `*`, `@`).
    /// - Parameter text: Multi-line text snippet.
    /// - Returns: Remaining meaningful code lines in original order.
    private static func extractMeaningfulCodeLines(_ text: String) -> [String] {
        let rawLines = text.split(whereSeparator: { $0.isNewline }).map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }

        var index = 0
        while index < rawLines.count {
            let line = rawLines[index]
            if line.hasPrefix("//") || line.hasPrefix("/*") || line.hasPrefix("*") || line.hasPrefix("@") {
                index += 1
            } else {
                break
            }
        }
        return Array(rawLines[index...])
    }

    /// Strips a trailing `//` line comment while preserving `//` sequences that appear inside quoted string literals.
    /// - Parameter line: Single line of code.
    /// - Returns: Line prefix prior to the first unquoted `//` token.
    private static func stripTrailingLineComment(_ line: String) -> String {
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if inDoubleQuote || inSingleQuote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if (inDoubleQuote && ch == "\"") || (inSingleQuote && ch == "'") {
                    inDoubleQuote = false
                    inSingleQuote = false
                }
                idx = line.index(after: idx)
                continue
            }
            if ch == "\"" {
                inDoubleQuote = true
            } else if ch == "'" {
                inSingleQuote = true
            } else if ch == "/" {
                let next = line.index(after: idx)
                if next < line.endIndex && line[next] == "/" {
                    return String(line[..<idx])
                }
            }
            idx = line.index(after: idx)
        }
        return line
    }

    /// Detects unquoted multi-word prose fragments (e.g. `first item`) inside parentheses so natural sentences stay `.text`.
    /// - Parameter rawArg: Single top-level comma-delimited argument fragment.
    /// - Returns: `true` when the argument consists purely of whitespace-separated natural words without code operators.
    private static func looksLikeNaturalLanguagePhrase(_ rawArg: String) -> Bool {
        let arg = stripTrailingLineComment(rawArg).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !arg.isEmpty else { return false }
        let stripped = stripQuotedStrings(arg).trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = stripped.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else { return false }

        let firstLower = tokens[0].lowercased()
        if ["new", "await", "typeof", "throw", "return", "try", "not"].contains(firstLower) {
            return false
        }

        let codeSymbols = CharacterSet(charactersIn: ".(){}[]:=+*/&|?!<>-^%~@")
        return stripped.unicodeScalars.allSatisfy { !codeSymbols.contains($0) }
    }

    /// Replaces double- and single-quoted string contents with empty quotes so regex checks inspect only code structure.
    /// - Parameter text: Source text that may contain string literals or escaped quotes.
    /// - Returns: Copy of `text` with quoted literal payloads stripped.
    private static func stripQuotedStrings(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var inDoubleQuote = false
        var inSingleQuote = false
        var escaped = false

        for ch in text {
            if inDoubleQuote || inSingleQuote {
                if escaped {
                    escaped = false
                    continue
                }
                if ch == "\\" {
                    escaped = true
                    continue
                }
                if inDoubleQuote && ch == "\"" {
                    inDoubleQuote = false
                    result.append("\"\"")
                } else if inSingleQuote && ch == "'" {
                    inSingleQuote = false
                    result.append("''")
                } else if ch == "\n" {
                    // Recover cleanly from unclosed single quotes (e.g. apostrophes in comments).
                    inDoubleQuote = false
                    inSingleQuote = false
                    result.append(ch)
                }
                continue
            }

            if ch == "\"" {
                inDoubleQuote = true
            } else if ch == "'" {
                inSingleQuote = true
            } else {
                result.append(ch)
            }
        }
        return result
    }

    // MARK: - Private Language Detection Helpers

    /// Resolves a normalized language tag from a leading `#!` shebang line when present.
    /// - Parameter text: Trimmed script text starting with `#!/`.
    /// - Returns: Uppercase language label (`"PYTHON"`, `"JS"`, `"SWIFT"`, `"SHELL"`) or `nil` if unrecognized.
    private static func detectShebangLanguage(_ text: String) -> String? {
        let firstLine = text.split(whereSeparator: { $0.isNewline }).first?.lowercased() ?? ""
        if firstLine.contains("python") { return "PYTHON" }
        if firstLine.contains("node") || firstLine.contains("deno") || firstLine.contains("bun") { return "JS" }
        if firstLine.contains("swift") { return "SWIFT" }
        if firstLine.contains("bash") || firstLine.contains("zsh") || firstLine.contains("fish")
            || firstLine.contains("dash") || firstLine.contains("ksh") || firstLine.hasSuffix("/sh")
            || firstLine.contains("/sh ") || firstLine.hasSuffix(" sh") {
            return "SHELL"
        }
        return nil
    }

    /// Unwraps a standalone Markdown fenced block (```lang ... ```) while preserving multi-section Markdown documents.
    /// - Parameter text: Trimmed candidate text.
    /// - Returns: Tuple of optional mapped language tag and trimmed inner code body, or `nil` when not a single fenced block.
    private static func extractStandaloneFencedBlock(_ text: String) -> (languageTag: String?, body: String)? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count >= 2 else { return nil }
        let first = lines[0].trimmingCharacters(in: .whitespaces)
        let last = lines[lines.count - 1].trimmingCharacters(in: .whitespaces)
        guard last == "```" else { return nil }

        let firstRange = NSRange(first.startIndex..<first.endIndex, in: first)
        guard let match = fencedBlockHeaderRegex?.firstMatch(in: first, options: [], range: firstRange),
              let tagRange = Range(match.range(at: 1), in: first) else {
            return nil
        }

        // If inner lines contain another fence marker, treat the whole payload as a Markdown document instead.
        let innerLines = lines.dropFirst().dropLast()
        if innerLines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }) {
            return nil
        }

        let rawTag = String(first[tagRange]).lowercased()
        let mappedTag = mapFencedLanguageTag(rawTag)
        let body = innerLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (mappedTag, body)
    }

    /// Checks whether `text` mixes surrounding Markdown prose/headings with one or more fenced code blocks.
    /// - Parameter text: Trimmed candidate text.
    /// - Returns: `true` when at least two fence lines exist and content appears outside the fences.
    private static func containsEmbeddedFencedMarkdown(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
        let fenceLines = lines.filter { $0.hasPrefix("```") }.count
        guard fenceLines >= 2 else { return false }
        let firstNonEmpty = lines.first ?? ""
        let lastNonEmpty = lines.last ?? ""
        return !firstNonEmpty.hasPrefix("```") || !lastNonEmpty.hasPrefix("```")
    }

    /// Maps a lowercase Markdown fence info-string (e.g. `"ts"`, `"py"`, `"bash"`) to the canonical uppercase label.
    /// - Parameter tag: Lowercase fence identifier.
    /// - Returns: Canonical language tag or `nil` when not in the supported 13-tag vocabulary.
    private static func mapFencedLanguageTag(_ tag: String) -> String? {
        switch tag {
        case "sql", "mysql", "postgresql", "postgres", "sqlite", "tsql", "plsql":
            return "SQL"
        case "java":
            return "JAVA"
        case "swift":
            return "SWIFT"
        case "ts", "typescript", "tsx":
            return "TS"
        case "js", "javascript", "jsx", "mjs", "cjs":
            return "JS"
        case "py", "python", "python3":
            return "PYTHON"
        case "go", "golang":
            return "GO"
        case "rs", "rust":
            return "RUST"
        case "sh", "bash", "zsh", "shell", "console", "terminal":
            return "SHELL"
        case "json", "jsonc":
            return "JSON"
        case "xml", "html", "xhtml", "svg", "plist":
            return "XML"
        case "yaml", "yml":
            return "YAML"
        case "md", "markdown":
            return "MD"
        default:
            return nil
        }
    }

    /// Scores Swift, Java, TypeScript, JavaScript, Python, Go, and Rust using high-specificity syntactic markers.
    /// - Parameters:
    ///   - trimmed: Trimmed original source snippet.
    ///   - outsideQuotes: Source snippet with quoted string bodies stripped to prevent false keyword matches.
    /// - Returns: Highest-scoring language tag meeting the confidence threshold (`>= 4`), or `nil` when ambiguous.
    private static func detectProgrammingLanguage(trimmed: String, outsideQuotes: String) -> String? {
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let outsideRange = NSRange(outsideQuotes.startIndex..<outsideQuotes.endIndex, in: outsideQuotes)

        func matches(_ regex: NSRegularExpression?, in text: String, range: NSRange) -> Bool {
            regex?.firstMatch(in: text, options: [], range: range) != nil
        }

        // Swift signals
        var swiftScore = 0
        if matches(swiftImportRegex, in: trimmed, range: fullRange) { swiftScore += 5 }
        if matches(swiftKeywordRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 5 }
        if matches(swiftFuncRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 5 }
        if matches(swiftTypeDeclRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 4 }
        if matches(swiftIfLetRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 4 }
        if matches(swiftTypeAnnotationRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 2 }
        if matches(swiftInitRegex, in: outsideQuotes, range: outsideRange) { swiftScore += 2 }
        if matches(swiftInterpolationRegex, in: trimmed, range: fullRange) && trimmed.contains("\"") { swiftScore += 3 }

        // Java signals
        var javaScore = 0
        if matches(javaTypeDeclRegex, in: outsideQuotes, range: outsideRange) { javaScore += 5 }
        if matches(javaStaticMemberRegex, in: outsideQuotes, range: outsideRange) { javaScore += 5 }
        if matches(javaPackageImportRegex, in: trimmed, range: fullRange) { javaScore += 5 }
        if matches(javaSystemOutRegex, in: outsideQuotes, range: outsideRange) { javaScore += 5 }
        if matches(javaAnnotationRegex, in: outsideQuotes, range: outsideRange) { javaScore += 4 }
        if matches(javaStdTypeRegex, in: outsideQuotes, range: outsideRange) { javaScore += 4 }
        if matches(javaNewObjectRegex, in: outsideQuotes, range: outsideRange) { javaScore += 3 }
        if matches(javaConstantMemberRegex, in: outsideQuotes, range: outsideRange) { javaScore += 2 }
        if looksLikeInvocationOrConstructorCode(trimmed) {
            let meaningful = extractMeaningfulCodeLines(trimmed)
            if let first = meaningful.first {
                let firstRange = NSRange(first.startIndex..<first.endIndex, in: first)
                let isScreamingCall = matches(screamingSnakeCallRegex, in: first, range: firstRange)
                let hasNonJavaNamedArg = matches(namedArgRegex, in: outsideQuotes, range: outsideRange)
                if isScreamingCall && !hasNonJavaNamedArg && !outsideQuotes.contains("::") {
                    javaScore += 4
                }
            }
        }

        // Rust signals
        var rustScore = 0
        if matches(rustMacroOrAttrRegex, in: outsideQuotes, range: outsideRange) { rustScore += 5 }
        if matches(rustStrongKeywordRegex, in: outsideQuotes, range: outsideRange) { rustScore += 5 }
        if matches(rustFnRegex, in: outsideQuotes, range: outsideRange) { rustScore += 4 }
        if matches(rustTypeTokenRegex, in: outsideQuotes, range: outsideRange) { rustScore += 3 }

        // Go signals
        var goScore = 0
        if matches(goPackageOrImportRegex, in: trimmed, range: fullRange) { goScore += 5 }
        if matches(goStrongSyntaxRegex, in: outsideQuotes, range: outsideRange) { goScore += 5 }
        if matches(goFuncRegex, in: outsideQuotes, range: outsideRange) { goScore += 3 }
        if matches(goMiscRegex, in: outsideQuotes, range: outsideRange) { goScore += 3 }

        // Python signals
        var pythonScore = 0
        if matches(pythonDefOrImportRegex, in: trimmed, range: fullRange) { pythonScore += 5 }
        if matches(pythonBlockRegex, in: outsideQuotes, range: outsideRange) { pythonScore += 4 }
        if matches(pythonStdImportRegex, in: trimmed, range: fullRange) { pythonScore += 4 }
        if matches(pythonLiteralRegex, in: outsideQuotes, range: outsideRange) && !outsideQuotes.contains(";") {
            pythonScore += 2
        }

        // JS / TS shared and TypeScript-only signals
        var jsCommonScore = 0
        if matches(jsConsoleOrModuleRegex, in: trimmed, range: fullRange) { jsCommonScore += 4 }
        if matches(jsFunctionRegex, in: outsideQuotes, range: outsideRange) { jsCommonScore += 4 }
        if outsideQuotes.contains("=>") && rustScore == 0 { jsCommonScore += 3 }
        if matches(jsSyntaxRegex, in: outsideQuotes, range: outsideRange) { jsCommonScore += 3 }
        if matches(jsTemplateInterpRegex, in: trimmed, range: fullRange) { jsCommonScore += 3 }

        var tsOnlyScore = 0
        if matches(tsDeclRegex, in: outsideQuotes, range: outsideRange) && javaScore == 0 {
            tsOnlyScore += 5
        }
        if matches(tsAnnotationRegex, in: outsideQuotes, range: outsideRange) {
            tsOnlyScore += 4
        }

        let tsScore = (tsOnlyScore >= 4 || (tsOnlyScore >= 3 && jsCommonScore >= 2))
            ? (jsCommonScore + tsOnlyScore + 2)
            : 0
        let jsScore = jsCommonScore

        let candidates: [(lang: String, score: Int)] = [
            ("SWIFT", swiftScore),
            ("JAVA", javaScore),
            ("RUST", rustScore),
            ("GO", goScore),
            ("PYTHON", pythonScore),
            ("TS", tsScore),
            ("JS", jsScore)
        ]

        guard let best = candidates.max(by: { $0.score < $1.score }), best.score >= 4 else {
            return nil
        }
        return best.lang
    }

    /// Detects structured YAML configuration blocks while rejecting plain prose or simple Markdown bullet lists.
    /// - Parameter text: Trimmed candidate text.
    /// - Returns: `true` when every non-comment line conforms to YAML syntax and structural nesting, document markers, or typed scalars are present.
    private static func looksLikeYAML(_ text: String) -> Bool {
        let rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var validLineCount = 0
        var keyLineCount = 0
        var hasDocumentMarker = false
        var hasNestedBlock = false
        var hasScalarHint = false
        var previousKeyIndent: Int?
        var blockScalarIndent: Int?

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                continue
            }

            let indent = rawLine.prefix { $0 == " " }.count
            if let scalarIndent = blockScalarIndent {
                if indent > scalarIndent {
                    validLineCount += 1
                    continue
                } else {
                    blockScalarIndent = nil
                }
            }

            if trimmed == "---" || trimmed == "..." {
                hasDocumentMarker = true
                validLineCount += 1
                previousKeyIndent = nil
                continue
            }

            let range = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
            if let keyMatch = yamlKeyLineRegex?.firstMatch(in: rawLine, options: [], range: range) {
                if let prevIndent = previousKeyIndent, indent > prevIndent {
                    hasNestedBlock = true
                }
                keyLineCount += 1
                validLineCount += 1

                if keyMatch.range(at: 3).location != NSNotFound,
                   let valueRange = Range(keyMatch.range(at: 3), in: rawLine) {
                    let value = rawLine[valueRange].trimmingCharacters(in: .whitespaces)
                    if value == "|" || value == ">" || value == "|-" || value == ">-" {
                        blockScalarIndent = indent
                        hasNestedBlock = true
                        previousKeyIndent = indent
                    } else {
                        previousKeyIndent = nil
                        let valRange = NSRange(value.startIndex..<value.endIndex, in: value)
                        if yamlScalarHintRegex?.firstMatch(in: value, options: [], range: valRange) != nil {
                            hasScalarHint = true
                        }
                    }
                } else {
                    previousKeyIndent = indent
                }
                continue
            }

            if yamlSequenceLineRegex?.firstMatch(in: rawLine, options: [], range: range) != nil {
                if let prevIndent = previousKeyIndent, indent >= prevIndent {
                    hasNestedBlock = true
                }
                validLineCount += 1
                continue
            }

            // Any non-YAML structural line disqualifies the whole snippet as pure YAML.
            return false
        }

        guard validLineCount >= 2, keyLineCount >= 1 else {
            return false
        }
        return hasNestedBlock || hasDocumentMarker || (keyLineCount >= 3 && hasScalarHint)
    }

    /// Distinguishes genuinely formatted RTF/HTML from boilerplate `public.html` wrappers emitted by Chromium/Electron apps.
    private static func isMeaningfulRichContent(payload: CapturedPayload) -> Bool {
        if let rtfData = payload.rtfData, !rtfData.isEmpty {
            return true
        }
        guard let htmlData = payload.htmlData, !htmlData.isEmpty else {
            return false
        }
        let html = String(data: htmlData, encoding: .utf8)
            ?? String(data: htmlData, encoding: .utf16)
            ?? String(decoding: htmlData, as: UTF8.self)
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return meaningfulHTMLTagRegex?.firstMatch(in: html, options: [], range: range) != nil
    }

    // MARK: - Private Color Helpers

    private static func parseHexColor(_ hex: String) -> ColorInfo? {
        let digits = String(hex.dropFirst())
        guard digits.allSatisfy({ $0.isHexDigit }) else { return nil }

        func parseByte(_ str: String) -> Double? {
            UInt8(str, radix: 16).map { Double($0) / 255.0 }
        }

        switch digits.count {
        case 3, 4:
            let chars = Array(digits)
            guard let r = parseByte("\(chars[0])\(chars[0])"),
                  let g = parseByte("\(chars[1])\(chars[1])"),
                  let b = parseByte("\(chars[2])\(chars[2])") else { return nil }
            let a = digits.count == 4 ? (parseByte("\(chars[3])\(chars[3])") ?? 1.0) : 1.0
            return ColorInfo(red: r, green: g, blue: b, alpha: a)

        case 6, 8:
            let chars = Array(digits)
            guard let r = parseByte("\(chars[0])\(chars[1])"),
                  let g = parseByte("\(chars[2])\(chars[3])"),
                  let b = parseByte("\(chars[4])\(chars[5])") else { return nil }
            let a = digits.count == 8 ? (parseByte("\(chars[6])\(chars[7])") ?? 1.0) : 1.0
            return ColorInfo(red: r, green: g, blue: b, alpha: a)

        default:
            return nil
        }
    }

    private static func splitColorComponents(_ args: String) -> [String] {
        // Support both legacy comma syntax and CSS Color 4 space + slash syntax.
        if args.contains(",") {
            return args.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let slashParts = args.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count <= 2 else { return [] }
        var components = slashParts[0].split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if slashParts.count == 2 {
            let alphaPart = slashParts[1].trimmingCharacters(in: .whitespaces)
            guard !alphaPart.isEmpty else { return [] }
            components.append(alphaPart)
        }
        return components
    }

    private static func parseRGBChannel(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let pct = Double(token.dropLast()), pct.isFinite, pct >= 0, pct <= 100 else { return nil }
            return pct / 100.0
        }
        guard let val = Double(token), val.isFinite, val >= 0, val <= 255 else { return nil }
        return val / 255.0
    }

    private static func parseAlphaChannel(_ token: String) -> Double? {
        if token.hasSuffix("%") {
            guard let pct = Double(token.dropLast()), pct.isFinite, pct >= 0, pct <= 100 else { return nil }
            return pct / 100.0
        }
        guard let val = Double(token), val.isFinite, val >= 0, val <= 1 else { return nil }
        return val
    }

    private static func parseHue(_ token: String) -> Double? {
        var cleaned = token.lowercased()
        if cleaned.hasSuffix("deg") {
            cleaned.removeLast(3)
        }
        guard let val = Double(cleaned), val.isFinite else { return nil }
        let mod = val.truncatingRemainder(dividingBy: 360.0)
        return mod < 0 ? mod + 360.0 : mod
    }

    private static func parsePercentage(_ token: String) -> Double? {
        guard token.hasSuffix("%"),
              let val = Double(token.dropLast()),
              val.isFinite, val >= 0, val <= 100 else {
            return nil
        }
        return val / 100.0
    }

    private static func hslToRGB(hue: Double, saturation: Double, lightness: Double) -> (r: Double, g: Double, b: Double) {
        let chroma = (1.0 - abs(2.0 * lightness - 1.0)) * saturation
        let sector = hue / 60.0
        let x = chroma * (1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = lightness - chroma / 2.0

        let (r1, g1, b1): (Double, Double, Double)
        switch sector {
        case 0..<1: (r1, g1, b1) = (chroma, x, 0)
        case 1..<2: (r1, g1, b1) = (x, chroma, 0)
        case 2..<3: (r1, g1, b1) = (0, chroma, x)
        case 3..<4: (r1, g1, b1) = (0, x, chroma)
        case 4..<5: (r1, g1, b1) = (x, 0, chroma)
        default: (r1, g1, b1) = (chroma, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }
}

private extension StringProtocol {
    func trimmingTrailingWhitespace() -> String {
        var end = endIndex
        while end > startIndex {
            let prev = index(before: end)
            if self[prev] == " " || self[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(self[..<end])
    }
}
