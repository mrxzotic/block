import AppKit
import Foundation
import JarvisCore

// MARK: - Live Currency Rates Store (160+ Fiat + Crypto, Offline Disk Cache, Zero API Keys)

public struct FXSnapshot: Codable, Sendable {
    /// Units of currency per 1 USD (e.g. RUB = 98.5, EUR = 0.92, BTC = 0.0000105)
    public var ratesPerUSD: [String: Double]
    public var updatedAt: Date
    public var cryptoUpdatedAt: Date?
}

public final class FXRatesStore: @unchecked Sendable {
    public static let shared = FXRatesStore()

    private let lock = NSLock()
    private var snapshot: FXSnapshot
    private var isRefreshing = false
    private let cacheURL: URL

    /// Sensible offline fallback rates so conversion works immediately even before first network fetch.
    private static let fallbackRates: [String: Double] = [
        "USD": 1.0,
        "USDT": 1.0,
        "USDC": 1.0,
        "RUB": 92.0,
        "EUR": 0.92,
        "GBP": 0.79,
        "AED": 3.6725,
        "TRY": 36.0,
        "CNY": 7.25,
        "KZT": 510.0,
        "THB": 34.0,
        "GEL": 2.75,
        "AMD": 395.0,
        "BYN": 3.25,
        "UAH": 41.5,
        "CHF": 0.89,
        "JPY": 152.0,
        "PLN": 4.02,
        "CAD": 1.42,
        "AUD": 1.58,
        "INR": 86.0,
        "KRW": 1440.0,
        "SGD": 1.34,
        "HKD": 7.78,
        "CZK": 23.8,
        "RSD": 108.0,
        "BTC": 1.0 / 95_000.0,
        "ETH": 1.0 / 3_200.0,
        "TON": 1.0 / 4.8,
        "SOL": 1.0 / 185.0
    ]

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Block", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.cacheURL = dir.appendingPathComponent("fx_rates.json")

        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? JSONDecoder().decode(FXSnapshot.self, from: data),
           decoded.ratesPerUSD["USD"] != nil {
            self.snapshot = decoded
        } else {
            self.snapshot = FXSnapshot(ratesPerUSD: Self.fallbackRates, updatedAt: .distantPast, cryptoUpdatedAt: nil)
        }
    }

    public func currentSnapshot() -> FXSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    public func refreshIfStale(maxAgeSeconds: TimeInterval = 3600, onUpdated: (@Sendable () -> Void)? = nil) {
        lock.lock()
        let age = Date().timeIntervalSince(snapshot.updatedAt)
        if isRefreshing || age < maxAgeSeconds {
            lock.unlock()
            return
        }
        isRefreshing = true
        lock.unlock()

        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            defer {
                self.lock.withLock {
                    self.isRefreshing = false
                }
            }

            var merged = self.currentSnapshot().ratesPerUSD
            for (k, v) in Self.fallbackRates where merged[k] == nil {
                merged[k] = v
            }
            var gotFiat = false
            var gotCrypto = false

            // 1) Fiat (160+ currencies, zero API key)
            if let url = URL(string: "https://open.er-api.com/v6/latest/USD") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let rates = json["rates"] as? [String: Double],
                   !rates.isEmpty {
                    for (code, val) in rates where val > 0 {
                        merged[code.uppercased()] = val
                    }
                    merged["USD"] = 1.0
                    if merged["USDT"] == nil { merged["USDT"] = 1.0 }
                    gotFiat = true
                }
            }

            // 2) Major Crypto (BTC, ETH, TON, SOL, USDT)
            if let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=bitcoin,ethereum,the-open-network,solana,tether&vs_currencies=usd") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Double]] {
                    let map: [(String, String)] = [
                        ("bitcoin", "BTC"),
                        ("ethereum", "ETH"),
                        ("the-open-network", "TON"),
                        ("solana", "SOL"),
                        ("tether", "USDT")
                    ]
                    for (cgID, sym) in map {
                        if let usdPrice = json[cgID]?["usd"], usdPrice > 0 {
                            merged[sym] = 1.0 / usdPrice
                            gotCrypto = true
                        }
                    }
                }
            }

            guard gotFiat || gotCrypto else { return }
            let now = Date()
            let prev = self.currentSnapshot()
            let updated = FXSnapshot(
                ratesPerUSD: merged,
                updatedAt: gotFiat ? now : prev.updatedAt,
                cryptoUpdatedAt: gotCrypto ? now : prev.cryptoUpdatedAt
            )
            self.lock.withLock {
                self.snapshot = updated
            }
            if let encoded = try? JSONEncoder().encode(updated) {
                try? encoded.write(to: self.cacheURL, options: .atomic)
            }
            onUpdated?()
        }
    }

    private static let cryptoCodes: Set<String> = ["BTC", "ETH", "TON", "SOL", "USDT", "USDC"]

    public func convert(amount: Double, from: String, to: String) -> (result: Double, unitRate: Double, ageText: String)? {
        let snap = currentSnapshot()
        let f = from.uppercased()
        let t = to.uppercased()
        guard let fromRate = snap.ratesPerUSD[f], fromRate > 0,
              let toRate = snap.ratesPerUSD[t], toRate > 0 else {
            return nil
        }
        let inUSD = amount / fromRate
        let result = inUSD * toRate
        let unitRate = toRate / fromRate

        // Report freshness of the OLDEST leg in the pair so stale/offline crypto never wears fiat's fresh badge
        let usesCrypto = Self.cryptoCodes.contains(f) || Self.cryptoCodes.contains(t)
        let usesFiat = !Self.cryptoCodes.contains(f) || !Self.cryptoCodes.contains(t)
        let effectiveDate: Date
        if usesCrypto && usesFiat {
            effectiveDate = min(snap.updatedAt, snap.cryptoUpdatedAt ?? .distantPast)
        } else if usesCrypto {
            effectiveDate = snap.cryptoUpdatedAt ?? .distantPast
        } else {
            effectiveDate = snap.updatedAt
        }

        let ageText: String
        if effectiveDate == .distantPast {
            ageText = "офлайн-курс"
        } else {
            let mins = max(0, Int(Date().timeIntervalSince(effectiveDate) / 60))
            if mins < 2 { ageText = "курс актуален" }
            else if mins < 60 { ageText = "курс \(mins) мин назад" }
            else { ageText = "курс \(mins / 60) ч назад" }
        }
        return (result, unitRate, ageText)
    }
}

