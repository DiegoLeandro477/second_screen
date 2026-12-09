import Foundation
import Network

/// TCP server that waits for ONE phone at a time and sends messages to it.
///
/// If the network is slower than the video, delta frames are dropped and the
/// server asks the encoder for a new key frame, so the phone never shows a
/// broken image and the delay never grows.
final class NetworkServer {
    enum MessageKind {
        /// Configuration messages (size, SPS, PPS). Never dropped.
        case essential
        /// A key frame. Never dropped. Ends the "waiting for key frame" state.
        case keyFrame
        /// A normal frame. Can be dropped when the network is behind.
        case deltaFrame
    }

    var onClientConnected: (() -> Void)?
    var onKeyFrameNeeded: (() -> Void)?
    var onStatusChanged: ((String) -> Void)?

    private let port: NWEndpoint.Port
    private let networkQueue = DispatchQueue(label: "second.screen.network.server")
    private var listener: NWListener?
    private var activeConnection: NWConnection?

    // These variables are only touched on networkQueue.
    private var pendingSendCount = 0
    private var isWaitingForKeyFrame = true
    private let maximumPendingSends = 3

    init(port: UInt16) {
        self.port = NWEndpoint.Port(rawValue: port)!
    }

    func start() throws {
        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.noDelay = true // Send small packets right away (lower latency).
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)

        let newListener = try NWListener(using: parameters, on: port)
        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.onStatusChanged?("Waiting for the phone on port \(self.port.rawValue)")
            case .failed(let error):
                self.onStatusChanged?("Server failed: \(error)")
            default:
                break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.acceptConnection(connection)
        }
        newListener.start(queue: networkQueue)
        listener = newListener
    }

    func stop() {
        networkQueue.async { [weak self] in
            self?.listener?.cancel()
            self?.activeConnection?.cancel()
            self?.listener = nil
            self?.activeConnection = nil
        }
    }

    func send(_ message: Data, kind: MessageKind) {
        networkQueue.async { [weak self] in
            guard let self, let connection = self.activeConnection else { return }

            switch kind {
            case .essential:
                break
            case .keyFrame:
                self.isWaitingForKeyFrame = false
            case .deltaFrame:
                if self.isWaitingForKeyFrame { return }
                if self.pendingSendCount >= self.maximumPendingSends {
                    // The network is behind: drop this frame and restart from a key frame.
                    self.isWaitingForKeyFrame = true
                    self.onKeyFrameNeeded?()
                    return
                }
            }

            self.pendingSendCount += 1
            connection.send(content: message, completion: .contentProcessed { [weak self] error in
                // This completion also runs on networkQueue.
                self?.pendingSendCount -= 1
                if let error {
                    self?.onStatusChanged?("Send error: \(error)")
                }
            })
        }
    }

    // Runs on networkQueue.
    private func acceptConnection(_ connection: NWConnection) {
        activeConnection?.cancel() // Only one phone at a time: the newest one wins.
        activeConnection = connection
        pendingSendCount = 0
        isWaitingForKeyFrame = true

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.onStatusChanged?("Phone connected: \(connection.endpoint)")
                self.onClientConnected?()
            case .failed, .cancelled:
                if self.activeConnection === connection {
                    self.activeConnection = nil
                    self.onStatusChanged?("Phone disconnected. Waiting again...")
                }
            default:
                break
            }
        }
        connection.start(queue: networkQueue)
    }
}
