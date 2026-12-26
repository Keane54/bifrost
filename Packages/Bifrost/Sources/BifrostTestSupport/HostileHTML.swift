// HTML that somebody could write to keep whoever reads it busy, about as long as asked for. What
// reads the text of a stranger has to get through each of these in time.
package enum HostileHTML {
    package static func texts(_ length: Int) -> [String] {
        func many(_ text: String) -> String {
            String(repeating: text, count: length / text.utf8.count)
        }
        func nested(_ open: String, _ close: String) -> String {
            let count = length / (open.utf8.count + close.utf8.count)
            return String(repeating: open, count: count) + "a"
                + String(repeating: close, count: count)
        }
        return [
            "<b>", "<div>", "<div>a", "<details>", "<details><summary>a</summary>", "<ul><li>a",
            "<blockquote>a", "<table><tr><td>a", "<td>a", "<script>", "</script>", "<script x>",
            "<svg>", "<a href=\"", "<a \"", "<a '\">", "<a b=", "<!--", "<!-- -->", "<b", "<", "&",
            "&amp;", "<hr>", "<br>", "<p>a", "<li>a", "`<b>", "<b>`", "`a``b```", "<p>`a``b```",
            "<img src=a>", "<pre>", "<a href=x>a</a>", "<b> ", "<div>\n\na\n\n",
        ].map(many) + [
            nested("<b>", "</b>"), nested("<div>", "</div>"),
            nested("<details><summary>a</summary>", "</details>"),
            nested("<ul><li>a", "</li></ul>"),
            nested("<blockquote>a", "</blockquote>"), nested("<script>", "</script>"),
            nested("<table><tr><td>", "</td></tr></table>"), nested("<a href=x>", "</a>"),
            nested("<pre>a", "</pre>"), nested("<h1>a", "</h1>"), nested("<svg>", "</svg>"),
            many("<details><summary>a</summary>b</details>"),
            "<table>" + many("<tr><td>a</td></tr>") + "</table>",
            "<table><tr>" + many("<td>a</td>") + "</tr></table>",
            "<table><tr>" + many("<td>a") + "</tr>"
                + String(repeating: "<tr><td>b", count: length / 9) + "</table>",
            "<p>" + String(repeating: "`", count: length), many("<a href=\"") + ">",
            "<div>" + many("<a '") + ">", "<blockquote>" + many("<i>a</i>") + "</blockquote>",
            nested("<blockquote>", "</blockquote>").replacing("a", with: many("<p>b")),
        ]
    }
}