// MARK: - Instant Calculator + Currency + Units Result

public struct InstantCalcResult: Equatable, Sendable {
    public let inputLabel: String
    public let outputDisplay: String
    public let copyValue: String
    public let subtitle: String
    public let badge: String
}

// MARK: - Crash-Proof Math, Currency & Units Evaluator

public enum InstantCalculator {
    private static let currencyAliases: [String: String] = [
        // USD
        "$": "USD", "usd": "USD", "dollar": "USD", "dollars": "USD",
        "доллар": "USD", "доллара": "USD", "долларов": "USD", "долларах": "USD", "долл": "USD",
        "бакс": "USD", "бакса": "USD", "баксов": "USD", "баксах": "USD",
        // RUB
        "₽": "RUB", "rub": "RUB", "rur": "RUB", "р": "RUB", "руб": "RUB",
        "рубля": "RUB", "рублей": "RUB", "рублях": "RUB", "рубль": "RUB",
        // EUR
        "€": "EUR", "eur": "EUR", "euro": "EUR", "евро": "EUR",
        // GBP
        "£": "GBP", "gbp": "GBP", "фунт": "GBP", "фунта": "GBP", "фунтов": "GBP", "фунтах": "GBP",
        // AED
        "aed": "AED", "дирхам": "AED", "дирхамов": "AED", "дирхама": "AED", "дирхамах": "AED",
        // TRY
        "try": "TRY", "₺": "TRY", "лира": "TRY", "лиры": "TRY", "лир": "TRY", "лирах": "TRY",
        // CNY
        "cny": "CNY", "rmb": "CNY", "¥": "CNY", "юань": "CNY", "юаня": "CNY", "юаней": "CNY", "юанях": "CNY",
        // KZT / BYN / UAH / GEL / AMD / THB / JPY / CHF / PLN / RSD
        "kzt": "KZT", "тенге": "KZT", "₸": "KZT",
        "byn": "BYN", "uah": "UAH", "грн": "UAH", "₴": "UAH",
        "gel": "GEL", "лари": "GEL", "amd": "AMD", "драм": "AMD",
        "thb": "THB", "бат": "THB", "бата": "THB", "батов": "THB", "батах": "THB", "฿": "THB",
        "jpy": "JPY", "иен": "JPY", "йен": "JPY", "иенах": "JPY",
        "chf": "CHF", "франк": "CHF", "франков": "CHF", "франках": "CHF",
        "pln": "PLN", "злот": "PLN", "злотых": "PLN",
        "cad": "CAD", "aud": "AUD", "sgd": "SGD", "hkd": "HKD", "czk": "CZK", "rsd": "RSD", "inr": "INR", "krw": "KRW",
        // Crypto
        "btc": "BTC", "биток": "BTC", "битка": "BTC", "битков": "BTC", "битках": "BTC", "биткоин": "BTC", "биткоина": "BTC", "биткоинов": "BTC", "биткоинах": "BTC", "bitcoin": "BTC",
        "eth": "ETH", "эфир": "ETH", "эфира": "ETH", "эфиров": "ETH", "эфирах": "ETH", "ethereum": "ETH",
        "ton": "TON", "тон": "TON", "тона": "TON", "тонов": "TON", "тонах": "TON",
        "sol": "SOL", "солана": "SOL", "соланы": "SOL",
        "usdt": "USDT", "тезер": "USDT", "тезере": "USDT", "usdc": "USDC"
    ]

    private static let currencySymbols: [String: String] = [
        "RUB": "₽", "USD": "$", "EUR": "€", "GBP": "£", "TRY": "₺", "CNY": "¥", "KZT": "₸", "UAH": "₴"
    ]

    public static func evaluate(_ rawQuery: String) -> InstantCalcResult? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 120 else { return nil }

