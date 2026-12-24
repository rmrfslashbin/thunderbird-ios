// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/

#if os(iOS)
import Core
import Foundation

/// What to find related things for: an email, or words that someone typed.
struct RelatedQuery: Identifiable, Equatable {
    let id: UUID = UUID()
    /// What is searched for by its meaning.
    let text: String
    /// Whom to look for among the people.
    let person: String
    /// The email that it was made from, which isn't related to itself.
    let email: Email?

    private static let limit: Int = 600

    init(_ words: String) {
        text = words
        person = words
        email = nil
    }

    init(_ email: Email) {
        let subject: String = (email.subject ?? "").replacing(/^(\s*(re|fwd?|aw|wg|tr|sv)(\[\d+\])?\s*:\s*)+/.ignoresCase(), with: "")
        // Quoted text belongs to other emails, and links say little
        let lines: [Substring] = (email.body?.plainText ?? email.preview ?? "").split(whereSeparator: \.isNewline).filter { !$0.hasPrefix(">") }
        let words: String = lines.joined(separator: " ").replacing(/https?:\/\/\S+/, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = [subject, email.senderName, String(words.prefix(Self.limit))].filter { !$0.isEmpty }.joined(separator: "\n")
        person = email.senderName
        self.email = email
    }

    // MARK: Equatable
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// Something that isn't an email.
struct RelatedItem: Identifiable, Hashable {
    enum Kind {
        case task, note, file, person
    }

    let id: String
    let kind: Kind
    let title: String
    /// More about it, on one line.
    let detail: String
    /// All of its text.
    let text: String
    let isDone: Bool
    /// Where it can be opened.
    let url: URL?

    init(id: String, kind: Kind, title: String, detail: String = "", text: String = "", isDone: Bool = false, url: URL? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.text = text
        self.isDone = isDone
        self.url = url
    }
}

/// An email that was found.
struct RelatedEmail: Identifiable, Hashable {
    let id: String
    /// The id that the mail server gave it, if it came from one that has such ids.
    let serverID: String?
    let messageID: String?
    let subject: String
    let sender: String
    let date: Date?
}

/// Searches Underveil by meaning. It knows more than one mailbox: also notes, tasks, packages and people.
struct RelatedSearch: Sendable {
    /// What was found, the closest first.
    struct Results: Sendable {
        var emails: [RelatedEmail] = []
        var items: [RelatedItem] = []
        /// What couldn't be searched.
        var missing: [Part] = []
        /// Why not.
        var problem: Error?

        var isEmpty: Bool { emails.isEmpty && items.isEmpty }

        fileprivate mutating func miss(_ part: Part, _ error: Error) {
            missing.append(part)
            problem = error
        }

        func items(_ kind: RelatedItem.Kind) -> [RelatedItem] { items.filter { $0.kind == kind } }
    }

    /// What is searched.
    enum Part {
        case mail, tasks, notes, files, people
    }

    enum Failure: Error {
        /// The sign-in may not search.
        case refused
        /// A service didn't do what it was asked.
        case unexpectedAnswer
    }

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// - Parameters:
    ///   - token: Returns what to sign in to the services with.
    ///   - send: Sends a request.
    init(
        token: @escaping @Sendable () async throws -> String,
        send: @escaping Send = { try await URLSession.shared.data(for: $0) }
    ) {
        self.token = token
        self.send = send
    }

    private let token: @Sendable () async throws -> String
    private let send: Send

    private static let life: URL = URL(string: "https://api.life.webby.sigler.io/api/v1/search")!
    private static let notes: URL = URL(string: "https://api.engram.webby.sigler.io/api/v1/memories/search")!
    private static let tasks: URL = URL(string: "https://api.pbj.webby.sigler.io/api/v1/search")!

    /// How close something has to be. The services always answer with whatever is closest, even if it has nothing to do with
    /// the question, and each has its own measure. These lie between what they gave for sensible and for absurd questions.
    private enum Closeness {
        static let email: Double = 0.6
        static let file: Double = 0.55
        static let person: Double = 0.65
        static let note: Double = 0.4
        static let taskDistance: Double = 0.4
    }

    /// Everything that is related. What can't be searched doesn't keep the rest from being found.
    func find(_ query: RelatedQuery) async throws -> Results {
        let token: String = try await token()
        async let emails: Result<[RelatedEmail], Error> = result { try await self.emails(query, token) }
        async let tasks: Result<[RelatedItem], Error> = result { try await self.tasks(query, token) }
        async let notes: Result<[RelatedItem], Error> = result { try await self.notes(query, token) }
        async let files: Result<[RelatedItem], Error> = result { try await self.files(query, token) }
        async let people: Result<[RelatedItem], Error> = result { try await self.people(query, token) }
        var results: Results = Results()
        switch await emails {
        case .success(let emails): results.emails = emails
        case .failure(let error): results.miss(.mail, error)
        }
        for (part, items) in await [(Part.tasks, tasks), (.notes, notes), (.files, files), (.people, people)] {
            switch items {
            case .success(let items): results.items += items
            case .failure(let error): results.miss(part, error)
            }
        }
        try Task.checkCancellation()
        return results
    }

    private func result<T: Sendable>(_ body: @Sendable () async throws -> T) async -> Result<T, Error> {
        do {
            return .success(try await body())
        } catch {
            return .failure(error)
        }
    }

    private func ask<Answer: Decodable>(_ url: URL, _ body: [String: any Sendable], _ token: String) async throws -> Answer {
        var request: URLRequest = URLRequest(url: url, timeoutInterval: 20.0)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("UnderveilMail-ios/\(Bundle.main.version)", forHTTPHeaderField: "User-Agent")
        let (data, response): (Data, URLResponse) = try await send(request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300:
            do {
                return try JSONDecoder().decode(Answer.self, from: data)
            } catch {
                throw Failure.unexpectedAnswer
            }
        case 401, 403: throw Failure.refused
        default: throw Failure.unexpectedAnswer
        }
    }
}

// MARK: - Life
private extension RelatedSearch {
    struct LifeAnswer: Decodable {
        struct Found: Decodable {
            struct Source: Decodable {
                let source_id: String?
            }

            struct Metadata: Decodable {
                let subject, from, date, message_id: String?
                let carrier, tracking_number, status, sender: String?
                let display_name, org, primary_email: String?
                let title, filename: String?
            }

            let id, type: String
            let score: Double
            let snippet: String?
            let source_ref: Source?
            let metadata: Metadata?
        }

        let results: [Found]?
    }

    func life(_ text: String, _ types: [String], limit: Int, closeness: Double, _ token: String) async throws -> [LifeAnswer.Found] {
        let answer: LifeAnswer = try await ask(Self.life, ["query": text, "types": types, "limit": limit], token)
        return (answer.results ?? []).filter { $0.score >= closeness }
    }

    func emails(_ query: RelatedQuery, _ token: String) async throws -> [RelatedEmail] {
        try await life(query.text, ["email"], limit: 12, closeness: Closeness.email, token).map { found in
            RelatedEmail(
                id: found.id,
                serverID: found.source_ref?.source_id.flatMap { $0.contains("/") ? $0.split(separator: "/").last.map(String.init) : nil },
                messageID: found.metadata?.message_id,
                subject: found.metadata?.subject ?? "",
                sender: found.metadata?.from ?? "",
                date: found.metadata?.date.flatMap(Date.init(rfc3339:)))
        }
    }

    func files(_ query: RelatedQuery, _ token: String) async throws -> [RelatedItem] {
        try await life(query.text, ["document", "package"], limit: 5, closeness: Closeness.file, token).map { found in
            let metadata: LifeAnswer.Found.Metadata? = found.metadata
            guard found.type == "package" else {
                return RelatedItem(id: found.id, kind: .file, title: metadata?.title ?? metadata?.filename ?? found.snippet ?? "", text: found.snippet ?? "")
            }
            let detail: String = [metadata?.carrier, metadata?.status?.replacing("_", with: " ")].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return RelatedItem(
                id: found.id, kind: .file, title: [metadata?.sender, metadata?.tracking_number].compactMap { $0 }.first { !$0.isEmpty } ?? "", detail: detail,
                text: [metadata?.tracking_number, found.snippet].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    func people(_ query: RelatedQuery, _ token: String) async throws -> [RelatedItem] {
        guard !query.person.isEmpty else { return [] }
        return try await life(query.person, ["contact"], limit: 3, closeness: Closeness.person, token).map { found in
            let metadata: LifeAnswer.Found.Metadata? = found.metadata
            let detail: String = [metadata?.org, metadata?.primary_email].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return RelatedItem(id: found.id, kind: .person, title: metadata?.display_name ?? "", detail: detail, text: found.snippet ?? "")
        }
    }
}

// MARK: - Engram and PBJ
private extension RelatedSearch {
    struct NotesAnswer: Decodable {
        struct Found: Decodable {
            // Notes hold anything here, so nothing else may be expected of it
            struct Metadata: Decodable {
                let title: String?

                private enum CodingKeys: CodingKey { case title }

                init(from decoder: Decoder) throws {
                    title = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .title)
                }
            }

            let id: String
            let content: String
            let score: Double
            let created_at: String?
            let collections: [String]?
            let metadata: Metadata?
        }

        let results: [Found]?
    }

    func notes(_ query: RelatedQuery, _ token: String) async throws -> [RelatedItem] {
        let answer: NotesAnswer = try await ask(Self.notes, ["query": query.text, "limit": 5, "score_threshold": Closeness.note], token)
        return (answer.results ?? []).filter { $0.score >= Closeness.note }.map { found in
            let title: String = found.metadata?.title ?? found.content.firstLine
            // The title needn't be there twice
            let text: String = found.content.firstLine == title ? found.content.withoutFirstLine : found.content
            let detail: [String] = [found.collections?.first, found.created_at.flatMap(Date.init(rfc3339:))?.day].compactMap { $0 }
            return RelatedItem(
                id: found.id, kind: .note, title: title, detail: detail.joined(separator: " · "), text: text)
        }
    }

    struct TasksAnswer: Decodable {
        struct Found: Decodable {
            struct Entry: Decodable {
                let id, content: String
                let status, entry_date, due_date, collection: String?
            }

            let entry: Entry
            let distance: Double
        }

        let results: [Found]?
    }

    func tasks(_ query: RelatedQuery, _ token: String) async throws -> [RelatedItem] {
        let answer: TasksAnswer = try await ask(Self.tasks, ["query": query.text, "entry_type": "task", "limit": 5], token)
        return (answer.results ?? []).filter { $0.distance <= Closeness.taskDistance }.map(\.entry).map { entry in
            let detail: [String] = [entry.collection, (entry.due_date ?? entry.entry_date).map { String($0.prefix(10)) }].compactMap { $0 }
            return RelatedItem(
                id: entry.id, kind: .task, title: entry.content.firstLine, detail: detail.joined(separator: " · "), text: entry.content, isDone: entry.status == "done",
                url: URL(string: "underveil://entry/\(entry.id)"))
        }
    }
}

private extension String {
    /// The first line that says something, without the marks of a Markdown heading.
    var firstLine: String {
        let line: Substring = split(whereSeparator: \.isNewline).first { $0.contains(where: \.isLetter) } ?? ""
        return line.trimmingCharacters(in: CharacterSet(charactersIn: "#*").union(.whitespaces))
    }
}

private extension String {
    /// What comes after ``firstLine``, if that is the first line at all.
    var withoutFirstLine: String {
        guard let end: Index = trimmingPrefix(while: \.isNewline).firstIndex(where: \.isNewline) else { return "" }
        return trimmingPrefix(while: \.isNewline)[end...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension Date {
    /// Services differ in whether they give fractions of a second.
    init?(rfc3339 text: String) {
        guard let date: Date = (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) else { return nil }
        self = date
    }
}
#endif
