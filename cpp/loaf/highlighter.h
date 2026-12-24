#pragma once

// Syntax highlighting for the editor tabs (v0.6). Rule based and small on
// purpose: keywords, strings, numbers, comments, plus Markdown and markup.
// Used from QML as `SyntaxHighlighter { document: area.textDocument }`.

#include <QColor>
#include <QPointer>
#include <QQuickTextDocument>
#include <QRegularExpression>
#include <QSyntaxHighlighter>
#include <QTextCharFormat>
#include <QVector>

class LoafSyntaxHighlighter : public QSyntaxHighlighter
{
    Q_OBJECT
    Q_PROPERTY(QQuickTextDocument *document READ document WRITE setDocument NOTIFY documentChanged)
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)
    Q_PROPERTY(QColor keywordColor MEMBER m_keyword WRITE setKeywordColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor stringColor MEMBER m_string WRITE setStringColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor numberColor MEMBER m_number WRITE setNumberColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor commentColor MEMBER m_comment WRITE setCommentColor NOTIFY colorsChanged)
    Q_PROPERTY(QColor typeColor MEMBER m_type WRITE setTypeColor NOTIFY colorsChanged)

public:
    explicit LoafSyntaxHighlighter(QObject *parent = nullptr);

    QQuickTextDocument *document() const { return m_quickDoc; }
    void setDocument(QQuickTextDocument *doc);
    QString language() const { return m_language; }
    void setLanguage(const QString &language);
    void setKeywordColor(const QColor &c) { m_keyword = c; colorsUpdated(); }
    void setStringColor(const QColor &c) { m_string = c; colorsUpdated(); }
    void setNumberColor(const QColor &c) { m_number = c; colorsUpdated(); }
    void setCommentColor(const QColor &c) { m_comment = c; colorsUpdated(); }
    void setTypeColor(const QColor &c) { m_type = c; colorsUpdated(); }

signals:
    void documentChanged();
    void languageChanged();
    void colorsChanged();

protected:
    void highlightBlock(const QString &text) override;

private:
    struct Rule {
        QRegularExpression re;
        QTextCharFormat format;
        int group = 0;
    };
    void colorsUpdated();
    void rebuildRules();
    QTextCharFormat fmt(const QColor &c, bool bold = false, bool italic = false) const;

    QPointer<QQuickTextDocument> m_quickDoc;
    QString m_language = QStringLiteral("text");
    QColor m_keyword { 0x6750a4 };
    QColor m_string { 0x386a20 };
    QColor m_number { 0x7d5260 };
    QColor m_comment { 0x79747e };
    QColor m_type { 0x006a6a };
    QVector<Rule> m_rules;
    QRegularExpression m_blockStart;
    QRegularExpression m_blockEnd;
    QTextCharFormat m_blockFormat;
};