        if let fx = evaluateCurrency(trimmed) { return fx }
        if let unit = evaluateUnits(trimmed) { return unit }
        if let math = evaluateMathQuery(trimmed) { return math }
        return nil
    }

    // MARK: - Currency

    private static func evaluateCurrency(_ raw: String) -> InstantCalcResult? {
        // Normalize currency signs attached to numbers: `$150` -> `150 $`, `150$` -> `150 $`, `5000₽` -> `5000 ₽`
        var s = raw
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "\u{2013}", with: "-")
            .replacingOccurrences(of: "\u{2014}", with: "-")

        // Prefix symbol (`$150`, `€200`, `£50`) -> move after expression if leading
        let symbolChars: Set<Character> = ["$", "€", "£", "₽", "₺", "¥", "₸", "₴", "฿"]
        var leadingSym: String? = nil
        if let first = s.first, symbolChars.contains(first) {
            leadingSym = String(first)
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        // Pad symbols so they tokenize cleanly
        for sym in symbolChars {
            s = s.replacingOccurrences(of: String(sym), with: " \(sym) ")
        }
        // Pad Cyrillic/Latin currency letters glued directly after a digit (`5000р` -> `5000 р`, `150usd` -> `150 usd`)
        // Keep `k`/`к`/`m`/`м` suffixes intact when followed by space or end!
        if let glueRegex = try? NSRegularExpression(pattern: #"(\d)([A-Za-z\p{Cyrillic}]+)"#) {
            let ns = s as NSString
            let matches = glueRegex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            var rebuilt = s
            for m in matches.reversed() {
                let letters = ns.substring(with: m.range(at: 2)).lowercased()
                if letters == "k" || letters == "к" || letters == "m" || letters == "м" || letters == "млн" {
                    continue
                }
                if currencyAliases[letters] != nil {
                    let digitStr = ns.substring(with: m.range(at: 1))
                    let wordStr = ns.substring(with: m.range(at: 2))
                    if let r = Range(m.range, in: rebuilt) {
                        rebuilt.replaceSubrange(r, with: "\(digitStr) \(wordStr)")
                    }
                }
            }
            s = rebuilt
        }

        let tokens = s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return nil }

        // Scan tokens: collect expression tokens before source currency, source currency, optional connector, optional target currency
        var exprTokens: [String] = []
        var srcCurrency: String? = leadingSym.flatMap { currencyAliases[$0] }
        var dstCurrency: String? = nil
        var seenConnector = false

        let connectors: Set<String> = ["to", "in", "into", "в", "на", "->", "=>", "="]

        for tok in tokens {
            let lower = tok.lowercased()
            if connectors.contains(lower) {
                seenConnector = true
                continue
            }
            if let code = currencyAliases[lower] {
                if srcCurrency == nil && !seenConnector {
                    srcCurrency = code
                } else if dstCurrency == nil {
                    dstCurrency = code
                } else {
                    return nil
                }
                continue
            }
            if srcCurrency == nil || (leadingSym != nil && !seenConnector && dstCurrency == nil) {
                exprTokens.append(tok)
            } else {
                // Unknown trailing word (e.g. a normal sentence mentioning "100$" in a note)
                return nil
            }
        }

        guard let fromCode = srcCurrency else { return nil }
        let exprStr = exprTokens.joined(separator: " ")
        guard !exprStr.isEmpty, let amount = evaluateNumericExpression(exprStr), amount.isFinite else {
            return nil
        }

        // Smart default target: any foreign currency -> RUB; RUB -> USD; crypto -> USD
        let toCode: String
        if let explicit = dstCurrency {
            toCode = explicit
        } else if fromCode == "RUB" {
            toCode = "USD"
        } else if ["BTC", "ETH", "TON", "SOL"].contains(fromCode) {
            toCode = "USD"
        } else {
            toCode = "RUB"
        }
        guard fromCode != toCode else { return nil }

        guard let conv = FXRatesStore.shared.convert(amount: amount, from: fromCode, to: toCode) else {
            return nil
        }

        let inStr = "\(formatAmount(amount, currency: fromCode)) \(fromCode)"
        let outNum = formatAmount(conv.result, currency: toCode)
        let outSym = currencySymbols[toCode] ?? toCode
        let outDisplay = (toCode == "USD" || toCode == "EUR" || toCode == "GBP")
            ? "\(outSym)\(outNum)"
            : "\(outNum) \(outSym)"

        let copyNum = formatPlainCopyNumber(conv.result, currency: toCode)
        let rateStr = "1 \(fromCode) = \(formatUnitRate(conv.unitRate)) \(toCode)"

        return InstantCalcResult(
            inputLabel: inStr,
            outputDisplay: outDisplay,
            copyValue: copyNum,
            subtitle: "\(rateStr) · \(conv.ageText)",
            badge: "Валюта"
        )
    }

    // MARK: - Units

    private static func evaluateUnits(_ raw: String) -> InstantCalcResult? {
        let lower = raw.lowercased()
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Pattern: `<number> <fromUnit> (to|in|в) <toUnit>`
        guard let rx = try? NSRegularExpression(pattern: #"^(-?\d+(?:\.\d+)?)\s*([a-z\p{Cyrillic}°]+)\s+(?:to|in|в|->)\s+([a-z\p{Cyrillic}°]+)$"#) else {
            return nil
        }
        let ns = lower as NSString
        guard let m = rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)),
              let val = Double(ns.substring(with: m.range(at: 1))) else {
            return nil
        }
        let u1 = ns.substring(with: m.range(at: 2))
        let u2 = ns.substring(with: m.range(at: 3))

        // Temperature
        let isC: (String) -> Bool = { ["c", "°c", "с", "цельсий"].contains($0) }
        let isF: (String) -> Bool = { ["f", "°f", "фаренгейт"].contains($0) }
        if isC(u1) && isF(u2) {
            let res = val * 9.0 / 5.0 + 32.0
            let fmt = formatDecimal(res, maxFrac: 1)
            return InstantCalcResult(inputLabel: "\(formatDecimal(val, maxFrac: 1)) °C", outputDisplay: "\(fmt) °F", copyValue: fmt.replacingOccurrences(of: " ", with: ""), subtitle: "Температура", badge: "Единицы")
        }
        if isF(u1) && isC(u2) {
            let res = (val - 32.0) * 5.0 / 9.0
            let fmt = formatDecimal(res, maxFrac: 1)
            return InstantCalcResult(inputLabel: "\(formatDecimal(val, maxFrac: 1)) °F", outputDisplay: "\(fmt) °C", copyValue: fmt.replacingOccurrences(of: " ", with: ""), subtitle: "Температура", badge: "Единицы")
        }

        // Linear dimensions (length in meters, mass in kg, data in bytes)
        let length: [String: (Double, String)] = [
            "mm": (0.001, "мм"), "мм": (0.001, "мм"),
            "cm": (0.01, "см"), "см": (0.01, "см"),
            "m": (1.0, "м"), "м": (1.0, "м"),
            "km": (1000.0, "км"), "км": (1000.0, "км"),
            "in": (0.0254, "in"), "inch": (0.0254, "in"), "дюйм": (0.0254, "in"), "дюймов": (0.0254, "in"),
            "ft": (0.3048, "ft"), "фут": (0.3048, "ft"), "футов": (0.3048, "ft"),
            "mi": (1609.344, "mi"), "миль": (1609.344, "mi")
        ]
        let mass: [String: (Double, String)] = [
            "g": (0.001, "г"), "г": (0.001, "г"),
            "kg": (1.0, "кг"), "кг": (1.0, "кг"),
            "lb": (0.45359237, "lb"), "lbs": (0.45359237, "lb"), "фунт": (0.45359237, "lb"),
            "oz": (0.0283495, "oz")
        ]
        let dataSizes: [String: (Double, String)] = [
            "kb": (1_024, "КБ"), "кб": (1_024, "КБ"),
            "mb": (1_048_576, "МБ"), "мб": (1_048_576, "МБ"),
            "gb": (1_073_741_824, "ГБ"), "гб": (1_073_741_824, "ГБ"),
            "tb": (1_099_511_627_776, "ТБ"), "тб": (1_099_511_627_776, "ТБ")
        ]

        for table in [length, mass, dataSizes] {
            if let f = table[u1], let t = table[u2] {
                let res = (val * f.0) / t.0
                let fmt = formatDecimal(res, maxFrac: res >= 100 ? 1 : 2)
                return InstantCalcResult(
                    inputLabel: "\(formatDecimal(val, maxFrac: 2)) \(f.1)",
                    outputDisplay: "\(fmt) \(t.1)",
                    copyValue: fmt.replacingOccurrences(of: " ", with: ""),
                    subtitle: "Конвертация единиц",
                    badge: "Единицы"
                )
            }
        }
        return nil
    }

    // MARK: - Pure Swift Crash-Proof Math Evaluator

    private static func evaluateMathQuery(_ raw: String) -> InstantCalcResult? {
        // Handle `15% of 80000` / `15% от 80000`
        let lower = raw.lowercased().replacingOccurrences(of: ",", with: ".")
        if let rx = try? NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)\s*%\s*(?:of|от)\s*(\d+(?:\.\d+)?[kкmм]?)$"#) {
            let ns = lower as NSString
            if let m = rx.firstMatch(in: lower, range: NSRange(location: 0, length: ns.length)),
               let pct = Double(ns.substring(with: m.range(at: 1))),
               let base = evaluateNumericExpression(ns.substring(with: m.range(at: 2))) {
                let res = base * (pct / 100.0)
                let fmt = formatDecimal(res, maxFrac: 2)
                return InstantCalcResult(
                    inputLabel: "\(formatDecimal(pct, maxFrac: 2))% от \(formatDecimal(base, maxFrac: 2))",
                    outputDisplay: fmt,
                    copyValue: formatPlainCopyNumber(res, currency: nil),
                    subtitle: "Процент",
                    badge: "Калькулятор"
                )
            }
        }

        // Require at least one operator (`+`, `-`, `*`, `/`, `^`, `%`, `×`, `÷`, or `k`/`m` suffix) so plain numbers like "2026" don't pop calculator noise
        let hasOperator = raw.contains(where: { "+-*/^%×÷()".contains($0) })
        guard hasOperator else { return nil }
        guard let val = evaluateNumericExpression(raw), val.isFinite else { return nil }

        let fmt = formatDecimal(val, maxFrac: abs(val) >= 1000 ? 2 : 4)
        return InstantCalcResult(
            inputLabel: raw.trimmingCharacters(in: .whitespaces),
            outputDisplay: fmt,
            copyValue: formatPlainCopyNumber(val, currency: nil),
            subtitle: "Enter · скопировать",
            badge: "Калькулятор"
        )
    }

    /// Recursive-descent arithmetic parser supporting `+ - * / ^ ()`, comma decimals, `k/к/m/м/млн` suffixes,
    /// and trailing percentage adjustments (`15000 - 13%` -> `13050`, `42000 + 20%` -> `50400`).
    public static func evaluateNumericExpression(_ input: String) -> Double? {
        var cleaned = input
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: ",", with: ".")
            .lowercased()

        // Replace `млн` with `m`
        cleaned = cleaned.replacingOccurrences(of: "млн", with: "m")
        guard !cleaned.isEmpty else { return nil }

        var parser = MathParser(Array(cleaned))
        guard let value = parser.parseExpression(), parser.isAtEnd else { return nil }
        return value.isFinite ? value : nil
    }

    private struct MathParser {
        let chars: [Character]
        var pos = 0

        init(_ chars: [Character]) { self.chars = chars }
        var isAtEnd: Bool { pos >= chars.count }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while pos < chars.count {
                let op = chars[pos]
                guard op == "+" || op == "-" else { break }
                pos += 1
                guard let (rhs, isPct) = parseTermWithPct() else { return nil }
                if isPct {
                    lhs = (op == "+") ? lhs * (1.0 + rhs / 100.0) : lhs * (1.0 - rhs / 100.0)
                } else {
                    lhs = (op == "+") ? (lhs + rhs) : (lhs - rhs)
                }
            }
            return lhs
        }

        mutating func parseTermWithPct() -> (Double, Bool)? {
            guard let val = parseTerm() else { return nil }
            if pos < chars.count && chars[pos] == "%" {
                pos += 1
                return (val, true)
            }
            return (val, false)
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while pos < chars.count {
                let op = chars[pos]
                guard op == "*" || op == "/" else { break }
                pos += 1
                guard let rhs = parsePower() else { return nil }
                if op == "/" {
                    guard abs(rhs) > 1e-12 else { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
            return lhs
        }

        mutating func parsePower() -> Double? {
            guard let base = parseUnary() else { return nil }
            if pos < chars.count && chars[pos] == "^" {
                pos += 1
                guard let exp = parsePower() else { return nil }
                return pow(base, exp)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if pos < chars.count && chars[pos] == "-" {
                pos += 1
                return parseUnary().map { -$0 }
            }
            if pos < chars.count && chars[pos] == "+" {
                pos += 1
                return parseUnary()
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard pos < chars.count else { return nil }
            if chars[pos] == "(" {
                pos += 1
                guard let inner = parseExpression(), pos < chars.count, chars[pos] == ")" else { return nil }
                pos += 1
                return inner
            }
            let start = pos
            var seenDot = false
            while pos < chars.count {
                let c = chars[pos]
                if c.isNumber {
                    pos += 1
                } else if c == "." && !seenDot {
                    seenDot = true
                    pos += 1
                } else {
                    break
                }
            }
            guard pos > start, var num = Double(String(chars[start..<pos])) else { return nil }

            // Magnitude suffix (`10k`, `10к`, `1.5m`, `1.5м`)
            if pos < chars.count {
                let suf = chars[pos]
                if suf == "k" || suf == "к" {
                    num *= 1_000.0
                    pos += 1
                } else if suf == "m" || suf == "м" {
                    num *= 1_000_000.0
                    pos += 1
                }
            }
            return num
        }
    }

    // MARK: - Formatting

    private static func formatAmount(_ value: Double, currency: String) -> String {
        if ["BTC", "ETH"].contains(currency) && abs(value) < 10 {
            return formatDecimal(value, maxFrac: 5)
        }
        if abs(value) >= 1000 {
            return formatDecimal(value, maxFrac: 0)
        }
        return formatDecimal(value, maxFrac: 2)
    }

    private static func formatUnitRate(_ value: Double) -> String {
        if value >= 100 { return formatDecimal(value, maxFrac: 2) }
        if value >= 1 { return formatDecimal(value, maxFrac: 3) }
        return formatDecimal(value, maxFrac: 6)
    }

    private static func formatPlainCopyNumber(_ value: Double, currency: String?) -> String {
        if let c = currency, ["BTC", "ETH"].contains(c), abs(value) < 10 {
            return String(format: "%.5f", value).replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        }
        if abs(value.rounded() - value) < 1e-6 || (currency != nil && abs(value) >= 1000) {
            return String(format: "%.0f", value.rounded())
        }
        return String(format: "%.2f", value)
            .replacingOccurrences(of: #"(\.\d*?[1-9])0+$"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\.00$"#, with: "", options: .regularExpression)
    }

    public static func formatDecimal(_ value: Double, maxFrac: Int) -> String {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = " "
        nf.decimalSeparator = "."
        nf.minimumFractionDigits = 0
        nf.maximumFractionDigits = maxFrac
        return nf.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }
}

// MARK: - Keyboard Layout Normalizer (RU <-> EN QWERTY so `еуду` finds `Telegram`!)

public enum KeyboardLayoutMapper {
    private static let ruToEn: [Character: Character] = [
        "й": "q", "ц": "w", "у": "e", "к": "r", "е": "t", "н": "y", "г": "u", "ш": "i", "щ": "o", "з": "p",
        "х": "[", "ъ": "]", "ф": "a", "ы": "s", "в": "d", "а": "f", "п": "g", "р": "h", "о": "j", "л": "k",
        "д": "l", "ж": ";", "э": "'", "я": "z", "ч": "x", "с": "c", "м": "v", "и": "b", "т": "n", "ь": "m",
        "б": ",", "ю": "."
    ]

    private static let enToRu: [Character: Character] = {
        var inv: [Character: Character] = [:]
        for (k, v) in ruToEn { inv[v] = k }
        return inv
    }()

    public static func toEnglishLayout(_ s: String) -> String {
        String(s.lowercased().map { ruToEn[$0] ?? $0 })
    }

    public static func toRussianLayout(_ s: String) -> String {
        String(s.lowercased().map { enToRu[$0] ?? $0 })
    }
}

// MARK: - Command Palette Items & Indexer (Apps + macOS Settings + Block Vault)

public enum CommandActionPayload: Equatable, Sendable {
    case copyText(String, feedback: String)
    case launchApp(URL)
    case openURL(URL)
    case openVaultHit(SearchHit)
    case openBlockSettings
    case openBlockMain
    case openBlockDay
    case openBlockMeetings
    case toggleMeetingOverlay
    case startMeeting(String?)
    case stopMeeting
    case saveWindowScene(String)
    case activateWindowScene(String)
    case captureBugReport(String)
    case activateVisitedContext(VisitedContextRecord)
    case saveQuickNote(String)
    case windowSnap(WindowSnapAction)
}

public struct CommandPaletteItem: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let badge: String
    public let appPathForIcon: String?
    public let sfSymbol: String?
    public let vaultThumbnailPath: String?
    public let faviconDomain: String?
    public let action: CommandActionPayload

    public init(
        id: String,
        title: String,
        subtitle: String,
        badge: String,
        appPathForIcon: String?,
        sfSymbol: String?,
        vaultThumbnailPath: String?,
        faviconDomain: String? = nil,
        action: CommandActionPayload
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.appPathForIcon = appPathForIcon
        self.sfSymbol = sfSymbol
        self.vaultThumbnailPath = vaultThumbnailPath
        self.faviconDomain = faviconDomain
        self.action = action
    }
}

public struct IndexedAppEntry: Sendable {
    public let name: String
    public let lowerName: String
    public let localizedName: String
    public let lowerLocalized: String
    public let url: URL
    public let aliases: [String]
}

public struct SystemSettingEntry: Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let keywords: [String]
    public let icon: String
    public let deepLink: URL
}

public final class AppLauncherIndex: @unchecked Sendable {
    public static let shared = AppLauncherIndex()

    private let lock = NSLock()
    private var apps: [IndexedAppEntry] = []
    private var frecencyCache: [String: Int] = [:]
    private var lastScan: Date = .distantPast
    private let frecencyKey = "block.commandbar.frecency"

    private static let knownAliases: [String: [String]] = [
        "telegram": ["тг", "телега", "телеграм", "tg"],
        "slack": ["слак", "слэк"],
        "safari": ["сафари", "браузер"],
        "aside": ["асайд", "браузер"],
        "firefox": ["лиса", "фаерфокс", "файрфокс"],
        "yandex": ["яндекс"],
        "yandex.telemost": ["телемост", "яндекс телемост"],
        "spotify": ["спотифай", "спотик", "музыка"],
        "finder": ["файндер", "проводник"],
        "terminal": ["терминал", "консоль"],
        "ghostty": ["терминал", "консоль"],
        "activity monitor": ["мониторинг системы", "диспетчер задач", "процессы"],
        "system settings": ["системные настройки", "настройки macos", "настройки системы", "settings", "preferences"],
        "notes": ["заметки"],
        "calendar": ["календарь"],
        "mail": ["почта"],
        "messages": ["сообщения"],
        "preview": ["просмотр"],
        "calculator": ["калькулятор"],
        "screenshot": ["скриншот", "снимок экрана"],
        "bitwarden": ["пароли", "passwords", "битварден"],
        "tailscale": ["впн", "vpn", "тейлскейл"],
        "amneziavpn": ["впн", "vpn", "амнезия"],
        "zoom.us": ["зум", "звонок", "zoom"],
        "chatgpt": ["гпт", "чатгпт"],
        "claude": ["клод"],
        "antigravity": ["антигравити", "аги"],
        "sonos": ["сонос", "колонка"],
        "express": ["экспресс"],
        "happ": ["хапп"],
        "obsbot_center": ["обсбот", "камера"],
        "block": ["блок"]
    ]

    public static let systemSettings: [SystemSettingEntry] = [
        SystemSettingEntry(
            id: "sys.root", title: "Настройки macOS", subtitle: "Системные настройки",
            keywords: ["настройки", "система", "settings", "system", "preferences", "macos"],
            icon: "gearshape", deepLink: URL(string: "x-apple.systempreferences:")!
        ),
        SystemSettingEntry(
            id: "sys.wifi", title: "Wi-Fi", subtitle: "Настройки macOS",
            keywords: ["wifi", "wi-fi", "вайфай", "вай-фай", "сеть", "интернет", "network"],
            icon: "wifi", deepLink: URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")!
        ),
        SystemSettingEntry(
            id: "sys.bt", title: "Bluetooth", subtitle: "Настройки macOS",
            keywords: ["bluetooth", "блютуз", "блютус", "наушники", "мышь", "клавиатура"],
            icon: "dot.radiowaves.left.and.right", deepLink: URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!
        ),
        SystemSettingEntry(
            id: "sys.sound", title: "Звук", subtitle: "Настройки macOS",
            keywords: ["sound", "audio", "звук", "микрофон", "динамики", "громкость"],
            icon: "speaker.wave.2", deepLink: URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!
        ),
        SystemSettingEntry(
            id: "sys.displays", title: "Дисплеи", subtitle: "Настройки macOS",
            keywords: ["display", "displays", "монитор", "экран", "дисплей", "яркость", "разрешение"],
            icon: "display", deepLink: URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!
        ),
        SystemSettingEntry(
            id: "sys.keyboard", title: "Клавиатура", subtitle: "Настройки macOS",
            keywords: ["keyboard", "клавиатура", "раскладка", "хоткеи", "shortcuts"],
            icon: "keyboard", deepLink: URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        ),
        SystemSettingEntry(
            id: "sys.privacy", title: "Конфиденциальность", subtitle: "Настройки macOS",
            keywords: ["privacy", "security", "приватность", "безопасность", "доступ", "микрофон", "accessibility"],
            icon: "hand.raised", deepLink: URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
        ),
        SystemSettingEntry(
            id: "sys.network", title: "Сеть и VPN", subtitle: "Настройки macOS",
            keywords: ["network", "vpn", "сеть", "прокси", "dns"],
            icon: "network", deepLink: URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension")!
        )
    ]

    private init() {
        self.frecencyCache = (UserDefaults.standard.dictionary(forKey: frecencyKey) as? [String: Int]) ?? [:]
        rescanAsync()
    }

    public func rescanAsync() {
        Task.detached(priority: .utility) { [weak self] in
            self?.rescanSync()
        }
    }

    public func rescanSync() {
        let fm = FileManager.default
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        let dirs: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true),
            homeApps
        ]

        var seen = Set<String>()
        var found: [IndexedAppEntry] = []

        func addBundle(_ rawItem: URL) {
            let item = rawItem.resolvingSymlinksInPath()
            guard item.pathExtension.lowercased() == "app",
                  fm.fileExists(atPath: item.path) else { return }
            let rawName = item.deletingPathExtension().lastPathComponent
            let lower = rawName.lowercased()
            guard !seen.contains(lower) else { return }
            seen.insert(lower)

            let loc = (try? item.resourceValues(forKeys: [.localizedNameKey]).localizedName)
                ?? fm.displayName(atPath: item.path)
            let cleanLoc = loc.hasSuffix(".app") ? String(loc.dropLast(4)) : loc
            let aliases = Self.knownAliases[lower] ?? []
            found.append(IndexedAppEntry(
                name: rawName,
                lowerName: lower,
                localizedName: cleanLoc,
                lowerLocalized: cleanLoc.lowercased(),
                url: item,
                aliases: aliases
            ))
        }

        // Explicit system & Cryptex bundles (Finder + Safari symlink hidden by UF_HIDDEN on macOS 27)
        for explicitPath in [
            "/System/Library/CoreServices/Finder.app",
            "/Applications/Safari.app",
            "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"
        ] {
            let u = URL(fileURLWithPath: explicitPath)
            if fm.fileExists(atPath: u.path) {
                addBundle(u)
            }
        }

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .localizedNameKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for item in items {
                if item.pathExtension.lowercased() == "app" {
                    addBundle(item)
                } else if (dir.path == "/Applications" || dir.path == homeApps.path),
                          (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    // Also index 1-level organizer folders inside /Applications or ~/Applications (e.g. Setapp, Chrome Apps)
                    if let subItems = try? fm.contentsOfDirectory(
                        at: item,
                        includingPropertiesForKeys: [.localizedNameKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for sub in subItems where sub.pathExtension.lowercased() == "app" {
                            addBundle(sub)
                        }
                    }
                }
            }
        }
        found.sort { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }

        lock.lock()
        self.apps = found
        self.lastScan = Date()
        lock.unlock()
    }

    public func allEntries() -> [IndexedAppEntry] {
        lock.lock()
        let copy = apps
        lock.unlock()
        if copy.isEmpty {
            rescanSync()
            lock.lock()
            let fresh = apps
            lock.unlock()
            return fresh
        }
        return copy
    }

    public func recordLaunch(id: String) {
        lock.lock()
        frecencyCache[id, default: 0] += 1
        let snapshot = frecencyCache
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: frecencyKey)
    }

    public func search(query: String, limit: Int = 5) -> [CommandPaletteItem] {
        lock.lock()
        var currentApps = apps
        let frecency = frecencyCache
        let stale = Date().timeIntervalSince(lastScan) > 300
        lock.unlock()

        if currentApps.isEmpty {
            rescanSync()
            lock.lock()
            currentApps = apps
            lock.unlock()
        } else if stale {
            rescanAsync()
        }

        var trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Strip optional launch verbs ("открыть сафари" -> "сафари", "open safari" -> "safari")
        let lowerRaw = trimmed.lowercased()
        let launchPrefixes = [
            "открыть ", "открой ", "запустить ", "запусти ", "включить ", "включи ", "покажи ",
            "open ", "launch ", "start "
        ]
        for pref in launchPrefixes where lowerRaw.hasPrefix(pref) {
            let stripped = String(trimmed.dropFirst(pref.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                trimmed = stripped
                break
            }
        }

        let qLower = trimmed.lowercased()
        let qEn = KeyboardLayoutMapper.toEnglishLayout(qLower)
        let qRu = KeyboardLayoutMapper.toRussianLayout(qLower)
        let variants = Array(Set([qLower, qEn, qRu])).filter { !$0.isEmpty }

        var scored: [(score: Int, item: CommandPaletteItem)] = []

        // 1) Block self-actions
        let blockSettingsKeys = ["настройки block", "block settings", "настройки блока", "оформление", "диктовка"]
        if let s = bestMatchScore(variants: variants, primary: "настройки block", aliases: blockSettingsKeys) {
            scored.append((s + 40, CommandPaletteItem(
                id: "block.settings",
                title: "Настройки Block",
                subtitle: "Оформление, диктовка, островок",
                badge: "Block",
                appPathForIcon: nil,
                sfSymbol: "slider.horizontal.3",
                vaultThumbnailPath: nil,
                action: .openBlockSettings
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "открыть block", aliases: ["block", "блок", "копилка", "поток"]) {
            scored.append((s + 20, CommandPaletteItem(
                id: "block.open",
                title: "Открыть Block",
                subtitle: "Поток записей и фото",
                badge: "Block",
                appPathForIcon: nil,
                sfSymbol: "square.inset.filled",
                vaultThumbnailPath: nil,
                action: .openBlockMain
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "день в процентах", aliases: ["день", "время", "статистика", "активность", "фокус", "куда заходил", "что читал", "day"]) {
            scored.append((s + 45, CommandPaletteItem(
                id: "block.day",
                title: "День в % · Куда ушло время",
                subtitle: "Контексты, приложения, что читал",
                badge: "Block",
                appPathForIcon: nil,
                sfSymbol: "chart.bar.xaxis",
                vaultThumbnailPath: nil,
                action: .openBlockDay
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "дашборд браузера", aliases: ["new tab", "радар", "дашборд", "стартовая", "dashboard", "localhost"]) {
            scored.append((s + 38, CommandPaletteItem(
                id: "block.dashboard",
                title: "Открыть дашборд Block (⌘T)",
                subtitle: "http://127.0.0.1:47777",
                badge: "Браузер",
                appPathForIcon: nil,
                sfSymbol: "safari",
                vaultThumbnailPath: nil,
                action: .openURL(LocalDashboardServer.dashboardURL)
            )))
        }

        // 1b) Granola-style Live Meetings ("встреча", "созвон", "транскрипт")
        if let s = bestMatchScore(variants: variants, primary: "начать запись встречи", aliases: ["встреча", "созвон", "звонок", "записать встречу", "granola", "гранола", "транскрипт встречи", "meeting"]) {
            scored.append((s + 48, CommandPaletteItem(
                id: "block.meeting.start",
                title: "Начать запись встречи",
                subtitle: "Живой транскрипт по спикерам без BlackHole и ботов",
                badge: "Встречи",
                appPathForIcon: nil,
                sfSymbol: "person.2.wave.2.fill",
                vaultThumbnailPath: nil,
                action: .startMeeting(nil)
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "остановить запись встречи", aliases: ["стоп встречи", "завершить встречу", "закончить созвон", "stop meeting"]) {
            scored.append((s + 46, CommandPaletteItem(
                id: "block.meeting.stop",
                title: "Завершить запись встречи",
                subtitle: "Сохранить итоговый транскрипт в ~/Block/meetings",
                badge: "Встречи",
                appPathForIcon: nil,
                sfSymbol: "stop.circle.fill",
                vaultThumbnailPath: nil,
                action: .stopMeeting
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "поверх звонка живой транскрипт", aliases: ["поверх звонка", "транскрипт поверх", "поверх окон", "плавающий транскрипт", "компактный транскрипт", "покажи транскрипт", "окно звонка", "granola"]) {
            scored.append((s + 47, CommandPaletteItem(
                id: "block.meeting.overlay",
                title: "Поверх звонка · Живой транскрипт (⌃⌥M)",
                subtitle: "Компактная карточка реплик по людям поверх Zoom / Meet (⌃⌥M быстро скрыть)",
                badge: "Встречи",
                appPathForIcon: nil,
                sfSymbol: "pip.fill",
                vaultThumbnailPath: nil,
                action: .toggleMeetingOverlay
            )))
        }
        if let s = bestMatchScore(variants: variants, primary: "открыть встречи и транскрипты", aliases: ["встречи", "транскрипт", "протоколы", "созвоны", "meetings"]) {
            scored.append((s + 42, CommandPaletteItem(
                id: "block.meetings.open",
                title: "Встречи · Живой транскрипт",
                subtitle: "Открыть экран встреч и реплик по людям",
                badge: "Block",
                appPathForIcon: nil,
                sfSymbol: "person.2.wave.2",
                vaultThumbnailPath: nil,
                action: .openBlockMeetings
            )))
        }

        // 1c) Voice / Typed Bug Report Packet for AI Agents ("баг: ...", "багрепорт")
        let lowerTrimmed = trimmed.lowercased().replacingOccurrences(of: "\u{0451}", with: "е")
        if lowerTrimmed.hasPrefix("баг:") || lowerTrimmed.hasPrefix("баг ") || lowerTrimmed.hasPrefix("bug:") || lowerTrimmed.hasPrefix("bug ") {
            let desc = trimmed.drop(while: { $0 != ":" && $0 != " " }).dropFirst().trimmingCharacters(in: .whitespaces)
            scored.append((265, CommandPaletteItem(
                id: "block.bug.inline",
                title: desc.isEmpty ? "Снять баг-пакет активного окна" : "Баг-пакет: \(desc)",
                subtitle: "Скрин окна + Vision OCR + активный URL -> block-mcp",
                badge: "Агенту",
                appPathForIcon: nil,
                sfSymbol: "ladybug.fill",
                vaultThumbnailPath: nil,
                action: .captureBugReport(desc)
            )))
        } else if let s = bestMatchScore(variants: variants, primary: "баг-репорт для агента", aliases: ["баг", "багрепорт", "bug report", "отчет об ошибке"]) {
            scored.append((s + 44, CommandPaletteItem(
                id: "block.bug.hotkey",
                title: "Записать голосовой баг-пакет (⌃⌥B)",
                subtitle: "Скрин активного окна + URL + голос GigaAM -> block-mcp",
                badge: "Агенту",
                appPathForIcon: nil,
                sfSymbol: "ladybug.fill",
                vaultThumbnailPath: nil,
                action: .captureBugReport("")
            )))
        }

        // 1d) Window Scenes ("сохрани сцену Код", "сцена Созвон", "режим кода")
        let saveScenePrefixes = ["сохрани сцену ", "сохранить сцену ", "запомни сцену ", "создай сцену ", "save scene "]
        for sp in saveScenePrefixes where lowerTrimmed.hasPrefix(sp) {
            let sceneName = String(trimmed.dropFirst(sp.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sceneName.isEmpty {
                scored.append((270, CommandPaletteItem(
                    id: "scene.save.\(sceneName.lowercased())",
                    title: "Сохранить сцену окон «\(sceneName)»",
                    subtitle: "Запомнить текущие открытые окна и их пропорции",
                    badge: "Сцена",
                    appPathForIcon: nil,
                    sfSymbol: "macwindow.on.rectangle",
                    vaultThumbnailPath: nil,
                    action: .saveWindowScene(sceneName)
                )))
            }
        }

        // 2) macOS System Settings panes
        for pane in Self.systemSettings {
            if let s = bestMatchScore(variants: variants, primary: pane.title.lowercased(), aliases: pane.keywords) {
                let bonus = min(40, (frecency[pane.id] ?? 0) * 6)
                scored.append((s + bonus, CommandPaletteItem(
                    id: pane.id,
                    title: pane.title,
                    subtitle: pane.subtitle,
                    badge: "Настройки",
                    appPathForIcon: nil,
                    sfSymbol: pane.icon,
                    vaultThumbnailPath: nil,
                    action: .openURL(pane.deepLink)
                )))
            }
        }

        // 2b) Window Management actions (Rectangle / Raycast parity inside Command Bar)
        let windowActions: [(WindowSnapAction, String, String, [String])] = [
            (.left, "⌘⌥← · 1/2 -> 2/3 -> 1/3", "rectangle.lefthalf.filled", ["окно влево", "влево", "левая половина", "left half", "window left"]),
            (.right, "⌘⌥→ · 1/2 -> 2/3 -> 1/3", "rectangle.righthalf.filled", ["окно вправо", "вправо", "правая половина", "right half", "window right"]),
            (.top, "⌘⌥↑ · 1/2 -> 2/3 -> 1/3", "rectangle.tophalf.filled", ["окно вверх", "вверх", "верхняя половина", "top half", "window top"]),
            (.bottom, "⌘⌥↓ · 1/2 -> 2/3 -> 1/3", "rectangle.bottomhalf.filled", ["окно вниз", "вниз", "нижняя половина", "bottom half", "window bottom"]),
            (.maximize, "⌘⌥↩ · Весь экран / Центр", "arrow.up.left.and.arrow.down.right", ["на весь экран", "развернуть окно", "максимизировать", "maximize", "full"]),
            (.center, "Окно по центру экрана", "rectangle.center.inset.filled", ["окно по центру", "по центру", "центр", "center window"]),
            (.restore, "⌘⌥⌫ · Вернуть исходный размер", "arrow.uturn.backward", ["вернуть размер", "вернуть окно", "restore window"]),
            (.nextDisplay, "⌃⌥⌘→ · Перенести на другой монитор", "display.2", ["следующий экран", "другой монитор", "next display"]),
            (.topLeft, "Четверть экрана", "rectangle.inset.topleft.filled", ["левый верхний", "верхний левый", "top left"]),
            (.topRight, "Четверть экрана", "rectangle.inset.topright.filled", ["правый верхний", "верхний правый", "top right"]),
            (.bottomLeft, "Четверть экрана", "rectangle.inset.bottomleft.filled", ["левый нижний", "нижний левый", "bottom left"]),
            (.bottomRight, "Четверть экрана", "rectangle.inset.bottomright.filled", ["правый нижний", "нижний правый", "bottom right"])
        ]
        for (act, sub, icon, keys) in windowActions {
            if let s = bestMatchScore(variants: variants, primary: act.title.lowercased(), aliases: keys) {
                scored.append((s + 15, CommandPaletteItem(
                    id: "win.\(act.rawValue)",
                    title: act.title,
                    subtitle: sub,
                    badge: "Окно",
                    appPathForIcon: nil,
                    sfSymbol: icon,
                    vaultThumbnailPath: nil,
                    action: .windowSnap(act)
                )))
            }
        }

        // 3) Installed macOS Apps (including localized display names + Finder)
        for app in currentApps {
            var allAliases = app.aliases
            if app.lowerLocalized != app.lowerName {
                allAliases.append(app.lowerLocalized)
            }
            if let s = bestMatchScore(variants: variants, primary: app.lowerName, aliases: allAliases) {
                let itemID = "app.\(app.lowerName)"
                let bonus = min(60, (frecency[itemID] ?? 0) * 8)
                scored.append((s + bonus + 10, CommandPaletteItem(
                    id: itemID,
                    title: app.localizedName,
                    subtitle: app.localizedName != app.name ? app.name : app.url.deletingLastPathComponent().path,
                    badge: "Приложение",
                    appPathForIcon: app.url.path,
                    sfSymbol: nil,
                    vaultThumbnailPath: nil,
                    action: .launchApp(app.url)
                )))
            }
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.item.title.localizedCaseInsensitiveCompare($1.item.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.item))
    }

    private func bestMatchScore(variants: [String], primary: String, aliases: [String]) -> Int? {
        var best: Int? = nil
        for q in variants {
            if let sc = scoreSingle(query: q, candidate: primary) {
                best = max(best ?? 0, sc + 20)
            }
            for al in aliases {
                if let sc = scoreSingle(query: q, candidate: al.lowercased()) {
                    best = max(best ?? 0, sc)
                }
            }
        }
        return best
    }

    private func scoreSingle(query: String, candidate: String) -> Int? {
        if candidate == query { return 200 }
        if candidate.hasPrefix(query) { return 160 - min(30, candidate.count - query.count) }
        // Word boundary match (e.g. `mon` -> `Activity Monitor`)
        let words = candidate.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if words.contains(where: { $0.hasPrefix(query) }) { return 120 }
        if query.count >= 2 && candidate.contains(query) { return 90 }
        // Tight subsequence match for >=3 chars (e.g. `tlg` -> `telegram`)
        if query.count >= 3 && isSubsequence(query, in: candidate) { return 60 }
        return nil
    }

    private func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        var nIdx = needle.startIndex
        for ch in haystack {
            if ch == needle[nIdx] {
                nIdx = needle.index(after: nIdx)
                if nIdx == needle.endIndex { return true }
            }
        }
        return false
    }
}
