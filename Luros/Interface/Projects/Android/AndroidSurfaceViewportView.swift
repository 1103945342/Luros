import Darwin
import LurosCore
import QuartzCore
import UIKit

/// Zero-copy shared-memory Android 15 framebuffer viewport (`display.shm`) +
/// low-latency multi-touch UDP packet forwarder (`127.0.0.1:15556`).
@MainActor
final class AndroidSurfaceViewportView: UIView {
    private static let displayMagic: UInt32 = 0x4C555244
    private static let dataOffset = 4096

    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: AndroidSurfaceViewportView?
        @objc func tick(_ link: CADisplayLink) {
            owner?.renderFrameIfUpdated()
        }
    }

    private struct TouchPacket {
        var type: UInt32
        var pointerID: Int32
        var x: Int32
        var y: Int32
        var timestampUS: UInt64
    }

    var onFrameRendered: ((Int, Int, Double) -> Void)?

    private let imageLayer = CALayer()
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var shmFD: Int32 = -1
    private var mappedPtr: UnsafeMutableRawPointer?
    private var mappedLength: Int = 0
    private var lastFrameSeq: UInt32 = 0
    private var displayLink: CADisplayLink?
    private let linkProxy = DisplayLinkProxy()

    private var touchSocketFD: Int32 = -1
    private var touchDestAddr = sockaddr_in()
    private var currentSurfaceSize: (w: Int, h: Int) = (540, 1170)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isMultipleTouchEnabled = true
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.magnificationFilter = .linear
        imageLayer.minificationFilter = .linear
        layer.addSublayer(imageLayer)
        linkProxy.owner = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        displayLink?.invalidate()
        displayLink = nil
        if let ptr = mappedPtr, mappedLength > 0 {
            munmap(ptr, mappedLength)
        }
        if shmFD >= 0 {
            Darwin.close(shmFD)
        }
        if touchSocketFD >= 0 {
            Darwin.close(touchSocketFD)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    func startDisplay() {
        guard displayLink == nil else { return }
        openTouchSocketIfNeeded()
        let link = CADisplayLink(target: linkProxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopDisplay() {
        displayLink?.invalidate()
        displayLink = nil
        imageLayer.contents = nil
        unmapSharedMemory()
        lastFrameSeq = 0
    }

    private func unmapSharedMemory() {
        if let ptr = mappedPtr, mappedLength > 0 {
            munmap(ptr, mappedLength)
        }
        mappedPtr = nil
        mappedLength = 0
        if shmFD >= 0 {
            Darwin.close(shmFD)
            shmFD = -1
        }
    }

    private func ensureSharedMemoryMapped() -> UnsafeRawPointer? {
        if let ptr = mappedPtr {
            let magic = ptr.load(fromByteOffset: 0, as: UInt32.self)
            let w = Int(ptr.load(fromByteOffset: 8, as: UInt32.self))
            let h = Int(ptr.load(fromByteOffset: 12, as: UInt32.self))
            let stride = Int(ptr.load(fromByteOffset: 16, as: UInt32.self))
            let needed = Self.dataOffset + stride * h * 2
            if magic == Self.displayMagic, w > 0, h > 0, needed <= mappedLength {
                return UnsafeRawPointer(ptr)
            }
            unmapSharedMemory()
        }

        let shmPath = DataFolder.app.androidRuntime.appendingPathComponent("display.shm").path
        let fd = Darwin.open(shmPath, O_RDONLY)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= Int64(Self.dataOffset + 4096) else {
            Darwin.close(fd)
            return nil
        }
        let len = Int(st.st_size)
        let ptr = mmap(nil, len, PROT_READ, MAP_SHARED, fd, 0)
        guard let ptr, ptr != MAP_FAILED else {
            Darwin.close(fd)
            return nil
        }
        shmFD = fd
        mappedPtr = ptr
        mappedLength = len
        return UnsafeRawPointer(ptr)
    }

    private func renderFrameIfUpdated() {
        guard let base = ensureSharedMemoryMapped() else { return }
        OSMemoryBarrier()
        let magic = base.load(fromByteOffset: 0, as: UInt32.self)
        guard magic == Self.displayMagic else { return }

        let seq = base.load(fromByteOffset: 28, as: UInt32.self)
        guard seq != lastFrameSeq else { return }

        let width = Int(base.load(fromByteOffset: 8, as: UInt32.self))
        let height = Int(base.load(fromByteOffset: 12, as: UInt32.self))
        let stride = Int(base.load(fromByteOffset: 16, as: UInt32.self))
        let activeBuf = Int(base.load(fromByteOffset: 24, as: UInt32.self) & 1)
        let fpsX10 = Double(base.load(fromByteOffset: 32, as: UInt32.self)) / 10.0

        let bufSize = stride * height
        let offset = Self.dataOffset + activeBuf * bufSize
        guard width > 0, height > 0, stride >= width * 4, offset + bufSize <= mappedLength else { return }

        let planePtr = base.advanced(by: offset)
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: planePtr,
            size: bufSize,
            releaseData: { _, _, _ in }
        ) else {
            return
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: stride,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.contents = image
            CATransaction.commit()
            lastFrameSeq = seq
            currentSurfaceSize = (width, height)
            onFrameRendered?(width, height, fpsX10)
        }
    }

    // MARK: - Touch Input Forwarding

    private func openTouchSocketIfNeeded() {
        guard touchSocketFD < 0 else { return }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(15556).bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)
        touchSocketFD = fd
        touchDestAddr = addr
    }

    private func aspectFitRect() -> CGRect {
        let w = CGFloat(currentSurfaceSize.w)
        let h = CGFloat(currentSurfaceSize.h)
        guard w > 0, h > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = min(bounds.width / w, bounds.height / h)
        let rw = w * scale
        let rh = h * scale
        return CGRect(x: (bounds.width - rw) * 0.5, y: (bounds.height - rh) * 0.5, width: rw, height: rh)
    }

    private func sendTouches(_ touches: Set<UITouch>, kind: UInt32) {
        openTouchSocketIfNeeded()
        guard touchSocketFD >= 0 else { return }
        let rect = aspectFitRect()
        let sw = Double(currentSurfaceSize.w)
        let sh = Double(currentSurfaceSize.h)
        let ts = UInt64(Date().timeIntervalSince1970 * 1_000_000)

        for touch in touches {
            let pt = touch.location(in: self)
            let nx = min(1.0, max(0.0, (Double(pt.x - rect.minX) / Double(max(1, rect.width)))))
            let ny = min(1.0, max(0.0, (Double(pt.y - rect.minY) / Double(max(1, rect.height)))))
            var pkt = TouchPacket(
                type: kind,
                pointerID: Int32(truncatingIfNeeded: touch.hash),
                x: Int32((nx * sw).rounded()),
                y: Int32((ny * sh).rounded()),
                timestampUS: ts
            )
            var dest = touchDestAddr
            _ = withUnsafeBytes(of: &pkt) { bytes in
                withUnsafePointer(to: &dest) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                        Darwin.sendto(
                            touchSocketFD,
                            bytes.baseAddress,
                            bytes.count,
                            0,
                            saPtr,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        sendTouches(touches, kind: 0)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        sendTouches(touches, kind: 1)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        sendTouches(touches, kind: 2)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        sendTouches(touches, kind: 3)
    }
}
