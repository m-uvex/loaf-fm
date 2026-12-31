#include "loaf/highlighter.h"

#include <QFont>
#include <QStringList>
#include <QTextDocument>

namespace {

QStringList keywordsFor(const QString &lang)
{
    if (lang == QLatin1String("rust"))
        return { "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false", "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return", "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while" };
    if (lang == QLatin1String("python"))
        return { "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except", "False", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not", "or", "pass", "raise", "return", "self", "True", "try", "while", "with", "yield" };
    if (lang == QLatin1String("javascript") || lang == QLatin1String("typescript"))
        return { "async", "await", "break", "case", "catch", "class", "const", "continue", "declare", "default", "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from", "function", "if", "implements", "import", "in", "infer", "instanceof", "interface", "keyof", "let", "namespace", "never", "new", "null", "of", "readonly", "return", "satisfies", "super", "switch", "this", "throw", "true", "try", "type", "typeof", "undefined", "unknown", "var", "void", "while", "yield" };
    if (lang == QLatin1String("go"))
        return { "break", "case", "chan", "const", "continue", "default", "defer", "else", "fallthrough", "false", "for", "func", "go", "goto", "if", "import", "interface", "map", "nil", "package", "range", "return", "select", "struct", "switch", "true", "type", "var" };
    if (lang == QLatin1String("shell"))
        return { "case", "do", "done", "elif", "else", "esac", "export", "fi", "for", "function", "if", "in", "local", "readonly", "return", "then", "until", "while" };
    if (lang == QLatin1String("nix"))
        return { "assert", "else", "if", "import", "in", "inherit", "let", "rec", "then", "with", "true", "false", "null" };
    if (lang == QLatin1String("lua"))
        return { "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while" };
    if (lang == QLatin1String("sql"))
        return { "select", "from", "where", "insert", "into", "values", "update", "set", "delete", "create", "table", "drop", "alter", "join", "left", "right", "inner", "outer", "on", "and", "or", "not", "null", "as", "order", "by", "group", "having", "limit", "offset", "union", "distinct", "primary", "key", "foreign", "references", "index", "default" };
    if (lang == QLatin1String("cmake"))
        return { "cmake_minimum_required", "project", "add_executable", "add_library", "target_link_libraries", "target_include_directories", "target_compile_options", "target_compile_definitions", "find_package", "set", "unset", "option", "if", "elseif", "else", "endif", "foreach", "endforeach", "while", "endwhile", "function", "endfunction", "macro", "endmacro", "include", "install", "message", "list", "string", "file", "configure_file" };
    if (lang == QLatin1String("dockerfile"))
        return { "from", "run", "cmd", "label", "maintainer", "expose", "env", "add", "copy", "entrypoint", "volume", "user", "workdir", "arg", "onbuild", "stopsignal", "healthcheck", "shell", "as" };
    if (lang == QLatin1String("make"))
        return { "ifeq", "ifneq", "ifdef", "ifndef", "else", "endif", "include", "export", "define", "endef", "override" };
    if (lang == QLatin1String("yaml") || lang == QLatin1String("toml") || lang == QLatin1String("ini"))
        return { "true", "false", "null", "yes", "no", "on", "off" };
    if (lang == QLatin1String("json"))
        return { "true", "false", "null" };
    if (lang == QLatin1String("zig"))
        return { "const", "var", "fn", "pub", "struct", "enum", "union", "error", "return", "if", "else", "switch", "while", "for", "break", "continue", "defer", "errdefer", "try", "catch", "orelse", "and", "or", "inline", "comptime", "test", "true", "false", "null", "undefined" };
    if (lang == QLatin1String("glsl"))
        return { "layout", "uniform", "in", "out", "inout", "attribute", "varying", "const", "struct", "void", "bool", "int", "uint", "float", "double", "vec2", "vec3", "vec4", "ivec2", "ivec3", "ivec4", "uvec2", "uvec3", "uvec4", "mat2", "mat3", "mat4", "sampler2D", "return", "if", "else", "for", "while", "do", "break", "continue", "discard", "true", "false" };
    // c, cpp, java, c_like, perl and friends share the C family words.
    return { "auto", "break", "case", "catch", "class", "const", "constexpr", "continue", "default", "delete", "do", "else", "enum", "extern", "false", "final", "for", "fun", "func", "function", "goto", "if", "import", "include", "let", "namespace", "new", "nullptr", "null", "nil", "override", "package", "private", "protected", "public", "return", "sizeof", "static", "struct", "switch", "template", "this", "throw", "true", "try", "typedef", "typename", "union", "using", "val", "var", "virtual", "void", "volatile", "while", "def", "end", "module", "self", "sub", "my", "use" };
}

QString lineCommentFor(const QString &lang)
{
    if (lang == QLatin1String("python") || lang == QLatin1String("shell") || lang == QLatin1String("yaml")
        || lang == QLatin1String("toml") || lang == QLatin1String("nix") || lang == QLatin1String("perl")
        || lang == QLatin1String("cmake") || lang == QLatin1String("dockerfile") || lang == QLatin1String("make")
        || lang == QLatin1String("ruby") || lang == QLatin1String("elixir"))
        return QStringLiteral("#[^\n]*");
    if (lang == QLatin1String("ini"))
        return QStringLiteral("[;#][^\n]*");
    if (lang == QLatin1String("lua") || lang == QLatin1String("sql") || lang == QLatin1String("haskell"))
        return QStringLiteral("--[^\n]*");
    if (lang == QLatin1String("asm"))
        return QStringLiteral("[;#][^\n]*");
    if (lang == QLatin1String("json") || lang == QLatin1String("markup") || lang == QLatin1String("css"))
        return QString();
    return QStringLiteral("//[^\n]*");
}

} // namespace

LoafSyntaxHighlighter::LoafSyntaxHighlighter(QObject *parent)
    : QSyntaxHighlighter(parent)
{
    rebuildRules();
}

void LoafSyntaxHighlighter::setDocument(QQuickTextDocument *doc)
{
    if (m_quickDoc == doc)
        return;
    m_quickDoc = doc;
    QSyntaxHighlighter::setDocument(doc ? doc->textDocument() : nullptr);
    emit documentChanged();
}

void LoafSyntaxHighlighter::setLanguage(const QString &language)
{
    if (m_language == language)
        return;
    m_language = language;
    rebuildRules();
    rehighlight();
    emit languageChanged();
}

void LoafSyntaxHighlighter::colorsUpdated()
{
    rebuildRules();
    rehighlight();
    emit colorsChanged();
}

QTextCharFormat LoafSyntaxHighlighter::fmt(const QColor &c, bool bold, bool italic) const
{
    QTextCharFormat f;
    f.setForeground(c);
    if (bold)
        f.setFontWeight(QFont::DemiBold);
    if (italic)
        f.setFontItalic(true);
    return f;
}

void LoafSyntaxHighlighter::rebuildRules()
{
    m_rules.clear();
    m_blockStart = QRegularExpression();
    m_blockEnd = QRegularExpression();
    const QString lang = m_language;
    auto add = [this](const QString &pattern, const QTextCharFormat &f, int group = 0,
                      QRegularExpression::PatternOptions opts = QRegularExpression::NoPatternOption) {
        m_rules.append({ QRegularExpression(pattern, opts), f, group });
    };

    if (lang == QLatin1String("text") || lang.isEmpty())
        return;

    if (lang == QLatin1String("markdown")) {
        add(QStringLiteral("^#{1,6}\\s.*$"), fmt(m_keyword, true));
        add(QStringLiteral("^\\s*([-*+]|\\d+\\.)\\s"), fmt(m_type, true));
        add(QStringLiteral("^\\s*>.*$"), fmt(m_comment, false, true));
        add(QStringLiteral("\\*\\*[^*]+\\*\\*|__[^_]+__"), fmt(m_number, true));
        add(QStringLiteral("(?<![*\\w])\\*[^*\\s][^*]*\\*(?!\\*)"), fmt(m_number, false, true));
        add(QStringLiteral("`[^`]+`"), fmt(m_string));
        add(QStringLiteral("\\[[^\\]]*\\]\\([^)]*\\)"), fmt(m_type));
        m_blockStart = QRegularExpression(QStringLiteral("^\\s*```"));
        m_blockEnd = QRegularExpression(QStringLiteral("^\\s*```"));
        m_blockFormat = fmt(m_string);
        return;
    }

    if (lang == QLatin1String("diff")) {
        add(QStringLiteral("^\\+.*$"), fmt(m_string));
        add(QStringLiteral("^-.*$"), fmt(QColor(0xb3261e)));
        add(QStringLiteral("^@@.*$"), fmt(m_type, true));
        return;
    }

    if (lang == QLatin1String("markup")) {
        add(QStringLiteral("</?[A-Za-z][\\w:.-]*|/?>"), fmt(m_keyword, true));
        add(QStringLiteral("\\s([\\w:-]+)="), fmt(m_type), 1);
        add(QStringLiteral("\"[^\"]*\"|'[^']*'"), fmt(m_string));
        m_blockStart = QRegularExpression(QStringLiteral("<!--"));
        m_blockEnd = QRegularExpression(QStringLiteral("-->"));
        m_blockFormat = fmt(m_comment, false, true);
        return;
    }

    if (lang == QLatin1String("css")) {
        add(QStringLiteral("^[^{}:;]+(?=\\{)"), fmt(m_keyword, true));
        add(QStringLiteral("([\\w-]+)\\s*:"), fmt(m_type), 1);
        add(QStringLiteral("#[0-9a-fA-F]{3,8}\\b|\\b\\d+(\\.\\d+)?(px|em|rem|%|s|ms|vh|vw)?\\b"), fmt(m_number));
        add(QStringLiteral("\"[^\"]*\"|'[^']*'"), fmt(m_string));
        m_blockStart = QRegularExpression(QStringLiteral("/\\*"));
        m_blockEnd = QRegularExpression(QStringLiteral("\\*/"));
        m_blockFormat = fmt(m_comment, false, true);
        return;
    }

    // Code. Order matters: later rules paint over earlier ones, so strings
    // and comments come last.
    const QStringList words = keywordsFor(lang);
    const auto kwOpts = (lang == QLatin1String("sql") || lang == QLatin1String("cmake")
                         || lang == QLatin1String("dockerfile"))
        ? QRegularExpression::CaseInsensitiveOption
        : QRegularExpression::NoPatternOption;
    if (!words.isEmpty())
        add(QStringLiteral("\\b(") + words.join(QLatin1Char('|')) + QStringLiteral(")\\b"),
            fmt(m_keyword, true), 0, kwOpts);
    if (lang == QLatin1String("json"))
        add(QStringLiteral("(\"(?:[^\"\\\\]|\\\\.)*\")\\s*:"), fmt(m_type), 1);
    else if (lang == QLatin1String("yaml") || lang == QLatin1String("toml") || lang == QLatin1String("ini"))
        add(QStringLiteral("^\\s*-?\\s*([\\w.\\-\"']+)\\s*[:=]"), fmt(m_type), 1);
    else {
        add(QStringLiteral("\\b[A-Z][A-Za-z0-9_]*\\b"), fmt(m_type));
        add(QStringLiteral("\\b([a-z_][A-Za-z0-9_]*)\\s*(?=\\()"), fmt(m_type), 1);
    }
    if (lang == QLatin1String("rust"))
        add(QStringLiteral("\\b[a-z_]+!"), fmt(m_keyword));
    if (lang == QLatin1String("c") || lang == QLatin1String("cpp"))
        add(QStringLiteral("^\\s*#\\s*\\w+"), fmt(m_keyword));
    if (lang == QLatin1String("python") || lang == QLatin1String("java") || lang == QLatin1String("javascript"))
        add(QStringLiteral("@[A-Za-z_][\\w.]*"), fmt(m_keyword));
    if (lang == QLatin1String("shell"))
        add(QStringLiteral("\\$\\{?[A-Za-z_][\\w]*\\}?"), fmt(m_type));
    add(QStringLiteral("\\b(0x[0-9a-fA-F_]+|\\d[\\d_]*(\\.\\d+)?([eE][+-]?\\d+)?)\\w*\\b"), fmt(m_number));
    add(QStringLiteral("\"(?:[^\"\\\\]|\\\\.)*\"|`(?:[^`\\\\]|\\\\.)*`"), fmt(m_string));
    if (lang != QLatin1String("rust"))
        add(QStringLiteral("'(?:[^'\\\\]|\\\\.)*'"), fmt(m_string));
    else
        add(QStringLiteral("'(?:[^'\\\\]|\\\\.)'"), fmt(m_string));
    const QString line = lineCommentFor(lang);
    if (!line.isEmpty())
        add(line, fmt(m_comment, false, true));

    const bool cBlocks = !(lang == QLatin1String("python") || lang == QLatin1String("shell")
                           || lang == QLatin1String("yaml") || lang == QLatin1String("toml")
                           || lang == QLatin1String("ini") || lang == QLatin1String("json")
                           || lang == QLatin1String("lua") || lang == QLatin1String("asm")
                           || lang == QLatin1String("perl") || lang == QLatin1String("cmake")
                           || lang == QLatin1String("dockerfile") || lang == QLatin1String("make")
                           || lang == QLatin1String("ruby") || lang == QLatin1String("elixir")
                           || lang == QLatin1String("haskell"));
    if (lang == QLatin1String("python")) {
        m_blockStart = QRegularExpression(QStringLiteral("\"\"\"|'''"));
        m_blockEnd = QRegularExpression(QStringLiteral("\"\"\"|'''"));
        m_blockFormat = fmt(m_string);
    } else if (lang == QLatin1String("lua")) {
        m_blockStart = QRegularExpression(QStringLiteral("--\\[\\["));
        m_blockEnd = QRegularExpression(QStringLiteral("\\]\\]"));
        m_blockFormat = fmt(m_comment, false, true);
    } else if (cBlocks) {
        m_blockStart = QRegularExpression(QStringLiteral("/\\*"));
        m_blockEnd = QRegularExpression(QStringLiteral("\\*/"));
        m_blockFormat = fmt(m_comment, false, true);
    }
}

void LoafSyntaxHighlighter::highlightBlock(const QString &text)
{
    for (const Rule &rule : std::as_const(m_rules)) {
        auto it = rule.re.globalMatch(text);
        while (it.hasNext()) {
            const auto m = it.next();
            const int start = m.capturedStart(rule.group);
            const int len = m.capturedLength(rule.group);
            if (start >= 0 && len > 0)
                setFormat(start, len, rule.format);
        }
    }

    // Multi-line blocks (comments, fenced code, docstrings). State 1 = inside.
    setCurrentBlockState(0);
    if (m_blockStart.pattern().isEmpty())
        return;
    const bool inside = previousBlockState() == 1;

    if (m_language == QLatin1String("markdown")) {
        // A fence opens and closes only on its own line.
        const bool fence = m_blockStart.match(text).hasMatch();
        if (inside || fence)
            setFormat(0, text.length(), m_blockFormat);
        setCurrentBlockState((inside != fence) ? 1 : 0);
        return;
    }

    int start = 0;
    int skip = 0; // length of the opening token to step over
    if (!inside) {
        const auto open = m_blockStart.match(text);
        start = open.hasMatch() ? open.capturedStart() : -1;
        skip = open.hasMatch() ? open.capturedLength() : 0;
    }
    while (start >= 0) {
        const auto end = m_blockEnd.match(text, start + skip);
        int len;
        if (!end.hasMatch()) {
            setCurrentBlockState(1);
            len = text.length() - start;
        } else {
            len = end.capturedEnd() - start;
        }
        setFormat(start, len, m_blockFormat);
        if (!end.hasMatch())
            break;
        const auto open = m_blockStart.match(text, start + len);
        start = open.hasMatch() ? open.capturedStart() : -1;
        skip = open.hasMatch() ? open.capturedLength() : 0;
    }
}
