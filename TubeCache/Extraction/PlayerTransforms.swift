import Foundation
import JavaScriptCore

/// Recognizes classic split/helper/join players. Unknown or obfuscated code fails closed.
/// Only our small, bounded transform interpreter runs in JSCore, never downloaded source.
struct PlayerTransforms: Sendable {
    private let signature: [String]
    private let throttle: [String]

    init(script: String) {
        let n = Self.groups(#"\.get\(["']n["']\)[\s\S]{0,160}?=\s*([\w$]+)\("#, script).first?.first
        var sigOps = [String]()
        var nOps = [String]()
        let definitions = #"(?:function\s+([\w$]+)|([\w$]+)\s*=\s*function)\s*\(([\w$]+)\)\s*\{([^{}]{1,3000})\}"#
        for parts in Self.groups(definitions, script) {
            let name = parts[0] + parts[1]
            let arg = parts[2]
            let body = parts[3].filter { !$0.isWhitespace && $0 != "'" }.replacingOccurrences(of: "\"", with: "")
            let lines = body.split(separator: ";").map(String.init)
            guard lines.first == "\(arg)=\(arg).split()", lines.last == "return\(arg).join()",
                  (3...66).contains(lines.count) else { continue }
            var operations = [String]()
            for line in lines.dropFirst().dropLast() {
                if line == "\(arg).reverse()" { operations.append("reverse:0"); continue }
                let call = #"^([\w$]+)\.([\w$]+)\(([\w$]+)(?:,(\d{1,5}))?\)$"#
                guard let fields = Self.groups(call, line).first, fields[2] == arg else { break }
                let object = NSRegularExpression.escapedPattern(for: fields[0])
                let method = NSRegularExpression.escapedPattern(for: fields[1])
                let pattern = object + #"\s*=\s*\{[\s\S]{0,2000}?["']?"# + method
                    + #"["']?\s*:\s*function\s*\([^)]*\)\s*\{([^{}]{1,250})\}"#
                guard let helper = Self.groups(pattern, script).first?.first else { break }
                let op: String
                if helper.contains(".reverse(") { op = "reverse" }
                else if helper.contains(".splice(0,") { op = "drop" }
                else if helper.contains("[0]"), helper.contains("%"), helper.contains(".length") { op = "swap" }
                else { break }
                operations.append(op + ":" + (fields[3].isEmpty ? "0" : fields[3]))
            }
            guard operations.count == lines.count - 2 else { continue }
            if name == n { nOps = operations }
            else if sigOps.isEmpty { sigOps = operations }
        }
        signature = sigOps
        throttle = nOps
    }

    static func groups(_ pattern: String, _ text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }

    private func apply(_ input: String, _ steps: [String]) -> String? {
        guard !steps.isEmpty, (1...4096).contains(input.utf8.count), let context = JSContext() else { return nil }
        let function = context.evaluateScript("""
        (function(value, steps) {
          const a = value.split("");
          for (let step of steps) {
            const [name, amount] = step.split(":");
            const i = Number(amount) % a.length;
            if (name === "reverse") a.reverse();
            if (name === "drop") a.splice(0, Number(amount));
            if (name === "swap") [a[0], a[i]] = [a[i], a[0]];
            if (!a.length) return "";
          }
          return a.join("");
        })
        """)
        guard let result = function?.call(withArguments: [input, steps]), result.isString,
              let output = result.toString(), !output.isEmpty, context.exception == nil else { return nil }
        return output
    }

    static func resolve(_ item: PlayerResponse.Format, using solver: Self?) -> URL? {
        let encoded = item.signatureCipher ?? item.cipher ?? ""
        // Parse the form wrapper separately so encoded '&' inside the media URL stays intact.
        let fields = URLComponents(string: "?" + encoded)?.queryItems ?? []
        func field(_ key: String) -> String? { fields.first { $0.name == key }?.value }
        guard let raw = item.url ?? field("url"), var parts = URLComponents(string: raw),
              parts.scheme == "https", parts.host?.lowercased().hasSuffix(".googlevideo.com") == true,
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        var query = parts.percentEncodedQueryItems ?? []
        if item.url != nil, !query.contains(where: { $0.name == "n" }) { return parts.url }
        if item.url == nil, let s = field("s") {
            let key = field("sp") ?? "signature"
            guard ["signature", "sig", "lsig"].contains(key), let solver,
                  let value = solver.apply(s, solver.signature) else { return nil }
            query.append(URLQueryItem(name: key, value: escape(value)))
        }
        if let index = query.firstIndex(where: { $0.name == "n" }) {
            guard let input = query[index].value?.removingPercentEncoding, let solver,
                  let value = solver.apply(input, solver.throttle) else { return nil }
            query[index].value = escape(value)
        }
        if !query.isEmpty { parts.percentEncodedQueryItems = query }
        return parts.url
    }

    private static func escape(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
