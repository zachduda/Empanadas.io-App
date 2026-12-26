import Foundation

struct FeedbackDraft: Equatable {
    let subject: Int
    let message: String
    let wantsReply: Bool
}

@MainActor
@Observable
final class FeedbackModel {
    let reason: Int?
    private(set) var form: FeedbackForm?
    private(set) var isLoading = false
    private(set) var loadError: AccountError?

    var subjectID: Int?
    var message = ""
    var wantsReply = true

    private(set) var isSending = false
    private(set) var sent = false
    private(set) var replyRequested = false
    var sendError: String?
    var needsCaptcha = false

    init(reason: Int?) {
        self.reason = reason
    }

    var subject: FeedbackForm.Subject? { form?.subject(subjectID) }

    var cleanedMessage: String { FeedbackForm.cleaned(message) }

    var canSend: Bool {
        guard let form, let subject, !isSending, !sent else { return false }
        return form.accepts(message, for: subject)
    }

    /// A reload after a failure keeps what the player already typed.
    func load(app: AppModel) async {
        if isLoading { guard await loadEnded({ isLoading }) else { return } }
        guard form == nil else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let fresh = try await app.account.feedbackForm()
            form = fresh
            subjectID = fresh.initialSubject(reason).id
            restore(app.feedbackDraft)
        } catch let error as AccountError {
            guard !Task.isCancelled else { return }
            if error == .signedOut { app.observe(.unsure) }
            loadError = error
        } catch {
            guard !Task.isCancelled else { return }
            loadError = .network
        }
    }

    /// One about something else waits for its own subject.
    private func restore(_ draft: FeedbackDraft?) {
        guard message.isEmpty, let draft, form?.subject(draft.subject) != nil, reason == nil || subjectID == draft.subject else { return }
        subjectID = draft.subject
        message = draft.message
        wantsReply = draft.wantsReply
    }

    func keepDraft(app: AppModel) {
        guard app.session == .signedIn, !sent, let subjectID else { return }
        if !cleanedMessage.isEmpty {
            app.feedbackDraft = FeedbackDraft(subject: subjectID, message: message, wantsReply: wantsReply)
        } else if app.feedbackDraft?.subject == subjectID {
            app.feedbackDraft = nil
        }
    }

    func send(app: AppModel) async {
        guard canSend, let subject else { return }
        isSending = true
        defer { isSending = false }
        let reply = subject.offersReply && wantsReply
        do {
            try await app.account.sendFeedback(subject: subject.id, message: message, wantsReply: reply)
            replyRequested = reply
            sent = true
            if app.feedbackDraft?.subject == subject.id { app.feedbackDraft = nil }
            Haptics.play("success")
        } catch {
            Haptics.play("error")
            switch error as? AccountError {
            case .signedOut?:
                app.observe(.unsure)
            case .needsCaptcha?:
                needsCaptcha = true
            case let error?:
                sendError = error.localizedDescription
            case nil:
                sendError = AccountError.network.localizedDescription
            }
        }
    }
}
