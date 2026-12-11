import Foundation

/// Search the last window scan, with one result per workspace. Match each app with
/// its own title so a word from a different window cannot complete the query.
public struct WorkspaceSearch {
    public struct Window: Equatable {
        let app: String
        let title: String

        public init(app: String, title: String) {
            self.app = app
            self.title = title
        }
    }

    public struct Result {
        public let number: Int
        public let subtitle: String
    }

    private struct Workspace {
        let windows: [Window]
        let summary: Result
        let names: [(key: Match.Name, subtitle: String)]

        init(number: Int, windows: [Window]) {
            self.windows = windows
            var apps = [String](), grouped = [String: [Window]]()
            for window in windows {
                if grouped[window.app] == nil { apps.append(window.app) }
                grouped[window.app, default: []].append(window)
            }
            let label = apps.isEmpty ? "Empty" : apps.joined(separator: ", ")
            summary = Result(number: number, subtitle: label)
            var names = [(Match.Name("Workspace \(number)"), label)]
            for app in apps {
                // "ws Preview" should tell two workspaces apart before you type the document name.
                let group = grouped[app] ?? []
                let titles = group.map(\.title).filter { !$0.isEmpty && $0 != app }
                let more = group.count > 1 ? " (+\(group.count - 1))" : ""
                names.append((Match.Name(app), titles.first.map { "\(app) · \($0)\(more)" } ?? label))
                for title in titles {
                    let detail = "\(app) · \(title)"
                    names.append((Match.Name(title), detail))
                    names.append((Match.Name("\(app) \(title)"), detail))
                }
            }
            self.names = names
        }

        func best(_ query: Match.Query) -> (row: Result, score: Int)? {
            var best: (Result, Int)?
            for name in names {
                guard let score = Match.score(query, name.key), score > (best?.1 ?? Int.min) else { continue }
                best = (Result(number: summary.number, subtitle: name.subtitle), score)
            }
            return best
        }
    }

    private var workspaces: [Workspace]

    public init(range: ClosedRange<Int>, windowsOn: (Int) -> [Window] = { _ in [] }) {
        workspaces = range.map { Workspace(number: $0, windows: windowsOn($0)) }
    }

    /// A scan can replace only a title. Prepare keys again only for workspaces whose contents changed.
    @discardableResult
    public mutating func update(windowsOn: (Int) -> [Window]) -> Bool {
        var changed = false
        for i in workspaces.indices {
            let number = workspaces[i].summary.number
            let windows = windowsOn(number)
            if workspaces[i].windows != windows {
                workspaces[i] = Workspace(number: number, windows: windows)
                changed = true
            }
        }
        return changed
    }

    /// Only a separate "ws " at the start narrows the main launcher.
    public static func shortcut(_ text: String) -> String? {
        let trimmed = text.drop(while: \.isWhitespace)
        guard trimmed.prefix(2).lowercased() == "ws", trimmed.dropFirst(2).first?.isWhitespace == true else { return nil }
        return trimmed.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func search(_ text: String) -> [Result] {
        let words = text.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return workspaces.map(\.summary) }
        if words.count == 1 || (words.count == 2 && words[0].lowercased() == "workspace"),
           let last = words.last, last.count == 1, let number = Int(last),
           let exact = workspaces.first(where: { $0.summary.number == number }) {
            return [exact.summary]
        }
        let query = Match.Query(text)
        return workspaces.compactMap { $0.best(query) }.sorted {
            $0.score == $1.score ? $0.row.number < $1.row.number : $0.score > $1.score
        }.map(\.row)
    }
}
