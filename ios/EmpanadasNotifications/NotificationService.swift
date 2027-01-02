import ImageIO
import Intents
import UIKit
import UserNotifications

/// Runs as a message's notification arrives: opens encrypted words on the device and adds the sender's picture. Anything that fails leaves what the site sent.
final class NotificationService: UNNotificationServiceExtension {
    private let delivery = Delivery()

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let sender = MessagePreview.sender(content.userInfo) else {
            contentHandler(request.content)
            return
        }
        let store = MessagePreviewStore.load()
        // Words kept out of notifications, or messages behind Face ID: who writes stays out of Siri's suggestions too.
        delivery.donates = store?.hidesText == false
        if let body = MessagePreview.body(content.userInfo, said: content.body, store: store, key: MessagePreviewKeychain.key()) {
            content.body = body
        }
        delivery.group = MessagePreview.group(content.userInfo)?.name
        delivery.begin(content, handler: contentHandler)
        guard let picture = sender.picture else {
            delivery.finish(from: sender.id, name: sender.name, picture: nil)
            return
        }
        let delivery = delivery
        let (id, name) = (sender.id, sender.name)
        URLSession.shared.dataTask(with: URLRequest(url: picture, timeoutInterval: 10)) { data, response, _ in
            let found = (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
            delivery.finish(from: id, name: name, picture: found.flatMap(Self.small))
        }.resume()
    }

    /// No larger than it is drawn. An extension has little memory, and one that runs out is ended: the message would then show as the site sent it, still sealed.
    private static func small(_ data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 256]
        return CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
            .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
            .flatMap { UIImage(cgImage: $0).pngData() }
    }

    override func serviceExtensionTimeWillExpire() {
        delivery.expire()
    }
}

/// Answers the system once, from whichever comes first: the picture or the time running out.
private final class Delivery: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: (content: UNMutableNotificationContent, handler: (UNNotificationContent) -> Void)?
    /// Set before begin(), read after it.
    var donates = false
    /// What the group it was sent in is called.
    var group: String?

    func begin(_ content: UNMutableNotificationContent, handler: @escaping (UNNotificationContent) -> Void) {
        lock.withLock { waiting = (content, handler) }
    }

    func expire() {
        guard let (content, handler) = take() else { return }
        handler(content)
    }

    func finish(from id: String, name: String, picture: Data?) {
        guard let (content, handler) = take() else { return }
        handler(Self.fromPerson(content, id: id, name: name.isEmpty ? content.title : name, picture: picture, group: group, donates: donates))
    }

    private func take() -> (content: UNMutableNotificationContent, handler: (UNNotificationContent) -> Void)? {
        lock.withLock {
            defer { waiting = nil }
            return waiting
        }
    }

    /// The system is told who wrote, never what.
    private static func fromPerson(_ content: UNMutableNotificationContent, id: String, name: String, picture: Data?, group: String?, donates: Bool) -> UNNotificationContent {
        let person = INPerson(personHandle: INPersonHandle(value: id, type: .unknown), nameComponents: nil, displayName: name,
                              image: picture.map { INImage(imageData: $0) }, contactIdentifier: nil, customIdentifier: id)
        let me = group.map { _ in
            [INPerson(personHandle: INPersonHandle(value: nil, type: .unknown), nameComponents: nil, displayName: nil, image: nil,
                      contactIdentifier: nil, customIdentifier: nil, isMe: true, suggestionType: .none)]
        }
        let intent = INSendMessageIntent(recipients: me, outgoingMessageType: .outgoingMessageText, content: nil,
                                         speakableGroupName: group.map { INSpeakableString(spokenPhrase: $0) },
                                         conversationIdentifier: content.threadIdentifier, serviceName: nil, sender: person, attachments: nil)
        // A group's notification draws the group's picture, which would be none.
        if group != nil, let picture { intent.setImage(INImage(imageData: picture), forParameterNamed: \.speakableGroupName) }
        if donates {
            let interaction = INInteraction(intent: intent, response: nil)
            interaction.direction = .incoming
            interaction.donate(completion: nil)
        }
        return (try? content.updating(from: intent)) ?? content
    }
}
